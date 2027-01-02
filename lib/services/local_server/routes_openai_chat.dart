part of '../local_ai_server.dart';

/// OpenAI `/v1/chat/completions` and session-chat preparation routes for `PaiosLocalAiServer`.
extension _RoutesOpenAiChat on PaiosLocalAiServer {
  /// Prepares or selects the session chat in `engine.chatData.chats`, optionally
  /// resetting it and seeding prior conversation history turns.
  Future<({String chatKey, bool isNewChat})> _prepareSessionChat({
    required String sessionId,
    required bool resetSession,
    List<Map<String, String>> priorTurns = const <Map<String, String>>[],
    List<String> systemMessages = const <String>[],
    bool isWebUiClient = false,
    String? initialUserMessage,
  }) async {
    // Allow continuing an existing phone chat directly by passing its chat ID as session_id.
    if (!resetSession &&
        sessionId != '0' &&
        sessionId != 'testing' &&
        engine.chatData.chats.containsKey(sessionId)) {
      _sessionChatKeys[sessionId] = sessionId;
      await engine.selectChat(sessionId);
      return (chatKey: sessionId, isNewChat: false);
    }

    String? chatKey = _sessionChatKeys[sessionId];
    final bool chatExists =
        chatKey != null && engine.chatData.chats.containsKey(chatKey);

    if (resetSession || !chatExists) {
      if (chatExists) {
        await engine.deleteChat(chatKey);
      }
      final newKey =
          'api_${sessionId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}_${DateTime.now().microsecondsSinceEpoch}';
      _sessionChatKeys[sessionId] = newKey;
      chatKey = newKey;

      final seededMessages = <Map<String, dynamic>>[];
      int tokenEstimate = 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final totalSeeded = systemMessages.length + priorTurns.length;
      int offsetIndex = 0;
      for (final sysMsg in systemMessages) {
        final content = sysMsg.trim();
        if (content.isEmpty) continue;
        tokenEstimate += content.split(RegExp(r'\s+')).length;
        seededMessages.add(<String, dynamic>{
          'user': 'System',
          'time': (nowMs - ((totalSeeded - offsetIndex) * 1000)).toString(),
          'message': content,
        });
        offsetIndex++;
      }
      String? firstUserTurnText;
      for (int i = 0; i < priorTurns.length; i++) {
        final turn = priorTurns[i];
        final role = (turn['role'] ?? 'user').toLowerCase();
        final content = (turn['content'] ?? '').trim();
        if (content.isEmpty) continue;
        final isAssistant = role == 'assistant' || role == 'model';
        if (!isAssistant && firstUserTurnText == null) {
          firstUserTurnText = content;
        }
        tokenEstimate += content.split(RegExp(r'\s+')).length;
        seededMessages.add(<String, dynamic>{
          'user': isAssistant ? 'Gemini' : 'User',
          if (isAssistant) 'author': engine.assistantAuthorLabel,
          'time': (nowMs - ((totalSeeded - offsetIndex) * 1000)).toString(),
          'message': content,
        });
        offsetIndex++;
      }

      final bool isWebSession = isWebUiClient || sessionId.startsWith('web_');
      final String chatTitle = isWebSession
          ? AIEngine.buildInitialChatTitle(
              firstUserTurnText ?? initialUserMessage ?? '',
            )
          : 'Local API ($sessionId)';

      final nowStr = nowMs.toString();
      engine.chatData.chats[chatKey] = <String, dynamic>{
        'name': chatTitle,
        'tokens': tokenEstimate.toString(),
        'messageCount': seededMessages.length,
        'pinned': false,
        'isArchived': false,
        'promptId': engine.config.defaultPromptId,
        'history': jsonEncode(seededMessages),
        'created': nowStr,
        'updated': nowStr,
      };
      await engine.selectChat(chatKey);
      return (chatKey: chatKey, isNewChat: true);
    } else {
      await engine.selectChat(chatKey);
      return (chatKey: chatKey, isNewChat: false);
    }
  }

  /// Handles `POST /v1/chat/completions` (JSON or SSE), routing to OpenAI passthrough
  /// or PAIOS agent mode with foreground-wait handling for AICore background limits.
  Future<void> _handleChatCompletions(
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
        !requestedModel.toLowerCase().startsWith('gemini-nano') &&
        requestedModel.toLowerCase() != 'paios-local' &&
        requestedModel.toLowerCase() != 'paios-agent' &&
        requestedModel.toLowerCase() != 'paios-demo-sim') {
      await engine.llamaService.refreshStatus();
    }
    final LocalGgufModel? matchedGguf = _findMatchingGgufModel(requestedModel);
    final bool explicitlyRequestsAiCore = requestedModel != null &&
        requestedModel.toLowerCase().startsWith('gemini-nano');
    final bool targetsGguf = matchedGguf != null ||
        (!explicitlyRequestsAiCore && engine.isLlamaBackend);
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
    final bool stream = body['stream'] == true;
    final String? rawSessionId = body['session_id']?.toString().trim();
    final bool hasExplicitSession =
        rawSessionId != null && rawSessionId.isNotEmpty;
    final String sessionId =
        hasExplicitSession ? rawSessionId : PaiosLocalAiServer.defaultSessionId;
    bool resetSession = body['reset_session'] == true;

    final rawMessages = body['messages'];
    final rawMessageMaps = <Map<String, dynamic>>[];
    final parsedMessages = <Map<String, String>>[];
    if (rawMessages is List) {
      for (final item in rawMessages) {
        if (item is Map) {
          final mapItem = Map<String, dynamic>.from(item);
          rawMessageMaps.add(mapItem);
          final role = mapItem['role']?.toString().trim().toLowerCase() ?? 'user';
          final content = _extractMessageText(mapItem['content']);
          parsedMessages.add(<String, String>{
            'role': role,
            'content': content,
          });
        }
      }
    } else if (body['prompt'] is String) {
      final promptStr = body['prompt'].toString();
      rawMessageMaps.add(<String, dynamic>{'role': 'user', 'content': promptStr});
      parsedMessages.add(<String, String>{
        'role': 'user',
        'content': promptStr,
      });
    }

    final systemMessages = parsedMessages
        .where((m) => m['role'] == 'system' || m['role'] == 'developer')
        .map((m) => (m['content'] ?? '').trim())
        .where((c) => c.isNotEmpty)
        .toList();
    final nonSystemTurns = parsedMessages
        .where((m) => m['role'] != 'system' && m['role'] != 'developer')
        .toList();
    if (nonSystemTurns.isEmpty) {
      await _sendJson(
        request,
        HttpStatus.badRequest,
        <String, dynamic>{
          'error': <String, dynamic>{
            'message': 'messages must contain at least one user message',
            'type': 'invalid_request_error',
          },
        },
      );
      return;
    }

    final rawPaiosClientHeader =
        request.headers.value('x-paios-client')?.trim() ?? '';
    if (rawPaiosClientHeader.toLowerCase() == 'paios web ui') {
      unawaited(
        engine.logger.log(
          'local_server',
          'web_ui',
          'source=web_ui chat_completion',
          sendRemote: true,
        ),
      );
    }

    final completionId =
        'chatcmpl-paios-${DateTime.now().millisecondsSinceEpoch}';
    final createdTs = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final modelId = body['model']?.toString().trim().isNotEmpty == true
        ? body['model'].toString().trim()
        : _resolveActiveVariantModelId();

    final normalizedModel = modelId.toLowerCase();
    final bool forcePaiosTools = body['paios_tools'] == true;
    final bool isPaiosAgentModel = normalizedModel == 'paios-local' ||
        normalizedModel == 'paios-agent' ||
        normalizedModel == 'paios-demo-sim';
    final bool usePaiosMode =
        forcePaiosTools || isPaiosAgentModel || engine.isDemoMode;

    if (!usePaiosMode) {
      await _handleOpenAiPassthrough(
        request: request,
        body: body,
        rawMessageMaps: rawMessageMaps,
        modelId: modelId,
        completionId: completionId,
        createdTs: createdTs,
        stream: stream,
        endpoint: endpoint,
        clientLabel: clientLabel,
        matchedGguf: matchedGguf,
        forceBackend: targetsGguf
            ? 'llama_cpp'
            : (explicitlyRequestsAiCore ? 'aicore' : null),
      );
      return;
    }

    // When no session_id is specified, treat the request as stateless and reset
    // the default session so client-sent priorTurns and system messages are honored.
    if (!hasExplicitSession) {
      resetSession = true;
    }

    final lastUserMessage = nonSystemTurns.last['content'] ?? '';
    final effectiveUserPrompt = systemMessages.isNotEmpty
        ? '[System instructions]\n${systemMessages.join('\n\n')}\n\n$lastUserMessage'
        : lastUserMessage;
    final priorTurns = nonSystemTurns.length > 1
        ? nonSystemTurns.sublist(0, nonSystemTurns.length - 1)
        : const <Map<String, String>>[];
    final nonSystemRawMaps = rawMessageMaps
        .where((m) {
          final role = m['role']?.toString().trim().toLowerCase() ?? 'user';
          return role != 'system' && role != 'developer';
        })
        .toList();
    String? decodedImagePath;
    if (nonSystemRawMaps.isNotEmpty) {
      final imageDataUris = _extractImageDataUrisFromContent(
        nonSystemRawMaps.last['content'],
      );
      if (imageDataUris.isNotEmpty) {
        decodedImagePath = await _saveDataUriToTempFile(imageDataUris.first);
      }
    }
    final paiosClientHeader =
        request.headers.value('x-paios-client')?.toLowerCase() ?? '';
    final bool isWebUiClient = sessionId.startsWith('web_') ||
        clientLabel.toLowerCase().contains('web ui') ||
        paiosClientHeader.contains('web');

    if (!stream) {
      String preparedChatKey = '';
      final PaiosEvalTrace trace;
      try {
        trace = await _enqueueGeneration(
          () async {
            final prepared = await _prepareSessionChat(
              sessionId: sessionId,
              resetSession: resetSession,
              priorTurns: priorTurns,
              systemMessages: systemMessages,
              isWebUiClient: isWebUiClient,
              initialUserMessage: lastUserMessage,
            );
            preparedChatKey = prepared.chatKey;
            return await engine.runLocalServerTurn(
              userPrompt: effectiveUserPrompt,
              sessionId: sessionId,
              chatKey: prepared.chatKey,
              isWebUiClient: isWebUiClient,
              isNewChat: prepared.isNewChat,
              imagePath: decodedImagePath,
            );
          },
          endpoint: endpoint,
          clientLabel: clientLabel,
        );
      } finally {
        await _deleteTempFile(decodedImagePath);
      }
      final resolvedChatKey =
          (trace.chatKey.isNotEmpty && trace.chatKey != '0')
              ? trace.chatKey
              : preparedChatKey;
      _recordTokensPerSec(trace.tokensPerSec);
      _emitStateChanged();

      if (ServerHttpHelpers.isBackgroundBlockedError(trace.error) ||
          (engine.isError &&
              ServerHttpHelpers.isBackgroundBlockedError(
                  trace.committedText))) {
        await _sendJson(
          request,
          HttpStatus.serviceUnavailable,
          ServerHttpHelpers.backgroundBlockedErrorPayload(),
        );
        return;
      }

      if (trace.error != null && trace.error!.trim().isNotEmpty) {
        final errMsg = trace.error!.trim();
        await _sendJson(
          request,
          ServerHttpHelpers.httpStatusForGenerationError(errMsg),
          ServerHttpHelpers.generationErrorPayload(errMsg),
        );
        return;
      }

      final promptTokens = lastUserMessage.trim().isEmpty
          ? 0
          : lastUserMessage.trim().split(RegExp(r'\s+')).length;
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
              'message': <String, dynamic>{
                'role': 'assistant',
                'content': trace.committedText,
                if (trace.thoughtProcess.isNotEmpty)
                  'reasoning_content': trace.thoughtProcess,
              },
              'finish_reason': 'stop',
            },
          ],
          'usage': <String, dynamic>{
            'prompt_tokens': promptTokens,
            'completion_tokens': trace.tokenCount,
            'total_tokens': promptTokens + trace.tokenCount,
          },
          'paios_chat_id': resolvedChatKey,
          'paios_trace': trace.toJson(),
        },
      );
      return;
    }

    // SSE Streaming response (PAIOS Agent mode — strictly monotonic suffix deltas)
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
      String emittedSseText = '';
      String preparedChatKey = '';

      final trace = await _enqueueGeneration(
        () async {
          if (clientDisconnected) {
            return PaiosEvalTrace(
              prompt: lastUserMessage,
              sessionId: sessionId,
              chatKey: preparedChatKey,
              modelVersion: '',
              isDemoMode: engine.isDemoMode,
              isNanoV4: engine.isNanoV4Active,
            );
          }
          isActiveForThisRequest = true;
          try {
            final prepared = await _prepareSessionChat(
              sessionId: sessionId,
              resetSession: resetSession,
              priorTurns: priorTurns,
              systemMessages: systemMessages,
              isWebUiClient: isWebUiClient,
              initialUserMessage: lastUserMessage,
            );
            preparedChatKey = prepared.chatKey;
            return await engine.runLocalServerTurn(
              userPrompt: effectiveUserPrompt,
              sessionId: sessionId,
              chatKey: prepared.chatKey,
              isWebUiClient: isWebUiClient,
              isNewChat: prepared.isNewChat,
              imagePath: decodedImagePath,
              onEvent: (PaiosEvalEvent event) {
                try {
                  if (clientDisconnected) return;
                  switch (event.type) {
                    case PaiosEvalEventType.chunk:
                      final fullText = event.data['text']?.toString() ?? '';
                      if (fullText.isEmpty ||
                          _looksLikeInternalToolJson(fullText)) {
                        break;
                      }
                      if (fullText.length > emittedSseText.length &&
                          fullText.startsWith(emittedSseText)) {
                        final deltaText =
                            fullText.substring(emittedSseText.length);
                        emittedSseText = fullText;
                        if (deltaText.isNotEmpty) {
                          writeSseChunk(<String, dynamic>{'content': deltaText});
                        }
                      }
                      break;
                    case PaiosEvalEventType.thought:
                      final deltaThought =
                          event.data['delta']?.toString() ?? '';
                      if (deltaThought.isNotEmpty) {
                        writeSseChunk(
                          <String, dynamic>{'reasoning_content': deltaThought},
                        );
                      }
                      break;
                    case PaiosEvalEventType.status:
                      final statusText =
                          event.data['status']?.toString().trim() ?? '';
                      if (statusText.isNotEmpty) {
                        writeSseChunk(
                          <String, dynamic>{'paios_status': statusText},
                        );
                      }
                      break;
                    case PaiosEvalEventType.toolCall:
                      emittedSseText = '';
                      writeSseChunk(<String, dynamic>{
                        'paios_tool_call': <String, dynamic>{
                          'app': event.data['app']?.toString() ?? '',
                          'tool': event.data['tool']?.toString() ?? '',
                          'arguments': event.data['arguments'] is Map
                              ? event.data['arguments']
                              : const <String, dynamic>{},
                        },
                      });
                      break;
                    case PaiosEvalEventType.toolResult:
                      emittedSseText = '';
                      writeSseChunk(<String, dynamic>{
                        'paios_tool_result': <String, dynamic>{
                          'app': event.data['app']?.toString() ?? '',
                          'tool': event.data['tool']?.toString() ?? '',
                          'result': event.data['result'],
                        },
                      });
                      break;
                    default:
                      break;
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
      final resolvedChatKey =
          (trace.chatKey.isNotEmpty && trace.chatKey != '0')
              ? trace.chatKey
              : preparedChatKey;
      _recordTokensPerSec(trace.tokensPerSec);
      _emitStateChanged();

      if (clientDisconnected) return;

      if (ServerHttpHelpers.isBackgroundBlockedError(trace.error) ||
          (engine.isError &&
              ServerHttpHelpers.isBackgroundBlockedError(
                  trace.committedText))) {
        response.add(
          utf8.encode(
            'data: ${jsonEncode(ServerHttpHelpers.backgroundBlockedErrorPayload())}\n\n',
          ),
        );
        response.add(utf8.encode('data: [DONE]\n\n'));
        return;
      }
      if (trace.error != null && trace.error!.trim().isNotEmpty) {
        response.add(
          utf8.encode(
            'data: ${jsonEncode(ServerHttpHelpers.generationErrorPayload(trace.error!.trim()))}\n\n',
          ),
        );
        response.add(utf8.encode('data: [DONE]\n\n'));
        return;
      }
      if (trace.committedText.length > emittedSseText.length &&
          trace.committedText.startsWith(emittedSseText)) {
        final tail = trace.committedText.substring(emittedSseText.length);
        if (tail.isNotEmpty) {
          writeSseChunk(<String, dynamic>{'content': tail});
        }
      } else if (emittedSseText.isEmpty && trace.committedText.isNotEmpty) {
        writeSseChunk(<String, dynamic>{'content': trace.committedText});
      }
      final finalChunk = <String, dynamic>{
        'id': completionId,
        'object': 'chat.completion.chunk',
        'created': createdTs,
        'model': modelId,
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'index': 0,
            'delta': const <String, dynamic>{},
            'finish_reason': 'stop',
          },
        ],
        'paios_chat_id': resolvedChatKey,
        'paios_trace': trace.toJson(),
      };
      response.add(utf8.encode('data: ${jsonEncode(finalChunk)}\n\n'));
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
      await _deleteTempFile(decodedImagePath);
      try {
        await response.close();
      } catch (_) {}
    }
  }
}
