part of '../../engine.dart';

/// Silent auto-continuation and tool-free fallback orchestration for `AIEngine`.
extension AIEngineStreamContinuation on AIEngine {
  /// Re-initialises the session specifically for silent continuation.
  /// Uses `promptEngine.generateContinuation` to embed the original question +
  /// partial text as a system directive so the model continues without a user turn.
  Future<void> _initForContinuation(
    String partialText, {
    bool isSynthesis = false,
    bool includeTools = true,
  }) async {
    if (isRemoteApiBackend && !isDemoMode) {
      return _initRemoteApiContinuation(
        partialText,
        isSynthesis: isSynthesis,
        includeTools: includeTools,
      );
    }
    if (isInitializing) return;
    final int myInitToken = ++_initToken;
    isInitializing = true;
    isError = false;
    _notify();
    try {
      String currentPromptId = chatData.chats.containsKey(currentChat)
          ? chatData.chats[currentChat]["promptId"] ?? config.defaultPromptId
          : config.defaultPromptId;
      String specificPromptText = promptData.getPromptContent(currentPromptId);
      bool runAddTime = chatData.chats.containsKey(currentChat) &&
              chatData.chats[currentChat].containsKey("addCurrentTime")
          ? chatData.chats[currentChat]["addCurrentTime"]
          : addCurrentTimeToRequests;
      bool runShareLocale = chatData.chats.containsKey(currentChat) &&
              chatData.chats[currentChat].containsKey("shareLocale")
          ? chatData.chats[currentChat]["shareLocale"]
          : shareLocale;
      final promptForContinuation =
          (isSynthesis && _currentSynthesisPrompt.isNotEmpty)
              ? _currentSynthesisPrompt
              : lastPrompt;
      final String? toolsSummary = includeTools
          ? Prompt.buildCompactToolsSummary(_collectActivePromptTools())
          : null;
      final instruction = await promptEngine.generateContinuation(
        specificPromptText,
        modelInfo,
        partialText,
        promptForContinuation, // original question or synthesis prompt so model knows when it's done
        addTime: runAddTime,
        shareLocale: runShareLocale,
        currentLocale: dict.value("current_language"),
        maxQuestionChars: isSynthesis
            ? 1400
            : Prompt.defaultContinuationQuestionChars,
        toolsSummary: toolsSummary,
        activeModelLabel: activeModelName,
        isLocalGguf: isLlamaBackend,
      );
      if (myInitToken != _initToken || _disposed) return;

      _lastLlamaSystemInstructions = instruction;
      final adapter = _activeBackendAdapter;
      final initResult = await adapter.initialize(
        BackendInitRequest(
          instructions: instruction,
          releaseStage: config.modelReleaseStage,
          preference: config.modelPreference,
          modelPath: llamaModelPath,
          nCtx: llamaContextSize,
          useNpu: llamaUseNpu,
          useGpu: llamaUseGpu && !llamaUseNpu,
          kvCacheType: llamaKvCacheType,
          gpuLayerPercent: llamaGpuLayerPercent,
          nThreads: llamaThreads,
          isContinuation: true,
        ),
      );
      if (myInitToken != _initToken || _disposed) return;

      if (initResult.success) {
        if (initResult.logMessage != null) {
          await log("model", "info", initResult.logMessage!, sendRemote: false);
          if (myInitToken != _initToken || _disposed) return;
        }
        isAvailable = true;
        isInitialized = true;
        if (isLlamaBackend) {
          isError = false;
        }
      } else {
        if (initResult.logMessage != null) {
          await log("model", "error", initResult.logMessage!, sendRemote: false);
          if (myInitToken != _initToken || _disposed) return;
        }
        final fallbackError = isLlamaBackend
            ? _dictValueOrFallback(
                'gguf_no_model_loaded',
                'No GGUF model loaded.',
              )
            : 'null';
        analyzeError(
          "ContinuationInit",
          initResult.errorMessage ?? fallbackError,
        );
      }
    } catch (e) {
      if (myInitToken != _initToken || _disposed) return;
      await log("model", "error", e.toString(), sendRemote: false);
      if (myInitToken != _initToken || _disposed) return;
      analyzeError("ContinuationInit", e);
    } finally {
      if (myInitToken == _initToken) {
        isInitializing = false;
        _notify();
      }
    }
  }

  /// Retries Turn-1 once WITHOUT tools when Nano outputs an incomplete or invalid
  /// tool-call draft for a conceptual/non-tool query.
  Future<void> _triggerToolFreeFallbackAnswer(String originalUserPrompt) async {
    _toolFreeFallbackUsed = true;
    final int myGenId = ++_streamGenerationId;
    bool receivedTerminalEvent = false;
    bool emittedFirstStreamTick = false;
    bool pendingStructuralNotify = false;
    final Stopwatch uiTickStopwatch = Stopwatch()..start();

    _resetTurnLifecycleFlags();
    _streamingTtsChunker.reset();
    _forcedFinalSynthesis = true;
    isLoading = true;
    isGenerating = true;
    isError = false;
    responseText = "";
    _clearThoughtChunk();
    _lastFinishReason = "";
    _combinedResponse = "";
    _continuationCount = 0;
    _nullReasonContinuationCount = 0;
    _stopCutoffContinuationCount = 0;
    _continuationZeroAddedRetried = false;
    streamingMessageTime = DateTime.now();
    status = _dictValueOrFallback(
      'retrying_without_tools',
      'Retrying without tools...',
    );
    _notify();

    await log(
      "mesh",
      "warning",
      "Tool request invalid/incomplete on turn 1; retrying without tools",
    );
    if (myGenId != _streamGenerationId || _disposed) return;

    final prevSub = _aiSubscription;
    _aiSubscription = null;
    await prevSub?.cancel();
    if (myGenId != _streamGenerationId || _disposed) return;

    final String? imagePath = chatData.lastImagePath;
    final bool hasAttachedImage =
        imagePath != null && imagePath.trim().isNotEmpty;

    await initEngine(includeTools: false, hasAttachedImage: hasAttachedImage);
    if (myGenId != _streamGenerationId || _disposed) return;

    if (isError ||
        (!isInitializing && !isInitialized) ||
        isAiCoreKnownUnavailable) {
      _resetTurnLifecycleFlags();
      responseText = _buildIncompleteToolFallback();
      status = "Done";
      await addToContext();
      _notify();
      return;
    }

    final effectivePrompt = originalUserPrompt.trim().isNotEmpty
        ? originalUserPrompt.trim()
        : (lastPrompt.trim().isNotEmpty
            ? lastPrompt.trim()
            : "Please answer my previous question.");
    lastPrompt = effectivePrompt;
    final userTurnPrompt = isLlamaBackend
        ? effectivePrompt
        : (hasAttachedImage
            ? "[Image attached to this message]\nUser's request: $effectivePrompt"
            : "User's request: $effectivePrompt");
    final double runTemperature = chatData.chats.containsKey(currentChat) &&
            chatData.chats[currentChat].containsKey("chatTemperature")
        ? chatData.chats[currentChat]["chatTemperature"]
        : temperature;

    final stream = _dispatchActiveBackendStream(
      prompt: userTurnPrompt,
      config: GenerationConfig(
        temperature: runTemperature,
        enableThinking: false,
      ),
      stream: true,
      imageBytes: ((isLlamaBackend && !llamaService.supportsVision) ||
              hasAttachedImage)
          ? null
          : _turnImageBytesForMemory,
      imagePath:
          (isLlamaBackend && !llamaService.supportsVision) ? null : imagePath,
      downsample: config.downsampleImages,
    );

    _aiSubscription = stream.listen(
      (AiEvent event) async {
        if (myGenId != _streamGenerationId || _disposed) return;
        switch (event.status) {
          case AiEventStatus.loading:
            isLoading = true;
            responseText = "";
            status = dict.value("waiting_for_AI");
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
            status = _dictValueOrFallback(
              'streaming_response',
              'Streaming response...',
            );
            _appendThoughtChunk(event.thought);
            final String? fr = event.response?.finishReason;
            if (fr != null && fr != "null" && fr.isNotEmpty) {
              _lastFinishReason = fr;
            }
            final bool isThoughtOnlyTick = event.thought != null &&
                event.thought!.trim().isNotEmpty &&
                (event.response == null || event.response!.text.trim().isEmpty);
            if (event.response != null) {
              response = event.response!;
              responseText = AIEngine.stripLeadingEllipsis(event.response!.text);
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
            _generationStopwatch.stop();
            _appendThoughtChunk(event.thought);
            if (event.response != null) {
              final doneResp = event.response!;
              final doneText = doneResp.text.trim().isNotEmpty
                  ? AIEngine.stripLeadingEllipsis(doneResp.text)
                  : '';
              if (doneText.isNotEmpty &&
                  (responseText.trim().isEmpty ||
                      doneText.length >= responseText.length)) {
                response = doneResp;
                if (responseText.trim().isEmpty ||
                    doneText.length > responseText.length) {
                  responseText = doneText;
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
            final String? doneReason = _lastFinishReason.isNotEmpty
                ? _lastFinishReason
                : event.reason;

            final bool emittedTool =
                M3xToolCallParser.extract(responseText) != null ||
                    _extractCtrlToolCall(responseText) != null ||
                    _looksLikeInvalidToolJson(responseText);
            if (emittedTool || responseText.trim().isEmpty) {
              await log(
                "mesh",
                "error",
                "Tool-free fallback retry also failed or emitted tool JSON; committing fallback message.",
              );
              if (myGenId != _streamGenerationId || _disposed) return;
              responseText = _buildIncompleteToolFallback();
              _resetTurnLifecycleFlags();
              status = "Done";
              await addToContext();
              unawaited(_captureVisualMemoryIfNeeded());
              break;
            }

            final bool shouldContinue =
                _shouldContinueOnDone(doneReason, responseText);
            if (shouldContinue) {
              _generationStopwatch.start();
              cumulativeGenerationMs += response.generationTimeMs?.toInt() ?? 0;
              cumulativeTokenCount += response.tokenCount?.toInt() ?? 0;
              if (_isMissingFinishReason(doneReason)) {
                _nullReasonContinuationCount++;
              } else if (_isStopFinishReason(doneReason)) {
                _stopCutoffContinuationCount++;
              }
              _continuationCount++;
              _combinedResponse = responseText;
              await continueGenerating(includeTools: false);
            } else {
              _lastRawUntrimmedText = responseText;
              responseText = AIEngine.scrubTrailingPartialMarkdown(
                AIEngine.trimTrailingIncompleteSentence(responseText),
              );
              _resetTurnLifecycleFlags();
              status = "Done";
              await addToContext();
              unawaited(_captureVisualMemoryIfNeeded());
            }
            break;

          case AiEventStatus.error:
            receivedTerminalEvent = true;
            _resetTurnLifecycleFlags();
            responseText = _buildIncompleteToolFallback();
            status = "Done";
            await addToContext();
            break;
        }
        genericRefresh();
      },
      onError: (e) async {
        if (myGenId != _streamGenerationId || _disposed) return;
        receivedTerminalEvent = true;
        _resetTurnLifecycleFlags();
        responseText = _buildIncompleteToolFallback();
        status = "Done";
        await addToContext();
        genericRefresh();
      },
      onDone: () => _handleUnexpectedStreamClose(myGenId, receivedTerminalEvent),
    );
  }

  /// Continues a generation that was cut off (finishReason 0=MAX_TOKENS or 1=OTHER/timeout).
  /// The model will see its own partial answer and continue — no user "please continue" turn,
  /// so it won't respond to a conversational prompt.
  Future<void> continueGenerating({
    bool isSynthesis = false,
    bool? includeTools,
    bool isTailAnchorRetry = false,
  }) async {
    if (isSynthesis) {
      _isSynthesizing = true;
    }
    final bool effectiveIncludeTools = includeTools ??
        (!_toolFreeFallbackUsed && !(isSynthesis && _forcedFinalSynthesis));
    final int myGenId = ++_streamGenerationId;
    bool receivedTerminalEvent = false;
    bool emittedFirstStreamTick = false;
    bool pendingStructuralNotify = false;
    final Stopwatch uiTickStopwatch = Stopwatch()..start();
    isContinuing = true;
    isGenerating = true;
    _lastFinishReason = "";
    response = const AiResponse(
      text: "",
      tokenCount: 0,
      chunk: "",
      generationTimeMs: 0,
      finishReason: "",
    );
    // Show full accumulated text immediately while continuation fires up
    responseText = _combinedResponse;
    _notify();

    final prevSub = _aiSubscription;
    _aiSubscription = null;
    await prevSub?.cancel();
    if (myGenId != _streamGenerationId || _disposed) return;

    // Use the continuation-specific init: system-level [CONTINUATION] directive,
    // no user turn, so the model simply outputs more text without addressing anyone
    await _initForContinuation(
      _combinedResponse,
      isSynthesis: isSynthesis,
      includeTools: effectiveIncludeTools,
    );
    if (myGenId != _streamGenerationId || _disposed) return;

    if (isError ||
        (!isInitializing && !isInitialized) ||
        isAiCoreKnownUnavailable) {
      final wasSynthesizing = _isSynthesizing;
      _resetTurnLifecycleFlags();
      if (_combinedResponse.trim().isNotEmpty &&
          !M3xToolCallParser.looksLikeIncompleteToolCall(_combinedResponse)) {
        if (wasSynthesizing) {
          await _commitSynthesisMessage(
            _combinedResponse,
            logNote: "Tool synthesis committed after continuation init failure",
          );
        } else {
          responseText = _combinedResponse;
          await addToContext();
        }
      } else {
        isError = true;
        streamingMessageTime = null;
        streamingUserMessageTime = null;
        _clearThoughtChunk();
        _activeTurnChatId = null;
        _completeActiveTraceWithError(
          status.isNotEmpty ? status : "Continuation initialization failed",
        );
      }
      _notify();
      return;
    }

    final double runTemperature = chatData.chats.containsKey(currentChat) &&
            chatData.chats[currentChat].containsKey("chatTemperature")
        ? chatData.chats[currentChat]["chatTemperature"]
        : temperature;

    // Send a minimal system cue — the actual instruction is in the system prompt
    // This is NOT shown to the user and does NOT appear as a user message in context
    final stream = _dispatchActiveBackendStream(
      prompt: () {
        final anchorTail =
            Prompt.boundTailAtBoundary(_combinedResponse, maxChars: 160).trim();
        if (anchorTail.isEmpty) return "Continue.";
        return isTailAnchorRetry
            ? 'Do not repeat any earlier sentences. Output ONLY the new continuation words immediately following:\n\n"...$anchorTail"'
            : 'Continue the text below immediately after the final word without repeating any part of it:\n\n"...$anchorTail"';
      }(),
      config: GenerationConfig(
        temperature: runTemperature,
        // Root cause of the ~100-char/round cap: AICore pins maxOutputTokens at 256
        // and thought tokens share that budget. Re-thinking every continuation round
        // leaves ~100 visible chars, so continuation rounds never think.
        enableThinking: false,
      ), // no token cap (AICore ceiling = 256 output tokens incl. thoughts)
      stream: true,
    );

    _aiSubscription = stream.listen(
      (AiEvent event) async {
        if (myGenId != _streamGenerationId || _disposed) return;
        switch (event.status) {
          case AiEventStatus.loading:
            status = dict.value("waiting_for_AI");
            _notify();
            break;

          case AiEventStatus.streaming:
            streamingMessageTime = DateTime.now();
            final bool wasContinuing = isContinuing;
            final bool hasThought =
                event.thought != null && event.thought!.trim().isNotEmpty;
            _appendThoughtChunk(event.thought);
            final String? fr = event.response?.finishReason;
            if (fr != null && fr != "null" && fr.isNotEmpty) {
              _lastFinishReason = fr;
            }
            if (event.response != null) {
              response = event.response!;
            }
            if (!emittedFirstStreamTick ||
                uiTickStopwatch.elapsed >= _streamUiTickInterval) {
              if (event.response != null) {
                // Dynamically re-stitch cumulative response.text against _combinedResponse
                // inside the 40ms UI throttle so multi-token overlaps are deduplicated live
                // without burning CPU on every single token.
                responseText = AIEngine.stitchContinuation(
                  _combinedResponse,
                  event.response!.text,
                );
                _lastRawUntrimmedText = responseText;
                _activeTurnTraceCollector?.onTextUpdate(responseText);
                if (responseText.isNotEmpty) {
                  _feedVoiceStreamIncremental(
                    responseText,
                    isThoughtStreaming:
                        hasThought && responseText == _combinedResponse,
                  );
                }
              }
              if (hasThought ||
                  (event.response != null &&
                      responseText != _combinedResponse)) {
                isContinuing = false;
              }
              if (wasContinuing != isContinuing) {
                pendingStructuralNotify = true;
              }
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
            } else if (hasThought) {
              if (isContinuing) {
                isContinuing = false;
                pendingStructuralNotify = true;
              }
            }
            return;

          case AiEventStatus.done:
            receivedTerminalEvent = true;
            _generationStopwatch.stop();
            _appendThoughtChunk(event.thought);
            if (event.response != null) {
              final doneResp = event.response!;
              if (doneResp.text.trim().isNotEmpty &&
                  (response.text.trim().isEmpty ||
                      doneResp.text.length >= response.text.length)) {
                response = doneResp;
              } else {
                response = AiResponse(
                  text: response.text.isNotEmpty ? response.text : doneResp.text,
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
            final String? contDoneReason = _lastFinishReason.isNotEmpty
                ? _lastFinishReason
                : event.reason;

            final stitchMeta =
                _stitchContinuationWithMeta(_combinedResponse, response.text);
            String stitched = stitchMeta.text;
            if (!_isSynthesizing && _isPureGreeting(lastPrompt)) {
              final stripped = _stripGreetingAccidentalToolBlock(stitched);
              if (stripped != null) {
                await log(
                  "mesh",
                  "info",
                  "Stripped accidental trailing tool JSON after greeting prose (continuation).",
                );
                if (myGenId != _streamGenerationId || _disposed) return;
                stitched = stripped;
              }
            }

            final stutterCheck = AIEngine.detectAndTrimStutterLoop(stitched);
            final bool loopDetected =
                stitchMeta.trimmedLoop || stutterCheck.detected;
            if (loopDetected) {
              await log(
                "model",
                "warning",
                "Detected and trimmed continuation stutter loop at round #$_continuationCount.",
                sendRemote: false,
              );
              if (myGenId != _streamGenerationId || _disposed) return;
              stitched = stutterCheck.text;
            }

            final int prevNonWs =
                _combinedResponse.replaceAll(RegExp(r'\s+'), '').length;
            final int nextNonWs =
                stitched.replaceAll(RegExp(r'\s+'), '').length;
            final int netAddedNonWs = nextNonWs - prevNonWs;

            // Update accumulator and displayed responseText consistently
            _combinedResponse = stitched;
            responseText = stitched;
            _lastRawUntrimmedText = stitched;
            _activeTurnTraceCollector?.onContinuationRound(
              round: _continuationCount,
              finishReason: contDoneReason,
              netAddedChars: netAddedNonWs,
              loopDetected: loopDetected,
            );

            // Note: stats are only added to cumulative when RECURSING (see cutAgain branch).
            // On the commit path we leave them in response.x so the UI formula
            // cumulative + response.x is always correct without double-counting.
            if (kDebugMode) {
              print(
                "[AUTO-CONTINUE DONE] reason=$contDoneReason netAddedNonWs=$netAddedNonWs",
              );
            }
            await log(
              "model",
              "info",
              "Continuation #$_continuationCount done. finishReason=$contDoneReason (nanoV4=$isNanoV4Active, netNonWs=$netAddedNonWs, stutter=$loopDetected, totalChars=${responseText.length})",
              sendRemote: false,
            );
            if (myGenId != _streamGenerationId || _disposed) return;

            bool cutAgain = _shouldContinueOnDone(
              contDoneReason,
              responseText,
              lastRoundAddedNonWs: netAddedNonWs,
            );
            // Quirk A: allow ONE tail-anchored retry when a continuation round adds 0 net chars.
            if (netAddedNonWs <= 0 &&
                !loopDetected &&
                !_continuationZeroAddedRetried &&
                _continuationCount <= 1 &&
                _shouldContinueOnDone(contDoneReason, responseText)) {
              _continuationZeroAddedRetried = true;
              _generationStopwatch.start();
              await log(
                "model",
                "info",
                "Continuation #$_continuationCount added 0 chars; retrying once with tail anchor.",
                sendRemote: false,
              );
              if (myGenId != _streamGenerationId || _disposed) return;
              await continueGenerating(
                isSynthesis: _isSynthesizing,
                includeTools: effectiveIncludeTools,
                isTailAnchorRetry: true,
              );
              break;
            }
            if (netAddedNonWs <= 0 || loopDetected) {
              cutAgain = false;
            }

            if (cutAgain) {
              // Snapshot this session's stats into cumulative before starting the next round
              _generationStopwatch.start();
              cumulativeGenerationMs += response.generationTimeMs?.toInt() ?? 0;
              cumulativeTokenCount += response.tokenCount?.toInt() ?? 0;
              if (_isMissingFinishReason(contDoneReason) &&
                  !M3xToolCallParser.looksLikeIncompleteToolCall(responseText)) {
                _nullReasonContinuationCount++;
              } else if (_isStopFinishReason(contDoneReason)) {
                _stopCutoffContinuationCount++;
              }
              _continuationCount++;
              await continueGenerating(
                isSynthesis: _isSynthesizing,
                includeTools: effectiveIncludeTools,
              );
            } else {
              final completedToolMap = _isSynthesizing
                  ? (M3xToolCallParser.extract(responseText) ??
                      _extractCtrlToolCall(responseText))
                  : _extractToolCall(responseText, userPrompt: lastPrompt);
              if (completedToolMap != null) {
                isContinuing = false;
                _activeToolHandling = true;
                final sub = _aiSubscription;
                _aiSubscription = null;
                unawaited(sub?.cancel());
                try {
                  if (_isSynthesizing) {
                    final synthPrompt =
                        _currentUserPromptForSynthesis.isNotEmpty
                            ? _currentUserPromptForSynthesis
                            : lastPrompt;
                    await _handleSynthesisToolCall(
                      completedToolMap,
                      synthPrompt,
                    );
                  } else {
                    await _handleToolCall(
                      completedToolMap,
                      originalPrompt: lastPrompt,
                    );
                  }
                } finally {
                  _activeToolHandling = false;
                }
                break;
              }

              final bool badToolDraft = _looksLikeInvalidToolJson(responseText);
              if (!_isSynthesizing &&
                  badToolDraft &&
                  !_toolFreeFallbackUsed &&
                  !_lastToolFailed &&
                  _lastToolResultPayload.isEmpty) {
                await _triggerToolFreeFallbackAnswer(lastPrompt);
                break;
              }

              if (badToolDraft ||
                  (_isSynthesizing &&
                      (_looksLikeUnformattedToolEcho(responseText) ||
                          _looksLikeHallucinatedNormalOnError(responseText)))) {
                await log(
                  "mesh",
                  "error",
                  "Discarding incomplete or unformatted tool response after continuation (chars=${responseText.length})",
                  sendRemote: false,
                );
                if (myGenId != _streamGenerationId || _disposed) return;
                responseText = _buildIncompleteToolFallback();
              } else {
                _lastRawUntrimmedText = responseText;
                // Quirk C: once continuation rounds are exhausted, the text was already streamed — never trim it back.
                final bool roundsExhausted = _continuationCount >=
                    effectiveMaxContinuationsFor(responseText);
                if (!roundsExhausted) {
                  responseText =
                      AIEngine.trimTrailingIncompleteSentence(responseText);
                }
                responseText =
                    AIEngine.scrubTrailingPartialMarkdown(responseText);
                _combinedResponse = responseText;
              }

              // Commit — cumulative stays as-is; UI shows cumulative + response.x = total
              final wasSynthesizing = _isSynthesizing;
              _resetTurnLifecycleFlags();
              status = "Done";

              if (wasSynthesizing) {
                await _commitSynthesisMessage(
                  responseText,
                  logNote: "Tool synthesis complete (via continuation)",
                );
              } else {
                await addToContext();
                unawaited(_captureVisualMemoryIfNeeded());

                final totalMs = cumulativeGenerationMs +
                    (response.generationTimeMs?.toInt() ?? 0);
                final totalTokens =
                    cumulativeTokenCount + (response.tokenCount?.toInt() ?? 0);
                final latency = totalMs > 0
                    ? totalMs
                    : _generationStopwatch.elapsedMilliseconds;

                await logger.logAiGeneration(
                  success: true,
                  latencyMs: latency,
                  tokensGenerated: totalTokens,
                  finishReason: _mapFinishReason(contDoneReason),
                  modelVersion: _getModelVersion(),
                  promptId: _getCurrentPromptId(),
                  isMultimodal: _isCurrentSessionMultimodal,
                );
              }
            }
            break;

          case AiEventStatus.error:
            receivedTerminalEvent = true;
            final wasSynthesizing = _isSynthesizing;
            _resetTurnLifecycleFlags();
            isError = true;
            status = "Error during continuation";
            if (wasSynthesizing) {
              String committedSynthesis = "";
              if (_combinedResponse.isNotEmpty &&
                  !M3xToolCallParser.looksLikeIncompleteToolCall(
                    _combinedResponse,
                  )) {
                committedSynthesis =
                    _sanitizeCommittedResponse(_combinedResponse);
                responseText = "";
                final trimmedThought =
                    _sanitizeThoughtChunk(currentThoughtChunk).trim();
                final commitTime = streamingMessageTime ?? DateTime.now();
                final perfStats = _consumeTurnPerformanceStats(
                  committedText: committedSynthesis,
                );
                if (!_disposed && Hive.isBoxOpen('paios_storage')) {
                  await chatData.appendMessage(
                    user: "Gemini",
                    author: assistantAuthorLabel,
                    message: committedSynthesis,
                    time: commitTime,
                    thoughtProcess:
                        trimmedThought.isNotEmpty ? trimmedThought : null,
                    ttftMs: perfStats.ttftMs,
                    generationTimeMs: perfStats.generationTimeMs,
                    tokenCount: perfStats.tokenCount,
                    tokPerSec: perfStats.tokPerSec,
                  );
                }
                _activeTurnChatId = null;
                lastPrompt = "";
              }
              _clearThoughtChunk();
              streamingMessageTime = null;
              streamingUserMessageTime = null;
              await log(
                "mesh",
                "error",
                "Error during tool synthesis continuation",
              );
              _completeActiveTraceWithError(
                event.error ?? "Error during tool synthesis continuation",
                rawText: committedSynthesis,
                committedText: committedSynthesis,
              );
            } else if (_combinedResponse.isNotEmpty &&
                !M3xToolCallParser.looksLikeIncompleteToolCall(
                  _combinedResponse,
                )) {
              responseText = _combinedResponse;
              await addToContext();

              final totalMs = cumulativeGenerationMs +
                  (response.generationTimeMs?.toInt() ?? 0);
              final totalTokens =
                  cumulativeTokenCount + (response.tokenCount?.toInt() ?? 0);
              final latency = totalMs > 0
                  ? totalMs
                  : _generationStopwatch.elapsedMilliseconds;

              await logger.logAiGeneration(
                success: true,
                latencyMs: latency,
                tokensGenerated: totalTokens,
                finishReason: "timeout",
                modelVersion: _getModelVersion(),
                promptId: _getCurrentPromptId(),
                isMultimodal: _isCurrentSessionMultimodal,
              );
            } else {
              _activeTurnChatId = null;
              _clearThoughtChunk();
              streamingMessageTime = null;
              streamingUserMessageTime = null;
              responseText = event.error ?? "Continuation failed";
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
            break;
        }
        genericRefresh();
      },
      onError: (e) async {
        if (myGenId != _streamGenerationId || _disposed) return;
        receivedTerminalEvent = true;
        final wasSynthesizing = _isSynthesizing;
        _resetTurnLifecycleFlags();
        if (wasSynthesizing) {
          String committedSynthesis = "";
          if (_combinedResponse.isNotEmpty &&
              !M3xToolCallParser.looksLikeIncompleteToolCall(
                _combinedResponse,
              )) {
            committedSynthesis = _sanitizeCommittedResponse(_combinedResponse);
            responseText = "";
            final trimmedThought =
                _sanitizeThoughtChunk(currentThoughtChunk).trim();
            final commitTime = streamingMessageTime ?? DateTime.now();
            final perfStats = _consumeTurnPerformanceStats(
              committedText: committedSynthesis,
            );
            if (!_disposed && Hive.isBoxOpen('paios_storage')) {
              await chatData.appendMessage(
                user: "Gemini",
                author: assistantAuthorLabel,
                message: committedSynthesis,
                time: commitTime,
                thoughtProcess:
                    trimmedThought.isNotEmpty ? trimmedThought : null,
                ttftMs: perfStats.ttftMs,
                generationTimeMs: perfStats.generationTimeMs,
                tokenCount: perfStats.tokenCount,
                tokPerSec: perfStats.tokPerSec,
              );
            }
            _activeTurnChatId = null;
            lastPrompt = "";
          }
          _clearThoughtChunk();
          streamingMessageTime = null;
          streamingUserMessageTime = null;
          await log("mesh", "error", "Synthesis continuation error: $e");
          analyzeError("SynthesisContinuation", e);
          _completeActiveTraceWithError(
            e.toString(),
            rawText: committedSynthesis,
            committedText: committedSynthesis,
          );
        } else {
          await log(
            "model",
            "error",
            "Continuation stream error: $e",
            sendRemote: false,
          );
          if (_combinedResponse.isNotEmpty &&
              !M3xToolCallParser.looksLikeIncompleteToolCall(
                _combinedResponse,
              )) {
            responseText = _combinedResponse;
            await addToContext();

            final totalMs = cumulativeGenerationMs +
                (response.generationTimeMs?.toInt() ?? 0);
            final totalTokens =
                cumulativeTokenCount + (response.tokenCount?.toInt() ?? 0);
            final latency = totalMs > 0
                ? totalMs
                : _generationStopwatch.elapsedMilliseconds;

            await logger.logAiGeneration(
              success: true,
              latencyMs: latency,
              tokensGenerated: totalTokens,
              finishReason: "timeout",
              modelVersion: _getModelVersion(),
              promptId: _getCurrentPromptId(),
              isMultimodal: _isCurrentSessionMultimodal,
            );
          } else {
            _activeTurnChatId = null;
            _clearThoughtChunk();
            streamingMessageTime = null;
            streamingUserMessageTime = null;
            analyzeError("Continuation", e);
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
          }
        }
        genericRefresh();
      },
      onDone: () => _handleUnexpectedStreamClose(myGenId, receivedTerminalEvent),
    );
  }
}
