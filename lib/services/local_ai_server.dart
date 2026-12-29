import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter/services.dart' show rootBundle;
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/services/llama_local_service.dart';

class _PayloadTooLargeException implements Exception {
  final int maxBytes;
  const _PayloadTooLargeException(this.maxBytes);
}

/// Snapshot of a recent HTTP client connected to [PaiosLocalAiServer].
class LocalServerClientInfo {
  final String ip;
  final String label;
  final String userAgent;
  final DateTime lastSeen;
  final int requestCount;

  const LocalServerClientInfo({
    required this.ip,
    required this.label,
    required this.userAgent,
    required this.lastSeen,
    required this.requestCount,
  });
}

/// Event types emitted during a live PAIOS evaluation or generation trace.
enum PaiosEvalEventType {
  chunk,
  thought,
  status,
  toolCall,
  toolResult,
  continuation,
  result,
}

/// A live evaluation event emitted while `AIEngine.generateStream()` runs.
class PaiosEvalEvent {
  final PaiosEvalEventType type;
  final Map<String, dynamic> data;

  const PaiosEvalEvent({
    required this.type,
    required this.data,
  });

  String get sseEventName => switch (type) {
        PaiosEvalEventType.chunk => 'chunk',
        PaiosEvalEventType.thought => 'thought',
        PaiosEvalEventType.status => 'status',
        PaiosEvalEventType.toolCall => 'tool_call',
        PaiosEvalEventType.toolResult => 'tool_result',
        PaiosEvalEventType.continuation => 'continuation',
        PaiosEvalEventType.result => 'result',
      };
}

/// Full diagnostic trace captured during a single turn through `AIEngine.generateStream()`.
class PaiosEvalTrace {
  final String prompt;
  final String sessionId;
  String chatKey;
  String modelVersion;
  bool isDemoMode;
  bool isNanoV4;
  final List<String> rawChunks = <String>[];
  String rawUntrimmedText = '';
  String committedText = '';
  int deletedTailChars = 0;
  String deletedTailText = '';
  String thoughtProcess = '';
  final List<Map<String, dynamic>> toolCalls = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> continuationRounds = <Map<String, dynamic>>[];
  int ttftMs = 0;
  int totalMs = 0;
  int tokenCount = 0;
  double tokensPerSec = 0.0;
  String? error;

  PaiosEvalTrace({
    required this.prompt,
    required this.sessionId,
    required this.chatKey,
    required this.modelVersion,
    required this.isDemoMode,
    required this.isNanoV4,
  });

  /// Computes [deletedTailChars] and [deletedTailText] deterministically from
  /// [rawUntrimmedText] vs [committedText].
  void finalizeCommit({
    required String rawUntrimmed,
    required String committed,
    String? finalThought,
    int? elapsedMs,
    int? tokens,
    String? errorMsg,
  }) {
    rawUntrimmedText = rawUntrimmed;
    committedText = committed;
    if (finalThought != null && finalThought.trim().isNotEmpty) {
      thoughtProcess = finalThought.trim();
    }
    if (rawUntrimmed.isNotEmpty &&
        committed.isNotEmpty &&
        rawUntrimmed.length > committed.length &&
        rawUntrimmed.startsWith(committed)) {
      deletedTailText = rawUntrimmed.substring(committed.length);
      deletedTailChars = deletedTailText.trim().isEmpty
          ? 0
          : (rawUntrimmed.length - committed.length);
      if (deletedTailChars == 0) {
        deletedTailText = '';
      }
    } else {
      deletedTailChars = 0;
      deletedTailText = '';
    }
    if (elapsedMs != null && elapsedMs >= 0) {
      totalMs = elapsedMs;
    }
    if (tokens != null && tokens >= 0) {
      tokenCount = tokens;
    }
    if (tokenCount <= 0 && committedText.trim().isNotEmpty) {
      tokenCount = committedText.trim().split(RegExp(r'\s+')).length;
    }
    if (totalMs > 0 && tokenCount > 0) {
      tokensPerSec =
          double.parse(((tokenCount * 1000.0) / totalMs).toStringAsFixed(2));
    } else {
      tokensPerSec = 0.0;
    }
    if (errorMsg != null && errorMsg.trim().isNotEmpty) {
      error = errorMsg.trim();
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'prompt': prompt,
        'session_id': sessionId,
        'chat_key': chatKey,
        'model_version': modelVersion,
        'is_demo_mode': isDemoMode,
        'is_nano_v4': isNanoV4,
        'raw_chunks': List<String>.unmodifiable(rawChunks),
        'raw_untrimmed_text': rawUntrimmedText,
        'committed_text': committedText,
        'deleted_tail_chars': deletedTailChars,
        'deleted_tail_text': deletedTailText,
        'thought_process': thoughtProcess,
        'tool_calls': List<Map<String, dynamic>>.unmodifiable(toolCalls),
        'continuation_rounds':
            List<Map<String, dynamic>>.unmodifiable(continuationRounds),
        'ttft_ms': ttftMs,
        'total_ms': totalMs,
        'token_count': tokenCount,
        'tokens_per_sec': tokensPerSec,
        'error': error,
      };
}

/// Active per-turn trace collector attached to `AIEngine` during generation.
class PaiosTurnTraceCollector {
  final PaiosEvalTrace trace;
  final void Function(PaiosEvalEvent event)? onEvent;
  final Stopwatch _stopwatch = Stopwatch()..start();
  final Completer<PaiosEvalTrace> _completer = Completer<PaiosEvalTrace>();
  String _lastObservedDisplayedText = '';
  String _lastObservedThought = '';
  bool _recordedTtft = false;
  bool _completed = false;

  PaiosTurnTraceCollector({
    required this.trace,
    this.onEvent,
  });

  Future<PaiosEvalTrace> get future => _completer.future;
  bool get isCompleted => _completed;

  void _ensureTtft() {
    if (!_recordedTtft) {
      _recordedTtft = true;
      trace.ttftMs = _stopwatch.elapsedMilliseconds;
    }
  }

  /// Records a raw cumulative or delta stream update from AICore or Demo Mode.
  void onTextUpdate(String fullDisplayedText, {String? rawDeltaOverride}) {
    _ensureTtft();
    String delta = '';
    if (rawDeltaOverride != null && rawDeltaOverride.isNotEmpty) {
      delta = rawDeltaOverride;
    } else if (fullDisplayedText.length > _lastObservedDisplayedText.length &&
        fullDisplayedText.startsWith(_lastObservedDisplayedText)) {
      delta = fullDisplayedText.substring(_lastObservedDisplayedText.length);
    } else if (fullDisplayedText != _lastObservedDisplayedText) {
      delta = fullDisplayedText;
    }
    _lastObservedDisplayedText = fullDisplayedText;
    if (delta.isNotEmpty) {
      trace.rawChunks.add(delta);
      onEvent?.call(
        PaiosEvalEvent(
          type: PaiosEvalEventType.chunk,
          data: <String, dynamic>{
            'delta': delta,
            'text': fullDisplayedText,
            'elapsed_ms': _stopwatch.elapsedMilliseconds,
          },
        ),
      );
    }
  }

  /// Reset cumulative displayed text tracking when tool call resets `responseText` for synthesis.
  void resetDisplayedTextBaseline() {
    _lastObservedDisplayedText = '';
  }

  void onThoughtUpdate(String currentThought) {
    final trimmed = currentThought.trim();
    if (trimmed.isEmpty || trimmed == _lastObservedThought) return;
    _ensureTtft();
    String delta = trimmed;
    if (trimmed.length > _lastObservedThought.length &&
        trimmed.startsWith(_lastObservedThought)) {
      delta = trimmed.substring(_lastObservedThought.length);
    }
    _lastObservedThought = trimmed;
    trace.thoughtProcess = trimmed;
    onEvent?.call(
      PaiosEvalEvent(
        type: PaiosEvalEventType.thought,
        data: <String, dynamic>{
          'delta': delta,
          'thought': trimmed,
          'elapsed_ms': _stopwatch.elapsedMilliseconds,
        },
      ),
    );
  }

  void onStatus(String status) {
    onEvent?.call(
      PaiosEvalEvent(
        type: PaiosEvalEventType.status,
        data: <String, dynamic>{
          'status': status,
          'elapsed_ms': _stopwatch.elapsedMilliseconds,
        },
      ),
    );
  }

  void onToolCall({
    required String app,
    required String tool,
    required Map<String, dynamic> arguments,
  }) {
    _ensureTtft();
    onEvent?.call(
      PaiosEvalEvent(
        type: PaiosEvalEventType.toolCall,
        data: <String, dynamic>{
          'app': app,
          'tool': tool,
          'arguments': arguments,
          'elapsed_ms': _stopwatch.elapsedMilliseconds,
        },
      ),
    );
  }

  void onToolResult({
    required String app,
    required String tool,
    required Map<String, dynamic> arguments,
    required dynamic result,
    required int durationMs,
  }) {
    _ensureTtft();
    final entry = <String, dynamic>{
      'app': app,
      'tool': tool,
      'arguments': arguments,
      'result': result,
      'duration_ms': durationMs,
    };
    trace.toolCalls.add(entry);
    onEvent?.call(
      PaiosEvalEvent(
        type: PaiosEvalEventType.toolResult,
        data: entry,
      ),
    );
  }

  void onContinuationRound({
    required int round,
    required String? finishReason,
    required int netAddedChars,
    required bool loopDetected,
  }) {
    final entry = <String, dynamic>{
      'round': round,
      'finish_reason': finishReason ?? 'unknown',
      'net_added_chars': netAddedChars,
      'loop_detected': loopDetected,
    };
    trace.continuationRounds.add(entry);
    onEvent?.call(
      PaiosEvalEvent(
        type: PaiosEvalEventType.continuation,
        data: entry,
      ),
    );
  }

  void complete({
    required String rawUntrimmedText,
    required String committedText,
    required String chatKey,
    String? thoughtProcess,
    int? totalTokens,
    String? error,
  }) {
    if (_completed) return;
    _completed = true;
    _stopwatch.stop();
    if (!_recordedTtft) {
      trace.ttftMs = _stopwatch.elapsedMilliseconds;
    }
    trace.chatKey = chatKey;
    trace.finalizeCommit(
      rawUntrimmed: rawUntrimmedText,
      committed: committedText,
      finalThought: thoughtProcess,
      elapsedMs: _stopwatch.elapsedMilliseconds,
      tokens: totalTokens,
      errorMsg: error,
    );
    onEvent?.call(
      PaiosEvalEvent(
        type: PaiosEvalEventType.result,
        data: trace.toJson(),
      ),
    );
    if (!_completer.isCompleted) {
      _completer.complete(trace);
    }
  }
}

/// Embedded pure `dart:io` HTTP Server providing OpenAI-compatible (`/v1/models`,
/// `/v1/chat/completions`) and Agent QA Terminal (`/paios/v1/status`,
/// `/paios/v1/eval`, `/paios/v1/control`) endpoints over loopback or LAN.
class PaiosLocalAiServer {
  static const int defaultPort = 11435;
  static const String defaultSessionId = '__local_api_default__';
  static const int _maxRecentClients = 8;
  static const int maxRequestBodyBytes = 20 * 1024 * 1024;
  static const String _backgroundBlockedMessage =
      'PAIOS is in the background on your phone. Reopen PAIOS in the foreground to run Gemini Nano.';

  /// Generates a cryptographically secure 32-byte (64-char hex) bearer token.
  static String generateApiToken() {
    final rng = Random.secure();
    final buf = StringBuffer();
    for (int i = 0; i < 32; i++) {
      buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  /// Removes any leftover temporary image files created for API requests.
  static Future<void> cleanupTempApiImages() async {
    try {
      final dir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}paios_api_images',
      );
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
  }

  static bool _constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    if (aBytes.length != bBytes.length) return false;
    int diff = 0;
    for (int i = 0; i < aBytes.length; i++) {
      diff |= aBytes[i] ^ bBytes[i];
    }
    return diff == 0;
  }

  static String _normalizeOpenAiFinishReason(String? raw) {
    final trimmed = raw?.trim().toLowerCase() ?? '';
    switch (trimmed) {
      case '':
      case '0':
      case 'null':
      case 'stop':
      case '-100':
        return 'stop';
      case '1':
      case 'max_tokens':
      case 'length':
        return 'length';
      case 'content_filter':
        return 'content_filter';
      default:
        return trimmed;
    }
  }

  static int _httpStatusForGenerationError(String error) {
    final lower = error.toLowerCase();
    if (_isBackgroundBlockedError(error) ||
        lower.contains('init failed') ||
        lower.contains('unavailable') ||
        lower.contains('not initialized') ||
        lower.contains('busy') ||
        lower.contains('timed out') ||
        lower.contains('timeout')) {
      return HttpStatus.serviceUnavailable;
    }
    return HttpStatus.internalServerError;
  }

  static Map<String, dynamic> _generationErrorPayload(String error) =>
      <String, dynamic>{
        'error': <String, dynamic>{
          'message': error.trim().isNotEmpty ? error.trim() : 'Generation failed',
          'type': 'server_error',
          'code': 'generation_error',
        },
      };

  static Map<String, dynamic> _backgroundBlockedErrorPayload() =>
      <String, dynamic>{
        'error': <String, dynamic>{
          'message': _backgroundBlockedMessage,
          'type': 'background_blocked',
          'code': 'aicore_background_blocked',
        },
      };

  static bool _isBackgroundBlockedError(String? error) {
    if (error == null || error.isEmpty) return false;
    final lower = error.toLowerCase();
    return lower.contains('errorcode 30') ||
        lower.contains('background usage is blocked');
  }

  final AIEngine engine;
  VoidCallback? onStateChanged;
  Duration backgroundWaitTimeout;
  HttpServer? _server;
  int _configuredPort = defaultPort;
  bool _allowLan = false;
  bool _webUiEnabled = true;
  bool _requireAuth = true;
  String _apiToken;
  int _requestsServed = 0;
  String? _lastError;
  List<String> _cachedLanIps = const <String>[];
  bool _isHandlingRequest = false;
  String? _activeRequestEndpoint;
  String? _activeRequestClient;
  double? _lastTokensPerSec;
  final Map<String, LocalServerClientInfo> _recentClientsByKey =
      <String, LocalServerClientInfo>{};
  final Map<String, String> _sessionChatKeys = <String, String>{};
  final Set<HttpResponse> _eventSubscribers = <HttpResponse>{};
  Timer? _eventKeepaliveTimer;
  Future<void> _generationQueue = Future<void>.value();

  PaiosLocalAiServer({
    required this.engine,
    int port = defaultPort,
    bool allowLan = false,
    bool requireAuth = true,
    String? apiToken,
    this.backgroundWaitTimeout = const Duration(seconds: 60),
  })  : _configuredPort = port,
        _allowLan = allowLan,
        _requireAuth = requireAuth,
        _apiToken = (apiToken != null && apiToken.trim().isNotEmpty)
            ? apiToken.trim()
            : generateApiToken();

  bool get isRunning => _server != null;
  int get port => _server?.port ?? _configuredPort;
  int get configuredPort => _configuredPort;
  bool get allowLan => _allowLan;
  bool get webUiEnabled => _webUiEnabled;
  set webUiEnabled(bool value) {
    if (_webUiEnabled == value) return;
    _webUiEnabled = value;
    _emitStateChanged();
  }

  bool get requireAuth => _requireAuth;
  set requireAuth(bool value) {
    if (_requireAuth == value) return;
    _requireAuth = value;
    _emitStateChanged();
  }

  String get apiToken => _apiToken;
  set apiToken(String value) {
    final trimmed = value.trim();
    final next = trimmed.isNotEmpty ? trimmed : generateApiToken();
    if (_apiToken == next) return;
    _apiToken = next;
    _emitStateChanged();
  }

  /// Generates and installs a fresh cryptographically random bearer token.
  String regenerateApiToken() {
    _apiToken = generateApiToken();
    _emitStateChanged();
    return _apiToken;
  }

  /// Updates the desired port without binding a socket when stopped.
  void setDesiredPort(int port) {
    final normalizedPort = (port >= 0 && port <= 65535) ? port : defaultPort;
    if (_configuredPort == normalizedPort) return;
    _configuredPort = normalizedPort;
    _emitStateChanged();
  }

  /// Updates the desired LAN binding flag without binding a socket when stopped.
  void setDesiredAllowLan(bool allowLan) {
    if (_allowLan == allowLan) return;
    _allowLan = allowLan;
    _emitStateChanged();
  }

  /// Updates whether the built-in Web UI is served at `/`.
  void setWebUiEnabled(bool enabled) {
    webUiEnabled = enabled;
  }
  int get requestsServed => _requestsServed;
  String? get lastError => _lastError;
  bool get isHandlingRequest => _isHandlingRequest;
  String? get activeRequestEndpoint => _activeRequestEndpoint;
  String? get activeRequestClient => _activeRequestClient;
  double? get lastTokensPerSec => _lastTokensPerSec;
  String get activeVariantModelId => _resolveActiveVariantModelId();

  List<LocalServerClientInfo> get recentClients {
    final list = _recentClientsByKey.values.toList()
      ..sort((a, b) => b.lastSeen.compareTo(a.lastSeen));
    if (list.length > _maxRecentClients) {
      return List<LocalServerClientInfo>.unmodifiable(
        list.sublist(0, _maxRecentClients),
      );
    }
    return List<LocalServerClientInfo>.unmodifiable(list);
  }

  /// Derives a friendly human-readable client label from an HTTP `User-Agent`.
  static String parseClientLabel(String userAgent) {
    final ua = userAgent.toLowerCase().trim();
    if (ua.isEmpty) return 'HTTP Client';
    if (ua.contains('android studio')) return 'Android Studio';
    if (ua.contains('jetbrains') ||
        ua.contains('intellij') ||
        ua.contains('pycharm') ||
        ua.contains('webstorm') ||
        ua.contains('clion') ||
        ua.contains('goland') ||
        ua.contains('rider')) {
      return 'JetBrains';
    }
    if (ua.contains('continue') ||
        ua.contains('vscode') ||
        ua.contains('vs code') ||
        ua.contains('visual studio code') ||
        ua.contains('cursor')) {
      return 'VS Code / Continue';
    }
    if (ua.contains('open-webui') ||
        ua.contains('open webui') ||
        ua.contains('openwebui')) {
      return 'Open WebUI';
    }
    if (ua.contains('curl/') || ua.startsWith('curl')) {
      return 'curl';
    }
    if (ua.contains('python') ||
        ua.contains('httpx') ||
        ua.contains('aiohttp') ||
        ua.contains('openai-python') ||
        ua.contains('urllib')) {
      return 'Python';
    }
    if (ua.contains('mozilla/') ||
        ua.contains('chrome/') ||
        ua.contains('safari/') ||
        ua.contains('firefox/') ||
        ua.contains('edg/')) {
      return 'Browser';
    }
    return 'HTTP Client';
  }

  void _emitStateChanged() {
    try {
      onStateChanged?.call();
    } catch (_) {}
    engine.notify();
  }

  LocalServerClientInfo _recordClientRequest(HttpRequest request) {
    final ip = request.connectionInfo?.remoteAddress.address.trim() ?? '127.0.0.1';
    final ua = request.headers.value(HttpHeaders.userAgentHeader)?.trim() ?? '';
    final customClient = request.headers.value('x-paios-client')?.trim() ?? '';
    final label = customClient.isNotEmpty ? customClient : parseClientLabel(ua);
    final key = '$ip|$label';
    final existing = _recentClientsByKey[key];
    final updated = LocalServerClientInfo(
      ip: ip,
      label: label,
      userAgent: ua,
      lastSeen: DateTime.now(),
      requestCount: (existing?.requestCount ?? 0) + 1,
    );
    _recentClientsByKey[key] = updated;

    if (_recentClientsByKey.length > _maxRecentClients) {
      final sortedEntries = _recentClientsByKey.entries.toList()
        ..sort((a, b) => b.value.lastSeen.compareTo(a.value.lastSeen));
      _recentClientsByKey
        ..clear()
        ..addEntries(sortedEntries.take(_maxRecentClients));
    }
    return updated;
  }

  void _recordTokensPerSec(double? tps) {
    if (tps != null && tps > 0 && tps.isFinite) {
      _lastTokensPerSec = double.parse(tps.toStringAsFixed(2));
    }
  }

  void _recordTokensPerSecFromMetrics({
    required int tokenCount,
    required String text,
    required int elapsedMs,
  }) {
    if (elapsedMs <= 0) return;
    final effectiveTokens = tokenCount > 0
        ? tokenCount
        : (text.trim().isEmpty ? 0 : text.trim().split(RegExp(r'\s+')).length);
    if (effectiveTokens <= 0) return;
    _recordTokensPerSec((effectiveTokens * 1000.0) / elapsedMs);
  }

  List<String> get urls {
    final activePort = port;
    final result = <String>['http://127.0.0.1:$activePort/v1'];
    if (_allowLan) {
      for (final ip in _cachedLanIps) {
        final url = 'http://$ip:$activePort/v1';
        if (!result.contains(url)) {
          result.add(url);
        }
      }
    }
    return List<String>.unmodifiable(result);
  }

  Future<void> refreshLanUrls() async {
    final ips = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && addr.address.trim().isNotEmpty) {
            ips.add(addr.address.trim());
          }
        }
      }
    } catch (_) {}
    _cachedLanIps = ips;
  }

  Future<bool> start({int? portOverride, bool? allowLanOverride}) async {
    if (portOverride != null) {
      _configuredPort = portOverride;
    }
    if (allowLanOverride != null) {
      _allowLan = allowLanOverride;
    }
    await stop();
    unawaited(cleanupTempApiImages());
    await refreshLanUrls();
    try {
      final bindAddress = _allowLan
          ? InternetAddress.anyIPv4
          : InternetAddress.loopbackIPv4;
      _server = await HttpServer.bind(
        bindAddress,
        _configuredPort,
        shared: true,
      );
      _server!.autoCompress = false;
      _lastError = null;
      _server!.listen(
        _handleHttpRequest,
        onError: (Object e) {
          _lastError = e.toString();
        },
        cancelOnError: false,
      );
      return true;
    } catch (e) {
      _lastError = e.toString();
      _server = null;
      return false;
    }
  }

  Future<void> stop() async {
    final srv = _server;
    _server = null;
    _isHandlingRequest = false;
    _activeRequestEndpoint = null;
    _activeRequestClient = null;
    _eventKeepaliveTimer?.cancel();
    _eventKeepaliveTimer = null;
    final subscribers = _eventSubscribers.toList();
    _eventSubscribers.clear();
    for (final sub in subscribers) {
      try {
        await sub.close();
      } catch (_) {}
    }
    if (srv != null) {
      try {
        await srv.close(force: true);
      } catch (_) {}
    }
    unawaited(cleanupTempApiImages());
  }

  void _removeEventSubscriber(HttpResponse response) {
    _eventSubscribers.remove(response);
    if (_eventSubscribers.isEmpty) {
      _eventKeepaliveTimer?.cancel();
      _eventKeepaliveTimer = null;
    }
  }

  void _ensureEventKeepaliveTimer() {
    if (_eventKeepaliveTimer != null || _eventSubscribers.isEmpty) return;
    _eventKeepaliveTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (_eventSubscribers.isEmpty) {
        _eventKeepaliveTimer?.cancel();
        _eventKeepaliveTimer = null;
        return;
      }
      final dead = <HttpResponse>[];
      for (final sub in _eventSubscribers.toList()) {
        try {
          sub.add(utf8.encode(': keepalive\n\n'));
        } catch (_) {
          dead.add(sub);
        }
      }
      for (final sub in dead) {
        _removeEventSubscriber(sub);
      }
    });
  }

  /// Sends periodic SSE comment keepalives (`: keepalive\n\n`) while an
  /// inference request is waiting on long prefill / TTFT so Web UI and OpenAI
  /// clients do not time out before the first token arrives.
  Timer _startSseKeepalive(
    HttpResponse response,
    bool Function() isClosed,
  ) {
    return Timer.periodic(const Duration(seconds: 8), (timer) {
      if (isClosed()) {
        timer.cancel();
        return;
      }
      try {
        response.add(utf8.encode(': keepalive\n\n'));
        unawaited(response.flush().catchError((_) {}));
      } catch (_) {
        timer.cancel();
      }
    });
  }

  Future<void> _handleEvents(HttpRequest request) async {
    final response = request.response;
    _applyCorsHeaders(request);
    response.statusCode = HttpStatus.ok;
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/event-stream; charset=utf-8',
    );
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    response.headers.set(HttpHeaders.connectionHeader, 'keep-alive');
    response.headers.set(HttpHeaders.contentEncodingHeader, 'identity');
    response.bufferOutput = false;

    _eventSubscribers.add(response);
    _ensureEventKeepaliveTimer();

    response.done.then(
      (_) => _removeEventSubscriber(response),
      onError: (_) => _removeEventSubscriber(response),
    );

    try {
      response.add(utf8.encode('event: connected\ndata: {"ok":true}\n\n'));
    } catch (_) {
      _removeEventSubscriber(response);
      try {
        await response.close();
      } catch (_) {}
    }
  }

  void broadcastEvent(String event, Map<String, dynamic> data) {
    if (_eventSubscribers.isEmpty) return;
    final bytes = utf8.encode('event: $event\ndata: ${jsonEncode(data)}\n\n');
    final dead = <HttpResponse>[];
    for (final sub in _eventSubscribers.toList()) {
      try {
        sub.add(bytes);
      } catch (_) {
        dead.add(sub);
      }
    }
    for (final sub in dead) {
      _removeEventSubscriber(sub);
    }
  }

  void notifyWakeWaiting({required String clientLabel}) {
    broadcastEvent('wake_waiting', <String, dynamic>{
      'waiting': true,
      'client': clientLabel,
    });
  }

  bool _isAllowedCorsOrigin(HttpRequest request, String origin) {
    final uri = Uri.tryParse(origin.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;

    final originHost = uri.host.toLowerCase();
    if (originHost == 'localhost' ||
        originHost == '127.0.0.1' ||
        originHost == '::1' ||
        originHost == '[::1]') {
      return true;
    }

    final int originPort =
        uri.hasPort ? uri.port : (scheme == 'https' ? 443 : 80);

    final hostHeader = request.headers.host?.trim().toLowerCase();
    final headerPort = request.headers.port ?? 0;
    if (hostHeader != null && hostHeader.isNotEmpty) {
      final effectiveHeaderPort = headerPort > 0 ? headerPort : port;
      if (originHost == hostHeader && originPort == effectiveHeaderPort) {
        return true;
      }
    }

    if (_allowLan && originPort == port) {
      for (final ip in _cachedLanIps) {
        if (originHost == ip.toLowerCase()) {
          return true;
        }
      }
    }

    return false;
  }

  void _applyCorsHeaders(HttpRequest request) {
    final response = request.response;
    response.headers.set('Vary', 'Origin');
    final origin = request.headers.value('origin')?.trim();
    if (origin != null &&
        origin.isNotEmpty &&
        _isAllowedCorsOrigin(request, origin)) {
      response.headers.set('Access-Control-Allow-Origin', origin);
      response.headers.set('Access-Control-Allow-Credentials', 'true');
    }
    response.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    response.headers.set(
      'Access-Control-Allow-Headers',
      'Content-Type, Authorization, Accept, X-Session-Id, X-PAIOS-Client',
    );
  }

  bool _requiresAuth(String method, String normalizedPath) {
    if (!_requireAuth) return false;
    if (method == 'OPTIONS') return false;
    if (method == 'GET' && normalizedPath == '/health') return false;
    if (normalizedPath.startsWith('/v1/') ||
        normalizedPath.startsWith('/paios/v1/') ||
        normalizedPath == '/models' ||
        normalizedPath == '/chat/completions' ||
        normalizedPath == '/completions') {
      return true;
    }
    return false;
  }

  bool _isAuthorized(HttpRequest request) {
    if (!_requireAuth) return true;
    final authHeader =
        request.headers.value(HttpHeaders.authorizationHeader)?.trim() ?? '';
    if (authHeader.length > 7 &&
        authHeader.substring(0, 7).toLowerCase() == 'bearer ') {
      final provided = authHeader.substring(7).trim();
      if (provided.isNotEmpty && _constantTimeEquals(provided, _apiToken)) {
        return true;
      }
    }
    final queryToken = request.uri.queryParameters['token']?.trim();
    if (queryToken != null &&
        queryToken.isNotEmpty &&
        _constantTimeEquals(queryToken, _apiToken)) {
      return true;
    }
    for (final cookie in request.cookies) {
      if (cookie.name == 'paios_token' &&
          cookie.value.isNotEmpty &&
          _constantTimeEquals(cookie.value, _apiToken)) {
        return true;
      }
    }
    return false;
  }

  Future<void> _sendJson(
    HttpRequest request,
    int statusCode,
    Map<String, dynamic> body,
  ) async {
    final response = request.response;
    _applyCorsHeaders(request);
    response.statusCode = statusCode;
    response.headers.contentType =
        ContentType('application', 'json', charset: 'utf-8');
    response.write(jsonEncode(body));
    await response.close();
  }

  Future<Map<String, dynamic>> _readJsonBody(HttpRequest request) async {
    if (request.contentLength > maxRequestBodyBytes) {
      throw const _PayloadTooLargeException(maxRequestBodyBytes);
    }
    final builder = BytesBuilder(copy: false);
    int totalBytes = 0;
    await for (final chunk in request) {
      totalBytes += chunk.length;
      if (totalBytes > maxRequestBodyBytes) {
        throw const _PayloadTooLargeException(maxRequestBodyBytes);
      }
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) return <String, dynamic>{};
    final raw = utf8.decode(bytes);
    if (raw.trim().isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
    throw const FormatException('Expected JSON object body');
  }

  /// Serializes generation turns so concurrent HTTP calls never collide on `AIEngine`.
  Future<T> _enqueueGeneration<T>(
    Future<T> Function() action, {
    String? endpoint,
    String? clientLabel,
  }) {
    final completer = Completer<T>();
    _generationQueue = _generationQueue.then((_) async {
      _isHandlingRequest = true;
      _activeRequestEndpoint = endpoint;
      _activeRequestClient = clientLabel;
      _emitStateChanged();
      try {
        final res = await action();
        completer.complete(res);
      } catch (e, st) {
        completer.completeError(e, st);
      } finally {
        _isHandlingRequest = false;
        _activeRequestEndpoint = null;
        _activeRequestClient = null;
        _emitStateChanged();
      }
    });
    return completer.future;
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    _applyCorsHeaders(request);
    if (request.method.toUpperCase() == 'OPTIONS') {
      request.response.statusCode = HttpStatus.noContent;
      await request.response.close();
      return;
    }

    _requestsServed++;
    final clientInfo = _recordClientRequest(request);
    _emitStateChanged();

    final path = request.uri.path.replaceAll(RegExp(r'/+$'), '');
    final normalizedPath = path.isEmpty ? '/' : path;
    final method = request.method.toUpperCase();

    if (_requiresAuth(method, normalizedPath) && !_isAuthorized(request)) {
      request.response.headers.set(
        HttpHeaders.wwwAuthenticateHeader,
        'Bearer realm="PAIOS Local AI Server"',
      );
      await _sendJson(
        request,
        HttpStatus.unauthorized,
        <String, dynamic>{
          'error': <String, dynamic>{
            'message': 'Missing or invalid Bearer token',
            'type': 'authentication_error',
            'code': 'invalid_api_key',
          },
        },
      );
      return;
    }

    if (_shouldTriggerExternalClientCallback(method, normalizedPath, request)) {
      engine.onExternalClientConnected?.call();
    }

    try {
      if (method == 'GET' &&
          (normalizedPath == '/health' ||
              normalizedPath == '/paios/v1/status' ||
              normalizedPath == '/v1/status')) {
        await _handleStatus(request);
        return;
      }

      if (method == 'GET' && normalizedPath == '/paios/v1/config') {
        await _handleConfig(request);
        return;
      }

      if (method == 'GET' && normalizedPath == '/paios/v1/theme') {
        await _handleTheme(request);
        return;
      }

      if (method == 'GET' && normalizedPath == '/paios/v1/events') {
        await _handleEvents(request);
        return;
      }

      if (method == 'GET' &&
          (normalizedPath == '/v1/models' || normalizedPath == '/models')) {
        await _handleModels(request);
        return;
      }

      if (method == 'GET' && normalizedPath == '/paios/v1/chats') {
        await _handleChatsList(request);
        return;
      }

      if (method == 'GET' && normalizedPath.startsWith('/paios/v1/chats/')) {
        final rest = normalizedPath.substring('/paios/v1/chats/'.length);
        final segments = rest.split('/');
        if (segments.length == 1 && segments[0].isNotEmpty) {
          await _handleChatDetail(request, Uri.decodeComponent(segments[0]));
          return;
        }
        if (segments.length == 3 &&
            segments[0].isNotEmpty &&
            segments[1] == 'image' &&
            segments[2].isNotEmpty) {
          await _handleChatImage(
            request,
            Uri.decodeComponent(segments[0]),
            segments[2],
          );
          return;
        }
      }

      if (method == 'POST' &&
          (normalizedPath == '/v1/chat/completions' ||
              normalizedPath == '/chat/completions')) {
        await _handleChatCompletions(
          request,
          endpoint: normalizedPath,
          clientLabel: clientInfo.label,
        );
        return;
      }

      if (method == 'POST' &&
          (normalizedPath == '/v1/completions' ||
              normalizedPath == '/completions')) {
        await _handleCompletions(
          request,
          endpoint: normalizedPath,
          clientLabel: clientInfo.label,
        );
        return;
      }

      if (method == 'POST' && normalizedPath == '/paios/v1/eval') {
        await _handleEval(
          request,
          endpoint: normalizedPath,
          clientLabel: clientInfo.label,
        );
        return;
      }

      if (method == 'POST' && normalizedPath == '/paios/v1/control') {
        await _handleControl(request);
        return;
      }

      if (method == 'GET') {
        final served = await _handleStaticWebUi(request, normalizedPath);
        if (served) return;
      }

      await _sendJson(
        request,
        HttpStatus.notFound,
        <String, dynamic>{
          'error': <String, dynamic>{
            'message': 'Unknown endpoint: $method $normalizedPath',
            'type': 'invalid_request_error',
          },
        },
      );
    } on _PayloadTooLargeException catch (e) {
      try {
        await _sendJson(
          request,
          HttpStatus.requestEntityTooLarge,
          <String, dynamic>{
            'error': <String, dynamic>{
              'message':
                  'Request body exceeds maximum size of ${e.maxBytes} bytes',
              'type': 'invalid_request_error',
              'code': 'payload_too_large',
            },
          },
        );
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    } catch (e) {
      _lastError = e.toString();
      try {
        await _sendJson(
          request,
          HttpStatus.badRequest,
          <String, dynamic>{
            'error': <String, dynamic>{
              'message': e.toString(),
              'type': 'invalid_request_error',
            },
          },
        );
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    }
  }

  bool _shouldTriggerExternalClientCallback(
    String method,
    String normalizedPath,
    HttpRequest request,
  ) {
    if (!engine.localServerAutoDashboard) return false;
    if (normalizedPath == '/paios/v1/config') return false;
    if (method == 'GET' &&
        (normalizedPath == '/' || normalizedPath == '/index.html')) {
      return true;
    }
    if (method == 'POST' &&
        (normalizedPath == '/v1/chat/completions' ||
            normalizedPath == '/chat/completions' ||
            normalizedPath == '/v1/completions' ||
            normalizedPath == '/completions')) {
      return true;
    }
    return false;
  }

  String _ggufModelId(LocalGgufModel m) {
    final raw = m.name.trim().isNotEmpty
        ? m.name.trim()
        : m.path.replaceAll('\\', '/').split('/').last;
    if (raw.toLowerCase().endsWith('.gguf')) {
      final stripped = raw.substring(0, raw.length - 5);
      return stripped.isNotEmpty ? stripped : raw;
    }
    return raw;
  }

  LocalGgufModel? _findMatchingGgufModel(String? requestedModel) {
    final req = requestedModel?.trim();
    if (req == null || req.isEmpty) return null;
    final reqLower = req.toLowerCase();
    for (final m in engine.llamaService.localModels) {
      final stem = _ggufModelId(m).toLowerCase();
      final fileName = m.name.trim().toLowerCase();
      final pathLower = m.path.trim().toLowerCase();
      if (reqLower == stem ||
          reqLower == fileName ||
          reqLower == pathLower ||
          reqLower == 'gguf/$stem') {
        return m;
      }
    }
    return null;
  }

  String _resolveActiveVariantModelId() {
    if (engine.isDemoMode) {
      return 'paios-demo-sim';
    }
    if (engine.isLlamaBackend &&
        engine.llamaService.isModelLoaded &&
        (engine.llamaService.loadedModelName ?? '').isNotEmpty) {
      return engine.llamaService.loadedModelName!;
    }
    if (engine.isNanoV4Active) {
      return engine.activePreference == 'fast'
          ? 'gemini-nano-v4-fast'
          : 'gemini-nano-v4-full';
    }
    return 'gemini-nano-v3';
  }

  Future<void> _handleStatus(HttpRequest request) async {
    final activeTools = engine.activePromptToolsForServer;
    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{
        'ok': true,
        'running': isRunning,
        'port': port,
        'allowLan': _allowLan,
        'webUiEnabled': _webUiEnabled,
        'requireAuth': _requireAuth,
        'autoDashboard': engine.localServerAutoDashboard,
        'activeModelName': activeVariantModelId,
        'urls': urls,
        'isAvailable': engine.isAvailable,
        'isInitialized': engine.isInitialized,
        'isGenerating': engine.isGenerating || engine.isLoading,
        'isDemoMode': engine.isDemoMode,
        'modelInfo': engine.modelInfo,
        'modelReleaseStage': engine.modelReleaseStage,
        'modelPreference': engine.modelPreference,
        'enableThinking': engine.enableThinking,
        'activeToolsCount': activeTools.length,
        'activeTools': activeTools,
        'isSpeechAvailable': engine.isSpeechAvailable,
        'currentChat': engine.currentChat,
        'requestsServed': _requestsServed,
        'inferenceBackend': engine.inferenceBackend,
        'llamaModelLoaded': engine.llamaService.isModelLoaded,
        'llamaModelName': engine.llamaService.loadedModelName,
        'llamaNpuActive': engine.llamaService.deviceInfo?.npuActive ?? false,
      },
    );
  }

  Future<void> _handleConfig(HttpRequest request) async {
    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{
        'theme': engine.themeSnapshot,
        'locale': engine.dict.locale,
        'activeModelName': activeVariantModelId,
        'isDemoMode': engine.isDemoMode,
        'isBackgrounded': engine.isAppInBackground && !engine.isLlamaBackend,
        'downsampleImages': engine.downsampleImages,
        'enableThinking': engine.enableThinking,
        'thinkingAvailable': engine.isActiveBackendThinkingAvailable,
        'showLiveThoughts': engine.showLiveThoughts,
        'inferenceBackend': engine.inferenceBackend,
        'llamaModelLoaded': engine.llamaService.isModelLoaded,
        'llamaModelName': engine.llamaService.loadedModelName,
        'llamaNpuActive': engine.llamaService.deviceInfo?.npuActive ?? false,
        'mcp_servers': engine.enabledMcpMentionTargets
            .map(
              (s) => <String, dynamic>{
                'id': s.id,
                'name': s.name,
                'description': s.description,
              },
            )
            .toList(),
      },
    );
  }

  Future<void> _handleTheme(HttpRequest request) async {
    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{
        'theme': engine.themeSnapshot,
      },
    );
  }

  Future<void> _handleModels(HttpRequest request) async {
    if (engine.llamaService.deviceInfo == null) {
      await engine.llamaService.refreshStatus();
    }
    final createdTs = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final activeVariantId = _resolveActiveVariantModelId();
    final bool activeIsGguf = engine.isLlamaBackend &&
        engine.llamaService.isModelLoaded &&
        (engine.llamaService.loadedModelName ?? '').isNotEmpty;
    final models = <Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'paios-local',
        'object': 'model',
        'created': createdTs,
        'owned_by': 'paios',
      },
      if (!activeIsGguf)
        <String, dynamic>{
          'id': activeVariantId,
          'object': 'model',
          'created': createdTs,
          'owned_by': 'google-aicore',
        },
    ];
    for (final v in engine.modelVariants) {
      final id = v.internalModelName;
      if (!models.any((m) => m['id'] == id)) {
        models.add(<String, dynamic>{
          'id': id,
          'object': 'model',
          'created': createdTs,
          'owned_by': 'google-aicore',
        });
      }
    }
    for (final gguf in engine.llamaService.localModels) {
      final id = _ggufModelId(gguf);
      if (!models.any((m) => m['id'] == id)) {
        models.add(<String, dynamic>{
          'id': id,
          'object': 'model',
          'created': createdTs,
          'owned_by': 'paios-llama-cpp',
          'loaded': engine.llamaService.loadedModelPath == gguf.path,
          'size_bytes': gguf.sizeBytes,
        });
      }
    }
    if (activeIsGguf && !models.any((m) => m['id'] == activeVariantId)) {
      models.add(<String, dynamic>{
        'id': activeVariantId,
        'object': 'model',
        'created': createdTs,
        'owned_by': 'paios-llama-cpp',
        'loaded': true,
      });
    }
    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{
        'object': 'list',
        'data': models,
      },
    );
  }

  /// Prepares or selects the session chat in `engine.chatData.chats`, optionally
  /// resetting it and seeding prior conversation history turns.
  Future<({String chatKey, bool isNewChat})> _prepareSessionChat({
    required String sessionId,
    required bool resetSession,
    List<Map<String, String>> priorTurns = const <Map<String, String>>[],
    List<String> systemMessages = const <String>[],
    bool isWebUiClient = false,
    String? initialUserMessage,
  }) async {
    // Allow continuing an existing phone chat directly by passing its chat ID as session_id.
    if (!resetSession &&
        sessionId != '0' &&
        sessionId != 'testing' &&
        engine.chatData.chats.containsKey(sessionId)) {
      _sessionChatKeys[sessionId] = sessionId;
      await engine.selectChat(sessionId);
      return (chatKey: sessionId, isNewChat: false);
    }

    String? chatKey = _sessionChatKeys[sessionId];
    final bool chatExists =
        chatKey != null && engine.chatData.chats.containsKey(chatKey);

    if (resetSession || !chatExists) {
      if (chatExists) {
        await engine.deleteChat(chatKey);
      }
      final newKey =
          'api_${sessionId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}_${DateTime.now().microsecondsSinceEpoch}';
      _sessionChatKeys[sessionId] = newKey;
      chatKey = newKey;

      final seededMessages = <Map<String, dynamic>>[];
      int tokenEstimate = 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final totalSeeded = systemMessages.length + priorTurns.length;
      int offsetIndex = 0;
      for (final sysMsg in systemMessages) {
        final content = sysMsg.trim();
        if (content.isEmpty) continue;
        tokenEstimate += content.split(RegExp(r'\s+')).length;
        seededMessages.add(<String, dynamic>{
          'user': 'System',
          'time': (nowMs - ((totalSeeded - offsetIndex) * 1000)).toString(),
          'message': content,
        });
        offsetIndex++;
      }
      String? firstUserTurnText;
      for (int i = 0; i < priorTurns.length; i++) {
        final turn = priorTurns[i];
        final role = (turn['role'] ?? 'user').toLowerCase();
        final content = (turn['content'] ?? '').trim();
        if (content.isEmpty) continue;
        final isAssistant = role == 'assistant' || role == 'model';
        if (!isAssistant && firstUserTurnText == null) {
          firstUserTurnText = content;
        }
        tokenEstimate += content.split(RegExp(r'\s+')).length;
        seededMessages.add(<String, dynamic>{
          'user': isAssistant ? 'Gemini' : 'User',
          if (isAssistant) 'author': engine.assistantAuthorLabel,
          'time': (nowMs - ((totalSeeded - offsetIndex) * 1000)).toString(),
          'message': content,
        });
        offsetIndex++;
      }

      final bool isWebSession = isWebUiClient || sessionId.startsWith('web_');
      final String chatTitle = isWebSession
          ? AIEngine.buildInitialChatTitle(
              firstUserTurnText ?? initialUserMessage ?? '',
            )
          : 'Local API ($sessionId)';

      final nowStr = nowMs.toString();
      engine.chatData.chats[chatKey] = <String, dynamic>{
        'name': chatTitle,
        'tokens': tokenEstimate.toString(),
        'messageCount': seededMessages.length,
        'pinned': false,
        'isArchived': false,
        'promptId': engine.config.defaultPromptId,
        'history': jsonEncode(seededMessages),
        'created': nowStr,
        'updated': nowStr,
      };
      await engine.selectChat(chatKey);
      return (chatKey: chatKey, isNewChat: true);
    } else {
      await engine.selectChat(chatKey);
      return (chatKey: chatKey, isNewChat: false);
    }
  }

  static String _extractMessageText(dynamic rawContent) {
    if (rawContent is String) return rawContent;
    if (rawContent is List) {
      final parts = <String>[];
      for (final part in rawContent) {
        if (part is Map && part['text'] != null) {
          parts.add(part['text'].toString());
        }
      }
      return parts.join('\n');
    }
    return rawContent?.toString() ?? '';
  }

  static List<String> _extractImageDataUrisFromContent(dynamic content) {
    if (content is! List) return const <String>[];
    final uris = <String>[];
    for (final part in content) {
      if (part is! Map) continue;
      final type = part['type']?.toString().trim().toLowerCase() ?? '';
      if (type != 'image_url') continue;
      final rawImageUrl = part['image_url'];
      String? url;
      if (rawImageUrl is Map) {
        url = rawImageUrl['url']?.toString().trim();
      } else if (rawImageUrl is String) {
        url = rawImageUrl.trim();
      }
      if (url != null &&
          RegExp(r'^data:image/[a-zA-Z0-9.+-]+;base64,', caseSensitive: false)
              .hasMatch(url)) {
        uris.add(url);
      }
    }
    return uris;
  }

  Future<String?> _saveDataUriToTempFile(String dataUri) async {
    final match = RegExp(
      r'^data:image/([a-zA-Z0-9.+-]+);base64,(.*)$',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(dataUri.trim());
    if (match == null) return null;
    final rawExt = (match.group(1) ?? 'jpg').toLowerCase();
    final sanitizedExt = rawExt.replaceAll(RegExp(r'[^a-z0-9]'), '');
    final ext = switch (rawExt) {
      'jpeg' || 'jpg' => 'jpg',
      'png' => 'png',
      'webp' => 'webp',
      'gif' => 'gif',
      _ => sanitizedExt.isEmpty ? 'jpg' : sanitizedExt,
    };
    final b64 = (match.group(2) ?? '').replaceAll(RegExp(r'\s+'), '');
    if (b64.isEmpty) return null;
    try {
      final bytes = base64Decode(b64);
      if (bytes.isEmpty) return null;
      final dir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}paios_api_images',
      );
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final file = File(
        '${dir.path}${Platform.pathSeparator}img_${DateTime.now().microsecondsSinceEpoch}.$ext',
      );
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  Future<void> _deleteTempFile(String? path) async {
    if (path == null || path.isEmpty) return;
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  static List<Map<String, dynamic>> _parseOpenAiTools(dynamic rawTools) {
    if (rawTools is! List) return const <Map<String, dynamic>>[];
    final parsed = <Map<String, dynamic>>[];
    for (final item in rawTools) {
      if (item is! Map) continue;
      final fn = item['function'] is Map
          ? Map<String, dynamic>.from(item['function'] as Map)
          : Map<String, dynamic>.from(item);
      final name = fn['name']?.toString().trim() ?? '';
      if (name.isEmpty) continue;
      parsed.add(<String, dynamic>{
        'name': name,
        'description': fn['description']?.toString().trim() ?? '',
        'parameters': fn['parameters'],
      });
    }
    return parsed;
  }

  static String _buildOpenAiToolInstructions(List<Map<String, dynamic>> tools) {
    if (tools.isEmpty) return '';
    final buf = StringBuffer()
      ..writeln('\n\nAvailable functions:')
      ..writeln('To call a function, reply ONLY with JSON: '
          '{"tool_calls":[{"name":"<name>","arguments":{...}}]}');
    for (final t in tools) {
      buf.write('- ${t['name']}');
      final desc = t['description']?.toString() ?? '';
      if (desc.isNotEmpty) buf.write(': $desc');
      if (t['parameters'] != null) {
        buf.write(' | params=${jsonEncode(t['parameters'])}');
      }
      buf.writeln();
    }
    return buf.toString();
  }

  static String _balanceJsonBrackets(String input) {
    final s = input.trim();
    if (s.isEmpty) return s;
    final stack = <String>[];
    bool inString = false;
    bool escaped = false;
    bool sawRoot = false;

    for (int i = 0; i < s.length; i++) {
      final ch = s[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }
      if (ch == '"') {
        inString = true;
      } else if (ch == '{') {
        sawRoot = true;
        stack.add('}');
      } else if (ch == '[') {
        sawRoot = true;
        stack.add(']');
      } else if (ch == '}' || ch == ']') {
        if (stack.isNotEmpty && stack.last == ch) {
          stack.removeLast();
          if (sawRoot && stack.isEmpty) {
            final trailing = s.substring(i + 1).trim();
            if (trailing.isEmpty) return s.substring(0, i + 1);
            if (trailing.length <= 2 &&
                RegExp(r'^[\}\]]+$').hasMatch(trailing)) {
              return s.substring(0, i + 1);
            }
            return s;
          }
        }
      }
    }

    if (!inString && sawRoot && stack.isNotEmpty && stack.length <= 2) {
      return '$s${stack.reversed.join()}';
    }
    return s;
  }

  static List<Map<String, dynamic>> extractOpenAiToolCalls(
    String text,
    Set<String> allowedNames,
  ) =>
      _extractOpenAiToolCalls(text, allowedNames);

  static List<Map<String, dynamic>> _extractOpenAiToolCalls(
    String text,
    Set<String> allowedNames,
  ) {
    if (allowedNames.isEmpty) return const <Map<String, dynamic>>[];
    var candidate = text.trim();
    if (candidate.startsWith('```')) {
      candidate = candidate
          .replaceFirst(RegExp(r'^```(?:json)?\s*', caseSensitive: false), '')
          .replaceFirst(RegExp(r'\s*```$'), '')
          .trim();
    }
    if (!candidate.startsWith('{') && !candidate.startsWith('[')) {
      return const <Map<String, dynamic>>[];
    }
    try {
      dynamic decoded;
      try {
        decoded = jsonDecode(candidate);
      } on FormatException {
        decoded = jsonDecode(_balanceJsonBrackets(candidate));
      }
      final rawList = <Map<String, dynamic>>[];
      if (decoded is Map) {
        if (decoded['tool_calls'] is List) {
          for (final item in decoded['tool_calls'] as List) {
            if (item is Map) rawList.add(Map<String, dynamic>.from(item));
          }
        } else if (decoded['name'] != null || decoded['tool'] != null) {
          rawList.add(Map<String, dynamic>.from(decoded));
        }
      } else if (decoded is List) {
        for (final item in decoded) {
          if (item is Map) rawList.add(Map<String, dynamic>.from(item));
        }
      }
      final result = <Map<String, dynamic>>[];
      final ts = DateTime.now().millisecondsSinceEpoch;
      for (int i = 0; i < rawList.length; i++) {
        final item = rawList[i];
        final fn = item['function'] is Map
            ? Map<String, dynamic>.from(item['function'] as Map)
            : item;
        final name = (fn['name'] ?? fn['tool'])?.toString().trim() ?? '';
        if (name.isEmpty || !allowedNames.contains(name)) continue;
        final rawArgs = fn['arguments'] ?? fn['args'] ?? const <String, dynamic>{};
        final argsStr = rawArgs is String ? rawArgs : jsonEncode(rawArgs);
        result.add(<String, dynamic>{
          'id': 'call_${ts}_$i',
          'type': 'function',
          'function': <String, dynamic>{
            'name': name,
            'arguments': argsStr,
          },
        });
      }
      return result;
    } catch (_) {
      return const <Map<String, dynamic>>[];
    }
  }

  static bool _looksLikeInternalToolJson(String text) {
    final t = text.trimLeft();
    if (!t.startsWith('{') && !t.startsWith('```')) return false;
    return t.contains('"tool"') ||
        t.contains('"action"') ||
        t.contains('"tool_calls"');
  }

  static const List<String> _leakedControlTokens = <String>[
    '<untrusted tool output>',
    '</untrusted tool output>',
    '<|im_end|>',
    '<end_of_turn>',
    '<|eot_id|>',
    '<channel|>',
    '<|channel>',
  ];

  /// Splits `<think>...</think>`, `<thought>...</thought>`, and Gemma 4
  /// `<|channel>thought...<channel|>` blocks out of cumulative model output
  /// while stripping leaked wrapper/control tokens. When [isFinal] is false
  /// (streaming), partial opening/closing/control tag prefixes at the tail
  /// (e.g. `<`, `<th`, `</thi`, `<|channel`, `<channel|`, `<|im_`) are held
  /// back so raw tags never flash to clients.
  static ({String content, String reasoning}) _splitThinkTags(
    String fullText, {
    required bool isFinal,
  }) {
    if (fullText.isEmpty) {
      return (content: '', reasoning: '');
    }
    final contentBuf = StringBuffer();
    final reasoningBuf = StringBuffer();
    bool inThink = false;
    bool sawThinkTag = false;
    int i = 0;

    while (i < fullText.length) {
      final lt = fullText.indexOf('<', i);
      if (lt == -1) {
        if (inThink) {
          reasoningBuf.write(fullText.substring(i));
        } else {
          contentBuf.write(fullText.substring(i));
        }
        break;
      }

      if (lt > i) {
        if (inThink) {
          reasoningBuf.write(fullText.substring(i, lt));
        } else {
          contentBuf.write(fullText.substring(i, lt));
        }
      }

      final remLower = fullText.substring(lt).toLowerCase();
      if (!inThink) {
        if (remLower.startsWith('<think>')) {
          inThink = true;
          sawThinkTag = true;
          i = lt + 7;
          continue;
        }
        if (remLower.startsWith('<thought>')) {
          inThink = true;
          sawThinkTag = true;
          i = lt + 9;
          continue;
        }
        if (remLower.startsWith('<|channel>thought')) {
          inThink = true;
          sawThinkTag = true;
          i = lt + 17;
          continue;
        }
        if (!isFinal &&
            ('<think>'.startsWith(remLower) ||
                '<thought>'.startsWith(remLower) ||
                '<|channel>thought'.startsWith(remLower))) {
          break;
        }
        int matchedControlLen = 0;
        bool holdBackControl = false;
        for (final token in _leakedControlTokens) {
          if (remLower.startsWith(token)) {
            matchedControlLen = token.length;
            break;
          }
          if (!isFinal && token.startsWith(remLower)) {
            holdBackControl = true;
          }
        }
        if (matchedControlLen > 0) {
          i = lt + matchedControlLen;
          continue;
        }
        if (holdBackControl) {
          break;
        }
        contentBuf.write('<');
        i = lt + 1;
      } else {
        if (remLower.startsWith('</think>')) {
          inThink = false;
          i = lt + 8;
          continue;
        }
        if (remLower.startsWith('</thought>')) {
          inThink = false;
          i = lt + 10;
          continue;
        }
        if (remLower.startsWith('<channel|>')) {
          inThink = false;
          i = lt + 10;
          continue;
        }
        if (!isFinal &&
            ('</think>'.startsWith(remLower) ||
                '</thought>'.startsWith(remLower) ||
                '<channel|>'.startsWith(remLower))) {
          break;
        }
        int matchedControlLen = 0;
        bool holdBackControl = false;
        for (final token in _leakedControlTokens) {
          if (remLower.startsWith(token)) {
            matchedControlLen = token.length;
            break;
          }
          if (!isFinal && token.startsWith(remLower)) {
            holdBackControl = true;
          }
        }
        if (matchedControlLen > 0) {
          i = lt + matchedControlLen;
          continue;
        }
        if (holdBackControl) {
          break;
        }
        reasoningBuf.write('<');
        i = lt + 1;
      }
    }

    final rawContent = contentBuf.toString();
    final rawReasoning = reasoningBuf.toString();
    return (
      content: sawThinkTag ? rawContent.trimLeft() : rawContent,
      reasoning: rawReasoning.trimLeft(),
    );
  }

  Future<void> _handleOpenAiPassthrough({
    required HttpRequest request,
    required Map<String, dynamic> body,
    required List<Map<String, dynamic>> rawMessageMaps,
    required String modelId,
    required String completionId,
    required int createdTs,
    required bool stream,
    required String endpoint,
    required String clientLabel,
    LocalGgufModel? matchedGguf,
    String? forceBackend,
  }) async {
    final clientTools = _parseOpenAiTools(body['tools']);
    final allowedToolNames =
        clientTools.map((t) => t['name'].toString()).toSet();

    final systemParts = <String>[];
    final transcript = StringBuffer();
    for (final msg in rawMessageMaps) {
      final role = msg['role']?.toString().trim().toLowerCase() ?? 'user';
      final content = _extractMessageText(msg['content']).trim();
      if (role == 'system' || role == 'developer') {
        if (content.isNotEmpty) systemParts.add(content);
      } else if (role == 'assistant') {
        final tc = msg['tool_calls'];
        if (content.isNotEmpty) {
          transcript.writeln('Assistant: $content');
        }
        if (tc is List && tc.isNotEmpty) {
          transcript.writeln('Assistant tool_calls: ${jsonEncode(tc)}');
        }
      } else if (role == 'tool') {
        final name = msg['name']?.toString().trim() ??
            msg['tool_call_id']?.toString().trim() ??
            'tool';
        transcript.writeln('Tool ($name): $content');
      } else {
        if (content.isNotEmpty) {
          transcript.writeln('User: $content');
        }
      }
    }
    final systemPrompt =
        '${systemParts.join('\n\n')}${_buildOpenAiToolInstructions(clientTools)}'
            .trim();
    final promptText = transcript.toString().trim();
    final double? temperature = (body['temperature'] as num?)?.toDouble();
    final int? maxTokens =
        (body['max_completion_tokens'] as num?)?.toInt() ??
            (body['max_tokens'] as num?)?.toInt();

    if (!stream) {
      final sw = Stopwatch()..start();
      final res = await _enqueueGeneration(
        () async {
          if (matchedGguf != null &&
              (!engine.llamaService.isModelLoaded ||
                  engine.llamaService.loadedModelPath != matchedGguf.path)) {
            final ok = await engine.loadLlamaModel(matchedGguf.path);
            if (!ok) {
              return (
                text: '',
                finishReason: 'error',
                tokenCount: 0,
                error: engine.llamaService.lastError ??
                    'Failed to load GGUF model ${_ggufModelId(matchedGguf)}',
              );
            }
          }
          return await engine.runOpenAiPassthroughTurn(
            systemPrompt: systemPrompt,
            prompt: promptText,
            temperature: temperature,
            maxTokens: maxTokens,
            forceBackend: forceBackend,
          );
        },
        endpoint: endpoint,
        clientLabel: clientLabel,
      );
      sw.stop();
      _recordTokensPerSecFromMetrics(
        tokenCount: res.tokenCount,
        text: res.text,
        elapsedMs: sw.elapsedMilliseconds,
      );
      _emitStateChanged();
      if (_isBackgroundBlockedError(res.error)) {
        await _sendJson(
          request,
          HttpStatus.serviceUnavailable,
          _backgroundBlockedErrorPayload(),
        );
        return;
      }
      if (res.error.trim().isNotEmpty || res.finishReason == 'error') {
        final errMsg =
            res.error.trim().isNotEmpty ? res.error.trim() : 'Generation failed';
        await _sendJson(
          request,
          _httpStatusForGenerationError(errMsg),
          _generationErrorPayload(errMsg),
        );
        return;
      }
      final parsedThink = _splitThinkTags(res.text, isFinal: true);
      final cleanText = parsedThink.content;
      final reasoningText = parsedThink.reasoning.trim();
      final toolCalls = _extractOpenAiToolCalls(cleanText, allowedToolNames);
      final promptTokens = promptText.isEmpty
          ? 0
          : promptText.split(RegExp(r'\s+')).length;
      final completionTokens = res.tokenCount > 0
          ? res.tokenCount
          : (res.text.trim().isEmpty
              ? 0
              : res.text.trim().split(RegExp(r'\s+')).length);
      final Map<String, dynamic> messageObj = toolCalls.isNotEmpty
          ? <String, dynamic>{
              'role': 'assistant',
              'content': null,
              if (reasoningText.isNotEmpty) 'reasoning_content': reasoningText,
              'tool_calls': toolCalls,
            }
          : <String, dynamic>{
              'role': 'assistant',
              'content': cleanText,
              if (reasoningText.isNotEmpty) 'reasoning_content': reasoningText,
            };
      final finishReason = toolCalls.isNotEmpty
          ? 'tool_calls'
          : _normalizeOpenAiFinishReason(res.finishReason);
      await _sendJson(
        request,
        HttpStatus.ok,
        <String, dynamic>{
          'id': completionId,
          'object': 'chat.completion',
          'created': createdTs,
          'model': modelId,
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'index': 0,
              'message': messageObj,
              'finish_reason': finishReason,
            },
          ],
          'usage': <String, dynamic>{
            'prompt_tokens': promptTokens,
            'completion_tokens': completionTokens,
            'total_tokens': promptTokens + completionTokens,
          },
        },
      );
      return;
    }

    final response = request.response;
    _applyCorsHeaders(request);
    response.statusCode = HttpStatus.ok;
    response.bufferOutput = false;
    response.headers.set('Content-Type', 'text/event-stream; charset=utf-8');
    response.headers.set('Cache-Control', 'no-cache');
    response.headers.set('Connection', 'keep-alive');
    response.headers.set(HttpHeaders.contentEncodingHeader, 'identity');

    bool streamCompletedNormally = false;
    bool clientDisconnected = false;
    bool isActiveForThisRequest = false;
    unawaited(
      response.done.then(
        (_) {
          if (!streamCompletedNormally) {
            clientDisconnected = true;
            if (isActiveForThisRequest) {
              unawaited(engine.cancelGeneration());
            }
          }
        },
        onError: (_) {
          if (!streamCompletedNormally) {
            clientDisconnected = true;
            if (isActiveForThisRequest) {
              unawaited(engine.cancelGeneration());
            }
          }
        },
      ),
    );

    void writeSseChunk(Map<String, dynamic> delta, {String? finishReason}) {
      if (clientDisconnected) return;
      final chunkObj = <String, dynamic>{
        'id': completionId,
        'object': 'chat.completion.chunk',
        'created': createdTs,
        'model': modelId,
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'index': 0,
            'delta': delta,
            'finish_reason': finishReason,
          },
        ],
      };
      response.add(utf8.encode('data: ${jsonEncode(chunkObj)}\n\n'));
    }

    final keepaliveTimer = _startSseKeepalive(
      response,
      () => clientDisconnected || streamCompletedNormally,
    );

    try {
      writeSseChunk(<String, dynamic>{'role': 'assistant'});
      String emittedContent = '';
      String emittedReasoning = '';
      final bool hasClientTools = allowedToolNames.isNotEmpty;

      final sw = Stopwatch()..start();
      final res = await _enqueueGeneration(
        () async {
          if (clientDisconnected) {
            return (
              text: '',
              finishReason: 'stop',
              tokenCount: 0,
              error: '',
            );
          }
          isActiveForThisRequest = true;
          try {
            if (matchedGguf != null &&
                (!engine.llamaService.isModelLoaded ||
                    engine.llamaService.loadedModelPath != matchedGguf.path)) {
              final ok = await engine.loadLlamaModel(matchedGguf.path);
              if (!ok) {
                return (
                  text: '',
                  finishReason: 'error',
                  tokenCount: 0,
                  error: engine.llamaService.lastError ??
                      'Failed to load GGUF model ${_ggufModelId(matchedGguf)}',
                );
              }
            }
            return await engine.runOpenAiPassthroughTurn(
              systemPrompt: systemPrompt,
              prompt: promptText,
              temperature: temperature,
              maxTokens: maxTokens,
              forceBackend: forceBackend,
              onText: (String fullText) {
                try {
                  if (clientDisconnected || fullText.isEmpty) return;
                  final parsed = _splitThinkTags(fullText, isFinal: false);
                  if (parsed.reasoning.length > emittedReasoning.length &&
                      parsed.reasoning.startsWith(emittedReasoning)) {
                    final rDelta =
                        parsed.reasoning.substring(emittedReasoning.length);
                    emittedReasoning = parsed.reasoning;
                    if (rDelta.isNotEmpty) {
                      writeSseChunk(<String, dynamic>{
                        'reasoning_content': rDelta,
                      });
                    }
                  }
                  final currentContent = parsed.content;
                  if (currentContent.isEmpty) return;
                  if (hasClientTools &&
                      emittedContent.isEmpty &&
                      (currentContent.trimLeft().startsWith('{') ||
                          currentContent.trimLeft().startsWith('[') ||
                          currentContent.trimLeft().startsWith('```'))) {
                    return;
                  }
                  if (currentContent.length > emittedContent.length &&
                      currentContent.startsWith(emittedContent)) {
                    final delta =
                        currentContent.substring(emittedContent.length);
                    emittedContent = currentContent;
                    if (delta.isNotEmpty) {
                      writeSseChunk(<String, dynamic>{'content': delta});
                    }
                  }
                } catch (_) {}
              },
            );
          } finally {
            isActiveForThisRequest = false;
          }
        },
        endpoint: endpoint,
        clientLabel: clientLabel,
      );
      sw.stop();
      _recordTokensPerSecFromMetrics(
        tokenCount: res.tokenCount,
        text: res.text,
        elapsedMs: sw.elapsedMilliseconds,
      );
      _emitStateChanged();

      if (clientDisconnected) return;

      if (_isBackgroundBlockedError(res.error)) {
        response.add(
          utf8.encode(
            'data: ${jsonEncode(_backgroundBlockedErrorPayload())}\n\n',
          ),
        );
        response.add(utf8.encode('data: [DONE]\n\n'));
        return;
      }
      if (res.error.trim().isNotEmpty || res.finishReason == 'error') {
        final errMsg =
            res.error.trim().isNotEmpty ? res.error.trim() : 'Generation failed';
        response.add(
          utf8.encode(
            'data: ${jsonEncode(_generationErrorPayload(errMsg))}\n\n',
          ),
        );
        response.add(utf8.encode('data: [DONE]\n\n'));
        return;
      }
      final finalParsed = _splitThinkTags(res.text, isFinal: true);
      final finalContent = finalParsed.content;
      final finalReasoning = finalParsed.reasoning;
      if (finalReasoning.length > emittedReasoning.length &&
          finalReasoning.startsWith(emittedReasoning)) {
        final rTail = finalReasoning.substring(emittedReasoning.length);
        if (rTail.isNotEmpty) {
          writeSseChunk(<String, dynamic>{'reasoning_content': rTail});
          emittedReasoning = finalReasoning;
        }
      } else if (emittedReasoning.isEmpty && finalReasoning.isNotEmpty) {
        writeSseChunk(<String, dynamic>{'reasoning_content': finalReasoning});
        emittedReasoning = finalReasoning;
      }
      final toolCalls = _extractOpenAiToolCalls(finalContent, allowedToolNames);
      if (toolCalls.isNotEmpty) {
        final streamedToolCalls = <Map<String, dynamic>>[
          for (int i = 0; i < toolCalls.length; i++)
            <String, dynamic>{
              'index': i,
              ...toolCalls[i],
            },
        ];
        writeSseChunk(<String, dynamic>{'tool_calls': streamedToolCalls});
        writeSseChunk(const <String, dynamic>{}, finishReason: 'tool_calls');
      } else {
        if (finalContent.length > emittedContent.length &&
            finalContent.startsWith(emittedContent)) {
          final tail = finalContent.substring(emittedContent.length);
          if (tail.isNotEmpty) {
            writeSseChunk(<String, dynamic>{'content': tail});
          }
        } else if (emittedContent.isEmpty && finalContent.isNotEmpty) {
          writeSseChunk(<String, dynamic>{'content': finalContent});
        }
        writeSseChunk(
          const <String, dynamic>{},
          finishReason: _normalizeOpenAiFinishReason(res.finishReason),
        );
      }
      response.add(utf8.encode('data: [DONE]\n\n'));
    } catch (e) {
      if (!clientDisconnected) {
        try {
          response.add(
            utf8.encode(
              'data: ${jsonEncode(_generationErrorPayload(e.toString()))}\n\n',
            ),
          );
          response.add(utf8.encode('data: [DONE]\n\n'));
        } catch (_) {}
      }
    } finally {
      keepaliveTimer.cancel();
      streamCompletedNormally = true;
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> _handleChatCompletions(
    HttpRequest request, {
    required String endpoint,
    required String clientLabel,
  }) async {
    final body = await _readJsonBody(request);
    final String? requestedModel =
        body['model']?.toString().trim().isNotEmpty == true
            ? body['model'].toString().trim()
            : null;
    if (requestedModel != null &&
        engine.llamaService.deviceInfo == null &&
        !requestedModel.toLowerCase().startsWith('gemini-nano') &&
        requestedModel.toLowerCase() != 'paios-local' &&
        requestedModel.toLowerCase() != 'paios-agent' &&
        requestedModel.toLowerCase() != 'paios-demo-sim') {
      await engine.llamaService.refreshStatus();
    }
    final LocalGgufModel? matchedGguf = _findMatchingGgufModel(requestedModel);
    final bool explicitlyRequestsAiCore = requestedModel != null &&
        requestedModel.toLowerCase().startsWith('gemini-nano');
    final bool targetsGguf = matchedGguf != null ||
        (!explicitlyRequestsAiCore && engine.isLlamaBackend);
    if (!targetsGguf && engine.isAppInBackground && !engine.isDemoMode) {
      engine.onBackgroundInferenceBlocked?.call(clientLabel);
      notifyWakeWaiting(clientLabel: clientLabel);
      final resumed = await engine.waitForForeground(
        timeout: backgroundWaitTimeout,
      );
      if (!resumed || engine.isAppInBackground || !isRunning) {
        await _sendJson(
          request,
          HttpStatus.serviceUnavailable,
          _backgroundBlockedErrorPayload(),
        );
        return;
      }
    }
    final bool stream = body['stream'] == true;
    final String? rawSessionId = body['session_id']?.toString().trim();
    final bool hasExplicitSession =
        rawSessionId != null && rawSessionId.isNotEmpty;
    final String sessionId =
        hasExplicitSession ? rawSessionId : defaultSessionId;
    bool resetSession = body['reset_session'] == true;

    final rawMessages = body['messages'];
    final rawMessageMaps = <Map<String, dynamic>>[];
    final parsedMessages = <Map<String, String>>[];
    if (rawMessages is List) {
      for (final item in rawMessages) {
        if (item is Map) {
          final mapItem = Map<String, dynamic>.from(item);
          rawMessageMaps.add(mapItem);
          final role = mapItem['role']?.toString().trim().toLowerCase() ?? 'user';
          final content = _extractMessageText(mapItem['content']);
          parsedMessages.add(<String, String>{
            'role': role,
            'content': content,
          });
        }
      }
    } else if (body['prompt'] is String) {
      final promptStr = body['prompt'].toString();
      rawMessageMaps.add(<String, dynamic>{'role': 'user', 'content': promptStr});
      parsedMessages.add(<String, String>{
        'role': 'user',
        'content': promptStr,
      });
    }

    final systemMessages = parsedMessages
        .where((m) => m['role'] == 'system' || m['role'] == 'developer')
        .map((m) => (m['content'] ?? '').trim())
        .where((c) => c.isNotEmpty)
        .toList();
    final nonSystemTurns = parsedMessages
        .where((m) => m['role'] != 'system' && m['role'] != 'developer')
        .toList();
    if (nonSystemTurns.isEmpty) {
      await _sendJson(
        request,
        HttpStatus.badRequest,
        <String, dynamic>{
          'error': <String, dynamic>{
            'message': 'messages must contain at least one user message',
            'type': 'invalid_request_error',
          },
        },
      );
      return;
    }

    final rawPaiosClientHeader =
        request.headers.value('x-paios-client')?.trim() ?? '';
    if (rawPaiosClientHeader.toLowerCase() == 'paios web ui') {
      unawaited(
        engine.logger.log(
          'local_server',
          'web_ui',
          'source=web_ui chat_completion',
          sendRemote: true,
        ),
      );
    }

    final completionId =
        'chatcmpl-paios-${DateTime.now().millisecondsSinceEpoch}';
    final createdTs = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final modelId = body['model']?.toString().trim().isNotEmpty == true
        ? body['model'].toString().trim()
        : _resolveActiveVariantModelId();

    final normalizedModel = modelId.toLowerCase();
    final bool forcePaiosTools = body['paios_tools'] == true;
    final bool isPaiosAgentModel = normalizedModel == 'paios-local' ||
        normalizedModel == 'paios-agent' ||
        normalizedModel == 'paios-demo-sim';
    final bool usePaiosMode =
        forcePaiosTools || isPaiosAgentModel || engine.isDemoMode;

    if (!usePaiosMode) {
      await _handleOpenAiPassthrough(
        request: request,
        body: body,
        rawMessageMaps: rawMessageMaps,
        modelId: modelId,
        completionId: completionId,
        createdTs: createdTs,
        stream: stream,
        endpoint: endpoint,
        clientLabel: clientLabel,
        matchedGguf: matchedGguf,
        forceBackend: targetsGguf
            ? 'llama_cpp'
            : (explicitlyRequestsAiCore ? 'aicore' : null),
      );
      return;
    }

    // When no session_id is specified, treat the request as stateless and reset
    // the default session so client-sent priorTurns and system messages are honored.
    if (!hasExplicitSession) {
      resetSession = true;
    }

    final lastUserMessage = nonSystemTurns.last['content'] ?? '';
    final effectiveUserPrompt = systemMessages.isNotEmpty
        ? '[System instructions]\n${systemMessages.join('\n\n')}\n\n$lastUserMessage'
        : lastUserMessage;
    final priorTurns = nonSystemTurns.length > 1
        ? nonSystemTurns.sublist(0, nonSystemTurns.length - 1)
        : const <Map<String, String>>[];
    final nonSystemRawMaps = rawMessageMaps
        .where((m) {
          final role = m['role']?.toString().trim().toLowerCase() ?? 'user';
          return role != 'system' && role != 'developer';
        })
        .toList();
    String? decodedImagePath;
    if (nonSystemRawMaps.isNotEmpty) {
      final imageDataUris = _extractImageDataUrisFromContent(
        nonSystemRawMaps.last['content'],
      );
      if (imageDataUris.isNotEmpty) {
        decodedImagePath = await _saveDataUriToTempFile(imageDataUris.first);
      }
    }
    final paiosClientHeader =
        request.headers.value('x-paios-client')?.toLowerCase() ?? '';
    final bool isWebUiClient = sessionId.startsWith('web_') ||
        clientLabel.toLowerCase().contains('web ui') ||
        paiosClientHeader.contains('web');

    if (!stream) {
      String preparedChatKey = '';
      final PaiosEvalTrace trace;
      try {
        trace = await _enqueueGeneration(
          () async {
            final prepared = await _prepareSessionChat(
              sessionId: sessionId,
              resetSession: resetSession,
              priorTurns: priorTurns,
              systemMessages: systemMessages,
              isWebUiClient: isWebUiClient,
              initialUserMessage: lastUserMessage,
            );
            preparedChatKey = prepared.chatKey;
            return await engine.runLocalServerTurn(
              userPrompt: effectiveUserPrompt,
              sessionId: sessionId,
              chatKey: prepared.chatKey,
              isWebUiClient: isWebUiClient,
              isNewChat: prepared.isNewChat,
              imagePath: decodedImagePath,
            );
          },
          endpoint: endpoint,
          clientLabel: clientLabel,
        );
      } finally {
        await _deleteTempFile(decodedImagePath);
      }
      final resolvedChatKey =
          (trace.chatKey.isNotEmpty && trace.chatKey != '0')
              ? trace.chatKey
              : preparedChatKey;
      _recordTokensPerSec(trace.tokensPerSec);
      _emitStateChanged();

      if (_isBackgroundBlockedError(trace.error) ||
          (engine.isError && _isBackgroundBlockedError(trace.committedText))) {
        await _sendJson(
          request,
          HttpStatus.serviceUnavailable,
          _backgroundBlockedErrorPayload(),
        );
        return;
      }

      if (trace.error != null && trace.error!.trim().isNotEmpty) {
        final errMsg = trace.error!.trim();
        await _sendJson(
          request,
          _httpStatusForGenerationError(errMsg),
          _generationErrorPayload(errMsg),
        );
        return;
      }

      final promptTokens = lastUserMessage.trim().isEmpty
          ? 0
          : lastUserMessage.trim().split(RegExp(r'\s+')).length;
      await _sendJson(
        request,
        HttpStatus.ok,
        <String, dynamic>{
          'id': completionId,
          'object': 'chat.completion',
          'created': createdTs,
          'model': modelId,
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'index': 0,
              'message': <String, dynamic>{
                'role': 'assistant',
                'content': trace.committedText,
                if (trace.thoughtProcess.isNotEmpty)
                  'reasoning_content': trace.thoughtProcess,
              },
              'finish_reason': 'stop',
            },
          ],
          'usage': <String, dynamic>{
            'prompt_tokens': promptTokens,
            'completion_tokens': trace.tokenCount,
            'total_tokens': promptTokens + trace.tokenCount,
          },
          'paios_chat_id': resolvedChatKey,
          'paios_trace': trace.toJson(),
        },
      );
      return;
    }

    // SSE Streaming response (PAIOS Agent mode — strictly monotonic suffix deltas)
    final response = request.response;
    _applyCorsHeaders(request);
    response.statusCode = HttpStatus.ok;
    response.bufferOutput = false;
    response.headers.set('Content-Type', 'text/event-stream; charset=utf-8');
    response.headers.set('Cache-Control', 'no-cache');
    response.headers.set('Connection', 'keep-alive');
    response.headers.set(HttpHeaders.contentEncodingHeader, 'identity');

    bool streamCompletedNormally = false;
    bool clientDisconnected = false;
    bool isActiveForThisRequest = false;
    unawaited(
      response.done.then(
        (_) {
          if (!streamCompletedNormally) {
            clientDisconnected = true;
            if (isActiveForThisRequest) {
              unawaited(engine.cancelGeneration());
            }
          }
        },
        onError: (_) {
          if (!streamCompletedNormally) {
            clientDisconnected = true;
            if (isActiveForThisRequest) {
              unawaited(engine.cancelGeneration());
            }
          }
        },
      ),
    );

    void writeSseChunk(Map<String, dynamic> delta, {String? finishReason}) {
      if (clientDisconnected) return;
      final chunkObj = <String, dynamic>{
        'id': completionId,
        'object': 'chat.completion.chunk',
        'created': createdTs,
        'model': modelId,
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'index': 0,
            'delta': delta,
            'finish_reason': finishReason,
          },
        ],
      };
      response.add(utf8.encode('data: ${jsonEncode(chunkObj)}\n\n'));
    }

    final keepaliveTimer = _startSseKeepalive(
      response,
      () => clientDisconnected || streamCompletedNormally,
    );

    try {
      writeSseChunk(<String, dynamic>{'role': 'assistant'});
      String emittedSseText = '';
      String preparedChatKey = '';

      final trace = await _enqueueGeneration(
        () async {
          if (clientDisconnected) {
            return PaiosEvalTrace(
              prompt: lastUserMessage,
              sessionId: sessionId,
              chatKey: preparedChatKey,
              modelVersion: '',
              isDemoMode: engine.isDemoMode,
              isNanoV4: engine.isNanoV4Active,
            );
          }
          isActiveForThisRequest = true;
          try {
            final prepared = await _prepareSessionChat(
              sessionId: sessionId,
              resetSession: resetSession,
              priorTurns: priorTurns,
              systemMessages: systemMessages,
              isWebUiClient: isWebUiClient,
              initialUserMessage: lastUserMessage,
            );
            preparedChatKey = prepared.chatKey;
            return await engine.runLocalServerTurn(
              userPrompt: effectiveUserPrompt,
              sessionId: sessionId,
              chatKey: prepared.chatKey,
              isWebUiClient: isWebUiClient,
              isNewChat: prepared.isNewChat,
              imagePath: decodedImagePath,
              onEvent: (PaiosEvalEvent event) {
                try {
                  if (clientDisconnected) return;
                  switch (event.type) {
                    case PaiosEvalEventType.chunk:
                      final fullText = event.data['text']?.toString() ?? '';
                      if (fullText.isEmpty ||
                          _looksLikeInternalToolJson(fullText)) {
                        break;
                      }
                      if (fullText.length > emittedSseText.length &&
                          fullText.startsWith(emittedSseText)) {
                        final deltaText =
                            fullText.substring(emittedSseText.length);
                        emittedSseText = fullText;
                        if (deltaText.isNotEmpty) {
                          writeSseChunk(<String, dynamic>{'content': deltaText});
                        }
                      }
                      break;
                    case PaiosEvalEventType.thought:
                      final deltaThought =
                          event.data['delta']?.toString() ?? '';
                      if (deltaThought.isNotEmpty) {
                        writeSseChunk(
                          <String, dynamic>{'reasoning_content': deltaThought},
                        );
                      }
                      break;
                    case PaiosEvalEventType.status:
                      final statusText =
                          event.data['status']?.toString().trim() ?? '';
                      if (statusText.isNotEmpty) {
                        writeSseChunk(
                          <String, dynamic>{'paios_status': statusText},
                        );
                      }
                      break;
                    case PaiosEvalEventType.toolCall:
                      emittedSseText = '';
                      writeSseChunk(<String, dynamic>{
                        'paios_tool_call': <String, dynamic>{
                          'app': event.data['app']?.toString() ?? '',
                          'tool': event.data['tool']?.toString() ?? '',
                          'arguments': event.data['arguments'] is Map
                              ? event.data['arguments']
                              : const <String, dynamic>{},
                        },
                      });
                      break;
                    case PaiosEvalEventType.toolResult:
                      emittedSseText = '';
                      writeSseChunk(<String, dynamic>{
                        'paios_tool_result': <String, dynamic>{
                          'app': event.data['app']?.toString() ?? '',
                          'tool': event.data['tool']?.toString() ?? '',
                          'result': event.data['result'],
                        },
                      });
                      break;
                    default:
                      break;
                  }
                } catch (_) {}
              },
            );
          } finally {
            isActiveForThisRequest = false;
          }
        },
        endpoint: endpoint,
        clientLabel: clientLabel,
      );
      final resolvedChatKey =
          (trace.chatKey.isNotEmpty && trace.chatKey != '0')
              ? trace.chatKey
              : preparedChatKey;
      _recordTokensPerSec(trace.tokensPerSec);
      _emitStateChanged();

      if (clientDisconnected) return;

      if (_isBackgroundBlockedError(trace.error) ||
          (engine.isError && _isBackgroundBlockedError(trace.committedText))) {
        response.add(
          utf8.encode(
            'data: ${jsonEncode(_backgroundBlockedErrorPayload())}\n\n',
          ),
        );
        response.add(utf8.encode('data: [DONE]\n\n'));
        return;
      }
      if (trace.error != null && trace.error!.trim().isNotEmpty) {
        response.add(
          utf8.encode(
            'data: ${jsonEncode(_generationErrorPayload(trace.error!.trim()))}\n\n',
          ),
        );
        response.add(utf8.encode('data: [DONE]\n\n'));
        return;
      }
      if (trace.committedText.length > emittedSseText.length &&
          trace.committedText.startsWith(emittedSseText)) {
        final tail = trace.committedText.substring(emittedSseText.length);
        if (tail.isNotEmpty) {
          writeSseChunk(<String, dynamic>{'content': tail});
        }
      } else if (emittedSseText.isEmpty && trace.committedText.isNotEmpty) {
        writeSseChunk(<String, dynamic>{'content': trace.committedText});
      }
      final finalChunk = <String, dynamic>{
        'id': completionId,
        'object': 'chat.completion.chunk',
        'created': createdTs,
        'model': modelId,
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'index': 0,
            'delta': const <String, dynamic>{},
            'finish_reason': 'stop',
          },
        ],
        'paios_chat_id': resolvedChatKey,
        'paios_trace': trace.toJson(),
      };
      response.add(utf8.encode('data: ${jsonEncode(finalChunk)}\n\n'));
      response.add(utf8.encode('data: [DONE]\n\n'));
    } catch (e) {
      if (!clientDisconnected) {
        try {
          response.add(
            utf8.encode(
              'data: ${jsonEncode(_generationErrorPayload(e.toString()))}\n\n',
            ),
          );
          response.add(utf8.encode('data: [DONE]\n\n'));
        } catch (_) {}
      }
    } finally {
      keepaliveTimer.cancel();
      streamCompletedNormally = true;
      await _deleteTempFile(decodedImagePath);
      try {
        await response.close();
      } catch (_) {}
    }
  }

  static ({String text, bool stopped}) _applyStopSequences(
    String text,
    List<String> stopSeqs,
  ) {
    if (stopSeqs.isEmpty || text.isEmpty) {
      return (text: text, stopped: false);
    }
    int earliestIndex = -1;
    for (final seq in stopSeqs) {
      if (seq.isEmpty) continue;
      final idx = text.indexOf(seq);
      if (idx != -1 && (earliestIndex == -1 || idx < earliestIndex)) {
        earliestIndex = idx;
      }
    }
    if (earliestIndex == -1) {
      return (text: text, stopped: false);
    }
    return (text: text.substring(0, earliestIndex), stopped: true);
  }

  Future<void> _handleCompletions(
    HttpRequest request, {
    required String endpoint,
    required String clientLabel,
  }) async {
    final body = await _readJsonBody(request);
    final String? requestedModel =
        body['model']?.toString().trim().isNotEmpty == true
            ? body['model'].toString().trim()
            : null;
    if (requestedModel != null &&
        engine.llamaService.deviceInfo == null &&
        !requestedModel.toLowerCase().startsWith('gemini-nano')) {
      await engine.llamaService.refreshStatus();
    }
    final LocalGgufModel? matchedGguf = _findMatchingGgufModel(requestedModel);
    final bool explicitlyRequestsAiCore = requestedModel != null &&
        requestedModel.toLowerCase().startsWith('gemini-nano');
    final bool targetsGguf = matchedGguf != null ||
        (!explicitlyRequestsAiCore && engine.isLlamaBackend);
    final String? forceBackend = targetsGguf
        ? 'llama_cpp'
        : (explicitlyRequestsAiCore ? 'aicore' : null);
    if (!targetsGguf && engine.isAppInBackground && !engine.isDemoMode) {
      engine.onBackgroundInferenceBlocked?.call(clientLabel);
      notifyWakeWaiting(clientLabel: clientLabel);
      final resumed = await engine.waitForForeground(
        timeout: backgroundWaitTimeout,
      );
      if (!resumed || engine.isAppInBackground || !isRunning) {
        await _sendJson(
          request,
          HttpStatus.serviceUnavailable,
          _backgroundBlockedErrorPayload(),
        );
        return;
      }
    }
    final rawPrompt = body['prompt'];
    String promptText = '';
    if (rawPrompt is String) {
      promptText = rawPrompt;
    } else if (rawPrompt is List) {
      promptText = rawPrompt
          .where((e) => e != null)
          .map((e) => e.toString())
          .join('\n');
    }

    if (promptText.trim().isEmpty) {
      await _sendJson(
        request,
        HttpStatus.badRequest,
        <String, dynamic>{
          'error': <String, dynamic>{
            'message': 'prompt must be a non-empty string or list of strings',
            'type': 'invalid_request_error',
          },
        },
      );
      return;
    }

    final modelId = body['model']?.toString().trim().isNotEmpty == true
        ? body['model'].toString().trim()
        : _resolveActiveVariantModelId();
    final bool stream = body['stream'] == true;
    final double? temperature = (body['temperature'] as num?)?.toDouble();
    final int? maxTokens = (body['max_tokens'] as num?)?.toInt();

    final stopSeqs = <String>[];
    final rawStop = body['stop'];
    if (rawStop is String && rawStop.isNotEmpty) {
      stopSeqs.add(rawStop);
    } else if (rawStop is List) {
      for (final item in rawStop) {
        if (item != null) {
          final s = item.toString();
          if (s.isNotEmpty) stopSeqs.add(s);
        }
      }
    }

    final completionId = 'cmpl-paios-${DateTime.now().millisecondsSinceEpoch}';
    final createdTs = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    if (!stream) {
      String rawText = '';
      int rawTokenCount = 0;
      String rawError = '';
      String rawFinishReason = '';

      if (engine.isDemoMode) {
        final trace = await _enqueueGeneration(
          () async {
            final prepared = await _prepareSessionChat(
              sessionId: defaultSessionId,
              resetSession: true,
            );
            return await engine.runLocalServerTurn(
              userPrompt: promptText,
              sessionId: defaultSessionId,
              chatKey: prepared.chatKey,
            );
          },
          endpoint: endpoint,
          clientLabel: clientLabel,
        );
        rawText = trace.committedText;
        rawTokenCount = trace.tokenCount;
        rawError = trace.error ?? '';
        _recordTokensPerSec(trace.tokensPerSec);
        _emitStateChanged();
      } else {
        final sw = Stopwatch()..start();
        final res = await _enqueueGeneration(
          () async {
            if (matchedGguf != null &&
                (!engine.llamaService.isModelLoaded ||
                    engine.llamaService.loadedModelPath != matchedGguf.path)) {
              final ok = await engine.loadLlamaModel(matchedGguf.path);
              if (!ok) {
                return (
                  text: '',
                  finishReason: 'error',
                  tokenCount: 0,
                  error: engine.llamaService.lastError ??
                      'Failed to load GGUF model ${_ggufModelId(matchedGguf)}',
                );
              }
            }
            return await engine.runOpenAiPassthroughTurn(
              systemPrompt: '',
              prompt: promptText,
              temperature: temperature,
              maxTokens: maxTokens,
              forceBackend: forceBackend,
            );
          },
          endpoint: endpoint,
          clientLabel: clientLabel,
        );
        sw.stop();
        rawText = res.text;
        rawTokenCount = res.tokenCount;
        rawError = res.error;
        rawFinishReason = res.finishReason;
        _recordTokensPerSecFromMetrics(
          tokenCount: res.tokenCount,
          text: res.text,
          elapsedMs: sw.elapsedMilliseconds,
        );
        _emitStateChanged();
      }

      if (_isBackgroundBlockedError(rawError) ||
          (engine.isError && _isBackgroundBlockedError(rawText))) {
        await _sendJson(
          request,
          HttpStatus.serviceUnavailable,
          _backgroundBlockedErrorPayload(),
        );
        return;
      }

      if (rawError.trim().isNotEmpty || rawFinishReason == 'error') {
        final errMsg =
            rawError.trim().isNotEmpty ? rawError.trim() : 'Generation failed';
        await _sendJson(
          request,
          _httpStatusForGenerationError(errMsg),
          _generationErrorPayload(errMsg),
        );
        return;
      }

      final stoppedResult = _applyStopSequences(rawText, stopSeqs);
      final finalText = stoppedResult.text;
      final promptTokens = promptText.trim().isEmpty
          ? 0
          : promptText.trim().split(RegExp(r'\s+')).length;
      final completionTokens = (!stoppedResult.stopped && rawTokenCount > 0)
          ? rawTokenCount
          : (finalText.trim().isEmpty
              ? 0
              : finalText.trim().split(RegExp(r'\s+')).length);
      final finishReason = stoppedResult.stopped
          ? 'stop'
          : (rawFinishReason.trim().isNotEmpty
              ? _normalizeOpenAiFinishReason(rawFinishReason)
              : ((maxTokens != null &&
                      maxTokens > 0 &&
                      completionTokens >= maxTokens)
                  ? 'length'
                  : 'stop'));

      await _sendJson(
        request,
        HttpStatus.ok,
        <String, dynamic>{
          'id': completionId,
          'object': 'text_completion',
          'created': createdTs,
          'model': modelId,
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'text': finalText,
              'index': 0,
              'logprobs': null,
              'finish_reason': finishReason,
            },
          ],
          'usage': <String, dynamic>{
            'prompt_tokens': promptTokens,
            'completion_tokens': completionTokens,
            'total_tokens': promptTokens + completionTokens,
          },
        },
      );
      return;
    }

    // SSE Streaming response for /v1/completions
    final response = request.response;
    _applyCorsHeaders(request);
    response.statusCode = HttpStatus.ok;
    response.bufferOutput = false;
    response.headers.set('Content-Type', 'text/event-stream; charset=utf-8');
    response.headers.set('Cache-Control', 'no-cache');
    response.headers.set('Connection', 'keep-alive');
    response.headers.set(HttpHeaders.contentEncodingHeader, 'identity');

    bool streamCompletedNormally = false;
    bool clientDisconnected = false;
    bool isActiveForThisRequest = false;
    unawaited(
      response.done.then(
        (_) {
          if (!streamCompletedNormally) {
            clientDisconnected = true;
            if (isActiveForThisRequest) {
              unawaited(engine.cancelGeneration());
            }
          }
        },
        onError: (_) {
          if (!streamCompletedNormally) {
            clientDisconnected = true;
            if (isActiveForThisRequest) {
              unawaited(engine.cancelGeneration());
            }
          }
        },
      ),
    );

    void writeSseChunk(String textDelta, {String? finishReason}) {
      if (clientDisconnected) return;
      final chunkObj = <String, dynamic>{
        'id': completionId,
        'object': 'text_completion',
        'created': createdTs,
        'model': modelId,
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'text': textDelta,
            'index': 0,
            'logprobs': null,
            'finish_reason': finishReason,
          },
        ],
      };
      response.add(utf8.encode('data: ${jsonEncode(chunkObj)}\n\n'));
    }

    final int holdback = stopSeqs.isEmpty
        ? 0
        : stopSeqs.fold<int>(
              0,
              (prev, s) => s.length > prev ? s.length : prev,
            ) -
            1;
    String emittedText = '';
    bool stopTriggered = false;

    void handleIncomingText(String fullText) {
      try {
        if (clientDisconnected || stopTriggered || fullText.isEmpty) return;
        final applied = _applyStopSequences(fullText, stopSeqs);
        if (applied.stopped) {
          stopTriggered = true;
          final target = applied.text;
          if (target.length > emittedText.length &&
              target.startsWith(emittedText)) {
            final delta = target.substring(emittedText.length);
            emittedText = target;
            if (delta.isNotEmpty) {
              writeSseChunk(delta);
            }
          }
          return;
        }
        final int safeLen = holdback > 0
            ? (fullText.length - holdback).clamp(0, fullText.length)
            : fullText.length;
        final safeText = fullText.substring(0, safeLen);
        if (safeText.length > emittedText.length &&
            safeText.startsWith(emittedText)) {
          final delta = safeText.substring(emittedText.length);
          emittedText = safeText;
          if (delta.isNotEmpty) {
            writeSseChunk(delta);
          }
        }
      } catch (_) {}
    }

    String finalRawText = '';
    int rawTokenCount = 0;
    String rawError = '';
    String rawFinishReason = '';

    final keepaliveTimer = _startSseKeepalive(
      response,
      () => clientDisconnected || streamCompletedNormally,
    );

    try {
      if (engine.isDemoMode) {
        final trace = await _enqueueGeneration(
          () async {
            if (clientDisconnected) {
              return PaiosEvalTrace(
                prompt: promptText,
                sessionId: defaultSessionId,
                chatKey: '',
                modelVersion: '',
                isDemoMode: true,
                isNanoV4: engine.isNanoV4Active,
              );
            }
            isActiveForThisRequest = true;
            try {
              final prepared = await _prepareSessionChat(
                sessionId: defaultSessionId,
                resetSession: true,
              );
              return await engine.runLocalServerTurn(
                userPrompt: promptText,
                sessionId: defaultSessionId,
                chatKey: prepared.chatKey,
                onEvent: (PaiosEvalEvent event) {
                  if (clientDisconnected) return;
                  if (event.type == PaiosEvalEventType.chunk) {
                    final fullText = event.data['text']?.toString() ?? '';
                    if (fullText.isEmpty ||
                        _looksLikeInternalToolJson(fullText)) {
                      return;
                    }
                    handleIncomingText(fullText);
                  }
                },
              );
            } finally {
              isActiveForThisRequest = false;
            }
          },
          endpoint: endpoint,
          clientLabel: clientLabel,
        );
        finalRawText = trace.committedText;
        rawTokenCount = trace.tokenCount;
        rawError = trace.error ?? '';
        _recordTokensPerSec(trace.tokensPerSec);
        _emitStateChanged();
      } else {
        final sw = Stopwatch()..start();
        final res = await _enqueueGeneration(
          () async {
            if (clientDisconnected) {
              return (
                text: '',
                finishReason: 'stop',
                tokenCount: 0,
                error: '',
              );
            }
            isActiveForThisRequest = true;
            try {
              if (matchedGguf != null &&
                  (!engine.llamaService.isModelLoaded ||
                      engine.llamaService.loadedModelPath !=
                          matchedGguf.path)) {
                final ok = await engine.loadLlamaModel(matchedGguf.path);
                if (!ok) {
                  return (
                    text: '',
                    finishReason: 'error',
                    tokenCount: 0,
                    error: engine.llamaService.lastError ??
                        'Failed to load GGUF model ${_ggufModelId(matchedGguf)}',
                  );
                }
              }
              return await engine.runOpenAiPassthroughTurn(
                systemPrompt: '',
                prompt: promptText,
                temperature: temperature,
                maxTokens: maxTokens,
                forceBackend: forceBackend,
                onText: handleIncomingText,
              );
            } finally {
              isActiveForThisRequest = false;
            }
          },
          endpoint: endpoint,
          clientLabel: clientLabel,
        );
        sw.stop();
        finalRawText = res.text;
        rawTokenCount = res.tokenCount;
        rawError = res.error;
        rawFinishReason = res.finishReason;
        _recordTokensPerSecFromMetrics(
          tokenCount: res.tokenCount,
          text: res.text,
          elapsedMs: sw.elapsedMilliseconds,
        );
        _emitStateChanged();
      }

      if (clientDisconnected) return;

      if (_isBackgroundBlockedError(rawError) ||
          (engine.isError && _isBackgroundBlockedError(finalRawText))) {
        response.add(
          utf8.encode(
            'data: ${jsonEncode(_backgroundBlockedErrorPayload())}\n\n',
          ),
        );
        response.add(utf8.encode('data: [DONE]\n\n'));
        return;
      }
      if (rawError.trim().isNotEmpty || rawFinishReason == 'error') {
        final errMsg =
            rawError.trim().isNotEmpty ? rawError.trim() : 'Generation failed';
        response.add(
          utf8.encode(
            'data: ${jsonEncode(_generationErrorPayload(errMsg))}\n\n',
          ),
        );
        response.add(utf8.encode('data: [DONE]\n\n'));
        return;
      }
      final appliedFinal = _applyStopSequences(finalRawText, stopSeqs);
      final finalText = appliedFinal.text;
      if (finalText.length > emittedText.length &&
          finalText.startsWith(emittedText)) {
        final tail = finalText.substring(emittedText.length);
        if (tail.isNotEmpty) {
          writeSseChunk(tail);
          emittedText = finalText;
        }
      } else if (emittedText.isEmpty && finalText.isNotEmpty) {
        writeSseChunk(finalText);
        emittedText = finalText;
      }
      final completionTokens = (!appliedFinal.stopped && rawTokenCount > 0)
          ? rawTokenCount
          : (finalText.trim().isEmpty
              ? 0
              : finalText.trim().split(RegExp(r'\s+')).length);
      final finishReason = appliedFinal.stopped
          ? 'stop'
          : (rawFinishReason.trim().isNotEmpty
              ? _normalizeOpenAiFinishReason(rawFinishReason)
              : ((maxTokens != null &&
                      maxTokens > 0 &&
                      completionTokens >= maxTokens)
                  ? 'length'
                  : 'stop'));
      writeSseChunk('', finishReason: finishReason);
      response.add(utf8.encode('data: [DONE]\n\n'));
    } catch (e) {
      if (!clientDisconnected) {
        try {
          response.add(
            utf8.encode(
              'data: ${jsonEncode(_generationErrorPayload(e.toString()))}\n\n',
            ),
          );
          response.add(utf8.encode('data: [DONE]\n\n'));
        } catch (_) {}
      }
    } finally {
      keepaliveTimer.cancel();
      streamCompletedNormally = true;
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> _handleEval(
    HttpRequest request, {
    required String endpoint,
    required String clientLabel,
  }) async {
    final body = await _readJsonBody(request);
    final String promptText = body['prompt']?.toString() ?? '';
    final String? rawSessionId = body['session_id']?.toString().trim();
    final bool hasExplicitSession =
        rawSessionId != null && rawSessionId.isNotEmpty;
    final String sessionId =
        hasExplicitSession ? rawSessionId : defaultSessionId;
    final bool resetSession =
        body['reset_session'] == true || !hasExplicitSession;
    final bool streamEvents = body['stream_events'] == true;

    if (!streamEvents) {
      final trace = await _enqueueGeneration(
        () async {
          final prepared = await _prepareSessionChat(
            sessionId: sessionId,
            resetSession: resetSession,
          );
          return await engine.runLocalServerTurn(
            userPrompt: promptText,
            sessionId: sessionId,
            chatKey: prepared.chatKey,
          );
        },
        endpoint: endpoint,
        clientLabel: clientLabel,
      );
      _recordTokensPerSec(trace.tokensPerSec);
      _emitStateChanged();
      final payload = trace.toJson();
      if (trace.error != null && trace.error!.isNotEmpty) {
        payload['error'] = trace.error;
      }
      await _sendJson(request, HttpStatus.ok, payload);
      return;
    }

    final response = request.response;
    _applyCorsHeaders(request);
    response.statusCode = HttpStatus.ok;
    response.bufferOutput = false;
    response.headers.set('Content-Type', 'text/event-stream; charset=utf-8');
    response.headers.set('Cache-Control', 'no-cache');
    response.headers.set('Connection', 'keep-alive');
    response.headers.set(HttpHeaders.contentEncodingHeader, 'identity');

    bool streamCompletedNormally = false;
    bool clientDisconnected = false;
    bool isActiveForThisRequest = false;
    unawaited(
      response.done.then(
        (_) {
          if (!streamCompletedNormally) {
            clientDisconnected = true;
            if (isActiveForThisRequest) {
              unawaited(engine.cancelGeneration());
            }
          }
        },
        onError: (_) {
          if (!streamCompletedNormally) {
            clientDisconnected = true;
            if (isActiveForThisRequest) {
              unawaited(engine.cancelGeneration());
            }
          }
        },
      ),
    );

    try {
      final trace = await _enqueueGeneration(
        () async {
          if (clientDisconnected) {
            return PaiosEvalTrace(
              prompt: promptText,
              sessionId: sessionId,
              chatKey: '',
              modelVersion: '',
              isDemoMode: engine.isDemoMode,
              isNanoV4: engine.isNanoV4Active,
            );
          }
          isActiveForThisRequest = true;
          try {
            final prepared = await _prepareSessionChat(
              sessionId: sessionId,
              resetSession: resetSession,
            );
            return await engine.runLocalServerTurn(
              userPrompt: promptText,
              sessionId: sessionId,
              chatKey: prepared.chatKey,
              onEvent: (PaiosEvalEvent event) {
                try {
                  if (clientDisconnected) return;
                  response.add(
                    utf8.encode(
                      'event: ${event.sseEventName}\ndata: ${jsonEncode(event.data)}\n\n',
                    ),
                  );
                } catch (_) {}
              },
            );
          } finally {
            isActiveForThisRequest = false;
          }
        },
        endpoint: endpoint,
        clientLabel: clientLabel,
      );
      _recordTokensPerSec(trace.tokensPerSec);
      _emitStateChanged();

      if (clientDisconnected) return;

      if (trace.error != null && trace.error!.isNotEmpty) {
        response.add(
          utf8.encode(
            'event: error\ndata: ${jsonEncode(<String, dynamic>{'error': trace.error})}\n\n',
          ),
        );
      }
      response.add(utf8.encode('data: [DONE]\n\n'));
    } catch (e) {
      if (!clientDisconnected) {
        try {
          response.add(
            utf8.encode(
              'event: error\ndata: ${jsonEncode(<String, dynamic>{'error': e.toString()})}\n\n',
            ),
          );
          response.add(utf8.encode('data: [DONE]\n\n'));
        } catch (_) {}
      }
    } finally {
      streamCompletedNormally = true;
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> _handleControl(HttpRequest request) async {
    final body = await _readJsonBody(request);
    final action = body['action']?.toString().trim().toLowerCase() ?? '';

    switch (action) {
      case 'reset_session':
        final sessionId =
            body['session_id']?.toString().trim().isNotEmpty == true
                ? body['session_id'].toString().trim()
                : defaultSessionId;
        final existingKey = _sessionChatKeys.remove(sessionId);
        if (existingKey != null &&
            engine.chatData.chats.containsKey(existingKey)) {
          await engine.deleteChat(existingKey);
        }
        engine.startNewChat();
        await _sendJson(
          request,
          HttpStatus.ok,
          <String, dynamic>{
            'ok': true,
            'action': 'reset_session',
            'session_id': sessionId,
          },
        );
        break;

      case 'cancel':
        await engine.cancelGeneration();
        await _sendJson(
          request,
          HttpStatus.ok,
          <String, dynamic>{'ok': true, 'action': 'cancel'},
        );
        break;

      case 'set_demo_mode':
        final enabled = body['enabled'] == true;
        await engine.setDemoMode(enabled);
        await _sendJson(
          request,
          HttpStatus.ok,
          <String, dynamic>{
            'ok': true,
            'action': 'set_demo_mode',
            'isDemoMode': engine.isDemoMode,
          },
        );
        break;

      case 'set_model_config':
        final releaseStage = body['release_stage']?.toString() ??
            body['releaseStage']?.toString();
        final preference = body['preference']?.toString();
        final backend = (body['inference_backend'] ??
                body['inferenceBackend'] ??
                body['backend'])
            ?.toString()
            .trim()
            .toLowerCase();
        final requestedGguf = (body['llama_model'] ??
                body['llamaModel'] ??
                body['model_path'] ??
                body['modelPath'] ??
                body['model_id'] ??
                body['modelId'])
            ?.toString()
            .trim();
        if (body.containsKey('enable_thinking') ||
            body.containsKey('enableThinking')) {
          final thinking =
              (body['enable_thinking'] ?? body['enableThinking']) == true;
          await engine.setEnableThinking(thinking);
        }
        if (body.containsKey('show_live_thoughts') ||
            body.containsKey('showLiveThoughts')) {
          final live =
              (body['show_live_thoughts'] ?? body['showLiveThoughts']) == true;
          await engine.setShowLiveThoughts(live);
        }
        if (backend != null &&
            backend.isNotEmpty &&
            (backend == 'aicore' || backend == 'llama_cpp')) {
          await engine.setInferenceBackend(backend);
        }
        if (requestedGguf != null && requestedGguf.isNotEmpty) {
          if (engine.llamaService.deviceInfo == null ||
              engine.llamaService.localModels.isEmpty) {
            await engine.llamaService.refreshStatus();
          }
          final matched = _findMatchingGgufModel(requestedGguf);
          final targetPath = matched?.path ??
              (requestedGguf.toLowerCase().endsWith('.gguf') &&
                      File(requestedGguf).existsSync()
                  ? requestedGguf
                  : null);
          if (targetPath != null) {
            final ok = await engine.loadLlamaModel(targetPath);
            if (!ok) {
              await _sendJson(
                request,
                HttpStatus.internalServerError,
                <String, dynamic>{
                  'ok': false,
                  'error': engine.llamaService.lastError ??
                      'Failed to load GGUF model: $requestedGguf',
                },
              );
              return;
            }
          }
        }
        if (releaseStage != null || preference != null) {
          await engine.setModelConfiguration(
            releaseStage: releaseStage,
            preference: preference,
          );
        }
        broadcastEvent('config_changed', <String, dynamic>{
          'reason': 'set_model_config',
        });
        await _sendJson(
          request,
          HttpStatus.ok,
          <String, dynamic>{
            'ok': true,
            'action': 'set_model_config',
            'modelReleaseStage': engine.modelReleaseStage,
            'modelPreference': engine.modelPreference,
            'enableThinking': engine.enableThinking,
            'thinkingAvailable': engine.isActiveBackendThinkingAvailable,
            'showLiveThoughts': engine.showLiveThoughts,
            'inferenceBackend': engine.inferenceBackend,
            'activeModelName': activeVariantModelId,
            'llamaModelLoaded': engine.llamaService.isModelLoaded,
            'llamaModelName': engine.llamaService.loadedModelName,
          },
        );
        break;

      case 'select_model':
        final rawModel = (body['model_id'] ??
                body['modelId'] ??
                body['model'] ??
                '')
            .toString()
            .trim();
        final ownedBy = (body['owned_by'] ?? body['ownedBy'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
        final explicitBackend = (body['inference_backend'] ??
                body['inferenceBackend'] ??
                body['backend'] ??
                '')
            .toString()
            .trim()
            .toLowerCase();
        if (rawModel.isEmpty && explicitBackend.isEmpty) {
          await _sendJson(
            request,
            HttpStatus.badRequest,
            <String, dynamic>{
              'ok': false,
              'error': 'Missing model_id for select_model',
            },
          );
          return;
        }

        final lowerModel = rawModel.toLowerCase();
        final bool targetAiCore = explicitBackend == 'aicore' ||
            ownedBy == 'google-aicore' ||
            lowerModel.startsWith('gemini-nano');

        if (targetAiCore) {
          if (engine.isLlamaBackend) {
            await engine.setInferenceBackend('aicore');
          }
          PaiosModelVariant? matchedVariant;
          for (final v in engine.modelVariants) {
            if (v.internalModelName.toLowerCase() == lowerModel) {
              matchedVariant = v;
              break;
            }
          }
          if (matchedVariant != null) {
            await engine.setModelConfiguration(
              releaseStage: matchedVariant.releaseStage,
              preference: matchedVariant.preference,
            );
          } else if (lowerModel.contains('v4-fast')) {
            await engine.setModelConfiguration(
              releaseStage: 'preview',
              preference: 'fast',
            );
          } else if (lowerModel.contains('v4-full')) {
            await engine.setModelConfiguration(
              releaseStage: 'preview',
              preference: 'full',
            );
          } else if (lowerModel.contains('v3')) {
            await engine.setModelConfiguration(
              releaseStage: 'stable',
              preference: 'full',
            );
          }
        } else if (lowerModel != 'paios-local') {
          if (engine.llamaService.deviceInfo == null ||
              engine.llamaService.localModels.isEmpty) {
            await engine.llamaService.refreshStatus();
          }
          final matchedGguf = _findMatchingGgufModel(rawModel);
          final targetPath = matchedGguf?.path ??
              (lowerModel.endsWith('.gguf') && File(rawModel).existsSync()
                  ? rawModel
                  : null);
          if (targetPath != null) {
            final ok = await engine.loadLlamaModel(targetPath);
            if (!ok) {
              await _sendJson(
                request,
                HttpStatus.internalServerError,
                <String, dynamic>{
                  'ok': false,
                  'error': engine.llamaService.lastError ??
                      'Failed to load GGUF model: $rawModel',
                },
              );
              return;
            }
          } else if (explicitBackend == 'llama_cpp' && rawModel.isEmpty) {
            await engine.setInferenceBackend('llama_cpp');
          } else {
            await _sendJson(
              request,
              HttpStatus.notFound,
              <String, dynamic>{
                'ok': false,
                'error': 'Model not found: $rawModel',
              },
            );
            return;
          }
        }

        broadcastEvent('config_changed', <String, dynamic>{
          'reason': 'select_model',
        });
        await _sendJson(
          request,
          HttpStatus.ok,
          <String, dynamic>{
            'ok': true,
            'action': 'select_model',
            'activeModelName': activeVariantModelId,
            'inferenceBackend': engine.inferenceBackend,
            'llamaModelLoaded': engine.llamaService.isModelLoaded,
            'llamaModelName': engine.llamaService.loadedModelName,
            'enableThinking': engine.enableThinking,
            'thinkingAvailable': engine.isActiveBackendThinkingAvailable,
            'showLiveThoughts': engine.showLiveThoughts,
          },
        );
        break;

      default:
        await _sendJson(
          request,
          HttpStatus.badRequest,
          <String, dynamic>{
            'ok': false,
            'error': 'Unknown control action: $action',
          },
        );
    }
  }

  Map<String, dynamic> _buildChatMetadata(
    String chatId,
    Map<dynamic, dynamic> raw,
  ) {
    return <String, dynamic>{
      'id': chatId,
      'name': raw['name']?.toString() ?? '',
      'tokens': raw['tokens'] ?? '0',
      'messageCount': raw['messageCount'] is num
          ? (raw['messageCount'] as num).toInt()
          : int.tryParse(raw['messageCount']?.toString() ?? '') ?? 0,
      'pinned': raw['pinned'] == true,
      'isArchived': raw['isArchived'] == true,
      'promptId': raw['promptId']?.toString() ?? '',
      'created': raw['created']?.toString() ?? '',
      'updated': raw['updated']?.toString() ?? '',
    };
  }

  Future<void> _handleChatsList(HttpRequest request) async {
    final list = <Map<String, dynamic>>[];
    for (final entry in engine.chatData.chats.entries) {
      final key = entry.key.toString();
      if (key == '0' || key == 'testing') continue;
      if (entry.value is! Map) continue;
      list.add(_buildChatMetadata(key, entry.value as Map<dynamic, dynamic>));
    }

    list.sort((a, b) {
      final aPinned = a['pinned'] == true;
      final bPinned = b['pinned'] == true;
      if (aPinned != bPinned) return aPinned ? -1 : 1;

      final aUpdatedStr = a['updated']?.toString() ?? '';
      final bUpdatedStr = b['updated']?.toString() ?? '';
      final aUpdatedNum = int.tryParse(aUpdatedStr);
      final bUpdatedNum = int.tryParse(bUpdatedStr);
      if (aUpdatedNum != null && bUpdatedNum != null) {
        return bUpdatedNum.compareTo(aUpdatedNum);
      }
      return bUpdatedStr.compareTo(aUpdatedStr);
    });

    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{'chats': list},
    );
  }

  List<dynamic> _decodeChatHistory(Map<dynamic, dynamic> rawChat) {
    final rawHistory = rawChat['history'];
    if (rawHistory is String && rawHistory.trim().isNotEmpty) {
      try {
        final parsed = jsonDecode(rawHistory);
        if (parsed is List) {
          return parsed;
        }
      } catch (_) {}
    } else if (rawHistory is List) {
      return rawHistory;
    }
    return <dynamic>[];
  }

  Future<void> _handleChatDetail(HttpRequest request, String chatId) async {
    final raw = engine.chatData.chats[chatId];
    if (raw is! Map) {
      await _sendJson(
        request,
        HttpStatus.notFound,
        <String, dynamic>{
          'error': <String, dynamic>{
            'message': 'Chat not found: $chatId',
            'type': 'not_found_error',
          },
        },
      );
      return;
    }

    final decodedHistory = _decodeChatHistory(raw);
    final encodedChatId = Uri.encodeComponent(chatId);
    final responseHistory = <dynamic>[];
    for (int i = 0; i < decodedHistory.length; i++) {
      final item = decodedHistory[i];
      if (item is Map) {
        final msgCopy = Map<String, dynamic>.from(item);
        final imagePath = msgCopy['imagePath'];
        if (imagePath is String &&
            imagePath.trim().isNotEmpty &&
            File(imagePath).existsSync()) {
          msgCopy['imageUrl'] = '/paios/v1/chats/$encodedChatId/image/$i';
        }
        responseHistory.add(msgCopy);
      } else {
        responseHistory.add(item);
      }
    }

    final metadata = _buildChatMetadata(chatId, raw);
    metadata['history'] = responseHistory;

    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{'chat': metadata},
    );
  }

  Future<void> _handleChatImage(
    HttpRequest request,
    String chatId,
    String rawIndex,
  ) async {
    Future<void> sendNotFound(String message) => _sendJson(
          request,
          HttpStatus.notFound,
          <String, dynamic>{
            'error': <String, dynamic>{
              'message': message,
              'type': 'not_found_error',
            },
          },
        );

    final msgIndex = int.tryParse(rawIndex);
    final raw = engine.chatData.chats[chatId];
    if (msgIndex == null || msgIndex < 0 || raw is! Map) {
      await sendNotFound('Chat image not found');
      return;
    }

    final history = _decodeChatHistory(raw);
    if (msgIndex >= history.length) {
      await sendNotFound('Chat image index out of range');
      return;
    }

    final msg = history[msgIndex];
    if (msg is! Map) {
      await sendNotFound('Chat image not found');
      return;
    }

    final imagePath = msg['imagePath'];
    if (imagePath is! String || imagePath.trim().isEmpty) {
      await sendNotFound('Message has no attached image');
      return;
    }

    final file = File(imagePath);
    if (!file.existsSync()) {
      await sendNotFound('Attached image file not found');
      return;
    }

    final lower = imagePath.toLowerCase();
    final contentType = lower.endsWith('.png')
        ? 'image/png'
        : lower.endsWith('.webp')
            ? 'image/webp'
            : 'image/jpeg';

    final response = request.response;
    _applyCorsHeaders(request);
    response.statusCode = HttpStatus.ok;
    response.headers.set(HttpHeaders.contentTypeHeader, contentType);
    await response.addStream(file.openRead());
    await response.close();
  }

  String _injectWebUiTokenIntoHtml(String html) {
    final tokenMeta =
        '<meta name="paios-token" content="$_apiToken">'
        '<script>window.__PAIOS_TOKEN__=${jsonEncode(_apiToken)};</script>';
    if (html.contains('</head>')) {
      return html.replaceFirst('</head>', '$tokenMeta</head>');
    }
    if (html.contains('<head>')) {
      return html.replaceFirst('<head>', '<head>$tokenMeta');
    }
    return '$tokenMeta$html';
  }

  void _attachWebUiSessionCookie(HttpResponse response) {
    response.headers.add(
      HttpHeaders.setCookieHeader,
      'paios_token=$_apiToken; Path=/; SameSite=Strict',
    );
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
  }

  static String _contentTypeForPath(String assetPath) {
    final lower = assetPath.toLowerCase();
    if (lower.endsWith('.html')) return 'text/html; charset=utf-8';
    if (lower.endsWith('.js') || lower.endsWith('.mjs')) {
      return 'application/javascript; charset=utf-8';
    }
    if (lower.endsWith('.wasm')) return 'application/wasm';
    if (lower.endsWith('.json')) return 'application/json; charset=utf-8';
    if (lower.endsWith('.css')) return 'text/css; charset=utf-8';
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.svg')) return 'image/svg+xml';
    if (lower.endsWith('.ico')) return 'image/x-icon';
    if (lower.endsWith('.ttf')) return 'font/ttf';
    if (lower.endsWith('.otf')) return 'font/otf';
    if (lower.endsWith('.woff2')) return 'font/woff2';
    return 'application/octet-stream';
  }

  Future<bool> _handleStaticWebUi(
    HttpRequest request,
    String normalizedPath,
  ) async {
    if (!_webUiEnabled) {
      return false;
    }

    final decodedPath = Uri.decodeComponent(normalizedPath);
    if (normalizedPath.contains('..') ||
        decodedPath.contains('..') ||
        request.uri.path.contains('..')) {
      await _sendJson(
        request,
        HttpStatus.badRequest,
        <String, dynamic>{
          'error': <String, dynamic>{
            'message': 'Invalid path',
            'type': 'invalid_request_error',
          },
        },
      );
      return true;
    }

    final relPath = (decodedPath == '/' || decodedPath.isEmpty)
        ? 'index.html'
        : decodedPath.replaceFirst(RegExp(r'^/+'), '');
    final assetKey = 'assets/web_ui/$relPath';

    try {
      final data = await rootBundle.load(assetKey);
      final bytes =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final response = request.response;
      _applyCorsHeaders(request);
      response.statusCode = HttpStatus.ok;
      response.headers.set(
        HttpHeaders.contentTypeHeader,
        _contentTypeForPath(assetKey),
      );
      if (relPath == 'index.html') {
        _attachWebUiSessionCookie(response);
        final injected = _injectWebUiTokenIntoHtml(utf8.decode(bytes));
        response.add(utf8.encode(injected));
      } else {
        response.add(bytes);
      }
      await response.close();
      return true;
    } catch (_) {
      if (normalizedPath == '/' || normalizedPath == '/index.html') {
        final response = request.response;
        _applyCorsHeaders(request);
        response.statusCode = HttpStatus.ok;
        response.headers.set(
          HttpHeaders.contentTypeHeader,
          'text/html; charset=utf-8',
        );
        _attachWebUiSessionCookie(response);
        final fallbackHtml =
            '<!DOCTYPE html>'
            '<html lang="en">'
            '<head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width,initial-scale=1">'
            '<title>PAIOS Local AI Server</title></head>'
            '<body style="font-family:system-ui,sans-serif;max-width:640px;margin:2rem auto;padding:0 1rem;">'
            '<h1>PAIOS Local AI Server</h1>'
            '<p>Server is running on port $port.</p>'
            '<ul>'
            '<li><a href="/health">/health</a></li>'
            '<li><a href="/v1/models">/v1/models</a></li>'
            '</ul>'
            '</body></html>';
        response.write(_injectWebUiTokenIntoHtml(fallbackHtml));
        await response.close();
        return true;
      }
      return false;
    }
  }
}
