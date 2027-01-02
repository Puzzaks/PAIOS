part of '../local_ai_server.dart';

/// OpenAI legacy `/v1/completions` text-completion route (JSON and SSE with stop-sequence holdback).
extension _RoutesOpenAiCompletions on PaiosLocalAiServer {
  /// Handles `POST /v1/completions`, enforcing stop-sequence holdback during SSE streaming
  /// and auto-loading a requested local GGUF model when specified.
  Future<void> _handleCompletions(
    HttpRequest request, {
    required String endpoint,
    required String clientLabel,
  }) async {
    final body = await _readJsonBody(request);
    final String? requestedModel =
        body['model']?.toString().trim().isNotEmpty == true
            ? body['model'].toString().trim()
            : null;
    if (requestedModel != null &&
        engine.llamaService.deviceInfo == null &&
        !requestedModel.toLowerCase().startsWith('gemini-nano')) {
      await engine.llamaService.refreshStatus();
    }
    final LocalGgufModel? matchedGguf = _findMatchingGgufModel(requestedModel);
    final bool explicitlyRequestsAiCore = requestedModel != null &&
        requestedModel.toLowerCase().startsWith('gemini-nano');
    final bool targetsGguf = matchedGguf != null ||
        (!explicitlyRequestsAiCore && engine.isLlamaBackend);
    final String? forceBackend = targetsGguf
        ? 'llama_cpp'
        : (explicitlyRequestsAiCore ? 'aicore' : null);
    final bool targetsBackgroundCapable = targetsGguf ||
        (!explicitlyRequestsAiCore &&
            engine.backendState.capabilities.supportsBackgroundExecution);
    if (!targetsBackgroundCapable &&
        engine.isAppInBackground &&
        !engine.isDemoMode) {
      engine.onBackgroundInferenceBlocked?.call(clientLabel);
      notifyWakeWaiting(clientLabel: clientLabel);
      final resumed = await engine.waitForForeground(
        timeout: backgroundWaitTimeout,
      );
      if (!resumed || engine.isAppInBackground || !isRunning) {
        await _sendJson(
          request,
          HttpStatus.serviceUnavailable,
          ServerHttpHelpers.backgroundBlockedErrorPayload(),
        );
        return;
      }
    }
    final rawPrompt = body['prompt'];
    String promptText = '';
    if (rawPrompt is String) {
      promptText = rawPrompt;
    } else if (rawPrompt is List) {
      promptText = rawPrompt
          .where((e) => e != null)
          .map((e) => e.toString())
          .join('\n');
    }

    if (promptText.trim().isEmpty) {
      await _sendJson(
        request,
        HttpStatus.badRequest,
        <String, dynamic>{
          'error': <String, dynamic>{
            'message': 'prompt must be a non-empty string or list of strings',
            'type': 'invalid_request_error',
          },
        },
      );
      return;
    }

    final modelId = body['model']?.toString().trim().isNotEmpty == true
        ? body['model'].toString().trim()
        : _resolveActiveVariantModelId();
    final bool stream = body['stream'] == true;
    final double? temperature = (body['temperature'] as num?)?.toDouble();
    final int? maxTokens = (body['max_tokens'] as num?)?.toInt();

    final stopSeqs = <String>[];
    final rawStop = body['stop'];
    if (rawStop is String && rawStop.isNotEmpty) {
      stopSeqs.add(rawStop);
    } else if (rawStop is List) {
      for (final item in rawStop) {
        if (item != null) {
          final s = item.toString();
          if (s.isNotEmpty) stopSeqs.add(s);
        }
      }
    }

    final completionId = 'cmpl-paios-${DateTime.now().millisecondsSinceEpoch}';
    final createdTs = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    if (!stream) {
      String rawText = '';
      int rawTokenCount = 0;
      String rawError = '';
      String rawFinishReason = '';

      if (engine.isDemoMode) {
        final trace = await _enqueueGeneration(
          () async {
            final prepared = await _prepareSessionChat(
              sessionId: PaiosLocalAiServer.defaultSessionId,
              resetSession: true,
            );
            return await engine.runLocalServerTurn(
              userPrompt: promptText,
              sessionId: PaiosLocalAiServer.defaultSessionId,
              chatKey: prepared.chatKey,
            );
          },
          endpoint: endpoint,
          clientLabel: clientLabel,
        );
        rawText = trace.committedText;
        rawTokenCount = trace.tokenCount;
        rawError = trace.error ?? '';
        _recordTokensPerSec(trace.tokensPerSec);
        _emitStateChanged();
      } else {
        final sw = Stopwatch()..start();
        final res = await _enqueueGeneration(
          () async {
            if (matchedGguf != null &&
                (!engine.llamaService.isModelLoaded ||
                    engine.llamaService.loadedModelPath != matchedGguf.path)) {
              final ok = await engine.loadLlamaModel(matchedGguf.path);
              if (!ok) {
                return (
                  text: '',
                  finishReason: 'error',
                  tokenCount: 0,
                  error: engine.llamaService.lastError ??
                      'Failed to load GGUF model ${_ggufModelId(matchedGguf)}',
                );
              }
            }
            return await engine.runOpenAiPassthroughTurn(
              systemPrompt: '',
              prompt: promptText,
              temperature: temperature,
              maxTokens: maxTokens,
              forceBackend: forceBackend,
            );
          },
          endpoint: endpoint,
          clientLabel: clientLabel,
        );
        sw.stop();
        rawText = res.text;
        rawTokenCount = res.tokenCount;
        rawError = res.error;
        rawFinishReason = res.finishReason;
        _recordTokensPerSecFromMetrics(
          tokenCount: res.tokenCount,
          text: res.text,
          elapsedMs: sw.elapsedMilliseconds,
        );
        _emitStateChanged();
      }

      if (ServerHttpHelpers.isBackgroundBlockedError(rawError) ||
          (engine.isError &&
              ServerHttpHelpers.isBackgroundBlockedError(rawText))) {
        await _sendJson(
          request,
          HttpStatus.serviceUnavailable,
          ServerHttpHelpers.backgroundBlockedErrorPayload(),
        );
        return;
      }

      if (rawError.trim().isNotEmpty || rawFinishReason == 'error') {
        final errMsg =
            rawError.trim().isNotEmpty ? rawError.trim() : 'Generation failed';
        await _sendJson(
          request,
          ServerHttpHelpers.httpStatusForGenerationError(errMsg),
          ServerHttpHelpers.generationErrorPayload(errMsg),
        );
        return;
      }

      final stoppedResult = ServerHttpHelpers.applyStopSequences(
        rawText,
        stopSeqs,
      );
      final finalText = stoppedResult.text;
      final promptTokens = promptText.trim().isEmpty
          ? 0
          : promptText.trim().split(RegExp(r'\s+')).length;
      final completionTokens = (!stoppedResult.stopped && rawTokenCount > 0)
          ? rawTokenCount
          : (finalText.trim().isEmpty
              ? 0
              : finalText.trim().split(RegExp(r'\s+')).length);
      final finishReason = stoppedResult.stopped
          ? 'stop'
          : (rawFinishReason.trim().isNotEmpty
              ? ServerHttpHelpers.normalizeOpenAiFinishReason(rawFinishReason)
              : ((maxTokens != null &&
                      maxTokens > 0 &&
                      completionTokens >= maxTokens)
                  ? 'length'
                  : 'stop'));

      await _sendJson(
        request,
        HttpStatus.ok,
        <String, dynamic>{
          'id': completionId,
          'object': 'text_completion',
          'created': createdTs,
          'model': modelId,
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'text': finalText,
              'index': 0,
              'logprobs': null,
              'finish_reason': finishReason,
            },
          ],
          'usage': <String, dynamic>{
            'prompt_tokens': promptTokens,
            'completion_tokens': completionTokens,
            'total_tokens': promptTokens + completionTokens,
          },
        },
      );
      return;
    }

    // SSE Streaming response for /v1/completions
    final response = request.response;
    _applyCorsHeaders(request);
    response.statusCode = HttpStatus.ok;
    response.bufferOutput = false;
    response.headers.set('Content-Type', 'text/event-stream; charset=utf-8');
    response.headers.set('Cache-Control', 'no-cache');
    response.headers.set('Connection', 'keep-alive');
    response.headers.set(HttpHeaders.contentEncodingHeader, 'identity');

    bool streamCompletedNormally = false;
    bool clientDisconnected = false;
    bool isActiveForThisRequest = false;
    unawaited(
      response.done.then(
        (_) {
          if (!streamCompletedNormally) {
            clientDisconnected = true;
            if (isActiveForThisRequest) {
              unawaited(engine.cancelGeneration());
            }
          }
        },
        onError: (_) {
          if (!streamCompletedNormally) {
            clientDisconnected = true;
            if (isActiveForThisRequest) {
              unawaited(engine.cancelGeneration());
            }
          }
        },
      ),
    );

    void writeSseChunk(String textDelta, {String? finishReason}) {
      if (clientDisconnected) return;
      final chunkObj = <String, dynamic>{
        'id': completionId,
        'object': 'text_completion',
        'created': createdTs,
        'model': modelId,
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'text': textDelta,
            'index': 0,
            'logprobs': null,
            'finish_reason': finishReason,
          },
        ],
      };
      response.add(utf8.encode('data: ${jsonEncode(chunkObj)}\n\n'));
    }

    final int holdback = stopSeqs.isEmpty
        ? 0
        : stopSeqs.fold<int>(
              0,
              (prev, s) => s.length > prev ? s.length : prev,
            ) -
            1;
    String emittedText = '';
    bool stopTriggered = false;

    void handleIncomingText(String fullText) {
      try {
        if (clientDisconnected || stopTriggered || fullText.isEmpty) return;
        final applied = ServerHttpHelpers.applyStopSequences(
          fullText,
          stopSeqs,
        );
        if (applied.stopped) {
          stopTriggered = true;
          final target = applied.text;
          if (target.length > emittedText.length &&
              target.startsWith(emittedText)) {
            final delta = target.substring(emittedText.length);
            emittedText = target;
            if (delta.isNotEmpty) {
              writeSseChunk(delta);
            }
          }
          return;
        }
        final int safeLen = holdback > 0
            ? (fullText.length - holdback).clamp(0, fullText.length)
            : fullText.length;
        final safeText = fullText.substring(0, safeLen);
        if (safeText.length > emittedText.length &&
            safeText.startsWith(emittedText)) {
          final delta = safeText.substring(emittedText.length);
          emittedText = safeText;
          if (delta.isNotEmpty) {
            writeSseChunk(delta);
          }
        }
      } catch (_) {}
    }

    String finalRawText = '';
    int rawTokenCount = 0;
    String rawError = '';
    String rawFinishReason = '';

    final keepaliveTimer = _startSseKeepalive(
      response,
      () => clientDisconnected || streamCompletedNormally,
    );

    try {
      if (engine.isDemoMode) {
        final trace = await _enqueueGeneration(
          () async {
            if (clientDisconnected) {
              return PaiosEvalTrace(
                prompt: promptText,
                sessionId: PaiosLocalAiServer.defaultSessionId,
                chatKey: '',
                modelVersion: '',
                isDemoMode: true,
                isNanoV4: engine.isNanoV4Active,
              );
            }
            isActiveForThisRequest = true;
            try {
              final prepared = await _prepareSessionChat(
                sessionId: PaiosLocalAiServer.defaultSessionId,
                resetSession: true,
              );
              return await engine.runLocalServerTurn(
                userPrompt: promptText,
                sessionId: PaiosLocalAiServer.defaultSessionId,
                chatKey: prepared.chatKey,
                onEvent: (PaiosEvalEvent event) {
                  if (clientDisconnected) return;
                  if (event.type == PaiosEvalEventType.chunk) {
                    final fullText = event.data['text']?.toString() ?? '';
                    if (fullText.isEmpty ||
                        _looksLikeInternalToolJson(fullText)) {
                      return;
                    }
                    handleIncomingText(fullText);
                  }
                },
              );
            } finally {
              isActiveForThisRequest = false;
            }
          },
          endpoint: endpoint,
          clientLabel: clientLabel,
        );
        finalRawText = trace.committedText;
        rawTokenCount = trace.tokenCount;
        rawError = trace.error ?? '';
        _recordTokensPerSec(trace.tokensPerSec);
        _emitStateChanged();
      } else {
        final sw = Stopwatch()..start();
        final res = await _enqueueGeneration(
          () async {
            if (clientDisconnected) {
              return (
                text: '',
                finishReason: 'stop',
                tokenCount: 0,
                error: '',
              );
            }
            isActiveForThisRequest = true;
            try {
              if (matchedGguf != null &&
                  (!engine.llamaService.isModelLoaded ||
                      engine.llamaService.loadedModelPath !=
                          matchedGguf.path)) {
                final ok = await engine.loadLlamaModel(matchedGguf.path);
                if (!ok) {
                  return (
                    text: '',
                    finishReason: 'error',
                    tokenCount: 0,
                    error: engine.llamaService.lastError ??
                        'Failed to load GGUF model ${_ggufModelId(matchedGguf)}',
                  );
                }
              }
              return await engine.runOpenAiPassthroughTurn(
                systemPrompt: '',
                prompt: promptText,
                temperature: temperature,
                maxTokens: maxTokens,
                forceBackend: forceBackend,
                onText: handleIncomingText,
              );
            } finally {
              isActiveForThisRequest = false;
            }
          },
          endpoint: endpoint,
          clientLabel: clientLabel,
        );
        sw.stop();
        finalRawText = res.text;
        rawTokenCount = res.tokenCount;
        rawError = res.error;
        rawFinishReason = res.finishReason;
        _recordTokensPerSecFromMetrics(
          tokenCount: res.tokenCount,
          text: res.text,
          elapsedMs: sw.elapsedMilliseconds,
        );
        _emitStateChanged();
      }

      if (clientDisconnected) return;

      if (ServerHttpHelpers.isBackgroundBlockedError(rawError) ||
          (engine.isError &&
              ServerHttpHelpers.isBackgroundBlockedError(finalRawText))) {
        response.add(
          utf8.encode(
            'data: ${jsonEncode(ServerHttpHelpers.backgroundBlockedErrorPayload())}\n\n',
          ),
        );
        response.add(utf8.encode('data: [DONE]\n\n'));
        return;
      }
      if (rawError.trim().isNotEmpty || rawFinishReason == 'error') {
        final errMsg =
            rawError.trim().isNotEmpty ? rawError.trim() : 'Generation failed';
        response.add(
          utf8.encode(
            'data: ${jsonEncode(ServerHttpHelpers.generationErrorPayload(errMsg))}\n\n',
          ),
        );
        response.add(utf8.encode('data: [DONE]\n\n'));
        return;
      }
      final appliedFinal = ServerHttpHelpers.applyStopSequences(
        finalRawText,
        stopSeqs,
      );
      final finalText = appliedFinal.text;
      if (finalText.length > emittedText.length &&
          finalText.startsWith(emittedText)) {
        final tail = finalText.substring(emittedText.length);
        if (tail.isNotEmpty) {
          writeSseChunk(tail);
          emittedText = finalText;
        }
      } else if (emittedText.isEmpty && finalText.isNotEmpty) {
        writeSseChunk(finalText);
        emittedText = finalText;
      }
      final completionTokens = (!appliedFinal.stopped && rawTokenCount > 0)
          ? rawTokenCount
          : (finalText.trim().isEmpty
              ? 0
              : finalText.trim().split(RegExp(r'\s+')).length);
      final finishReason = appliedFinal.stopped
          ? 'stop'
          : (rawFinishReason.trim().isNotEmpty
              ? ServerHttpHelpers.normalizeOpenAiFinishReason(rawFinishReason)
              : ((maxTokens != null &&
                      maxTokens > 0 &&
                      completionTokens >= maxTokens)
                  ? 'length'
                  : 'stop'));
      writeSseChunk('', finishReason: finishReason);
      response.add(utf8.encode('data: [DONE]\n\n'));
    } catch (e) {
      if (!clientDisconnected) {
        try {
          response.add(
            utf8.encode(
              'data: ${jsonEncode(ServerHttpHelpers.generationErrorPayload(e.toString()))}\n\n',
            ),
          );
          response.add(utf8.encode('data: [DONE]\n\n'));
        } catch (_) {}
      }
    } finally {
      keepaliveTimer.cancel();
      streamCompletedNormally = true;
      try {
        await response.close();
      } catch (_) {}
    }
  }
}
