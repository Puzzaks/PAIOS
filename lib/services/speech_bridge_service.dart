import 'dart:async';

import 'package:flutter/services.dart';

/// Normalized STT and TTS lifecycle event types emitted by the native Android speech plugin.
enum SpeechBridgeEventType {
  listeningStarted,
  partialResult,
  finalResult,
  rmsChanged,
  listeningStopped,
  listeningError,
  ttsStart,
  ttsDone,
  ttsError,
  unknown,
}

/// Typed event payload parsed from the `page.puzzak.paios/speech_events` EventChannel.
class SpeechBridgeEvent {
  final SpeechBridgeEventType type;
  final String? text;
  final double? rmsDb;
  final String? error;
  final Map<String, dynamic> raw;

  const SpeechBridgeEvent({
    required this.type,
    this.text,
    this.rmsDb,
    this.error,
    this.raw = const {},
  });

  factory SpeechBridgeEvent.fromDynamic(dynamic rawEvent) {
    if (rawEvent is! Map) {
      return const SpeechBridgeEvent(type: SpeechBridgeEventType.unknown);
    }
    final map = <String, dynamic>{
      for (final entry in rawEvent.entries) entry.key.toString(): entry.value,
    };
    final rawType = (map['type'] ?? map['event'] ?? '').toString().trim();
    final type = _parseEventType(rawType);
    final rawText = map['text'] ?? map['partial'] ?? map['result'];
    final rawRms = map['rmsDb'] ?? map['rms'] ?? map['db'] ?? map['value'];
    final rawErr = map['error'] ?? map['message'];
    return SpeechBridgeEvent(
      type: type,
      text: rawText?.toString(),
      rmsDb: rawRms is num ? rawRms.toDouble() : double.tryParse(rawRms?.toString() ?? ''),
      error: rawErr?.toString(),
      raw: map,
    );
  }

  /// Maps snake_case, camelCase, and Android SpeechRecognizer event aliases into `SpeechBridgeEventType`.
  static SpeechBridgeEventType _parseEventType(String raw) {
    switch (raw.toLowerCase()) {
      case 'listeningstarted':
      case 'listening_started':
      case 'ready':
      case 'readyforspeech':
        return SpeechBridgeEventType.listeningStarted;
      case 'partialresult':
      case 'partial_result':
      case 'partial':
        return SpeechBridgeEventType.partialResult;
      case 'finalresult':
      case 'final_result':
      case 'result':
      case 'final':
        return SpeechBridgeEventType.finalResult;
      case 'rmschanged':
      case 'rms_changed':
      case 'rms':
      case 'soundlevel':
        return SpeechBridgeEventType.rmsChanged;
      case 'listeningstopped':
      case 'listening_stopped':
      case 'endofspeech':
      case 'end_of_speech':
        return SpeechBridgeEventType.listeningStopped;
      case 'listeningerror':
      case 'listening_error':
      case 'stterror':
      case 'stt_error':
      case 'error':
        return SpeechBridgeEventType.listeningError;
      case 'ttsstart':
      case 'tts_start':
      case 'speakingstarted':
      case 'speaking_started':
        return SpeechBridgeEventType.ttsStart;
      case 'ttsdone':
      case 'tts_done':
      case 'speakingdone':
      case 'speaking_done':
      case 'ttsstop':
      case 'tts_stop':
        return SpeechBridgeEventType.ttsDone;
      case 'ttserror':
      case 'tts_error':
      case 'speakingerror':
      case 'speaking_error':
        return SpeechBridgeEventType.ttsError;
      default:
        return SpeechBridgeEventType.unknown;
    }
  }
}

/// Bridges Flutter to the native Android `page.puzzak.speech` integration
/// over `MethodChannel('page.puzzak.paios/speech')` and
/// `EventChannel('page.puzzak.paios/speech_events')`.
class SpeechBridgeService {
  static const String methodChannelName = 'page.puzzak.paios/speech';
  static const String eventChannelName = 'page.puzzak.paios/speech_events';
  static const Duration _channelTimeout = Duration(seconds: 2);

  static final RegExp _sentenceBoundaryRegex =
      RegExp(r'[.!?。！？\n]+(?:\s+|$)');
  static final RegExp _thoughtBlockRegex =
      RegExp(r'<thought>[\s\S]*?</thought>', caseSensitive: false);
  static final RegExp _ctrlTagRegex =
      RegExp(r'</?ctrl\d+>', caseSensitive: false);
  static final RegExp _codeFenceOpenRegex =
      RegExp(r'```[a-zA-Z0-9_+-]*\s*');
  static final RegExp _imageMarkdownRegex =
      RegExp(r'!\[([^\]]*)\]\(([^)]*)\)');
  static final RegExp _linkMarkdownRegex =
      RegExp(r'\[([^\]]+)\]\(([^)]*)\)');
  static final RegExp _headingLineRegex =
      RegExp(r'^\s{0,3}#{1,6}\s+', multiLine: true);
  static final RegExp _blockquoteLineRegex =
      RegExp(r'^\s{0,3}>\s?', multiLine: true);
  static final RegExp _bulletLineRegex =
      RegExp(r'^\s*[-*+]\s+', multiLine: true);
  static final RegExp _horizontalRuleRegex =
      RegExp(r'^\s*([-*_])\1{2,}\s*$', multiLine: true);
  static final RegExp _underscoreEmphasisRegex =
      RegExp(r'(^|[^\w])_{1,3}([^\s_][^_]*?)_{1,3}(?=$|[^\w])');

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final Stream<dynamic>? _overrideEventStream;

  SpeechBridgeService({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    Stream<dynamic>? eventStream,
  })  : _methodChannel = methodChannel ?? const MethodChannel(methodChannelName),
        _eventChannel = eventChannel ?? const EventChannel(eventChannelName),
        _overrideEventStream = eventStream;

  Stream<SpeechBridgeEvent>? _events;

  Stream<SpeechBridgeEvent> get events {
    return _events ??= (_overrideEventStream ??
            _eventChannel.receiveBroadcastStream())
        .map(SpeechBridgeEvent.fromDynamic)
        .handleError((_) {});
  }

  /// Strips Markdown formatting, code fences, links, headers, and stray tags so
  /// TTS speaks clean natural prose.
  static String sanitizeForSpeech(String markdown) {
    if (markdown.trim().isEmpty) return '';
    var text = markdown;
    text = text.replaceAll(_thoughtBlockRegex, ' ');
    text = text.replaceAll(_ctrlTagRegex, ' ');
    text = text.replaceAll(_codeFenceOpenRegex, ' ');
    text = text.replaceAll('```', ' ');
    text = text.replaceAllMapped(_imageMarkdownRegex, (m) => m.group(1) ?? '');
    text = text.replaceAllMapped(_linkMarkdownRegex, (m) => m.group(1) ?? '');
    text = text.replaceAll(_horizontalRuleRegex, ' ');
    text = text.replaceAll(_headingLineRegex, '');
    text = text.replaceAll(_blockquoteLineRegex, '');
    text = text.replaceAll(_bulletLineRegex, '');
    text = text.replaceAll('`', '');
    text = text.replaceAll(RegExp(r'\*{1,3}|~{2}'), '');
    text = text.replaceAllMapped(
      _underscoreEmphasisRegex,
      (m) => '${m.group(1) ?? ''}${m.group(2) ?? ''}',
    );
    text = text.replaceAll(RegExp(r'\s+'), ' ');
    return text.trim();
  }

  /// Splits [buffer] into completed sentences terminating at `[.!?。！？\n]+(?:\s+|$)`
  /// plus the trailing incomplete [remainder].
  static ({List<String> sentences, String remainder}) splitCompletedSentences(
    String buffer,
  ) {
    if (buffer.isEmpty) {
      return (sentences: const <String>[], remainder: '');
    }
    final List<String> sentences = <String>[];
    int lastIndex = 0;
    for (final match in _sentenceBoundaryRegex.allMatches(buffer)) {
      final candidate = buffer.substring(lastIndex, match.end).trim();
      if (candidate.isNotEmpty) {
        sentences.add(candidate);
      }
      lastIndex = match.end;
    }
    final remainder =
        lastIndex < buffer.length ? buffer.substring(lastIndex) : '';
    return (sentences: sentences, remainder: remainder);
  }

  /// Checks whether the companion Android speech service is installed and reachable.
  Future<bool> isSpeechAvailable() async {
    try {
      final result = await _methodChannel
          .invokeMethod<bool>('isSpeechAvailable')
          .timeout(_channelTimeout);
      return result == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TimeoutException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Returns `true` if microphone permission is currently granted.
  Future<bool> hasMicPermission() async {
    try {
      final result = await _methodChannel
          .invokeMethod<bool>('hasMicPermission')
          .timeout(_channelTimeout);
      return result == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TimeoutException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Prompts the user for Android `RECORD_AUDIO` permission (up to 30s timeout).
  Future<bool> requestMicPermission() async {
    try {
      final result = await _methodChannel
          .invokeMethod<bool>('requestMicPermission')
          .timeout(const Duration(seconds: 30));
      return result == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TimeoutException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Starts native speech-to-text recognition with an optional BCP-47 `locale`.
  Future<bool> startListening({String? locale}) async {
    try {
      final dynamic result = await _methodChannel.invokeMethod<dynamic>(
        'startListening',
        <String, dynamic>{
          if (locale != null && locale.trim().isNotEmpty) 'locale': locale.trim(),
        },
      );
      if (result is bool) return result;
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Gracefully stops active listening and requests final transcription delivery.
  Future<void> stopListening() async {
    try {
      await _methodChannel.invokeMethod<void>('stopListening');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    } catch (_) {
      return;
    }
  }

  /// Aborts active listening without waiting for a final transcription result.
  Future<void> cancelListening() async {
    try {
      await _methodChannel.invokeMethod<void>('cancelListening');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    } catch (_) {
      return;
    }
  }

  /// Speaks `text` via native TTS using `'flush'` (interrupt) or `'add'` (enqueue) mode.
  Future<bool> speakText(
    String text, {
    String queueMode = 'flush',
    bool? queueFlush,
    String? locale,
  }) async {
    if (text.trim().isEmpty) return false;
    final normalizedQueueMode = queueMode.toLowerCase() == 'add'
        ? 'add'
        : (queueFlush == false ? 'add' : 'flush');
    final effectiveQueueFlush = normalizedQueueMode == 'flush';
    try {
      final dynamic result = await _methodChannel.invokeMethod<dynamic>(
        'speakText',
        <String, dynamic>{
          'text': text,
          'queueMode': normalizedQueueMode,
          'queueFlush': effectiveQueueFlush,
          if (locale != null && locale.trim().isNotEmpty) 'locale': locale.trim(),
        },
      );
      if (result is bool) return result;
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Immediately stops any in-progress TTS playback.
  Future<void> stopSpeaking() async {
    try {
      await _methodChannel.invokeMethod<void>('stopSpeaking');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    } catch (_) {
      return;
    }
  }

  /// Opens the companion Android speech app's settings screen.
  Future<bool> openSpeechSettings() async {
    try {
      final dynamic result =
          await _methodChannel.invokeMethod<dynamic>('openSpeechSettings');
      if (result is bool) return result;
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }
}

/// Incremental sentence/phrase chunker for real-time streaming TTS.
///
/// Tracks [spokenOffset] into the live streamed response text, emitting clean
/// speakable chunks as soon as a complete phrase boundary (`[.!?]\s+`, `[。！？]`,
/// or paragraph break `\n\n`) is reached with at least [minCleanChars] characters
/// of sanitized prose (skipping bare list ordinals like `1. `).
class StreamingTtsChunker {
  static final RegExp _boundaryRegex = RegExp(
    r'''(?:[.!?]+["'”’)\]*_]*\s+|[。！？]+["'”’)\]」』）*_]*(?:\s+)?|\r?\n[ \t]*\r?\n)''',
  );
  static final RegExp _bareListNumberRegex = RegExp(r'^\d+\.$');

  final int minCleanChars;
  int _spokenOffset = 0;
  bool _hasSpokenFirstChunk = false;

  StreamingTtsChunker({this.minCleanChars = 24});

  int get spokenOffset => _spokenOffset;
  bool get hasSpokenFirstChunk => _hasSpokenFirstChunk;

  void reset() {
    _spokenOffset = 0;
    _hasSpokenFirstChunk = false;
  }

  /// Extracts all newly completed chunks ready to speak from [fullText].
  /// Each returned item includes the sanitized [text] and its [queueMode]
  /// (`'flush'` for the first emitted chunk of a turn, `'add'` thereafter).
  List<({String text, String queueMode})> takeReadyChunks(String fullText) {
    if (fullText.isEmpty) return const [];
    if (_spokenOffset > fullText.length) {
      _spokenOffset = fullText.length;
    }
    final List<({String text, String queueMode})> ready = [];

    while (_spokenOffset < fullText.length) {
      final remaining = fullText.substring(_spokenOffset);
      bool emitted = false;
      for (final match in _boundaryRegex.allMatches(remaining)) {
        final rawSlice = remaining.substring(0, match.end);
        final trimmedSlice = rawSlice.trim();
        if (trimmedSlice.isEmpty || _bareListNumberRegex.hasMatch(trimmedSlice)) {
          continue;
        }
        final clean = SpeechBridgeService.sanitizeForSpeech(rawSlice);
        if (clean.length >= minCleanChars) {
          final mode = _hasSpokenFirstChunk ? 'add' : 'flush';
          _hasSpokenFirstChunk = true;
          _spokenOffset += match.end;
          ready.add((text: clean, queueMode: mode));
          emitted = true;
          break;
        }
      }
      if (!emitted) break;
    }
    return ready;
  }

  /// Flushes any remaining unspoken clean tail when generation finishes.
  ({String text, String queueMode})? flushTail(String finalText) {
    if (finalText.trim().isEmpty) {
      _spokenOffset = finalText.length;
      return null;
    }
    if (_spokenOffset > finalText.length) {
      _spokenOffset = _hasSpokenFirstChunk ? finalText.length : 0;
    }
    final remaining = finalText.substring(_spokenOffset);
    _spokenOffset = finalText.length;
    final clean = SpeechBridgeService.sanitizeForSpeech(remaining);
    if (clean.isEmpty) return null;
    final mode = _hasSpokenFirstChunk ? 'add' : 'flush';
    _hasSpokenFirstChunk = true;
    return (text: clean, queueMode: mode);
  }
}
