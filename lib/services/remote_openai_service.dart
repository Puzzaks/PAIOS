import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../parts/gemini.dart';
import '../utils/think_tag_parser.dart';

/// Built-in OpenAI-compatible provider preset.
class RemoteApiPreset {
  final String id;
  final String name;
  final String baseUrl;
  final String defaultModel;
  final bool requiresApiKey;
  final String description;

  const RemoteApiPreset({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.defaultModel = '',
    this.requiresApiKey = true,
    this.description = '',
  });
}

/// Persisted OpenAI-compatible remote provider profile (BYOK).
class RemoteApiProviderProfile {
  final String id;
  final String name;
  final String presetId;
  final String baseUrl;
  final String apiKey;
  final String defaultModel;
  final List<String> cachedModels;
  final Map<String, String> customHeaders;

  const RemoteApiProviderProfile({
    required this.id,
    required this.name,
    this.presetId = 'custom',
    required this.baseUrl,
    this.apiKey = '',
    this.defaultModel = '',
    this.cachedModels = const <String>[],
    this.customHeaders = const <String, String>{},
  });

  String get normalizedBaseUrl {
    String u = baseUrl.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  bool get hasApiKey => apiKey.trim().isNotEmpty;

  String get hostLabel {
    final uri = Uri.tryParse(normalizedBaseUrl);
    if (uri != null && uri.host.isNotEmpty) {
      return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
    }
    return normalizedBaseUrl;
  }

  RemoteApiProviderProfile copyWith({
    String? id,
    String? name,
    String? presetId,
    String? baseUrl,
    String? apiKey,
    String? defaultModel,
    List<String>? cachedModels,
    Map<String, String>? customHeaders,
  }) {
    return RemoteApiProviderProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      presetId: presetId ?? this.presetId,
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      defaultModel: defaultModel ?? this.defaultModel,
      cachedModels: cachedModels ?? this.cachedModels,
      customHeaders: customHeaders ?? this.customHeaders,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'presetId': presetId,
      'baseUrl': baseUrl,
      'apiKey': apiKey,
      'defaultModel': defaultModel,
      'cachedModels': cachedModels,
      if (customHeaders.isNotEmpty) 'customHeaders': customHeaders,
    };
  }

  factory RemoteApiProviderProfile.fromJson(Map<dynamic, dynamic> json) {
    final rawModels = json['cachedModels'];
    final List<String> parsedModels = rawModels is List
        ? rawModels
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .toList(growable: false)
        : const <String>[];

    final rawHeaders = json['customHeaders'];
    final Map<String, String> parsedHeaders = <String, String>{};
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) {
        final key = k?.toString().trim() ?? '';
        final val = v?.toString() ?? '';
        if (key.isNotEmpty) {
          parsedHeaders[key] = val;
        }
      });
    }

    return RemoteApiProviderProfile(
      id: (json['id'] ?? '').toString().trim(),
      name: (json['name'] ?? '').toString().trim(),
      presetId: (json['presetId'] ?? 'custom').toString().trim(),
      baseUrl: (json['baseUrl'] ?? '').toString().trim(),
      apiKey: (json['apiKey'] ?? '').toString(),
      defaultModel: (json['defaultModel'] ?? '').toString().trim(),
      cachedModels: parsedModels,
      customHeaders: Map<String, String>.unmodifiable(parsedHeaders),
    );
  }

  /// Never expose [apiKey] in string representations or logs.
  @override
  String toString() =>
      'RemoteApiProviderProfile(id=$id, name=$name, preset=$presetId, host=$hostLabel, defaultModel=$defaultModel, hasKey=$hasApiKey)';
}

/// Immutable result of a lightweight `/models` reachability ping against a
/// Remote OpenAI-compatible (BYOK) endpoint.
class RemotePingResult {
  final bool reachable;
  final int? latencyMs;
  final String? error;
  final DateTime checkedAt;

  const RemotePingResult({
    required this.reachable,
    this.latencyMs,
    this.error,
    required this.checkedAt,
  });
}

/// Client for OpenAI-compatible remote and LAN endpoints (Google AI Studio,
/// Ollama, LM Studio, OpenRouter, OpenAI, or any custom `/v1` server).
class RemoteOpenAiService extends ChangeNotifier {
  static const List<RemoteApiPreset> builtInPresets = <RemoteApiPreset>[
    RemoteApiPreset(
      id: 'google_ai_studio',
      name: 'Google AI Studio',
      baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
      defaultModel: 'gemini-2.5-flash',
      requiresApiKey: true,
      description: 'Gemini models via Google AI Studio OpenAI compatibility',
    ),
    RemoteApiPreset(
      id: 'ollama',
      name: 'Ollama (LAN / Local)',
      baseUrl: 'http://127.0.0.1:11434/v1',
      defaultModel: '',
      requiresApiKey: false,
      description: 'Local or LAN Ollama server',
    ),
    RemoteApiPreset(
      id: 'lm_studio',
      name: 'LM Studio (LAN / Local)',
      baseUrl: 'http://127.0.0.1:1234/v1',
      defaultModel: '',
      requiresApiKey: false,
      description: 'Local or LAN LM Studio server',
    ),
    RemoteApiPreset(
      id: 'openrouter',
      name: 'OpenRouter',
      baseUrl: 'https://openrouter.ai/api/v1',
      defaultModel: '',
      requiresApiKey: true,
      description: 'Unified gateway to 200+ models',
    ),
    RemoteApiPreset(
      id: 'openai',
      name: 'OpenAI',
      baseUrl: 'https://api.openai.com/v1',
      defaultModel: 'gpt-4o-mini',
      requiresApiKey: true,
      description: 'OpenAI API',
    ),
    RemoteApiPreset(
      id: 'custom',
      name: 'Custom OpenAI-Compatible',
      baseUrl: '',
      defaultModel: '',
      requiresApiKey: false,
      description: 'Any OpenAI-compatible /v1 endpoint',
    ),
  ];

  /// Looks up a built-in provider preset by `id`, returning `null` if not found.
  static RemoteApiPreset? presetById(String id) {
    for (final preset in builtInPresets) {
      if (preset.id == id) return preset;
    }
    return null;
  }

  void Function(String level, String message)? onLog;

  http.Client? _activeGenerationClient;
  bool _generationCancelled = false;
  bool _isGenerating = false;
  bool _disposed = false;
  String? _lastError;

  RemotePingResult? _lastPingResult;
  String? _lastPingProfileId;
  final Map<String, RemotePingResult> _profilePingResults =
      <String, RemotePingResult>{};
  bool _isPinging = false;
  Timer? _pingTimer;

  int? _lastDoneTtftMs;
  double? _lastDoneTps;
  int? _lastDoneGenTimeMs;
  int? _lastDoneTokenCount;

  bool get isGenerating => _isGenerating;
  String? get lastError => _lastError;
  RemotePingResult? get lastPingResult => _lastPingResult;
  String? get lastPingProfileId => _lastPingProfileId;
  bool get isPinging => _isPinging;
  int? get lastDoneTtftMs => _lastDoneTtftMs;
  double? get lastDoneTps => _lastDoneTps;
  int? get lastDoneGenTimeMs => _lastDoneGenTimeMs;
  int? get lastDoneTokenCount => _lastDoneTokenCount;

  RemotePingResult? pingResultForProfile(String profileId) =>
      _profilePingResults[profileId];

  void setPinging(bool value, {bool notify = true}) {
    if (_isPinging == value) return;
    _isPinging = value;
    if (notify) {
      _safeNotifyListeners();
    }
  }

  void recordPingResult(
    String profileId,
    RemotePingResult result, {
    bool notify = true,
  }) {
    _lastPingResult = result;
    _lastPingProfileId = profileId;
    if (profileId.isNotEmpty) {
      _profilePingResults[profileId] = result;
    }
    if (notify) {
      _safeNotifyListeners();
    }
  }

  void clearPingState({String? profileId, bool notify = true}) {
    if (profileId == null || profileId.isEmpty) {
      _lastPingResult = null;
      _lastPingProfileId = null;
      _profilePingResults.clear();
    } else {
      _profilePingResults.remove(profileId);
      if (_lastPingProfileId == profileId) {
        _lastPingResult = null;
        _lastPingProfileId = null;
      }
    }
    if (notify) {
      _safeNotifyListeners();
    }
  }

  void startPeriodicPing({
    required Duration interval,
    required Future<void> Function() onTick,
  }) {
    stopPeriodicPing();
    if (_disposed) return;
    _pingTimer = Timer.periodic(interval, (_) {
      if (_disposed) {
        stopPeriodicPing();
        return;
      }
      unawaited(onTick());
    });
  }

  void stopPeriodicPing() {
    _pingTimer?.cancel();
    _pingTimer = null;
  }

  void _log(String level, String message) {
    onLog?.call(level, message);
  }

  void _safeNotifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  String _sanitizeError(Object error, String apiKey) {
    String msg = error.toString();
    final trimmedKey = apiKey.trim();
    if (trimmedKey.isNotEmpty && msg.contains(trimmedKey)) {
      msg = msg.replaceAll(trimmedKey, '[REDACTED]');
    }
    return msg;
  }

  Map<String, String> _buildHeaders(
    RemoteApiProviderProfile profile, {
    bool isJsonBody = false,
  }) {
    final headers = <String, String>{
      'Accept': 'application/json',
      if (isJsonBody) 'Content-Type': 'application/json',
    };
    profile.customHeaders.forEach((k, v) {
      final key = k.trim();
      if (key.isNotEmpty) {
        headers[key] = v;
      }
    });
    final key = profile.apiKey.trim();
    if (key.isNotEmpty) {
      headers['Authorization'] = 'Bearer $key';
    }
    return headers;
  }

  Uri? _buildEndpointUri(RemoteApiProviderProfile profile, String suffix) {
    final base = profile.normalizedBaseUrl;
    if (base.isEmpty) return null;
    final cleanSuffix = suffix.startsWith('/') ? suffix : '/$suffix';
    return Uri.tryParse('$base$cleanSuffix');
  }

  /// Extracts a human-readable error message from OpenAI/Gemini error JSON while redacting `apiKey`.
  String _extractHttpErrorMessage(int statusCode, String body, String apiKey) {
    String detail = '';
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final err = decoded['error'];
        if (err is Map && err['message'] != null) {
          detail = err['message'].toString().trim();
        } else if (err is String && err.trim().isNotEmpty) {
          detail = err.trim();
        } else if (decoded['message'] != null) {
          detail = decoded['message'].toString().trim();
        }
      } else if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
        final first = decoded.first as Map;
        final err = first['error'];
        if (err is Map && err['message'] != null) {
          detail = err['message'].toString().trim();
        }
      }
    } catch (_) {
      final trimmed = body.trim();
      if (trimmed.isNotEmpty && trimmed.length <= 240) {
        detail = trimmed;
      }
    }
    if (detail.isNotEmpty) {
      detail = _sanitizeError(detail, apiKey);
      return 'HTTP $statusCode: $detail';
    }
    if (statusCode == 401 || statusCode == 403) {
      return 'HTTP $statusCode: Authentication failed. Check your API key.';
    }
    if (statusCode == 404) {
      return 'HTTP 404: Endpoint not found. Verify the Base URL.';
    }
    return 'HTTP $statusCode';
  }

  /// Fetches available model IDs from `GET <baseUrl>/models`.
  Future<({bool ok, List<String> models, String? error})> fetchModels(
    RemoteApiProviderProfile profile, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final uri = _buildEndpointUri(profile, '/models');
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      return (
        ok: false,
        models: const <String>[],
        error: 'Invalid Base URL. Use http:// or https://.',
      );
    }

    final client = http.Client();
    try {
      final resp = await client
          .get(uri, headers: _buildHeaders(profile))
          .timeout(timeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final err = _extractHttpErrorMessage(
          resp.statusCode,
          resp.body,
          profile.apiKey,
        );
        _lastError = err;
        _log('warning', 'Remote API fetchModels (${profile.hostLabel}) failed: $err');
        return (ok: false, models: const <String>[], error: err);
      }

      final dynamic decoded = jsonDecode(resp.body);
      final Set<String> modelSet = <String>{};
      List<dynamic>? rawList;
      if (decoded is Map) {
        if (decoded['data'] is List) {
          rawList = decoded['data'] as List;
        } else if (decoded['models'] is List) {
          rawList = decoded['models'] as List;
        }
      } else if (decoded is List) {
        rawList = decoded;
      }

      if (rawList != null) {
        for (final item in rawList) {
          if (item is Map) {
            final rawId = (item['id'] ?? item['name'] ?? '').toString().trim();
            if (rawId.isNotEmpty) {
              modelSet.add(rawId);
            }
          } else if (item is String && item.trim().isNotEmpty) {
            modelSet.add(item.trim());
          }
        }
      }

      final sorted = modelSet.toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      _lastError = null;
      _log(
        'info',
        'Remote API fetchModels (${profile.hostLabel}): ${sorted.length} models',
      );
      return (ok: true, models: sorted, error: null);
    } on TimeoutException {
      const err = 'Connection timed out while fetching models.';
      _lastError = err;
      _log('warning', 'Remote API fetchModels (${profile.hostLabel}): $err');
      return (ok: false, models: const <String>[], error: err);
    } on SocketException catch (e) {
      final err = 'Network error: ${_sanitizeError(e.message, profile.apiKey)}';
      _lastError = err;
      _log('warning', 'Remote API fetchModels (${profile.hostLabel}): $err');
      return (ok: false, models: const <String>[], error: err);
    } catch (e) {
      final err = _sanitizeError(e, profile.apiKey);
      _lastError = err;
      _log('warning', 'Remote API fetchModels (${profile.hostLabel}): $err');
      return (ok: false, models: const <String>[], error: err);
    } finally {
      client.close();
    }
  }

  String _conciseNetworkError(Object error, String apiKey) {
    final String raw = _sanitizeError(error, apiKey);
    final String lower = raw.toLowerCase();
    if (lower.contains('refused')) return 'Connection refused';
    if (lower.contains('failed host lookup') ||
        lower.contains('no address associated') ||
        lower.contains('name or service not known')) {
      return 'Host not found';
    }
    if (lower.contains('network is unreachable') ||
        lower.contains('no route to host')) {
      return 'Network unreachable';
    }
    if (lower.contains('connection reset') ||
        lower.contains('broken pipe') ||
        lower.contains('closed before full header')) {
      return 'Connection closed';
    }
    if (lower.contains('handshake') || lower.contains('certificate')) {
      return 'TLS/SSL error';
    }
    final cleaned = raw
        .replaceFirst(RegExp(r'^(SocketException|ClientException):\s*'), '')
        .trim();
    if (cleaned.length > 64) {
      return '${cleaned.substring(0, 61)}...';
    }
    return cleaned.isEmpty ? 'Connection error' : cleaned;
  }

  /// Performs a lightweight `GET <baseUrl>/models` reachability check with no
  /// heavy JSON body parsing.
  Future<RemotePingResult> pingEndpoint({
    required RemoteApiProviderProfile profile,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final uri = _buildEndpointUri(profile, '/models');
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      return RemotePingResult(
        reachable: false,
        error: 'Invalid Base URL',
        checkedAt: DateTime.now(),
      );
    }

    final client = http.Client();
    final sw = Stopwatch()..start();
    try {
      final resp = await client
          .get(uri, headers: _buildHeaders(profile))
          .timeout(timeout);
      sw.stop();
      final int latency = sw.elapsedMilliseconds;

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return RemotePingResult(
          reachable: true,
          latencyMs: latency,
          checkedAt: DateTime.now(),
        );
      }
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        return RemotePingResult(
          reachable: false,
          latencyMs: latency,
          error: 'Auth failed (${resp.statusCode})',
          checkedAt: DateTime.now(),
        );
      }
      if (resp.statusCode == 404) {
        return RemotePingResult(
          reachable: false,
          latencyMs: latency,
          error: 'Endpoint not found (404)',
          checkedAt: DateTime.now(),
        );
      }
      return RemotePingResult(
        reachable: false,
        latencyMs: latency,
        error: 'HTTP ${resp.statusCode}',
        checkedAt: DateTime.now(),
      );
    } on TimeoutException {
      sw.stop();
      return RemotePingResult(
        reachable: false,
        error: 'Timed out',
        checkedAt: DateTime.now(),
      );
    } on HandshakeException {
      sw.stop();
      return RemotePingResult(
        reachable: false,
        error: 'TLS/SSL error',
        checkedAt: DateTime.now(),
      );
    } on SocketException catch (e) {
      sw.stop();
      return RemotePingResult(
        reachable: false,
        error: _conciseNetworkError(
          e.osError?.message.isNotEmpty == true ? e.osError!.message : e.message,
          profile.apiKey,
        ),
        checkedAt: DateTime.now(),
      );
    } catch (e) {
      sw.stop();
      return RemotePingResult(
        reachable: false,
        error: _conciseNetworkError(e, profile.apiKey),
        checkedAt: DateTime.now(),
      );
    } finally {
      client.close();
    }
  }

  /// Tests connectivity and returns latency + sorted model list.
  Future<({bool ok, List<String> models, String? error, int latencyMs})>
      testConnection(RemoteApiProviderProfile profile) async {
    final sw = Stopwatch()..start();
    final res = await fetchModels(profile);
    sw.stop();
    if (profile.id.isNotEmpty) {
      recordPingResult(
        profile.id,
        RemotePingResult(
          reachable: res.ok,
          latencyMs: sw.elapsedMilliseconds,
          error: res.ok ? null : res.error,
          checkedAt: DateTime.now(),
        ),
      );
    }
    return (
      ok: res.ok,
      models: res.models,
      error: res.error,
      latencyMs: sw.elapsedMilliseconds,
    );
  }

  String _guessImageMimeType(String imagePath) {
    final lower = imagePath.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.gif')) return 'image/gif';
    return 'image/jpeg';
  }

  /// Encodes `imagePath` as a base64 `image_url` part and attaches it to the last `user` message.
  Future<List<Map<String, dynamic>>> _attachImageIfNeeded(
    List<Map<String, dynamic>> messages,
    String? imagePath,
  ) async {
    if (imagePath == null || imagePath.trim().isEmpty) {
      return messages;
    }
    final file = File(imagePath.trim());
    if (!await file.exists()) {
      return messages;
    }
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) {
      return messages;
    }
    final mime = _guessImageMimeType(imagePath);
    final dataUri = 'data:$mime;base64,${base64Encode(bytes)}';

    final copy = messages
        .map((m) => Map<String, dynamic>.from(m))
        .toList(growable: true);

    int lastUserIdx = -1;
    for (int i = copy.length - 1; i >= 0; i--) {
      if ((copy[i]['role'] ?? '').toString() == 'user') {
        lastUserIdx = i;
        break;
      }
    }
    if (lastUserIdx < 0) {
      copy.add(<String, dynamic>{
        'role': 'user',
        'content': <Map<String, dynamic>>[
          <String, dynamic>{'type': 'text', 'text': 'Describe this image.'},
          <String, dynamic>{
            'type': 'image_url',
            'image_url': <String, dynamic>{'url': dataUri},
          },
        ],
      });
      return copy;
    }

    final existingContent = copy[lastUserIdx]['content'];
    if (existingContent is List) {
      final list = List<dynamic>.from(existingContent)
        ..add(<String, dynamic>{
          'type': 'image_url',
          'image_url': <String, dynamic>{'url': dataUri},
        });
      copy[lastUserIdx]['content'] = list;
    } else {
      final textStr = (existingContent ?? '').toString();
      copy[lastUserIdx]['content'] = <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'text',
          'text': textStr.isNotEmpty ? textStr : 'Describe this image.',
        },
        <String, dynamic>{
          'type': 'image_url',
          'image_url': <String, dynamic>{'url': dataUri},
        },
      ];
    }
    return copy;
  }

  /// Cancels any active streaming generation immediately.
  void cancelGeneration() {
    _generationCancelled = true;
    final client = _activeGenerationClient;
    _activeGenerationClient = null;
    try {
      client?.close();
    } catch (_) {}
    if (_isGenerating) {
      _isGenerating = false;
      _safeNotifyListeners();
    }
  }

  /// Streams chat completions from `POST <baseUrl>/chat/completions` as [AiEvent]s.
  Stream<AiEvent> generateTextEvents({
    required RemoteApiProviderProfile profile,
    required String modelId,
    required List<Map<String, dynamic>> messages,
    required double temperature,
    int maxTokens = 2048,
    String? imagePath,
    bool enableThinking = true,
  }) async* {
    final uri = _buildEndpointUri(profile, '/chat/completions');
    final trimmedModel = modelId.trim();
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      const err = 'Invalid Remote API Base URL.';
      _lastError = err;
      yield AiEvent(status: AiEventStatus.error, error: err);
      return;
    }
    if (trimmedModel.isEmpty) {
      const err = 'No Remote API model selected.';
      _lastError = err;
      yield AiEvent(status: AiEventStatus.error, error: err);
      return;
    }

    cancelGeneration();
    _generationCancelled = false;
    _isGenerating = true;
    _lastError = null;
    _lastDoneTtftMs = null;
    _lastDoneTps = null;
    _lastDoneGenTimeMs = null;
    _lastDoneTokenCount = null;
    _safeNotifyListeners();

    final client = http.Client();
    _activeGenerationClient = client;
    final stopwatch = Stopwatch()..start();

    yield AiEvent(status: AiEventStatus.loading);

    try {
      final preparedMessages = await _attachImageIfNeeded(messages, imagePath);
      if (_generationCancelled || _disposed) return;

      final payload = <String, dynamic>{
        'model': trimmedModel,
        'messages': preparedMessages,
        'temperature': temperature,
        'max_tokens': maxTokens,
        'stream': true,
      };

      final request = http.Request('POST', uri)
        ..headers.addAll(_buildHeaders(profile, isJsonBody: true))
        ..body = jsonEncode(payload);

      final streamedResponse = await client
          .send(request)
          .timeout(const Duration(seconds: 30));

      if (_generationCancelled || _disposed) return;

      if (streamedResponse.statusCode < 200 ||
          streamedResponse.statusCode >= 300) {
        final errBody = await streamedResponse.stream.bytesToString();
        final err = _extractHttpErrorMessage(
          streamedResponse.statusCode,
          errBody,
          profile.apiKey,
        );
        _lastError = err;
        _log('error', 'Remote API generation error (${profile.hostLabel}): $err');
        yield AiEvent(status: AiEventStatus.error, error: err);
        return;
      }

      final rawContentBuf = StringBuffer();
      final reasoningBuf = StringBuffer();
      String lastEmittedAnswer = '';
      String finishReason = '';
      int chunkTokenEstimate = 0;
      int? reportedCompletionTokens;
      int? ttftMs;

      final lines = streamedResponse.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter());

      await for (final String rawLine in lines) {
        if (_generationCancelled || _disposed) break;
        final line = rawLine.trim();
        if (line.isEmpty || line.startsWith(':')) continue;
        if (!line.startsWith('data:')) continue;

        final dataStr = line.substring(5).trim();
        if (dataStr.isEmpty) continue;
        if (dataStr == '[DONE]') break;

        dynamic decoded;
        try {
          decoded = jsonDecode(dataStr);
        } catch (_) {
          continue;
        }
        if (decoded is! Map) continue;

        final errObj = decoded['error'];
        if (errObj != null) {
          final errMsg = errObj is Map && errObj['message'] != null
              ? _sanitizeError(errObj['message'], profile.apiKey)
              : _sanitizeError(errObj, profile.apiKey);
          _lastError = errMsg;
          _log('error', 'Remote API stream error (${profile.hostLabel}): $errMsg');
          yield AiEvent(status: AiEventStatus.error, error: errMsg);
          return;
        }

        final usage = decoded['usage'];
        if (usage is Map) {
          final comp = (usage['completion_tokens'] as num?)?.toInt();
          if (comp != null && comp > 0) {
            reportedCompletionTokens = comp;
          }
        }

        final choices = decoded['choices'];
        if (choices is! List || choices.isEmpty || choices.first is! Map) {
          continue;
        }
        final firstChoice = choices.first as Map;
        final rawFinish = firstChoice['finish_reason']?.toString().trim() ?? '';
        if (rawFinish.isNotEmpty && rawFinish != 'null') {
          finishReason = rawFinish;
        }

        final delta = firstChoice['delta'];
        if (delta is! Map) continue;

        final String deltaReasoning =
            (delta['reasoning_content'] ?? delta['reasoning'] ?? '').toString();
        final String deltaContent = (delta['content'] ?? '').toString();

        if (deltaReasoning.isEmpty && deltaContent.isEmpty) {
          continue;
        }

        ttftMs ??= stopwatch.elapsedMilliseconds;
        chunkTokenEstimate++;

        if (deltaReasoning.isNotEmpty) {
          reasoningBuf.write(deltaReasoning);
        }
        if (deltaContent.isNotEmpty) {
          rawContentBuf.write(deltaContent);
        }

        final split = splitThinkTags(
          rawContentBuf.toString(),
          isFinal: false,
        );
        final String combinedThought = _mergeThoughts(
          reasoningBuf.toString(),
          split.thought,
        );
        final String answer = split.answer;
        final String adjustedChunk = answer.startsWith(lastEmittedAnswer)
            ? answer.substring(lastEmittedAnswer.length)
            : answer;
        lastEmittedAnswer = answer;

        final int elapsedMs = stopwatch.elapsedMilliseconds > 0
            ? stopwatch.elapsedMilliseconds
            : 1;
        final int effectiveTokens =
            reportedCompletionTokens ?? chunkTokenEstimate;

        yield AiEvent(
          status: AiEventStatus.streaming,
          response: AiResponse(
            text: answer,
            chunk: adjustedChunk,
            tokenCount: effectiveTokens,
            generationTimeMs: elapsedMs,
            finishReason: finishReason.isNotEmpty ? finishReason : null,
          ),
          reason: finishReason.isNotEmpty ? finishReason : null,
          thought: (enableThinking && combinedThought.isNotEmpty)
              ? combinedThought
              : null,
        );
      }

      if (_generationCancelled || _disposed) return;

      stopwatch.stop();
      final finalSplit = splitThinkTags(
        rawContentBuf.toString(),
        isFinal: true,
      );
      final String finalThought = _mergeThoughts(
        reasoningBuf.toString(),
        finalSplit.thought,
      );
      final String finalAnswer = finalSplit.answer;
      final int genTimeMs = stopwatch.elapsedMilliseconds > 0
          ? stopwatch.elapsedMilliseconds
          : 1;
      final int finalTokens = reportedCompletionTokens ?? chunkTokenEstimate;
      final int decodeMs =
          (ttftMs != null && ttftMs > 0 && genTimeMs > ttftMs)
              ? (genTimeMs - ttftMs)
              : genTimeMs;
      final double tps =
          decodeMs > 0 ? (finalTokens * 1000.0 / decodeMs) : 0.0;

      _lastDoneTtftMs = (ttftMs != null && ttftMs > 0) ? ttftMs : null;
      _lastDoneTps = tps > 0 ? tps : null;
      _lastDoneGenTimeMs = genTimeMs;
      _lastDoneTokenCount = finalTokens > 0 ? finalTokens : null;

      _log(
        'info',
        'Remote API (${profile.hostLabel}/$trimmedModel): ${finalTokens}t in ${genTimeMs}ms (${tps.toStringAsFixed(1)} t/s, ttft=${ttftMs ?? 0}ms)',
      );

      yield AiEvent(
        status: AiEventStatus.done,
        response: AiResponse(
          text: finalAnswer,
          chunk: '',
          tokenCount: finalTokens,
          generationTimeMs: genTimeMs,
          finishReason: finishReason.isNotEmpty ? finishReason : 'stop',
        ),
        reason: finishReason.isNotEmpty ? finishReason : 'stop',
        thought: (enableThinking && finalThought.isNotEmpty)
            ? finalThought
            : null,
      );
    } on TimeoutException {
      if (_generationCancelled || _disposed) return;
      const err = 'Remote API request timed out.';
      _lastError = err;
      _log('error', 'Remote API timeout (${profile.hostLabel})');
      yield AiEvent(status: AiEventStatus.error, error: err);
    } catch (e) {
      if (_generationCancelled || _disposed) return;
      final err = _sanitizeError(e, profile.apiKey);
      _lastError = err;
      _log('error', 'Remote API error (${profile.hostLabel}): $err');
      yield AiEvent(status: AiEventStatus.error, error: err);
    } finally {
      try {
        client.close();
      } catch (_) {}
      if (identical(_activeGenerationClient, client)) {
        _activeGenerationClient = null;
      }
      _isGenerating = false;
      _safeNotifyListeners();
    }
  }

  static String _mergeThoughts(String reasoning, String inlineThought) {
    final a = reasoning.trim();
    final b = inlineThought.trim();
    if (a.isEmpty) return b;
    if (b.isEmpty) return a;
    if (a == b) return a;
    return '$a\n\n$b';
  }

  /// Non-streaming inference (`stream: false`) for internal tasks like chat auto-titling.
  Future<String> generateInternalInference({
    required RemoteApiProviderProfile profile,
    required String modelId,
    required String prompt,
    String? instructions,
    int maxTokens = 48,
    double temperature = 0.2,
  }) async {
    final uri = _buildEndpointUri(profile, '/chat/completions');
    final trimmedModel = modelId.trim();
    if (uri == null || trimmedModel.isEmpty) return '';

    final messages = <Map<String, dynamic>>[
      if (instructions != null && instructions.trim().isNotEmpty)
        <String, dynamic>{'role': 'system', 'content': instructions.trim()},
      <String, dynamic>{'role': 'user', 'content': prompt},
    ];

    final client = http.Client();
    try {
      final resp = await client
          .post(
            uri,
            headers: _buildHeaders(profile, isJsonBody: true),
            body: jsonEncode(<String, dynamic>{
              'model': trimmedModel,
              'messages': messages,
              'temperature': temperature,
              'max_tokens': maxTokens,
              'stream': false,
            }),
          )
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return '';
      }
      final dynamic decoded = jsonDecode(resp.body);
      if (decoded is! Map) return '';
      final choices = decoded['choices'];
      if (choices is! List || choices.isEmpty || choices.first is! Map) {
        return '';
      }
      final message = (choices.first as Map)['message'];
      if (message is! Map) return '';
      final rawContent = (message['content'] ?? '').toString();
      if (rawContent.trim().isEmpty) return '';
      return splitThinkTags(rawContent, isFinal: true).answer.trim();
    } catch (_) {
      return '';
    } finally {
      client.close();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    stopPeriodicPing();
    cancelGeneration();
    super.dispose();
  }
}
