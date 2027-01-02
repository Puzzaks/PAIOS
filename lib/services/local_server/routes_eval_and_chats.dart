part of '../local_ai_server.dart';

/// Evaluation trace (`/paios/v1/eval`), chat history/image API, and bundled Web UI
/// static asset routes for `PaiosLocalAiServer`.
extension _RoutesEvalAndChats on PaiosLocalAiServer {
  /// Handles `POST /paios/v1/eval` in either JSON trace or live SSE event-stream mode,
  /// cancelling generation if the SSE client disconnects mid-turn.
  Future<void> _handleEval(
    HttpRequest request, {
    required String endpoint,
    required String clientLabel,
  }) async {
    final body = await _readJsonBody(request);
    final String promptText = body['prompt']?.toString() ?? '';
    final String? rawSessionId = body['session_id']?.toString().trim();
    final bool hasExplicitSession =
        rawSessionId != null && rawSessionId.isNotEmpty;
    final String sessionId =
        hasExplicitSession ? rawSessionId : PaiosLocalAiServer.defaultSessionId;
    final bool resetSession =
        body['reset_session'] == true || !hasExplicitSession;
    final bool streamEvents = body['stream_events'] == true;

    if (!streamEvents) {
      final trace = await _enqueueGeneration(
        () async {
          final prepared = await _prepareSessionChat(
            sessionId: sessionId,
            resetSession: resetSession,
          );
          return await engine.runLocalServerTurn(
            userPrompt: promptText,
            sessionId: sessionId,
            chatKey: prepared.chatKey,
          );
        },
        endpoint: endpoint,
        clientLabel: clientLabel,
      );
      _recordTokensPerSec(trace.tokensPerSec);
      _emitStateChanged();
      final payload = trace.toJson();
      if (trace.error != null && trace.error!.isNotEmpty) {
        payload['error'] = trace.error;
      }
      await _sendJson(request, HttpStatus.ok, payload);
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

    try {
      final trace = await _enqueueGeneration(
        () async {
          if (clientDisconnected) {
            return PaiosEvalTrace(
              prompt: promptText,
              sessionId: sessionId,
              chatKey: '',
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
            );
            return await engine.runLocalServerTurn(
              userPrompt: promptText,
              sessionId: sessionId,
              chatKey: prepared.chatKey,
              onEvent: (PaiosEvalEvent event) {
                try {
                  if (clientDisconnected) return;
                  response.add(
                    utf8.encode(
                      'event: ${event.sseEventName}\ndata: ${jsonEncode(event.data)}\n\n',
                    ),
                  );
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
      _recordTokensPerSec(trace.tokensPerSec);
      _emitStateChanged();

      if (clientDisconnected) return;

      if (trace.error != null && trace.error!.isNotEmpty) {
        response.add(
          utf8.encode(
            'event: error\ndata: ${jsonEncode(<String, dynamic>{'error': trace.error})}\n\n',
          ),
        );
      }
      response.add(utf8.encode('data: [DONE]\n\n'));
    } catch (e) {
      if (!clientDisconnected) {
        try {
          response.add(
            utf8.encode(
              'event: error\ndata: ${jsonEncode(<String, dynamic>{'error': e.toString()})}\n\n',
            ),
          );
          response.add(utf8.encode('data: [DONE]\n\n'));
        } catch (_) {}
      }
    } finally {
      streamCompletedNormally = true;
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Map<String, dynamic> _buildChatMetadata(
    String chatId,
    Map<dynamic, dynamic> raw,
  ) {
    return <String, dynamic>{
      'id': chatId,
      'name': raw['name']?.toString() ?? '',
      'tokens': raw['tokens'] ?? '0',
      'messageCount': raw['messageCount'] is num
          ? (raw['messageCount'] as num).toInt()
          : int.tryParse(raw['messageCount']?.toString() ?? '') ?? 0,
      'pinned': raw['pinned'] == true,
      'isArchived': raw['isArchived'] == true,
      'promptId': raw['promptId']?.toString() ?? '',
      'created': raw['created']?.toString() ?? '',
      'updated': raw['updated']?.toString() ?? '',
    };
  }

  /// Handles `GET /paios/v1/chats`, returning pinned-first, newest-first chat metadata.
  Future<void> _handleChatsList(HttpRequest request) async {
    final list = <Map<String, dynamic>>[];
    for (final entry in engine.chatData.chats.entries) {
      final key = entry.key.toString();
      if (key == '0' || key == 'testing') continue;
      if (entry.value is! Map) continue;
      list.add(_buildChatMetadata(key, entry.value as Map<dynamic, dynamic>));
    }

    list.sort((a, b) {
      final aPinned = a['pinned'] == true;
      final bPinned = b['pinned'] == true;
      if (aPinned != bPinned) return aPinned ? -1 : 1;

      final aUpdatedStr = a['updated']?.toString() ?? '';
      final bUpdatedStr = b['updated']?.toString() ?? '';
      final aUpdatedNum = int.tryParse(aUpdatedStr);
      final bUpdatedNum = int.tryParse(bUpdatedStr);
      if (aUpdatedNum != null && bUpdatedNum != null) {
        return bUpdatedNum.compareTo(aUpdatedNum);
      }
      return bUpdatedStr.compareTo(aUpdatedStr);
    });

    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{'chats': list},
    );
  }

  List<dynamic> _decodeChatHistory(Map<dynamic, dynamic> rawChat) {
    final rawHistory = rawChat['history'];
    if (rawHistory is String && rawHistory.trim().isNotEmpty) {
      try {
        final parsed = jsonDecode(rawHistory);
        if (parsed is List) {
          return parsed;
        }
      } catch (_) {}
    } else if (rawHistory is List) {
      return rawHistory;
    }
    return <dynamic>[];
  }

  /// Handles `GET /paios/v1/chats/<id>`, attaching `/image/<idx>` URLs for existing files.
  Future<void> _handleChatDetail(HttpRequest request, String chatId) async {
    final raw = engine.chatData.chats[chatId];
    if (raw is! Map) {
      await _sendJson(
        request,
        HttpStatus.notFound,
        <String, dynamic>{
          'error': <String, dynamic>{
            'message': 'Chat not found: $chatId',
            'type': 'not_found_error',
          },
        },
      );
      return;
    }

    final decodedHistory = _decodeChatHistory(raw);
    final encodedChatId = Uri.encodeComponent(chatId);
    final responseHistory = <dynamic>[];
    for (int i = 0; i < decodedHistory.length; i++) {
      final item = decodedHistory[i];
      if (item is Map) {
        final msgCopy = Map<String, dynamic>.from(item);
        final imagePath = msgCopy['imagePath'];
        if (imagePath is String &&
            imagePath.trim().isNotEmpty &&
            File(imagePath).existsSync()) {
          msgCopy['imageUrl'] = '/paios/v1/chats/$encodedChatId/image/$i';
        }
        responseHistory.add(msgCopy);
      } else {
        responseHistory.add(item);
      }
    }

    final metadata = _buildChatMetadata(chatId, raw);
    metadata['history'] = responseHistory;

    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{'chat': metadata},
    );
  }

  /// Handles `GET /paios/v1/chats/<id>/image/<idx>`, streaming the attached image file.
  Future<void> _handleChatImage(
    HttpRequest request,
    String chatId,
    String rawIndex,
  ) async {
    Future<void> sendNotFound(String message) => _sendJson(
          request,
          HttpStatus.notFound,
          <String, dynamic>{
            'error': <String, dynamic>{
              'message': message,
              'type': 'not_found_error',
            },
          },
        );

    final msgIndex = int.tryParse(rawIndex);
    final raw = engine.chatData.chats[chatId];
    if (msgIndex == null || msgIndex < 0 || raw is! Map) {
      await sendNotFound('Chat image not found');
      return;
    }

    final history = _decodeChatHistory(raw);
    if (msgIndex >= history.length) {
      await sendNotFound('Chat image index out of range');
      return;
    }

    final msg = history[msgIndex];
    if (msg is! Map) {
      await sendNotFound('Chat image not found');
      return;
    }

    final imagePath = msg['imagePath'];
    if (imagePath is! String || imagePath.trim().isEmpty) {
      await sendNotFound('Message has no attached image');
      return;
    }

    final file = File(imagePath);
    if (!file.existsSync()) {
      await sendNotFound('Attached image file not found');
      return;
    }

    final lower = imagePath.toLowerCase();
    final contentType = lower.endsWith('.png')
        ? 'image/png'
        : lower.endsWith('.webp')
            ? 'image/webp'
            : 'image/jpeg';

    final response = request.response;
    _applyCorsHeaders(request);
    response.statusCode = HttpStatus.ok;
    response.headers.set(HttpHeaders.contentTypeHeader, contentType);
    await response.addStream(file.openRead());
    await response.close();
  }

  /// Serves bundled `assets/web_ui/` files while rejecting `..` path-traversal attempts.
  Future<bool> _handleStaticWebUi(
    HttpRequest request,
    String normalizedPath,
  ) async {
    if (!_webUiEnabled) {
      return false;
    }

    final decodedPath = Uri.decodeComponent(normalizedPath);
    if (normalizedPath.contains('..') ||
        decodedPath.contains('..') ||
        request.uri.path.contains('..')) {
      await _sendJson(
        request,
        HttpStatus.badRequest,
        <String, dynamic>{
          'error': <String, dynamic>{
            'message': 'Invalid path',
            'type': 'invalid_request_error',
          },
        },
      );
      return true;
    }

    final relPath = (decodedPath == '/' || decodedPath.isEmpty)
        ? 'index.html'
        : decodedPath.replaceFirst(RegExp(r'^/+'), '');
    final assetKey = 'assets/web_ui/$relPath';

    try {
      final data = await rootBundle.load(assetKey);
      final bytes =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final response = request.response;
      _applyCorsHeaders(request);
      response.statusCode = HttpStatus.ok;
      response.headers.set(
        HttpHeaders.contentTypeHeader,
        ServerHttpHelpers.contentTypeForPath(assetKey),
      );
      if (relPath == 'index.html') {
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      }
      response.add(bytes);
      await response.close();
      return true;
    } catch (_) {
      if (normalizedPath == '/' || normalizedPath == '/index.html') {
        final response = request.response;
        _applyCorsHeaders(request);
        response.statusCode = HttpStatus.ok;
        response.headers.set(
          HttpHeaders.contentTypeHeader,
          'text/html; charset=utf-8',
        );
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        final fallbackHtml =
            '<!DOCTYPE html>'
            '<html lang="en">'
            '<head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width,initial-scale=1">'
            '<title>PAIOS Local AI Server</title></head>'
            '<body style="font-family:system-ui,sans-serif;max-width:640px;margin:2rem auto;padding:0 1rem;">'
            '<h1>PAIOS Local AI Server</h1>'
            '<p>Server is running on port $port.</p>'
            '<ul>'
            '<li><a href="/health">/health</a></li>'
            '<li><a href="/v1/models">/v1/models</a></li>'
            '</ul>'
            '</body></html>';
        response.write(fallbackHtml);
        await response.close();
        return true;
      }
      return false;
    }
  }
}
