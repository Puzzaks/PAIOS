part of '../engine.dart';

String _sanitizeCommittedResponse(String text) =>
    sanitizeCommittedResponse(text);

String _sanitizeThoughtChunk(String input) => sanitizeThoughtChunk(input);

String _stripLeadingEllipsis(String chunk) => stripLeadingEllipsis(chunk);

String _stripLeadingSpeakerPrefix(String text) =>
    stripLeadingSpeakerPrefix(text);

bool _isPotentialLeadingSpeakerPrefix(String text) =>
    isPotentialLeadingSpeakerPrefix(text);

String _scrubTrailingPartialMarkdown(String text) =>
    scrubTrailingPartialMarkdown(text);

String _stitchContinuation(String existing, String incoming) =>
    stitchContinuation(existing, incoming);

({String text, bool trimmedLoop}) _stitchContinuationWithMeta(
  String existing,
  String incoming,
) =>
    stitchContinuationWithMeta(existing, incoming);

({String text, bool detected}) _detectAndTrimStutterLoop(String text) =>
    detectAndTrimStutterLoop(text);

bool _hasToolCallMarker(String text) => hasToolCallMarker(text);

bool _isMissingFinishReason(String? reason) => isMissingFinishReason(reason);

bool _isStopFinishReason(String? reason) => isStopFinishReason(reason);

bool _isLikelyMidClauseCutoff(String text) => isLikelyMidClauseCutoff(text);

String _trimTrailingIncompleteSentence(String text) =>
    trimTrailingIncompleteSentence(text);

String _canonicalizeToolName(String rawName) => canonicalizeToolName(rawName);

String _canonicalToolSignature(
  String tool,
  String? app,
  Map<String, dynamic> args,
) =>
    canonicalToolSignature(tool, app, args);

/// Engine-bound facade over pure continuation, cutoff, and tool-call parsing
/// utilities in `lib/engine/parsing/`.
extension AIEngineToolParsing on AIEngine {
  bool _isKnownTool(String name) =>
      toolRegistry.get(name) != null ||
      InternalToolsService.moduleForTool(name) != null;

  bool _looksLikeInvalidToolJson(String text) => looksLikeInvalidToolJson(text);

  /// Returns `true` if `toolName` declares required or non-empty schema
  /// parameters in `toolRegistry` or `InternalToolsService`.
  bool _toolRequiresArguments(String toolName) {
    final normalized = toolName.trim();
    if (normalized.isEmpty) return false;
    final tool = toolRegistry.get(normalized);
    if (tool != null) {
      final req = tool.parameters['required'];
      if (req is List && req.isNotEmpty) return true;
      final props = tool.parameters['properties'];
      if (req == null && props is Map && props.isNotEmpty) return true;
      return false;
    }
    final mod = InternalToolsService.moduleForTool(normalized);
    if (mod != null) {
      for (final spec in mod.tools) {
        if (spec.name == normalized.toLowerCase()) {
          final req = spec.parameters['required'];
          if (req is List && req.isNotEmpty) return true;
          final props = spec.parameters['properties'];
          if (req == null && props is Map && props.isNotEmpty) return true;
          return false;
        }
      }
    }
    return false;
  }

  /// Returns the maximum auto-continuation rounds permitted for `text`.
  int effectiveMaxContinuationsFor(String text) =>
      computeEffectiveMaxContinuations(
        text,
        maxToolJsonContinuations: AIEngine.maxToolJsonContinuations,
        maxContinuations: AIEngine.maxContinuations,
        maxProseContinuations: AIEngine.maxProseContinuations,
      );

  @visibleForTesting
  bool shouldContinueOnDoneForTest(
    String? reason,
    String text, {
    int? lastRoundAddedNonWs,
    int? continuationCount,
    int? nullReasonCount,
    int? stopCutoffCount,
    bool? isSynthesis,
  }) =>
      _shouldContinueOnDone(
        reason,
        text,
        lastRoundAddedNonWs: lastRoundAddedNonWs,
        continuationCountOverride: continuationCount,
        nullReasonCountOverride: nullReasonCount,
        stopCutoffCountOverride: stopCutoffCount,
        isSynthesisOverride: isSynthesis,
      );

  bool _shouldContinueOnDone(
    String? reason,
    String text, {
    int? lastRoundAddedNonWs,
    int? continuationCountOverride,
    int? nullReasonCountOverride,
    int? stopCutoffCountOverride,
    bool? isSynthesisOverride,
  }) =>
      shouldContinueOnDone(
        reason: reason,
        text: text,
        continuationCount: continuationCountOverride ?? _continuationCount,
        nullReasonCount:
            nullReasonCountOverride ?? _nullReasonContinuationCount,
        stopCutoffCount:
            stopCutoffCountOverride ?? _stopCutoffContinuationCount,
        forcedFinalSynthesis: _forcedFinalSynthesis,
        toolRequiresArguments: _toolRequiresArguments,
        maxContinuationChars: AIEngine.maxContinuationChars,
        maxToolJsonContinuations: AIEngine.maxToolJsonContinuations,
        maxContinuations: AIEngine.maxContinuations,
        maxProseContinuations: AIEngine.maxProseContinuations,
        maxProseHardStopChars: AIEngine.maxProseHardStopChars,
        maxProseSoftStopChars: AIEngine.maxProseSoftStopChars,
        maxStopCutoffContinuations: AIEngine.maxStopCutoffContinuations,
        maxNullReasonContinuations: AIEngine.maxNullReasonContinuations,
        lastRoundAddedNonWs: lastRoundAddedNonWs,
      );

  bool _isPureGreeting(String userPrompt) => isPureGreeting(userPrompt);

  String? _stripGreetingAccidentalToolBlock(String text) =>
      stripGreetingAccidentalToolBlock(text);

  Map<String, dynamic>? _extractCtrlToolCall(String text) =>
      extractCtrlToolCall(text, isKnownTool: _isKnownTool);

  Map<String, dynamic>? _extractNativeSmallModelToolCall(String text) =>
      extractNativeSmallModelToolCall(text, isKnownTool: _isKnownTool);

  /// Extracts a tool call from `text` (JSON, `<ctrl>` syntax, or native
  /// Qwen/Gemma formats), stripping accidental tool blocks on pure greetings.
  Map<String, dynamic>? _extractToolCall(
    String text, {
    required String userPrompt,
    bool mutateResponseOnGreeting = true,
  }) {
    if (_isPureGreeting(userPrompt)) {
      final sanitized = _stripGreetingAccidentalToolBlock(text);
      if (sanitized != null) {
        if (mutateResponseOnGreeting) {
          responseText = sanitized;
          _combinedResponse = sanitized;
        }
        return null;
      }
    }
    return M3xToolCallParser.extract(text) ??
        _extractCtrlToolCall(text) ??
        _extractNativeSmallModelToolCall(text);
  }

  bool _isInfrastructureToolError(String message) =>
      isInfrastructureToolError(message);

  String? _extractSoftToolError(Map<String, dynamic>? resultMap) =>
      extractSoftToolError(resultMap);

  bool _looksLikeUnformattedToolEcho(String text) =>
      looksLikeUnformattedToolEcho(text);

  bool _looksLikeHallucinatedNormalOnError(String text) =>
      looksLikeHallucinatedNormalOnError(
        text,
        lastToolFailed: _lastToolFailed,
      );

  String _formatReadableToolSummary(String toolName, dynamic decoded) =>
      InternalToolsService.formatResultForSynthesis(toolName, decoded);

  String _buildRecoverableErrorHint(String toolName, String errorMessage) =>
      buildRecoverableErrorHint(toolName, errorMessage);

  String _dictValueOrFallback(String key, String fallback) {
    final direct = dict.tryValue(key);
    if (direct != null && direct.isNotEmpty) {
      return direct;
    }
    final val = dict.value(key);
    if (val.isEmpty ||
        val == "Loading..." ||
        val == key ||
        val.startsWith("!!!") ||
        val.startsWith("!")) {
      return fallback;
    }
    return val;
  }

  /// Builds a user-facing fallback message when tool execution or final
  /// synthesis failed, preferring localized dictionary templates.
  String _buildIncompleteToolFallback() {
    if (_lastToolFailed && _lastToolErrorText.isNotEmpty) {
      final appLabel = _lastToolCall?.app?.trim();
      final hasInfraApp =
          _lastToolErrorIsInfra && appLabel != null && appLabel.isNotEmpty;
      final scope = hasInfraApp ? " from '$appLabel'" : '';
      final fallback = "Unable to retrieve live data$scope: $_lastToolErrorText";
      final raw = _dictValueOrFallback('tool_fallback_infra_error', fallback);
      return raw
          .replaceAll('{app}', hasInfraApp ? appLabel : 'the connected app')
          .replaceAll('{error}', _lastToolErrorText);
    }
    if (_lastToolResultPayload.isNotEmpty) {
      try {
        final decoded = jsonDecode(_lastToolResultPayload);
        return _formatReadableToolSummary(_lastToolCall?.tool ?? '', decoded);
      } catch (_) {
        final toolName = _lastToolCall?.tool.trim() ?? '';
        final toolLabel = toolName.isNotEmpty ? toolName : 'the requested action';
        final fallback =
            "Completed $toolLabel, but could not format the response.";
        final raw =
            _dictValueOrFallback('tool_fallback_partial_error', fallback);
        return raw.replaceAll('{tool}', toolLabel);
      }
    }
    return _dictValueOrFallback(
      'tool_fallback_invalid_request',
      "The assistant could not complete a valid tool request for this query. Please try rephrasing or try again.",
    );
  }

  String _resolveEffectiveToolApp(M3xToolCall call) {
    final matchedTool = toolRegistry.get(call.tool);
    return (call.app != null && call.app!.isNotEmpty)
        ? ((call.app!.contains('.') || matchedTool == null)
            ? call.app!
            : (matchedTool.packageName ?? call.app!))
        : (matchedTool?.packageName ?? matchedTool?.app ?? _selfPackageId);
  }
}
