part of '../local_ai_server.dart';

/// Direct OpenAI-compatible passthrough handler (bypassing PAIOS chat history/tools)
/// with reasoning-tag splitting and client-supplied tool-call extraction.
extension _RoutesOpenAiPassthrough on PaiosLocalAiServer {
  /// Executes a stateless OpenAI chat turn directly against the target backend,
  /// returning or streaming `reasoning_content`, `content`, or extracted `tool_calls`.
  Future<void> _handleOpenAiPassthrough({
    required HttpRequest request,
    required Map<String, dynamic> body,
    required List<Map<String, dynamic>> rawMessageMaps,
    required String modelId,
    required String completionId,
    required int createdTs,
    required bool stream,
    required String endpoint,
    required String clientLabel,
    LocalGgufModel? matchedGguf,
    String? forceBackend,
  }) async {
    final clientTools = _parseOpenAiTools(body['tools']);
    final allowedToolNames =
        clientTools.map((t) => t['name'].toString()).toSet();

    final systemParts = <String>[];
    final transcript = StringBuffer();
    for (final msg in rawMessageMaps) {
      final role = msg['role']?.toString().trim().toLowerCase() ?? 'user';
      final content = _extractMessageText(msg['content']).trim();
      if (role == 'system' || role == 'developer') {
        if (content.isNotEmpty) systemParts.add(content);
      } else if (role == 'assistant') {
        final tc = msg['tool_calls'];
        if (content.isNotEmpty) {
          transcript.writeln('Assistant: $content');
        }
        if (tc is List && tc.isNotEmpty) {
          transcript.writeln('Assistant tool_calls: ${jsonEncode(tc)}');
        }
      } else if (role == 'tool') {
        final name = msg['name']?.toString().trim() ??
            msg['tool_call_id']?.toString().trim() ??
            'tool';
        transcript.writeln('Tool ($name): $content');
      } else {
        if (content.isNotEmpty) {
          transcript.writeln('User: $content');
        }
      }
    }
    final systemPrompt =
        '${systemParts.join('\n\n')}${_buildOpenAiToolInstructions(clientTools)}'
            .trim();
    final promptText = transcript.toString().trim();
    final double? temperature = (body['temperature'] as num?)?.toDouble();
    final int? maxTokens =
        (body['max_completion_tokens'] as num?)?.toInt() ??
            (body['max_tokens'] as num?)?.toInt();

    if (!stream) {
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
            systemPrompt: systemPrompt,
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
      _recordTokensPerSecFromMetrics(
        tokenCount: res.tokenCount,
        text: res.text,
        elapsedMs: sw.elapsedMilliseconds,
      );
      _emitStateChanged();
      if (ServerHttpHelpers.isBackgroundBlockedError(res.error)) {
        await _sendJson(
          request,
          HttpStatus.serviceUnavailable,
          ServerHttpHelpers.backgroundBlockedErrorPayload(),
        );
        return;
      }
      if (res.error.trim().isNotEmpty || res.finishReason == 'error') {
        final errMsg =
            res.error.trim().isNotEmpty ? res.error.trim() : 'Generation failed';
        await _sendJson(
          request,
          ServerHttpHelpers.httpStatusForGenerationError(errMsg),
          ServerHttpHelpers.generationErrorPayload(errMsg),
        );
        return;
      }
      final parsedThink = _splitThinkTags(res.text, isFinal: true);
      final cleanText = parsedThink.content;
      final reasoningText = parsedThink.reasoning.trim();
      final toolCalls = _extractOpenAiToolCalls(cleanText, allowedToolNames);
      final promptTokens = promptText.isEmpty
          ? 0
          : promptText.split(RegExp(r'\s+')).length;
      final completionTokens = res.tokenCount > 0
          ? res.tokenCount
          : (res.text.trim().isEmpty
              ? 0
              : res.text.trim().split(RegExp(r'\s+')).length);
      final Map<String, dynamic> messageObj = toolCalls.isNotEmpty
          ? <String, dynamic>{
              'role': 'assistant',
              'content': null,
              if (reasoningText.isNotEmpty) 'reasoning_content': reasoningText,
              'tool_calls': toolCalls,
            }
          : <String, dynamic>{
              'role': 'assistant',
              'content': cleanText,
              if (reasoningText.isNotEmpty) 'reasoning_content': reasoningText,
            };
      final finishReason = toolCalls.isNotEmpty
          ? 'tool_calls'
          : ServerHttpHelpers.normalizeOpenAiFinishReason(res.finishReason);
      await _sendJson(
        request,
        HttpStatus.ok,
        <String, dynamic>{
          'id': completionId,
          'object': 'chat.completion',
          'created': createdTs,
          'model': modelId,
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'index': 0,
              'message': messageObj,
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

    void writeSseChunk(Map<String, dynamic> delta, {String? finishReason}) {
      if (clientDisconnected) return;
      final chunkObj = <String, dynamic>{
        'id': completionId,
        'object': 'chat.completion.chunk',
        'created': createdTs,
        'model': modelId,
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'index': 0,
            'delta': delta,
            'finish_reason': finishReason,
          },
        ],
      };
      response.add(utf8.encode('data: ${jsonEncode(chunkObj)}\n\n'));
    }

    final keepaliveTimer = _startSseKeepalive(
      response,
      () => clientDisconnected || streamCompletedNormally,
    );

    try {
      writeSseChunk(<String, dynamic>{'role': 'assistant'});
      String emittedContent = '';
      String emittedReasoning = '';
      final bool hasClientTools = allowedToolNames.isNotEmpty;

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
              systemPrompt: systemPrompt,
              prompt: promptText,
              temperature: temperature,
              maxTokens: maxTokens,
              forceBackend: forceBackend,
              onText: (String fullText) {
                try {
                  if (clientDisconnected || fullText.isEmpty) return;
                  final parsed = _splitThinkTags(fullText, isFinal: false);
                  if (parsed.reasoning.length > emittedReasoning.length &&
                      parsed.reasoning.startsWith(emittedReasoning)) {
                    final rDelta =
                        parsed.reasoning.substring(emittedReasoning.length);
                    emittedReasoning = parsed.reasoning;
                    if (rDelta.isNotEmpty) {
                      writeSseChunk(<String, dynamic>{
                        'reasoning_content': rDelta,
                      });
                    }
                  }
                  final currentContent = parsed.content;
                  if (currentContent.isEmpty) return;
                  if (hasClientTools &&
                      emittedContent.isEmpty &&
                      (currentContent.trimLeft().startsWith('{') ||
                          currentContent.trimLeft().startsWith('[') ||
                          currentContent.trimLeft().startsWith('```'))) {
                    return;
                  }
                  if (currentContent.length > emittedContent.length &&
                      currentContent.startsWith(emittedContent)) {
                    final delta =
                        currentContent.substring(emittedContent.length);
                    emittedContent = currentContent;
                    if (delta.isNotEmpty) {
                      writeSseChunk(<String, dynamic>{'content': delta});
                    }
                  }
                } catch (_) {}
              },
            );
          } finally {
            isActiveForThisRequest = false;
          }
        },
        endpoint: endpoint,
        clientLabel: clientLabel,
      );
      sw.stop();
      _recordTokensPerSecFromMetrics(
        tokenCount: res.tokenCount,
        text: res.text,
        elapsedMs: sw.elapsedMilliseconds,
      );
      _emitStateChanged();

      if (clientDisconnected) return;

      if (ServerHttpHelpers.isBackgroundBlockedError(res.error)) {
        response.add(
          utf8.encode(
            'data: ${jsonEncode(ServerHttpHelpers.backgroundBlockedErrorPayload())}\n\n',
          ),
        );
        response.add(utf8.encode('data: [DONE]\n\n'));
        return;
      }
      if (res.error.trim().isNotEmpty || res.finishReason == 'error') {
        final errMsg =
            res.error.trim().isNotEmpty ? res.error.trim() : 'Generation failed';
        response.add(
          utf8.encode(
            'data: ${jsonEncode(ServerHttpHelpers.generationErrorPayload(errMsg))}\n\n',
          ),
        );
        response.add(utf8.encode('data: [DONE]\n\n'));
        return;
      }
      final finalParsed = _splitThinkTags(res.text, isFinal: true);
      final finalContent = finalParsed.content;
      final finalReasoning = finalParsed.reasoning;
      if (finalReasoning.length > emittedReasoning.length &&
          finalReasoning.startsWith(emittedReasoning)) {
        final rTail = finalReasoning.substring(emittedReasoning.length);
        if (rTail.isNotEmpty) {
          writeSseChunk(<String, dynamic>{'reasoning_content': rTail});
          emittedReasoning = finalReasoning;
        }
      } else if (emittedReasoning.isEmpty && finalReasoning.isNotEmpty) {
        writeSseChunk(<String, dynamic>{'reasoning_content': finalReasoning});
        emittedReasoning = finalReasoning;
      }
      final toolCalls = _extractOpenAiToolCalls(finalContent, allowedToolNames);
      if (toolCalls.isNotEmpty) {
        final streamedToolCalls = <Map<String, dynamic>>[
          for (int i = 0; i < toolCalls.length; i++)
            <String, dynamic>{
              'index': i,
              ...toolCalls[i],
            },
        ];
        writeSseChunk(<String, dynamic>{'tool_calls': streamedToolCalls});
        writeSseChunk(const <String, dynamic>{}, finishReason: 'tool_calls');
      } else {
        if (finalContent.length > emittedContent.length &&
            finalContent.startsWith(emittedContent)) {
          final tail = finalContent.substring(emittedContent.length);
          if (tail.isNotEmpty) {
            writeSseChunk(<String, dynamic>{'content': tail});
          }
        } else if (emittedContent.isEmpty && finalContent.isNotEmpty) {
          writeSseChunk(<String, dynamic>{'content': finalContent});
        }
        writeSseChunk(
          const <String, dynamic>{},
          finishReason:
              ServerHttpHelpers.normalizeOpenAiFinishReason(res.finishReason),
        );
      }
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
