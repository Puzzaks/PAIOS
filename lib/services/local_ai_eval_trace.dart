part of 'local_ai_server.dart';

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
    int? ttftMs,
    double? tokPerSec,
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
    if (ttftMs != null && ttftMs >= 0) {
      this.ttftMs = ttftMs;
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
    if (tokPerSec != null && tokPerSec > 0) {
      tokensPerSec = double.parse(tokPerSec.toStringAsFixed(2));
    } else if (totalMs > 0 && tokenCount > 0) {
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

  /// Records cumulative reasoning text updates and emits a `thought` delta event.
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

  /// Appends a completed tool invocation with timing to the trace and emits `tool_result`.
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

  /// Finalizes trace metrics once, emits the terminal `result` event, and resolves `future`.
  void complete({
    required String rawUntrimmedText,
    required String committedText,
    required String chatKey,
    String? thoughtProcess,
    int? totalTokens,
    int? ttftMs,
    double? tokPerSec,
    String? error,
  }) {
    if (_completed) return;
    _completed = true;
    _stopwatch.stop();
    if (ttftMs != null && ttftMs >= 0) {
      trace.ttftMs = ttftMs;
    } else if (!_recordedTtft) {
      trace.ttftMs = _stopwatch.elapsedMilliseconds;
    }
    trace.chatKey = chatKey;
    trace.finalizeCommit(
      rawUntrimmed: rawUntrimmedText,
      committed: committedText,
      finalThought: thoughtProcess,
      elapsedMs: _stopwatch.elapsedMilliseconds,
      tokens: totalTokens,
      ttftMs: ttftMs,
      tokPerSec: tokPerSec,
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
