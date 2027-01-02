part of '../../engine.dart';

/// Offline Lorem Ipsum Demo Mode streaming runner for `AIEngine`.
extension AIEngineStreamDemoRunner on AIEngine {
  /// Simulates a full streaming turn (thoughts, optional tool call/result, and
  /// prose) via `PaiosDemoService` without touching native inference backends.
  Future<void> _runDemoGenerateStream({
    required bool submittedViaVoice,
    String? promptOverride,
  }) async {
    final int myGenId = ++_streamGenerationId;
    _activeTurnChatId = chatData.currentChat;
    final String submittedPrompt = promptOverride ?? prompt.text;
    if (promptOverride == null) {
      prompt.clear();
    }
    _resetTurnLifecycleFlags();
    isLoading = true;
    isGenerating = true;
    isError = false;
    responseText = "";
    _clearThoughtChunk();
    _lastFinishReason = "";
    _combinedResponse = "";
    cumulativeGenerationMs = 0;
    cumulativeTokenCount = 0;
    _firstTokenMs = null;
    _activeTurnUsedLlama = false;
    streamingUserMessageTime = DateTime.now();
    streamingMessageTime = DateTime.now();
    status = _dictValueOrFallback('sending_prompt', 'Sending prompt...');
    _notify();

    final prevSub = _aiSubscription;
    _aiSubscription = null;
    await prevSub?.cancel();
    final prevDemoSub = _demoSubscription;
    _demoSubscription = null;
    await prevDemoSub?.cancel();
    if (myGenId != _streamGenerationId || _disposed) return;

    final Uint8List? attachedImageBytes = pendingImageBytes;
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
        return;
      }
      chatData.lastImagePath = savedImagePath;
      pendingImageBytes = null;
      pendingImageName = null;
    }

    await initEngine(hasAttachedImage: savedImagePath != null);
    if (myGenId != _streamGenerationId || _disposed) return;

    final String effectiveUserPrompt = submittedPrompt.trim().isNotEmpty
        ? submittedPrompt.trim()
        : "Describe this image.";
    lastPrompt = effectiveUserPrompt;

    _generationStopwatch.reset();
    _generationStopwatch.start();
    _firstTokenMs = null;
    _isCurrentSessionMultimodal = savedImagePath != null;

    final int turnIdx = _demoTurnCounter++;
    bool committedUserAndTool = false;
    bool receivedDone = false;

    final demoStream = PaiosDemoService.streamLoremIpsumResponse(
      prompt: effectiveUserPrompt,
      enableThinking: effectiveEnableThinking,
      turnIndex: turnIdx,
    );

    Future<void> eventQueue = Future<void>.value();

    _demoSubscription = demoStream.listen(
      (DemoStreamEvent event) {
        eventQueue = eventQueue.then((_) async {
          if (myGenId != _streamGenerationId || _disposed) return;
          switch (event.type) {
            case DemoStreamEventType.thought:
              if (_firstTokenMs == null &&
                  _generationStopwatch.isRunning &&
                  (event.thought?.isNotEmpty ?? false)) {
                _firstTokenMs = _generationStopwatch.elapsedMilliseconds;
              }
              final bool wasThinking =
                  currentThoughtChunk.isNotEmpty && responseText.isEmpty;
              isLoading = true;
              streamingMessageTime = DateTime.now();
              status =
                  _dictValueOrFallback('thinking_in_progress', 'Thinking...');
              _appendThoughtChunk(event.thought);
              cumulativeGenerationMs = _generationStopwatch.elapsedMilliseconds;
              cumulativeTokenCount = event.tokenCount;
              final bool isNowThinking =
                  currentThoughtChunk.isNotEmpty && responseText.isEmpty;
              if (wasThinking != isNowThinking) {
                genericRefresh();
              } else {
                _notifyStreamTick();
              }
              try {
                scrollChatlog(const Duration(milliseconds: 120));
              } catch (_) {}
              break;

            case DemoStreamEventType.toolCall:
              isLoading = true;
              _isSynthesizing = true;
              Map<String, dynamic> demoToolMap = <String, dynamic>{};
              try {
                final decoded = jsonDecode(event.toolCallJson ?? event.text);
                if (decoded is Map) {
                  demoToolMap = Map<String, dynamic>.from(decoded);
                }
              } catch (_) {}
              _activeTurnTraceCollector?.onToolCall(
                app: demoToolMap['app']?.toString() ?? 'paios',
                tool: demoToolMap['tool']?.toString() ?? 'demo_tool',
                arguments: demoToolMap['arguments'] is Map
                    ? Map<String, dynamic>.from(demoToolMap['arguments'] as Map)
                    : const <String, dynamic>{},
              );
              _activeTurnTraceCollector?.resetDisplayedTextBaseline();
              final thoughtBeforeTool =
                  _sanitizeThoughtChunk(currentThoughtChunk).trim();
              if (!committedUserAndTool) {
                committedUserAndTool = true;
                await chatData.appendMessage(
                  user: 'User',
                  message: effectiveUserPrompt,
                  time: streamingUserMessageTime,
                  imagePath: savedImagePath,
                );
                chatData.lastImagePath = null;
                lastPrompt = "";
              }
              if (myGenId != _streamGenerationId || _disposed) return;
              await chatData.appendMessage(
                user: 'Gemini',
                author: assistantAuthorLabel,
                message: event.toolCallJson ?? event.text,
                thoughtProcess:
                    thoughtBeforeTool.isNotEmpty ? thoughtBeforeTool : null,
                time: DateTime.now(),
              );
              if (myGenId != _streamGenerationId || _disposed) return;
              _clearThoughtChunk();
              responseText = "";
              cumulativeGenerationMs = _generationStopwatch.elapsedMilliseconds;
              cumulativeTokenCount = event.tokenCount;
              status = _dictValueOrFallback(
                'streaming_response',
                'Streaming response...',
              );
              genericRefresh();
              try {
                scrollChatlog(const Duration(milliseconds: 120));
              } catch (_) {}
              break;

            case DemoStreamEventType.toolResult:
              if (myGenId != _streamGenerationId || _disposed) return;
              final rawDemoPayload =
                  event.toolResultPayload ?? '[TOOL RESULT: {}]';
              dynamic parsedDemoResult = rawDemoPayload;
              if (rawDemoPayload.startsWith('[TOOL RESULT:') &&
                  rawDemoPayload.endsWith(']')) {
                final inner = rawDemoPayload
                    .substring(
                      '[TOOL RESULT:'.length,
                      rawDemoPayload.length - 1,
                    )
                    .trim();
                try {
                  parsedDemoResult = jsonDecode(inner);
                } catch (_) {
                  parsedDemoResult = inner;
                }
              }
              _activeTurnTraceCollector?.onToolResult(
                app: 'paios',
                tool: 'demo_tool',
                arguments: const <String, dynamic>{},
                result: parsedDemoResult,
                durationMs: 35,
              );
              await chatData.appendMessage(
                user: 'System',
                message: rawDemoPayload,
                time: DateTime.now(),
              );
              if (myGenId != _streamGenerationId || _disposed) return;
              genericRefresh();
              try {
                scrollChatlog(const Duration(milliseconds: 120));
              } catch (_) {}
              break;

            case DemoStreamEventType.text:
              if (_firstTokenMs == null &&
                  _generationStopwatch.isRunning &&
                  event.text.isNotEmpty) {
                _firstTokenMs = _generationStopwatch.elapsedMilliseconds;
              }
              final bool hadText = responseText.isNotEmpty;
              isLoading = true;
              streamingMessageTime = DateTime.now();
              status = _dictValueOrFallback(
                'streaming_response',
                'Streaming response...',
              );
              responseText = event.text;
              _lastRawUntrimmedText = event.text;
              _activeTurnTraceCollector?.onTextUpdate(event.text);
              cumulativeGenerationMs = _generationStopwatch.elapsedMilliseconds;
              cumulativeTokenCount = event.tokenCount;
              response = AiResponse(
                text: event.text,
                tokenCount: event.tokenCount,
                generationTimeMs: cumulativeGenerationMs,
              );
              if (submittedViaVoice) {
                _feedVoiceStreamIncremental(event.text);
              }
              if (hadText != responseText.isNotEmpty) {
                genericRefresh();
              } else {
                _notifyStreamTick();
              }
              try {
                scrollChatlog(const Duration(milliseconds: 120));
              } catch (_) {}
              break;

            case DemoStreamEventType.done:
              receivedDone = true;
              _generationStopwatch.stop();
              cumulativeGenerationMs = event.elapsedMs > 0
                  ? event.elapsedMs
                  : _generationStopwatch.elapsedMilliseconds;
              cumulativeTokenCount = event.tokenCount;
              responseText = event.text;
              response = AiResponse(
                text: event.text,
                tokenCount: event.tokenCount,
                generationTimeMs: cumulativeGenerationMs,
                finishReason: '0',
              );
              if (submittedViaVoice) {
                _flushVoiceStreamFinal(event.text);
              }
              _resetTurnLifecycleFlags();
              status = "Done";
              if (committedUserAndTool) {
                final finalAnswer = responseText;
                final rawUntrimmed = _lastRawUntrimmedText.isNotEmpty
                    ? _lastRawUntrimmedText
                    : finalAnswer;
                _lastRawUntrimmedText = "";
                final trimmedThought =
                    _sanitizeThoughtChunk(currentThoughtChunk).trim();
                responseText = "";
                _clearThoughtChunk();
                streamingMessageTime = null;
                streamingUserMessageTime = null;
                final perfStats =
                    _consumeTurnPerformanceStats(committedText: finalAnswer);
                if (!_disposed && Hive.isBoxOpen('paios_storage')) {
                  await chatData.appendMessage(
                    user: 'Gemini',
                    author: assistantAuthorLabel,
                    message: finalAnswer,
                    thoughtProcess:
                        trimmedThought.isNotEmpty ? trimmedThought : null,
                    time: DateTime.now(),
                    ttftMs: perfStats.ttftMs,
                    generationTimeMs: perfStats.generationTimeMs,
                    tokenCount: perfStats.tokenCount,
                    tokPerSec: perfStats.tokPerSec,
                  );
                }
                _activeTurnChatId = null;
                _activeTurnTraceCollector?.complete(
                  rawUntrimmedText: rawUntrimmed,
                  committedText: finalAnswer,
                  chatKey: chatData.currentChat,
                  thoughtProcess:
                      trimmedThought.isNotEmpty ? trimmedThought : null,
                  totalTokens: perfStats.tokenCount ?? cumulativeTokenCount,
                  ttftMs: perfStats.ttftMs,
                  tokPerSec: perfStats.tokPerSec,
                );
                if (submittedViaVoice) {
                  await _tagRecentContextMessagesViaVoice(count: 1);
                }
                _broadcastLocalServerChatUpdated(chatData.currentChat);
              } else {
                await addToContext();
                if (submittedViaVoice) {
                  await _tagRecentContextMessagesViaVoice(count: 2);
                }
              }
              _checkAndTriggerTitle();
              genericRefresh();
              try {
                scrollChatlog(const Duration(milliseconds: 250));
              } catch (_) {}
              break;
          }
        });
      },
      onError: (e) {
        if (myGenId != _streamGenerationId || _disposed) return;
        _resetTurnLifecycleFlags();
        isError = true;
        status = _dictValueOrFallback('error_status', 'Error');
        responseText = e.toString();
        genericRefresh();
      },
      onDone: () {
        eventQueue.whenComplete(() {
          if (myGenId != _streamGenerationId || _disposed) return;
          if (!receivedDone) {
            _resetTurnLifecycleFlags();
            genericRefresh();
          }
        });
      },
    );
  }
}
