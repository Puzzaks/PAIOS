import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter/services.dart' show rootBundle;
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/services/llama_local_service.dart';
import 'package:geminilocal/services/local_server/server_auth_pairing.dart';
import 'package:geminilocal/services/local_server/server_models.dart';
import 'package:geminilocal/services/local_server/server_sse_hub.dart';
import 'package:geminilocal/utils/think_tag_parser.dart';

export 'local_server/server_models.dart';

part 'local_ai_eval_trace.dart';
part 'local_ai_openai_codec.dart';
part 'local_server/routes_system_and_pairing.dart';
part 'local_server/routes_openai_chat.dart';
part 'local_server/routes_openai_completions.dart';
part 'local_server/routes_openai_passthrough.dart';
part 'local_server/routes_eval_and_chats.dart';

/// Embedded pure `dart:io` HTTP Server providing OpenAI-compatible (`/v1/models`,
/// `/v1/chat/completions`) and Agent QA Terminal (`/paios/v1/status`,
/// `/paios/v1/eval`, `/paios/v1/control`) endpoints over loopback or LAN.
class PaiosLocalAiServer {
  static const int defaultPort = 11435;
  static const String defaultSessionId = '__local_api_default__';
  static const int _maxRecentClients = 8;
  static const Duration pairingRequestTtl =
      ServerAuthPairingStore.pairingRequestTtl;
  static const int maxRequestBodyBytes = 20 * 1024 * 1024;

  /// Generates a cryptographically secure 32-byte (64-char hex) bearer token.
  static String generateApiToken() => ServerAuthPairingStore.generateApiToken();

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

  /// Derives a friendly human-readable client label from an HTTP `User-Agent`.
  static String parseClientLabel(String userAgent) =>
      ServerHttpHelpers.parseClientLabel(userAgent);

  /// Parses model JSON output into OpenAI `tool_calls` entries filtered to `allowedNames`.
  static List<Map<String, dynamic>> extractOpenAiToolCalls(
    String text,
    Set<String> allowedNames,
  ) =>
      _extractOpenAiToolCalls(text, allowedNames);

  final AIEngine engine;
  VoidCallback? onStateChanged;
  Duration backgroundWaitTimeout;
  HttpServer? _server;
  int _configuredPort = defaultPort;
  bool _allowLan = false;
  bool _webUiEnabled = true;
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
  late final ServerAuthPairingStore _authPairing;
  final ServerSseHub _sseHub = ServerSseHub();
  Future<void> _generationQueue = Future<void>.value();

  PaiosLocalAiServer({
    required this.engine,
    int port = defaultPort,
    bool allowLan = false,
    bool requireAuth = true,
    String? apiToken,
    this.backgroundWaitTimeout = const Duration(seconds: 60),
  })  : _configuredPort = port,
        _allowLan = allowLan {
    _authPairing = ServerAuthPairingStore(
      requireAuth: requireAuth,
      apiToken: apiToken,
      onStateChanged: _emitStateChanged,
    );
  }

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

  bool get requireAuth => _authPairing.requireAuth;
  set requireAuth(bool value) => _authPairing.requireAuth = value;

  String get apiToken => _authPairing.apiToken;
  set apiToken(String value) => _authPairing.apiToken = value;

  /// Generates and installs a fresh cryptographically random bearer token.
  String regenerateApiToken() => _authPairing.regenerateApiToken();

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

  /// Active pending pairing requests awaiting user approval on the phone.
  List<PendingPairingRequest> get pendingPairingRequests =>
      _authPairing.pendingPairingRequests;

  /// Approved persistent Web UI / client sessions.
  List<PairedWebSession> get pairedSessions => _authPairing.pairedSessions;

  /// Approves a pending pairing request, issuing a 32-byte hex session token.
  PairedWebSession? approvePairingRequest(String requestId) =>
      _authPairing.approvePairingRequest(requestId);

  /// Denies a pending pairing request.
  bool denyPairingRequest(String requestId) =>
      _authPairing.denyPairingRequest(requestId);

  /// Revokes a single paired session by ID.
  bool revokePairedSession(String sessionId) =>
      _authPairing.revokePairedSession(sessionId);

  /// Revokes all paired sessions and returns the number of revoked sessions.
  int revokeAllPairedSessions() => _authPairing.revokeAllPairedSessions();

  /// Serializes all active paired sessions to a JSON array string for Hive.
  String encodePairedSessionsJson() => _authPairing.encodePairedSessionsJson();

  /// Restores persisted paired sessions from a JSON array string.
  void loadPairedSessionsJson(String? rawJson) =>
      _authPairing.loadPairedSessionsJson(rawJson);

  void _emitStateChanged() {
    try {
      onStateChanged?.call();
    } catch (_) {}
    engine.notify();
  }

  /// Tracks up to `_maxRecentClients` recent callers keyed by IP and client label.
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

  /// Enumerates non-loopback IPv4 LAN addresses for displaying reachable server URLs.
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

  /// Binds the HTTP server on loopback or `0.0.0.0` (when `allowLan` is enabled).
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

  /// Shuts down the HTTP server, closes active SSE streams, and cleans temp API images.
  Future<void> stop() async {
    final srv = _server;
    _server = null;
    _isHandlingRequest = false;
    _activeRequestEndpoint = null;
    _activeRequestClient = null;
    _authPairing.cancelExpiryTimers();
    await _sseHub.closeAll();
    if (srv != null) {
      try {
        await srv.close(force: true);
      } catch (_) {}
    }
    unawaited(cleanupTempApiImages());
  }

  Timer _startSseKeepalive(
    HttpResponse response,
    bool Function() isClosed,
  ) =>
      _sseHub.startStreamKeepalive(response, isClosed);

  Future<void> _handleEvents(HttpRequest request) =>
      _sseHub.handleEvents(request, applyCorsHeaders: _applyCorsHeaders);

  /// Pushes a named SSE event payload to all connected `/paios/v1/events` subscribers.
  void broadcastEvent(String event, Map<String, dynamic> data) =>
      _sseHub.broadcastEvent(event, data);

  /// Emits a wake-waiting SSE notification when a client awaits foreground resumption.
  void notifyWakeWaiting({required String clientLabel}) =>
      _sseHub.notifyWakeWaiting(clientLabel: clientLabel);

  void _applyCorsHeaders(HttpRequest request) => _authPairing.applyCorsHeaders(
        request,
        activePort: port,
        allowLan: _allowLan,
        cachedLanIps: _cachedLanIps,
      );

  bool _requiresAuth(String method, String normalizedPath) =>
      _authPairing.requiresAuth(method, normalizedPath);

  bool _isAuthorized(HttpRequest request) => _authPairing.isAuthorized(request);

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

  /// Reads and decodes a JSON object request body, enforcing `maxRequestBodyBytes`.
  Future<Map<String, dynamic>> _readJsonBody(HttpRequest request) async {
    if (request.contentLength > maxRequestBodyBytes) {
      throw const PayloadTooLargeException(maxRequestBodyBytes);
    }
    final builder = BytesBuilder(copy: false);
    int totalBytes = 0;
    await for (final chunk in request) {
      totalBytes += chunk.length;
      if (totalBytes > maxRequestBodyBytes) {
        throw const PayloadTooLargeException(maxRequestBodyBytes);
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

  /// Top-level HTTP router applying CORS, bearer/session auth, and endpoint dispatch.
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
      if (method == 'POST' && normalizedPath == '/paios/v1/pair/request') {
        await _handlePairRequest(request, clientInfo);
        return;
      }

      if (method == 'GET' &&
          normalizedPath.startsWith('/paios/v1/pair/status/')) {
        final requestId = Uri.decodeComponent(
          normalizedPath.substring('/paios/v1/pair/status/'.length),
        ).trim();
        await _handlePairStatus(request, requestId);
        return;
      }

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
    } on PayloadTooLargeException catch (e) {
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
}
