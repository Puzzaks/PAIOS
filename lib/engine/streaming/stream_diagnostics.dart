part of '../../engine.dart';

bool _isContextOverflowError(dynamic error) {
  if (error == null) return false;
  final str = error.toString().toLowerCase();
  return str.contains('request_too_large') ||
      str.contains('too large') ||
      str.contains('context') ||
      str.contains('overflow') ||
      str.contains('max_tokens') ||
      str.contains('token limit') ||
      str.contains('processing error') ||
      RegExp(r'(?:error|code|status)[\s:=]+12\b|\berror\s*12\b').hasMatch(str);
}

bool _isCancellationError(dynamic error) {
  if (error == null) return false;
  final str = error.toString().toLowerCase();
  return str.contains('cancel');
}

bool _isRemoteApiNetworkError(dynamic error) {
  if (error == null) return false;
  if (error is SocketException || error is TimeoutException) return true;
  final str = error.toString().toLowerCase();
  return str.contains('socketexception') ||
      str.contains('clientexception') ||
      str.contains('timeoutexception') ||
      str.contains('connection refused') ||
      str.contains('failed host lookup') ||
      str.contains('connection reset') ||
      str.contains('connection timed out') ||
      str.contains('timed out') ||
      str.contains('network is unreachable');
}

String _conciseRemoteApiNetworkReason(dynamic error) {
  final raw = error?.toString().trim() ?? '';
  final lower = raw.toLowerCase();
  if (lower.contains('connection refused')) return 'Connection refused';
  if (lower.contains('failed host lookup')) return 'Failed host lookup';
  if (error is TimeoutException ||
      lower.contains('timeoutexception') ||
      lower.contains('timed out')) {
    return 'Connection timed out';
  }
  if (lower.contains('connection reset')) return 'Connection reset';
  if (lower.contains('network is unreachable')) return 'Network is unreachable';
  if (raw.isEmpty) return 'Server unreachable';
  final singleLine = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (singleLine.length <= 140) return singleLine;
  return '${singleLine.substring(0, 137)}...';
}

/// Stream error classification, finish-reason normalization, and eval trace
/// failure reporting for `AIEngine`.
extension AIEngineStreamDiagnostics on AIEngine {
  /// Immediately flips the active Remote API profile to unreachable when a
  /// network/connection failure occurs so Model Selector & Settings update
  /// without waiting for the next 60s periodic ping.
  void _recordRemoteApiUnreachableIfNetworkError(dynamic e) {
    if (!isRemoteApiBackend || !_isRemoteApiNetworkError(e)) return;
    final profile = activeRemoteApiProfile ?? _pingTargetRemoteApiProfile;
    if (profile == null || profile.id.isEmpty) return;
    remoteApiService.recordPingResult(
      profile.id,
      RemotePingResult(
        reachable: false,
        error: _conciseRemoteApiNetworkReason(e),
        checkedAt: DateTime.now(),
      ),
    );
  }

  /// Sets the error state
  void analyzeError(String action, dynamic e) {
    isAvailable = false;
    isError = true;
    isInitialized = false;
    isInitializing = false;
    _resetTurnLifecycleFlags();
    lastAiCoreError = e?.toString() ?? "";
    status = "Error during $action: ${e.toString()}";
    _recordRemoteApiUnreachableIfNetworkError(e);
    _notify();
  }

  String _getModelVersion() {
    final v = modelInfo["version"]?.toString();
    if (v != null && v.isNotEmpty && v != "null") {
      return v;
    }
    final aicoreV = modelInfo["aicoreVersion"]?.toString();
    if (aicoreV != null && aicoreV.isNotEmpty && aicoreV != "null") {
      return aicoreV;
    }
    return "unknown";
  }

  String _getCurrentPromptId() {
    if (chatData.chats.containsKey(currentChat)) {
      final id = chatData.chats[currentChat]["promptId"]?.toString();
      if (id != null && id.isNotEmpty) return id;
    }
    return config.defaultPromptId.isNotEmpty
        ? config.defaultPromptId
        : "system_default";
  }

  /// Maps raw backend finish reasons (`"0"`, `"1"`, `"-100"`, etc.) to
  /// canonical analytics labels (`stop`, `max_tokens`, `other`).
  String _mapFinishReason(String? rawReason) {
    switch (rawReason) {
      case "0":
        return "stop";
      case "1":
        return "max_tokens";
      case "-100":
        return "other";
      case null:
      case "":
      case "null":
        return "stop";
      default:
        return rawReason.toLowerCase();
    }
  }

  /// Classifies a backend error string into a coarse analytics error bucket
  /// (`timeout`, `busy`, `context_overflow`, `compute_error`, `npu_unavailable`,
  /// `cancelled`, or `unknown`).
  String _classifyError(dynamic error) {
    if (error == null) return "none";
    final str = error.toString().toLowerCase();
    if (str.isEmpty || str == "none") return "none";
    if (str.contains("timeout") || str.contains("timed out")) {
      return "timeout";
    }
    if (str.contains("code 9") ||
        str.contains("errorcode 9") ||
        str.contains("busy") ||
        str.contains("resource_exhausted") ||
        str.contains("model busy")) {
      return "busy";
    }
    if (str.contains("context") ||
        str.contains("overflow") ||
        str.contains("max_tokens") ||
        str.contains("token limit")) {
      return "context_overflow";
    }
    if (str.contains("compute_error") ||
        str.contains("code 5") ||
        str.contains("errorcode 5") ||
        str.contains("inference_error")) {
      return "compute_error";
    }
    if (str.contains("npu") ||
        str.contains("unavailable") ||
        str.contains("not installed") ||
        str.contains("aicore") ||
        str.contains("download_error")) {
      return "npu_unavailable";
    }
    if (str.contains("cancel")) {
      return "cancelled";
    }
    return "unknown";
  }

  /// Extracts the first numeric error/status code from `error`, or `0` if none.
  int _extractErrorCode(dynamic error) {
    if (error == null) return 0;
    final str = error.toString();
    final match = RegExp(
      r'(?:code|error|status)[\s:=]+(-?\d+)',
      caseSensitive: false,
    ).firstMatch(str);
    if (match != null) {
      return int.tryParse(match.group(1)!) ?? 0;
    }
    final numMatch = RegExp(r'\b(-?\d{1,5})\b').firstMatch(str);
    if (numMatch != null) {
      return int.tryParse(numMatch.group(1)!) ?? 0;
    }
    return 0;
  }

  /// Finalizes any active `PaiosTurnTraceCollector` with `errorMessage` and
  /// detaches it from the engine.
  void _completeActiveTraceWithError(
    String errorMessage, {
    String? rawText,
    String? committedText,
  }) {
    final collector = _activeTurnTraceCollector;
    if (collector == null) return;
    _activeTurnTraceCollector = null;
    final effectiveRaw = rawText ??
        (_lastRawUntrimmedText.isNotEmpty ? _lastRawUntrimmedText : responseText);
    final effectiveCommitted = committedText ?? responseText;
    final trimmedThought = _sanitizeThoughtChunk(currentThoughtChunk).trim();
    collector.complete(
      rawUntrimmedText: effectiveRaw,
      committedText: effectiveCommitted,
      chatKey: chatData.currentChat,
      thoughtProcess: trimmedThought.isNotEmpty ? trimmedThought : null,
      totalTokens: cumulativeTokenCount,
      error: errorMessage,
    );
  }
}
