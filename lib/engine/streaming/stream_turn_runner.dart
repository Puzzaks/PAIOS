part of '../../engine.dart';

/// Primary Turn-1 streaming orchestrator, direct `@mention` MCP dispatch,
/// retry handling, and unexpected stream-close recovery for `AIEngine`.
extension AIEngineStreamTurnRunner on AIEngine {
  /// Resets per-turn accumulators, tool-call tracking, and streaming flags
  /// before starting a new generation turn (preserving retry counters on retry).
  void _resetTurnStateForGeneration({
    required String effectiveUserPrompt,
    required bool shouldClearPrompt,
    required bool isEmptyStreamRetry,
    required bool isErrorRetry,
  }) {
    _activeTurnChatId = chatData.currentChat;
    lastPrompt = effectiveUserPrompt;
    if (shouldClearPrompt) {
      prompt.clear();
    }
    _resetTurnLifecycleFlags();
    isLoading = true;
    isGenerating = true;
    isError = false;
    _toolFreeFallbackUsed = false;
    _toolTurnCount = 0;
    _executedToolCallSignatures.clear();
    _turnPrioritizedToolName = null;
    _lastToolFailed = false;
    _lastToolErrorIsInfra = false;
    _lastToolErrorText = "";
    _lastToolResultPayload = "";
    _lastToolCall = null;
    _recoverableErrorRetries = 0;
    if (!isEmptyStreamRetry && !isErrorRetry) {
      _emptyStreamRetryCount = 0;
      _streamErrorRetryCount = 0;
    }
    responseText = "";
    response = const AiResponse(text: "");
    _clearThoughtChunk();
    _lastFinishReason = ""; // reset for new generation
    _combinedResponse = ""; // reset accumulator
    _currentSynthesisPrompt = "";
    _currentUserPromptForSynthesis = "";
    _continuationCount = 0;
    _nullReasonContinuationCount = 0;
    _stopCutoffContinuationCount = 0;
    _continuationZeroAddedRetried = false;
    cumulativeGenerationMs = 0;
    cumulativeTokenCount = 0;
    _firstTokenMs = null;
    _activeTurnUsedLlama = false;
    streamingUserMessageTime = DateTime.now();
    streamingMessageTime = DateTime.now();
    status = _dictValueOrFallback('sending_prompt', 'Sending prompt...');
    _notify();
  }

  /// Persists any pending image attachment to chat storage (or reuses the
  /// retry image), clearing attachments when `llamaWithoutVision` is true.
  Future<({Uint8List? attachedImageBytes, String? savedImagePath, bool aborted})>
      _prepareTurnImageAttachment({
    required int myGenId,
    required bool llamaWithoutVision,
    required bool hasRetryImage,
  }) async {
    final Uint8List? attachedImageBytes =
        llamaWithoutVision ? null : pendingImageBytes;
    if (llamaWithoutVision &&
        (pendingImageBytes != null || pendingImageName != null)) {
      pendingImageBytes = null;
      pendingImageName = null;
    }
    String? savedImagePath;
    if (attachedImageBytes != null) {
      savedImagePath = await chatData.saveChatImage(attachedImageBytes);
      if (myGenId != _streamGenerationId || _disposed) {
        unawaited(
          chatData.purgeOrphanedTurnImage(
            savedImagePath,
            chatId: chatData.currentChat,
          ),
        );
        return (
          attachedImageBytes: attachedImageBytes,
          savedImagePath: savedImagePath,
          aborted: true,
        );
      }
      chatData.lastImagePath = savedImagePath;
      pendingImageBytes = null;
      pendingImageName = null;
      _turnImageBytesForMemory = null;
      _turnImagePathForMemory = savedImagePath;
      _turnChatIdForMemory = chatData.currentChat;
    } else if (!llamaWithoutVision && hasRetryImage) {
      savedImagePath = chatData.lastImagePath;
      _turnImageBytesForMemory = null;
      _turnImagePathForMemory = savedImagePath;
      _turnChatIdForMemory = chatData.currentChat;
    } else {
      _clearTurnVisualMemory();
    }
    return (
      attachedImageBytes: attachedImageBytes,
      savedImagePath: savedImagePath,
      aborted: false,
    );
  }

  /// Short-circuits directly into `_handleToolCall` when the user prompt
  /// contains an explicit `@server` MCP mention; returns `true` if handled.
  Future<bool> _tryDispatchDirectMcpMention({
    required String effectiveUserPrompt,
    required bool hasEnabledMcpServers,
    required bool isEmptyStreamRetry,
    required bool isErrorRetry,
    required bool isMultimodal,
  }) async {
    if (!hasEnabledMcpServers || isEmptyStreamRetry || isErrorRetry) {
      return false;
    }
    final explicitMention = McpClientService.parseExplicitServerMention(
      effectiveUserPrompt,
      _mcpServers,
    );
    if (explicitMention == null) return false;

    if (isRemoteApiBackend && remoteApiReachable == false) {
      final int myGenId = _streamGenerationId;
      final pingResult = await pingRemoteApiNow(silent: true);
      if (myGenId != _streamGenerationId || _disposed) return true;
      final bool stillUnreachable = pingResult != null
          ? !pingResult.reachable
          : remoteApiReachable == false;
      if (stillUnreachable) {
        final String detail =
            (pingResult?.error ?? remoteApiPingError ?? '').trim();
        final String errorMessage = detail.isNotEmpty
            ? 'Remote API server is unreachable ($detail).'
            : 'Remote API server is unreachable.';
        await log(
          "mesh",
          "warning",
          "Aborted direct @${explicitMention.server.name} MCP dispatch: $errorMessage",
          sendRemote: false,
        );
        if (myGenId != _streamGenerationId || _disposed) return true;
        final orphanPath = chatData.lastImagePath ?? _turnImagePathForMemory;
        final orphanChatId = _turnChatIdForMemory ?? chatData.currentChat;
        chatData.lastImagePath = null;
        _clearTurnVisualMemory();
        if (orphanPath != null && orphanPath.isNotEmpty) {
          unawaited(
            chatData.purgeOrphanedTurnImage(orphanPath, chatId: orphanChatId),
          );
        }
        _resetTurnLifecycleFlags();
        _clearThoughtChunk();
        isError = true;
        lastAiCoreError = errorMessage;
        status = errorMessage;
        responseText = errorMessage;
        streamingMessageTime = null;
        streamingUserMessageTime = null;
        _completeActiveTraceWithError(
          errorMessage,
          rawText: "",
          committedText: "",
        );
        _notify();
        return true;
      }
    }

    _generationStopwatch.reset();
    _generationStopwatch.start();
    _firstTokenMs = null;
    _isCurrentSessionMultimodal = isMultimodal;
    streamingMessageTime = DateTime.now();
    lastPrompt = effectiveUserPrompt;
    final directToolMap = <String, dynamic>{
      'tool': explicitMention.server.orchestratorToolName,
      'app': 'paios_mcp',
      'arguments': <String, dynamic>{
        'request': explicitMention.strippedPrompt,
      },
    };
    responseText = jsonEncode(directToolMap);
    _combinedResponse = responseText;
    _activeToolHandling = true;
    try {
      await _handleToolCall(
        directToolMap,
        originalPrompt: effectiveUserPrompt,
      );
    } catch (e, st) {
      await log(
        "mesh",
        "error",
        "Unhandled error in direct @mention _handleToolCall: $e\n$st",
        sendRemote: false,
      );
      if (!_disposed) {
        _resetTurnLifecycleFlags();
        streamingMessageTime = null;
        streamingUserMessageTime = null;
        _completeActiveTraceWithError(e.toString());
        _notify();
      }
    } finally {
      _activeToolHandling = false;
    }
    return true;
  }

  /// Processes a terminal `AiEventStatus.done` event for Turn 1: promotes
  /// thought-embedded tool calls, retries empty/thought-only turns, dispatches
  /// valid tool calls, triggers continuation, or commits the final message.
  Future<bool> _handleTurnDoneEvent({
    required AiEvent event,
    required int myGenId,
    required String effectiveUserPrompt,
    required bool hasAttachedImage,
    required bool? enableThinkingOverride,
    required VoidCallback purgeTurnImageOnFailure,
  }) async {
    _generationStopwatch.stop();
    _appendThoughtChunk(event.thought);
    if (event.response != null) {
      final doneResp = event.response!;
      if (doneResp.text.trim().isNotEmpty &&
          (responseText.trim().isEmpty ||
              doneResp.text.length >= responseText.length)) {
        response = doneResp;
        if (responseText.trim().isEmpty ||
            doneResp.text.length > responseText.length) {
          responseText = doneResp.text;
          _lastRawUntrimmedText = responseText;
          _activeTurnTraceCollector?.onTextUpdate(responseText);
        }
      } else {
        response = AiResponse(
          text: response.text.isNotEmpty ? response.text : responseText,
          chunk: doneResp.chunk ?? response.chunk,
          tokenCount: doneResp.tokenCount ?? response.tokenCount,
          generationTimeMs:
              doneResp.generationTimeMs ?? response.generationTimeMs,
          finishReason: doneResp.finishReason ?? response.finishReason,
          ttftMs: doneResp.ttftMs ?? response.ttftMs,
          tokPerSec: doneResp.tokPerSec ?? response.tokPerSec,
        );
      }
    }
    // ── Prominent finishReason debug log ─────────────────────────────
    // NOTE: _lastFinishReason is cached from streaming — the done event also carries fallback reason
    final String? doneReason =
        _lastFinishReason.isNotEmpty ? _lastFinishReason : event.reason;
    if (kDebugMode) {
      final String friendlyReason = switch (doneReason) {
        "0" => "STOP (natural end)",
        "1" => "MAX_TOKENS (token budget exhausted)",
        "-100" => "OTHER (timeout or forced stop)",
        null => "null (no reason reported during streaming)",
        _ => "UNKNOWN code: $doneReason",
      };
      print("╔═══════════════════════════════════════════╗");
      print("║  GENERATION DONE  finishReason: $friendlyReason");
      print("║  responseText length: ${responseText.length} chars");
      print("╚═══════════════════════════════════════════╝");
    }
    await log(
      "model",
      "info",
      "Generation done. finishReason=$doneReason (nanoV4=$isNanoV4Active, chars=${responseText.length})",
      sendRemote: false,
    );
    if (myGenId != _streamGenerationId || _disposed) return false;
    // ─────────────────────────────────────────────────────────────────
    final String rawThoughtForPromotion = _rawThoughtChunk.trim().isNotEmpty
        ? _rawThoughtChunk
        : currentThoughtChunk;
    if (responseText.trim().isEmpty &&
        rawThoughtForPromotion.trim().isNotEmpty) {
      final thoughtToolMap = _extractToolCall(
        rawThoughtForPromotion,
        userPrompt: effectiveUserPrompt,
        mutateResponseOnGreeting: false,
      );
      if (thoughtToolMap != null) {
        currentThoughtChunk = _sanitizeThoughtChunk(rawThoughtForPromotion);
        responseText = jsonEncode(thoughtToolMap);
        _combinedResponse = responseText;
        _emptyStreamRetryCount = 0;
        _activeToolHandling = true;
        final sub = _aiSubscription;
        _aiSubscription = null;
        unawaited(sub?.cancel());
        try {
          await _handleToolCall(
            thoughtToolMap,
            originalPrompt: effectiveUserPrompt,
          );
        } finally {
          _activeToolHandling = false;
        }
        return true;
      }
    }
    if (responseText.trim().isEmpty &&
        isLlamaBackend &&
        _sanitizeThoughtChunk(currentThoughtChunk).trim().isNotEmpty) {
      if (_emptyStreamRetryCount == 0 && enableThinkingOverride != false) {
        _emptyStreamRetryCount++;
        _resetTurnLifecycleFlags();
        _clearThoughtChunk();
        await log(
          "model",
          "warning",
          "Llama turn ended with thought-only output; retrying once with thinking disabled.",
          sendRemote: false,
        );
        if (myGenId != _streamGenerationId || _disposed) return false;
        unawaited(
          generateStream(
            isEmptyStreamRetry: true,
            isErrorRetry: hasAttachedImage,
            enableThinkingOverride: false,
          ),
        );
        return false;
      }
      final String finalThought =
          _sanitizeThoughtChunk(currentThoughtChunk).trim();
      final totalTokensForTrace =
          cumulativeTokenCount + (response.tokenCount?.toInt() ?? 0);
      _emptyStreamRetryCount = 0;
      _lastRawUntrimmedText = responseText;
      _resetTurnLifecycleFlags();
      status = "Done";
      await addToContext();
      _activeTurnTraceCollector?.complete(
        rawUntrimmedText: _lastRawUntrimmedText,
        committedText: "",
        chatKey: chatData.currentChat,
        thoughtProcess: finalThought.isNotEmpty ? finalThought : null,
        totalTokens: totalTokensForTrace,
      );
      unawaited(_captureVisualMemoryIfNeeded());

      final totalMs =
          cumulativeGenerationMs + (response.generationTimeMs?.toInt() ?? 0);
      final totalTokens =
          cumulativeTokenCount + (response.tokenCount?.toInt() ?? 0);
      final latency =
          totalMs > 0 ? totalMs : _generationStopwatch.elapsedMilliseconds;

      await logger.logAiGeneration(
        success: true,
        latencyMs: latency,
        tokensGenerated: totalTokens,
        finishReason: _mapFinishReason(doneReason),
        modelVersion: _getModelVersion(),
        promptId: _getCurrentPromptId(),
        isMultimodal: _isCurrentSessionMultimodal,
      );

      try {
        scrollChatlog(Duration(milliseconds: 250));
      } catch (e) {
        if (kDebugMode) print("Can't scroll: $e");
      }
      return true;
    }
    if (responseText.trim().isEmpty) {
      if (errorRetry) {
        if (event.response?.text == null ||
            _emptyStreamRetryCount >= AIEngine.maxEmptyStreamRetries) {
          _emptyStreamRetryCount = 0;
          purgeTurnImageOnFailure();
          _resetTurnLifecycleFlags();
          _clearThoughtChunk();
          responseText = "";
          streamingMessageTime = null;
          streamingUserMessageTime = null;
          await _showToast(
            _dictValueOrFallback(
              'error_no_response',
              'Unable to generate response.',
            ),
          );
          await logger.logAiGeneration(
            success: false,
            latencyMs: _generationStopwatch.elapsedMilliseconds,
            errorType: "empty_response",
            errorCode: 0,
            finishReason: "error",
            modelVersion: _getModelVersion(),
            promptId: _getCurrentPromptId(),
            isMultimodal: _isCurrentSessionMultimodal,
          );
          _completeActiveTraceWithError(
            "empty_response",
            rawText: "",
            committedText: "",
          );
        } else {
          _emptyStreamRetryCount++;
          _resetTurnLifecycleFlags();
          await Future.delayed(Duration(milliseconds: 500));
          if (myGenId != _streamGenerationId || _disposed) return false;
          unawaited(
            generateStream(
              isEmptyStreamRetry: true,
              isErrorRetry: hasAttachedImage,
              enableThinkingOverride:
                  (rawThoughtForPromotion.trim().isNotEmpty ||
                          isActiveBackendThinkingAvailable)
                      ? false
                      : enableThinkingOverride,
            ),
          );
          return false;
        }
      } else {
        _emptyStreamRetryCount = 0;
        purgeTurnImageOnFailure();
        _resetTurnLifecycleFlags();
        _clearThoughtChunk();
        isError = true;
        streamingMessageTime = null;
        streamingUserMessageTime = null;
        status = _dictValueOrFallback('error_status', 'Error');
        responseText = event.error ??
            _dictValueOrFallback(
              'error_no_response',
              'Unknown stream error',
            );
        await log("model", "error", responseText, sendRemote: false);
        await logger.logAiGeneration(
          success: false,
          latencyMs: _generationStopwatch.elapsedMilliseconds,
          errorType: _classifyError(responseText),
          errorCode: _extractErrorCode(responseText),
          finishReason: "error",
          modelVersion: _getModelVersion(),
          promptId: _getCurrentPromptId(),
          isMultimodal: _isCurrentSessionMultimodal,
        );
        _completeActiveTraceWithError(responseText);
      }
      return true;
    }

    _emptyStreamRetryCount = 0;
    if (_isPureGreeting(effectiveUserPrompt)) {
      final stripped = _stripGreetingAccidentalToolBlock(responseText);
      if (stripped != null) {
        await log(
          "mesh",
          "info",
          "Stripped accidental trailing tool JSON after greeting prose.",
        );
        if (myGenId != _streamGenerationId || _disposed) return false;
        responseText = stripped;
        _combinedResponse = stripped;
      }
    }
    final toolMap = _extractToolCall(
      responseText,
      userPrompt: effectiveUserPrompt,
    );
    if (toolMap != null) {
      if (!_isKnownActiveTool(toolMap)) {
        final unknownToolName = M3xToolCall.fromJson(toolMap).tool.trim();
        await log(
          "mesh",
          "warning",
          "Ignoring unknown/hallucinated tool call '$unknownToolName' (toolFreeFallbackUsed=$_toolFreeFallbackUsed).",
          sendRemote: false,
        );
        if (myGenId != _streamGenerationId || _disposed) return false;
        if (!_toolFreeFallbackUsed) {
          await _triggerToolFreeFallbackAnswer(effectiveUserPrompt);
          return true;
        }
      } else {
        _activeToolHandling = true;
        final sub = _aiSubscription;
        _aiSubscription = null;
        unawaited(sub?.cancel());
        try {
          await _handleToolCall(toolMap, originalPrompt: effectiveUserPrompt);
        } catch (e, st) {
          await log(
            "mesh",
            "error",
            "Unhandled error in _handleToolCall: $e\n$st",
            sendRemote: false,
          );
          if (!_disposed) {
            _resetTurnLifecycleFlags();
            streamingMessageTime = null;
            streamingUserMessageTime = null;
            _completeActiveTraceWithError(e.toString());
            _notify();
          }
        } finally {
          _activeToolHandling = false;
        }
        return true;
      }
    }

    final bool shouldContinue = _shouldContinueOnDone(doneReason, responseText);

    if (shouldContinue) {
      // Model was cut off by timeout / token limit / mid-JSON — snapshot stats, start silent continuation
      _generationStopwatch.start();
      cumulativeGenerationMs += response.generationTimeMs?.toInt() ?? 0;
      cumulativeTokenCount += response.tokenCount?.toInt() ?? 0;
      if (_isMissingFinishReason(doneReason) &&
          !M3xToolCallParser.looksLikeIncompleteToolCall(responseText)) {
        _nullReasonContinuationCount++;
      } else if (_isStopFinishReason(doneReason)) {
        _stopCutoffContinuationCount++;
      }
      _continuationCount++;
      _combinedResponse = responseText;
      await log(
        "model",
        "info",
        "Response interrupted (reason=$doneReason, nanoV4=$isNanoV4Active), triggering continuation #$_continuationCount",
        sendRemote: false,
      );
      if (myGenId != _streamGenerationId || _disposed) return false;
      if (kDebugMode) {
        print("[AUTO-CONTINUE #$_continuationCount] reason=$doneReason");
      }
      await continueGenerating();
    } else {
      final bool invalidTurn1Tool = _looksLikeInvalidToolJson(responseText);
      if (invalidTurn1Tool) {
        if (!_toolFreeFallbackUsed &&
            !_lastToolFailed &&
            _lastToolResultPayload.isEmpty &&
            !_isSynthesizing) {
          await _triggerToolFreeFallbackAnswer(effectiveUserPrompt);
          return true;
        }
        await log(
          "mesh",
          "error",
          "Discarding incomplete tool call after continuation limit (chars=${responseText.length})",
          sendRemote: false,
        );
        responseText = _buildIncompleteToolFallback();
      } else {
        _lastRawUntrimmedText = responseText;
        responseText = AIEngine.scrubTrailingPartialMarkdown(
          AIEngine.trimTrailingIncompleteSentence(responseText),
        );
      }
      // Natural stop or cap reached — commit
      _resetTurnLifecycleFlags();
      status = "Done";
      await addToContext();
      unawaited(_captureVisualMemoryIfNeeded());

      final totalMs =
          cumulativeGenerationMs + (response.generationTimeMs?.toInt() ?? 0);
      final totalTokens =
          cumulativeTokenCount + (response.tokenCount?.toInt() ?? 0);
      final latency =
          totalMs > 0 ? totalMs : _generationStopwatch.elapsedMilliseconds;

      await logger.logAiGeneration(
        success: true,
        latencyMs: latency,
        tokensGenerated: totalTokens,
        finishReason: _mapFinishReason(doneReason),
        modelVersion: _getModelVersion(),
        promptId: _getCurrentPromptId(),
        isMultimodal: _isCurrentSessionMultimodal,
      );

      try {
        scrollChatlog(Duration(milliseconds: 250));
      } catch (e) {
        if (kDebugMode) print("Can't scroll: $e");
      }
    }
    return true;
  }

  /// Executes a full generation turn (validation, image staging, MCP mention
  /// dispatch, engine init, streaming, retries, and commit) guarded by
  /// `_streamGenerationId` against stale callbacks.
  Future<void> _generateStreamImpl({
    bool isEmptyStreamRetry = false,
    bool isErrorRetry = false,
    int? retryHistoryBudget,
    int? retrySystemPromptBudget,
    bool submittedViaVoice = false,
    bool? enableThinkingOverride,
    String? promptOverride,
  }) async {
    final bool hasRetryImage = isErrorRetry &&
        chatData.lastImagePath != null &&
        chatData.lastImagePath!.trim().isNotEmpty;
    final String submittedPrompt = promptOverride ??
        ((isEmptyStreamRetry || isErrorRetry) && prompt.text.trim().isEmpty
            ? lastPrompt
            : prompt.text);
    if (submittedPrompt.isEmpty && pendingImageBytes == null && !hasRetryImage) {
      status = _dictValueOrFallback('prompt', 'Please enter your prompt');
      isError = true;
      _notify();
      return;
    }
    if (isLoading ||
        isGenerating ||
        isContinuing ||
        _isSynthesizing ||
        _activeToolHandling) {
      return; // Don't run if already generating
    }

    if (!isEmptyStreamRetry && !isErrorRetry) {
      _lastTurnSubmittedByVoice = submittedViaVoice;
      _currentTurnSubmittedViaVoice = submittedViaVoice;
      _voiceTtsMutedForTurn = false;
      _streamingTtsChunker.reset();
      _spokenSentenceCount = 0;
    }

    if (isDemoMode) {
      await _runDemoGenerateStream(
        submittedViaVoice: submittedViaVoice,
        promptOverride: promptOverride,
      );
      return;
    }

    if (isAiCoreKnownUnavailable) {
      final oldSub = _aiSubscription;
      _aiSubscription = null;
      await oldSub?.cancel();
      _resetTurnLifecycleFlags();
      isError = true;
      status = _unavailableStatusMessage();
      if (!_unavailableToastShown) {
        _unavailableToastShown = true;
        await _showToast(_unavailableToastText());
      }
      _completeActiveTraceWithError(status, rawText: "", committedText: "");
      _notify();
      return;
    }

    // Allocate generation ID and lock active flags BEFORE the first await so
    // rapid double-taps or cancelGeneration() during saveChatImage/initEngine
    // cannot double-enter or resurrect a cancelled turn.
    final int myGenId = ++_streamGenerationId;
    final String effectiveUserPrompt = submittedPrompt.trim().isNotEmpty
        ? submittedPrompt.trim()
        : "Describe this image.";
    _resetTurnStateForGeneration(
      effectiveUserPrompt: effectiveUserPrompt,
      shouldClearPrompt:
          promptOverride == null && !isEmptyStreamRetry && !isErrorRetry,
      isEmptyStreamRetry: isEmptyStreamRetry,
      isErrorRetry: isErrorRetry,
    );

    // Cancel any old streams
    final prevSub = _aiSubscription;
    _aiSubscription = null;
    await prevSub?.cancel();
    if (myGenId != _streamGenerationId || _disposed) return;

    // Capture and persist any attached image before initializing/starting stream
    final bool llamaWithoutVision =
        isLlamaBackend && !llamaService.supportsVision;
    final imagePrep = await _prepareTurnImageAttachment(
      myGenId: myGenId,
      llamaWithoutVision: llamaWithoutVision,
      hasRetryImage: hasRetryImage,
    );
    if (imagePrep.aborted) return;

    final Uint8List? attachedImageBytes = imagePrep.attachedImageBytes;
    final String? savedImagePath = imagePrep.savedImagePath;
    final String? imagePath = savedImagePath;
    final bool hasAttachedImage =
        imagePath != null && imagePath.trim().isNotEmpty;

    final bool hasEnabledMcpServers =
        _mcpServers.any((s) => s.enabled && s.enabledTools.isNotEmpty);

    if (await _tryDispatchDirectMcpMention(
      effectiveUserPrompt: effectiveUserPrompt,
      hasEnabledMcpServers: hasEnabledMcpServers,
      isEmptyStreamRetry: isEmptyStreamRetry,
      isErrorRetry: isErrorRetry,
      isMultimodal: attachedImageBytes != null || hasAttachedImage,
    )) {
      return;
    }

    final McpServerConfig? hintedServer = hasEnabledMcpServers
        ? (McpClientService.matchBestServerHint(
              effectiveUserPrompt,
              _mcpServers,
            ) ??
            _lastUsedMcpServerInRecentChat())
        : null;
    _turnPrioritizedToolName = hintedServer?.orchestratorToolName;

    // Ensure engine is ready with current attachment cue in instructions
    if (!isInitializing) {
      await initEngine(
        includeTools: !hasAttachedImage,
        hasAttachedImage: hasAttachedImage,
        maxHistoryCharsOverride: retryHistoryBudget,
        maxSystemPromptCharsOverride: retrySystemPromptBudget,
      );
    }
    if (myGenId != _streamGenerationId || _disposed) return;

    if (isError ||
        (!isInitializing && !isInitialized) ||
        isAiCoreKnownUnavailable) {
      _resetTurnLifecycleFlags();
      isError = true;
      streamingMessageTime = null;
      streamingUserMessageTime = null;
      if (savedImagePath != null && savedImagePath.isNotEmpty) {
        final orphanChatId = _turnChatIdForMemory ?? chatData.currentChat;
        chatData.lastImagePath = null;
        _clearTurnVisualMemory();
        unawaited(
          chatData.purgeOrphanedTurnImage(savedImagePath, chatId: orphanChatId),
        );
      }
      if (isAiCoreKnownUnavailable) {
        status = _unavailableStatusMessage();
        if (!_unavailableToastShown) {
          _unavailableToastShown = true;
          await _showToast(_unavailableToastText());
          if (myGenId != _streamGenerationId || _disposed) return;
        }
      } else if (status.isEmpty) {
        status = _dictValueOrFallback(
          'model_init_failed',
          'Failed to initialize Gemini Nano.',
        );
      }
      _completeActiveTraceWithError(status, rawText: "", committedText: "");
      _notify();
      return;
    }

    // Set initial state for this new stream
    _generationStopwatch.reset();
    _generationStopwatch.start();
    _firstTokenMs = null;
    _isCurrentSessionMultimodal = attachedImageBytes != null || hasAttachedImage;

    bool receivedTerminalEvent = false;
    bool emittedFirstStreamTick = false;
    bool pendingStructuralNotify = false;
    final Stopwatch uiTickStopwatch = Stopwatch()..start();
    streamingMessageTime = DateTime.now();

    double runTemperature = chatData.chats.containsKey(currentChat) &&
            chatData.chats[currentChat].containsKey("chatTemperature")
        ? chatData.chats[currentChat]["chatTemperature"]
        : temperature;

    final String baseUserTurnPrompt = isLlamaBackend
        ? effectiveUserPrompt
        : (hasAttachedImage
            ? "[Image attached to this message]\nUser's request: $effectiveUserPrompt"
            : "User's request: $effectiveUserPrompt");
    final String userTurnPrompt = hintedServer != null
        ? '[Hint: ${hintedServer.orchestratorToolName} (${hintedServer.name}) may help if this needs live/domain lookup.]\n$baseUserTurnPrompt'
        : baseUserTurnPrompt;

    final stream = _dispatchActiveBackendStream(
      prompt: userTurnPrompt,
      // No maxTokens — let the model generate freely; only OS timeout (reason 1) or natural stop (reason -100) will end it
      config: GenerationConfig(
        temperature: runTemperature,
        enableThinking: enableThinkingOverride ?? effectiveEnableThinking,
      ),
      stream: true,
      imageBytes:
          (llamaWithoutVision || hasAttachedImage) ? null : attachedImageBytes,
      imagePath: llamaWithoutVision ? null : imagePath,
      downsample: config.downsampleImages,
    );
    lastPrompt = effectiveUserPrompt;

    Future<bool> handleErrorWithRetry(dynamic err) async {
      final bool overflowErr = _isContextOverflowError(err);
      final bool canOverflowRetry = overflowErr && retryHistoryBudget == null;
      final bool canTransientRetry =
          !overflowErr && _streamErrorRetryCount < AIEngine.maxStreamErrorRetries;
      if (!errorRetry || (!canOverflowRetry && !canTransientRetry)) {
        return false;
      }
      if (canOverflowRetry) {
        await log(
          "model",
          "warning",
          "Context overflow / request too large detected; retrying with trimmed history (600 chars): $err",
          sendRemote: false,
        );
      } else {
        _streamErrorRetryCount++;
      }
      _resetTurnLifecycleFlags();
      await Future.delayed(const Duration(milliseconds: 500));
      if (myGenId != _streamGenerationId || _disposed) return true;
      unawaited(
        generateStream(
          isErrorRetry: true,
          retryHistoryBudget: canOverflowRetry ? 600 : retryHistoryBudget,
          retrySystemPromptBudget:
              canOverflowRetry ? 400 : retrySystemPromptBudget,
          enableThinkingOverride: isActiveBackendThinkingAvailable
              ? false
              : enableThinkingOverride,
        ),
      );
      return true;
    }

    void purgeTurnImageOnFailure() {
      final orphanPath = savedImagePath ?? _turnImagePathForMemory;
      final orphanChatId = _turnChatIdForMemory ?? chatData.currentChat;
      chatData.lastImagePath = null;
      _clearTurnVisualMemory();
      if (orphanPath != null && orphanPath.isNotEmpty) {
        unawaited(
          chatData.purgeOrphanedTurnImage(orphanPath, chatId: orphanChatId),
        );
      }
    }

    _aiSubscription = stream.listen(
      (AiEvent event) async {
        if (myGenId != _streamGenerationId || _disposed) return;
        switch (event.status) {
          case AiEventStatus.loading:
            isLoading = true;
            responseText = "";
            status = dict.value("waiting_for_AI");
            await log(
              "model",
              "info",
              "Waiting for model to initialize",
              sendRemote: false,
            );
            if (myGenId != _streamGenerationId || _disposed) return;
            _notify();
            break;

          case AiEventStatus.streaming:
            if (_firstTokenMs == null &&
                _generationStopwatch.isRunning &&
                ((event.response?.text.isNotEmpty ?? false) ||
                    (event.thought?.isNotEmpty ?? false))) {
              _firstTokenMs = _generationStopwatch.elapsedMilliseconds;
            }
            final bool wasThinking =
                currentThoughtChunk.isNotEmpty && responseText.isEmpty;
            final bool hadText = responseText.isNotEmpty;
            isLoading = true;
            streamingMessageTime = DateTime.now();
            final String? finishReason = event.response?.finishReason;
            // Capture finishReason whenever the API reports one (it won't be on the done event)
            if (finishReason != null &&
                finishReason != "null" &&
                finishReason.isNotEmpty) {
              _lastFinishReason = finishReason;
            }
            status = _dictValueOrFallback(
              'streaming_response',
              'Streaming response...',
            );
            _appendThoughtChunk(event.thought);
            final bool isThoughtOnlyTick = event.thought != null &&
                event.thought!.trim().isNotEmpty &&
                (event.response == null || event.response!.text.trim().isEmpty);
            if (event.response != null) {
              response = event.response!;
              responseText = event.response!.text;
              _lastRawUntrimmedText = responseText;
              _activeTurnTraceCollector?.onTextUpdate(responseText);
              if (responseText.isNotEmpty) {
                _feedVoiceStreamIncremental(
                  responseText,
                  isThoughtStreaming: isThoughtOnlyTick,
                );
              }
            }
            final bool isNowThinking =
                currentThoughtChunk.isNotEmpty && responseText.isEmpty;
            if (wasThinking != isNowThinking ||
                hadText != responseText.isNotEmpty) {
              pendingStructuralNotify = true;
            }
            if (!emittedFirstStreamTick ||
                uiTickStopwatch.elapsed >= _streamUiTickInterval) {
              final bool shouldFullNotify =
                  !emittedFirstStreamTick || pendingStructuralNotify;
              emittedFirstStreamTick = true;
              pendingStructuralNotify = false;
              uiTickStopwatch.reset();
              if (shouldFullNotify) {
                genericRefresh();
              } else {
                _notifyStreamTick();
              }
              try {
                scrollChatlog(const Duration(milliseconds: 120));
              } catch (_) {}
            }
            return;

          case AiEventStatus.done:
            receivedTerminalEvent = true;
            final shouldRefresh = await _handleTurnDoneEvent(
              event: event,
              myGenId: myGenId,
              effectiveUserPrompt: effectiveUserPrompt,
              hasAttachedImage: hasAttachedImage,
              enableThinkingOverride: enableThinkingOverride,
              purgeTurnImageOnFailure: purgeTurnImageOnFailure,
            );
            if (!shouldRefresh) return;
            break;

          case AiEventStatus.error:
            receivedTerminalEvent = true;
            if (await handleErrorWithRetry(event.error)) {
              return;
            }
            purgeTurnImageOnFailure();
            _resetTurnLifecycleFlags();
            isError = true;
            streamingMessageTime = null;
            streamingUserMessageTime = null;
            status = _dictValueOrFallback('error_status', 'Error');
            _clearThoughtChunk();
            responseText = event.error ?? "Unknown stream error";
            _recordRemoteApiUnreachableIfNetworkError(event.error);
            await log("model", "error", responseText, sendRemote: false);
            await logger.logAiGeneration(
              success: false,
              latencyMs: _generationStopwatch.elapsedMilliseconds,
              errorType: _classifyError(responseText),
              errorCode: _extractErrorCode(responseText),
              finishReason: "error",
              modelVersion: _getModelVersion(),
              promptId: _getCurrentPromptId(),
              isMultimodal: _isCurrentSessionMultimodal,
            );
            _completeActiveTraceWithError(responseText);
            break;
        }
        genericRefresh();
      },
      onError: (e) async {
        if (myGenId != _streamGenerationId || _disposed) return;
        receivedTerminalEvent = true;
        if (await handleErrorWithRetry(e)) {
          return;
        }
        purgeTurnImageOnFailure();
        _resetTurnLifecycleFlags();
        _clearThoughtChunk();
        streamingMessageTime = null;
        streamingUserMessageTime = null;
        await log("model", "error", e.toString(), sendRemote: false);
        analyzeError("Streaming", e);
        await logger.logAiGeneration(
          success: false,
          latencyMs: _generationStopwatch.elapsedMilliseconds,
          errorType: _classifyError(e),
          errorCode: _extractErrorCode(e),
          finishReason: "error",
          modelVersion: _getModelVersion(),
          promptId: _getCurrentPromptId(),
          isMultimodal: _isCurrentSessionMultimodal,
        );
        _completeActiveTraceWithError(e.toString());
      },
      onDone: () => _handleUnexpectedStreamClose(myGenId, receivedTerminalEvent),
    );
  }

  /// Handles unexpected native stream closure without a terminal Done/Error event.
  void _handleUnexpectedStreamClose(int myGenId, bool receivedTerminalEvent) {
    if (myGenId != _streamGenerationId ||
        _disposed ||
        receivedTerminalEvent ||
        _activeToolHandling) {
      return;
    }
    final sub = _aiSubscription;
    _aiSubscription = null;
    unawaited(sub?.cancel());
    final wasSynthesizing = _isSynthesizing;

    final candidate =
        responseText.trim().isNotEmpty ? responseText : _combinedResponse;

    if (!wasSynthesizing && !isError && candidate.trim().isNotEmpty) {
      final rescuedCall = _extractToolCall(
        candidate,
        userPrompt: lastPrompt,
      );
      if (rescuedCall != null) {
        responseText = candidate;
        _combinedResponse = candidate;
        isLoading = true;
        isGenerating = true;
        isContinuing = false;
        _activeToolHandling = true;
        _notify();
        unawaited(() async {
          try {
            await log(
              "mesh",
              "info",
              "Rescued complete tool call after unexpected stream close.",
              sendRemote: false,
            );
            if (myGenId != _streamGenerationId || _disposed) return;
            await _handleToolCall(
              rescuedCall,
              originalPrompt: lastPrompt,
            );
          } catch (e, st) {
            await log(
              "mesh",
              "error",
              "Unhandled error in rescued _handleToolCall: $e\n$st",
              sendRemote: false,
            );
            if (!_disposed) {
              _resetTurnLifecycleFlags();
              streamingMessageTime = null;
              streamingUserMessageTime = null;
              _completeActiveTraceWithError(e.toString());
              _notify();
            }
          } finally {
            _activeToolHandling = false;
          }
        }());
        return;
      }
    }

    _resetTurnLifecycleFlags();

    final hasValidPartial = candidate.trim().isNotEmpty &&
        !M3xToolCallParser.looksLikeIncompleteToolCall(candidate) &&
        !_looksLikeInvalidToolJson(candidate);

    if (hasValidPartial && !isError) {
      responseText = candidate;
      if (wasSynthesizing) {
        unawaited(
          _commitSynthesisMessage(
            candidate,
            logNote: "Tool synthesis committed after unexpected stream close",
          ),
        );
        return;
      }
      status = "Stream complete";
      unawaited(() async {
        await addToContext();
        unawaited(_captureVisualMemoryIfNeeded());
        genericRefresh();
      }());
      return;
    }

    _activeTurnChatId = null;
    final orphanPath = chatData.lastImagePath ?? _turnImagePathForMemory;
    final orphanChatId = _turnChatIdForMemory ?? chatData.currentChat;
    chatData.lastImagePath = null;
    _clearTurnVisualMemory();
    if (orphanPath != null && orphanPath.isNotEmpty) {
      unawaited(
        chatData.purgeOrphanedTurnImage(orphanPath, chatId: orphanChatId),
      );
    }
    responseText = "";
    lastPrompt = "";
    _clearThoughtChunk();
    _combinedResponse = "";
    _currentSynthesisPrompt = "";
    streamingMessageTime = null;
    streamingUserMessageTime = null;
    if (!isError) {
      status = _dictValueOrFallback('stream_complete', 'Stream complete');
    }
    _completeActiveTraceWithError(
      isError && status.isNotEmpty ? status : 'Unexpected stream close',
      rawText: "",
      committedText: "",
    );
    genericRefresh();
  }
}
