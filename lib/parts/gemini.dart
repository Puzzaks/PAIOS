import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

/// Inference hyperparameters forwarded to the Android AICore native bridge.
class GenerationConfig {
  final int? maxTokens;
  final double? temperature;
  final int candidates;
  final bool enableThinking;
  const GenerationConfig({
    this.maxTokens,
    this.temperature,
    this.candidates = 1,
    this.enableThinking = false,
  });
  Map<String, dynamic> toMap() {
    return {
      if (maxTokens != null) 'maxTokens': maxTokens,
      'candidates': candidates,
      if (temperature != null) 'temperature': temperature,
      'enableThinking': enableThinking,
    };
  }
}

/// Lifecycle stages emitted on the native AICore event stream.
enum AiEventStatus {loading, streaming, done, error}

/// Normalized event payload decoded from the `flutter_local_ai_events` channel.
class AiEvent {
  final AiEventStatus status;
  final AiResponse? response;
  final String? error;
  final String? reason;
  final String? thought;

  AiEvent({
    required this.status,
    this.response,
    this.error,
    this.reason,
    this.thought,
  });

  /// Parses a raw platform event map, normalizing sentinel `'null'`/`'UNKNOWN'` fields.
  factory AiEvent.fromMap(Map<dynamic, dynamic> map) {
    final statusString = map['status'] as String;
    final dynamic rawResponse = map['response'];
    final Map<String, dynamic>? responseMap = (rawResponse is Map)
        ? Map<String, dynamic>.from(rawResponse)
        : null;
    final errorString = map['error'] as String?;
    String? reasonString =
        (map['reason'] ?? responseMap?['reason'])?.toString();
    if (reasonString != null &&
        (reasonString.isEmpty ||
            reasonString == 'null' ||
            reasonString == 'UNKNOWN')) {
      reasonString = null;
    }
    String? thoughtString =
        (map['thought'] ?? responseMap?['thought'])?.toString();
    if (thoughtString != null &&
        (thoughtString.isEmpty || thoughtString == 'null')) {
      thoughtString = null;
    }
    AiEventStatus status;
    switch (statusString) {
      case 'Loading':
        status = AiEventStatus.loading;
        break;
      case 'Streaming':
        status = AiEventStatus.streaming;
        break;
      case 'Done':
        status = AiEventStatus.done;
        break;
      case 'Error':
        status = AiEventStatus.error;
        break;
      default:
        throw Exception('Unknown AiEventStatus: $statusString');
    }

    return AiEvent(
      status: status,
      response: responseMap != null
          ? AiResponse.fromMap(responseMap)
          : null,
      error: errorString,
      reason: reasonString,
      thought: thoughtString,
    );
  }
}

/// Decoded text and telemetry payload for a single AICore streaming or final event.
class AiResponse {
  final String text;
  final int? tokenCount;
  final String? chunk;
  final int? generationTimeMs;
  final String? finishReason;
  final int? ttftMs;
  final double? tokPerSec;

  const AiResponse({
    required this.text,
    this.tokenCount,
    this.chunk,
    this.generationTimeMs,
    this.finishReason,
    this.ttftMs,
    this.tokPerSec,
  });

  factory AiResponse.fromMap(Map<String, dynamic> map) {
    final rawTtft = map['ttftMs'];
    final int? parsedTtft = rawTtft is num
        ? rawTtft.toInt()
        : (rawTtft is String ? int.tryParse(rawTtft) : null);
    final rawTps = map['tokPerSec'] ?? map['tps'];
    final double? parsedTps = rawTps is num
        ? rawTps.toDouble()
        : (rawTps is String ? double.tryParse(rawTps) : null);
    return AiResponse(
      text: (map['text'] ?? '').toString(),
      chunk: map['chunk']?.toString(),
      tokenCount: (map['tokenCount'] as num?)?.toInt(),
      generationTimeMs: (map['generationTimeMs'] as num?)?.toInt(),
      finishReason: map['reason']?.toString(),
      ttftMs: parsedTtft,
      tokPerSec: parsedTps,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'text': text,
      if (tokenCount != null) 'tokenCount': tokenCount,
      if (generationTimeMs != null) 'generationTimeMs': generationTimeMs,
      if (ttftMs != null) 'ttftMs': ttftMs,
      if (tokPerSec != null) 'tokPerSec': tokPerSec,
    };
  }
}


/// Platform-channel bridge to Android AICore / Gemini Nano inference and system actions.
///
/// Safely degrades to unavailable stubs on non-Android platforms (except `FLUTTER_TEST`).
class GeminiNano {
  static const MethodChannel _methodChannel = MethodChannel('flutter_local_ai');      /// Send instructions for Kotlin part
  static const EventChannel _eventChannel = EventChannel('flutter_local_ai_events');  /// Receive updates
  EventChannel downloadChannel = EventChannel('download_channel');                    /// Status of model
  late Stream<String> statusStream;

  static bool get _isAndroidPlatform {
    if (kIsWeb) return false;
    try {
      if (Platform.environment.containsKey('FLUTTER_TEST')) return true;
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  static Map<String, dynamic> _unsupportedPlatformModelInfo() => {
        'status': 'unavailable',
        'available': false,
        'statusCode': 0,
        'version': 'Unsupported platform',
      };

  /// Normalizes a raw native model-info map into string-keyed entries with a string `version`.
  Map<String, dynamic> _normalizeModelInfoMap(Map<dynamic, dynamic>? raw) {
    if (raw == null) {
      return {
        'status': 'Error',
        'available': false,
        'version': 'Null response from platform',
      };
    }
    final map = <String, dynamic>{};
    raw.forEach((key, value) {
      if (key != null && value != null) {
        map[key.toString()] = value;
      }
    });
    if (map.containsKey('version') && map['version'] != null) {
      map['version'] = map['version'].toString();
    }
    return map;
  }

  /// Queries Android AICore for current model availability and version metadata.
  Future<Map<String, dynamic>> getModelInfo({
    String releaseStage = 'stable',
    String preference = 'full',
  }) async {
    if (!_isAndroidPlatform) {
      return _unsupportedPlatformModelInfo();
    }
    try {
      final Map<dynamic, dynamic>? info = await _methodChannel.invokeMethod(
        'getModelInfo',
        {
          'releaseStage': releaseStage,
          'preference': preference,
        },
      );
      return _normalizeModelInfoMap(info);
    } on MissingPluginException {
      return _unsupportedPlatformModelInfo();
    } on UnsupportedError {
      return _unsupportedPlatformModelInfo();
    } catch (e) {
      return {'status': 'Error', 'available': false, 'version': e.toString()};
    }
  }

  /// Initializes AICore with optional system `instructions` and returns normalized model info.
  Future<Map<String, dynamic>> initAiCore({
    String? instructions,
    String releaseStage = 'stable',
    String preference = 'full',
  }) async {
    if (!_isAndroidPlatform) {
      return _unsupportedPlatformModelInfo();
    }
    try {
      final dynamic res = await _methodChannel.invokeMethod(
        'initAiCore',
        {
          if (instructions != null) 'instructions': instructions,
          'releaseStage': releaseStage,
          'preference': preference,
        },
      );
      if (res is Map) {
        return _normalizeModelInfoMap(res);
      }
      return await getModelInfo(
        releaseStage: releaseStage,
        preference: preference,
      );
    } on MissingPluginException {
      return _unsupportedPlatformModelInfo();
    } on UnsupportedError {
      return _unsupportedPlatformModelInfo();
    } catch (e) {
      return {'status': 'Error', 'available': false, 'version': e.toString()};
    }
  }

  /// Switches the active AICore release stage and model preference, returning updated status.
  Future<Map<String, dynamic>> switchModelConfig({
    required String releaseStage,
    required String preference,
  }) async {
    if (!_isAndroidPlatform) {
      return _unsupportedPlatformModelInfo();
    }
    try {
      final dynamic res = await _methodChannel.invokeMethod(
        'switchModelConfig',
        {
          'releaseStage': releaseStage,
          'preference': preference,
        },
      );
      if (res is Map) {
        return _normalizeModelInfoMap(res);
      }
      return await getModelInfo(
        releaseStage: releaseStage,
        preference: preference,
      );
    } on MissingPluginException {
      return _unsupportedPlatformModelInfo();
    } on UnsupportedError {
      return _unsupportedPlatformModelInfo();
    } catch (e) {
      return {'status': 'Error', 'available': false, 'version': e.toString()};
    }
  }

  /// Triggers an on-device AICore model download for the given stage and preference.
  Future<Map<String, dynamic>> downloadModel({
    required String releaseStage,
    required String preference,
  }) async {
    if (!_isAndroidPlatform) {
      return _unsupportedPlatformModelInfo();
    }
    try {
      final dynamic res = await _methodChannel.invokeMethod(
        'downloadModel',
        {
          'releaseStage': releaseStage,
          'preference': preference,
        },
      );
      if (res is Map) {
        return _normalizeModelInfoMap(res);
      }
      return await getModelInfo(
        releaseStage: releaseStage,
        preference: preference,
      );
    } on MissingPluginException {
      return _unsupportedPlatformModelInfo();
    } on UnsupportedError {
      return _unsupportedPlatformModelInfo();
    } catch (e) {
      return {'status': 'Error', 'available': false, 'version': e.toString()};
    }
  }

  /// Legacy initializer returning a `'Status=Detail=Code'` string for backwards compatibility.
  Future<String?> init({
    String? instructions,
    String releaseStage = 'stable',
    String preference = 'full',
  }) async {
    if (!_isAndroidPlatform) {
      return 'Error=AICore=Unavailable';
    }
    try {
      final dynamic res = await _methodChannel.invokeMethod(
        'init',
        {
          'instructions': instructions,
          'releaseStage': releaseStage,
          'preference': preference,
        },
      );
      if (res is Map) {
        final map = _normalizeModelInfoMap(res);
        final status = map['status']?.toString() ?? '';
        if (map['available'] == true || status.toLowerCase() == 'available') {
          return 'Available=Available=0';
        }
        if (status.toLowerCase() == 'unavailable') {
          return 'Error=AICore=Unavailable';
        }
        return status.isNotEmpty ? status : 'Available=Available=0';
      }
      return res?.toString();
    } on MissingPluginException {
      return 'Error=AICore=Unavailable';
    } on UnsupportedError {
      return 'Error=AICore=Unavailable';
    }
  }

  /// Opens the native Android image picker and returns the selected image payload, if any.
  Future<Map<String, dynamic>?> pickImage() async {
    if (!_isAndroidPlatform) return null;
    try {
      final Map<dynamic, dynamic>? res =
          await _methodChannel.invokeMethod('pickImage');
      if (res == null) return null;
      return res.map((key, value) => MapEntry(key.toString(), value));
    } on MissingPluginException {
      return null;
    } on UnsupportedError {
      return null;
    }
  }

  /// Subscribes to the native event channel for a single text or multimodal inference request.
  Stream<AiEvent> _getAiEvents({
    required String prompt,
    GenerationConfig? config,
    required bool stream,
    Uint8List? imageBytes,
    String? imagePath,
    String? imageBase64,
    bool downsample = true,
    String? sessionId,
  }) {
    if (!_isAndroidPlatform) {
      return Stream<AiEvent>.value(
        AiEvent(
          status: AiEventStatus.error,
          error: 'On-device AICore is only available on Android.',
        ),
      );
    }
    final trimmedSessionId = sessionId?.trim();
    final arguments = {
      'method': stream ? 'generateTextStream' : 'generateText',
      'payload': {
        'prompt': prompt,
        'config': config?.toMap(),
        if (imageBytes != null) 'imageBytes': imageBytes,
        if (imagePath != null) 'imagePath': imagePath,
        if (imageBase64 != null) 'imageBase64': imageBase64,
        'downsample': downsample,
        if (trimmedSessionId != null && trimmedSessionId.isNotEmpty)
          'sessionId': trimmedSessionId,
      }
    };
    return _eventChannel.receiveBroadcastStream(arguments).map((event) {
      final Map<dynamic, dynamic> eventMap = Map<dynamic, dynamic>.from(event as Map);
      return AiEvent.fromMap(eventMap);
    });
  }

  /// Runs streaming inference and resolves with the final accumulated text or `'Error'` on failure/timeout.
  Future<String> generateText({
    required String prompt,
    GenerationConfig? config,
    Uint8List? imageBytes,
    String? imagePath,
    String? imageBase64,
    bool downsample = true,
    String? sessionId,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    if (!_isAndroidPlatform) {
      return "Error";
    }
    final stream = _getAiEvents(
      prompt: prompt,
      config: config,
      stream: true,
      imageBytes: imageBytes,
      imagePath: imagePath,
      imageBase64: imageBase64,
      downsample: downsample,
      sessionId: sessionId,
    );
    final completer = Completer<String>();
    String response = "";
    final sub = stream.listen(
      (AiEvent event) {
        if (event.status == AiEventStatus.streaming) {
          final text = event.response?.text;
          if (text != null && text.isNotEmpty) {
            response = text;
          }
        } else if (event.status == AiEventStatus.done) {
          final doneText = event.response?.text;
          if (doneText != null && doneText.isNotEmpty) {
            response = doneText;
          }
          if (!completer.isCompleted) {
            completer.complete(response.isNotEmpty ? response : "Error");
          }
        } else if (event.status == AiEventStatus.error) {
          if (!completer.isCompleted) {
            completer.complete("Error");
          }
        }
      },
      onError: (_) {
        if (!completer.isCompleted) {
          completer.complete("Error");
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete(response.isNotEmpty ? response : "Error");
        }
      },
    );
    try {
      return await completer.future.timeout(
        timeout,
        onTimeout: () => response.isNotEmpty ? response : "Error",
      );
    } finally {
      await sub.cancel();
    }
  }

  /// Streams incremental `AiResponse` chunks during active on-device generation.
  Stream<AiResponse> generateTextStream({
    required String prompt,
    GenerationConfig? config,
    Uint8List? imageBytes,
    String? imagePath,
    String? imageBase64,
    bool downsample = true,
    String? sessionId,
  }) {
    return _getAiEvents(
      prompt: prompt,
      config: config,
      stream: true,
      imageBytes: imageBytes,
      imagePath: imagePath,
      imageBase64: imageBase64,
      downsample: downsample,
      sessionId: sessionId,
    ).where((event) => event.status == AiEventStatus.streaming).map((event) => event.response!);
  }

  /// Streams raw `AiEvent` lifecycle updates (`loading`, `streaming`, `done`, `error`).
  Stream<AiEvent> generateTextEvents({
    required String prompt,
    GenerationConfig? config,
    bool stream = true,
    Uint8List? imageBytes,
    String? imagePath,
    String? imageBase64,
    bool downsample = true,
    String? sessionId,
  }) {
    return _getAiEvents(
      prompt: prompt,
      config: config,
      stream: stream,
      imageBytes: imageBytes,
      imagePath: imagePath,
      imageBase64: imageBase64,
      downsample: downsample,
      sessionId: sessionId,
    );
  }

  /// Executes an isolated one-shot on-device inference without modifying active
  /// session instructions or cancelling any running chat stream.
  Future<String> generateInternalInference({
    required String prompt,
    String? instructions,
    Uint8List? imageBytes,
    int maxTokens = 192,
    double temperature = 0.2,
  }) async {
    if (!_isAndroidPlatform) return '';
    try {
      final int clampedTokens = maxTokens.clamp(1, 256);
      final String? result = await _methodChannel.invokeMethod<String>(
        'generateInternalInference',
        {
          'prompt': prompt,
          if (instructions != null && instructions.isNotEmpty)
            'instructions': instructions,
          if (imageBytes != null && imageBytes.isNotEmpty)
            'imageBytes': imageBytes,
          'maxTokens': clampedTokens,
          'temperature': temperature,
        },
      );
      return result ?? '';
    } on MissingPluginException {
      return '';
    } on UnsupportedError {
      return '';
    }
  }

  /// Opens the Google Play Store listing for Android AICore.
  Future<void> openAICorePlayStore() async {
    if (!_isAndroidPlatform) return;
    try {
      await _methodChannel.invokeMethod('openAICorePlayStore');
    } on MissingPluginException {
      return;
    } on UnsupportedError {
      return;
    }
  }

  /// Opens the AICore beta opt-in page on Android.
  Future<void> openAICoreBetaProgram() async {
    if (!_isAndroidPlatform) return;
    try {
      await _methodChannel.invokeMethod('openAICoreBetaProgram');
    } on MissingPluginException {
      return;
    } on UnsupportedError {
      return;
    }
  }

  /// Opens Android's hidden AICore developer settings screen.
  Future<void> openAICoreDevSettings() async {
    if (!_isAndroidPlatform) return;
    try {
      await _methodChannel.invokeMethod('openAICoreDevSettings');
    } on MissingPluginException {
      return;
    } on UnsupportedError {
      return;
    }
  }

  /// Retrieves any pending assistant-overlay chat handoff that launched the app.
  Future<Map<String, dynamic>?> getInitialAssistantChat() async {
    if (!_isAndroidPlatform) return null;
    try {
      final res = await _methodChannel.invokeMethod('getInitialAssistantChat');
      if (res is Map) {
        return Map<String, dynamic>.from(res);
      }
    } catch (_) {}
    return null;
  }

  /// Registers a callback for live assistant-overlay chat handoffs while the app is running.
  void setAssistantChatHandler(void Function(Map<String, dynamic> payload) handler) {
    if (!_isAndroidPlatform) return;
    _methodChannel.setMethodCallHandler((call) async {
      if (call.method == 'onAssistantChatReceived' && call.arguments is Map) {
        handler(Map<String, dynamic>.from(call.arguments as Map));
      }
    });
  }

  /// Returns whether PAIOS is currently set as the device's default digital assistant.
  Future<bool> isDefaultAssistant() async {
    if (!_isAndroidPlatform) return false;
    try {
      final bool? isDefault = await _methodChannel.invokeMethod<bool>('isDefaultAssistant');
      return isDefault ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Opens Android's default digital assistant settings screen.
  Future<void> openAssistantSettings() async {
    if (!_isAndroidPlatform) return;
    try {
      await _methodChannel.invokeMethod('openAssistantSettings');
    } catch (_) {}
  }

  /// Releases native AICore session resources on the Android side.
  Future<void> dispose() async {
    if (!_isAndroidPlatform) return;
    try {
      await _methodChannel.invokeMethod('dispose');
    } catch (_) {}
  }
}
