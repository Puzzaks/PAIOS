part of '../remote_paios_controller.dart';

/// Remote `/v1/chat/completions` streaming runner, SSE delta/tool-event
/// reducer, and host cancellation for `RemotePaiosController`.
extension _RemoteStreamRunner on RemotePaiosController {
  // ---------------------------------------------------------------------------
  // Sending & Streaming (/v1/chat/completions)
  // ---------------------------------------------------------------------------

  String? _extractPaiosChatId(Map<dynamic, dynamic> decoded) {
    final raw =
        decoded['paios_chat_id'] ?? decoded['chat_id'] ?? decoded['chatKey'];
    if (raw == null) return null;
    final trimmed = raw.toString().trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  void _clearTransientSubAgentStatus() {
    if (_status.startsWith('Routing ') ||
        _status.startsWith('Calling ') ||
        _status.startsWith('Distilling ')) {
      _status = '';
    }
  }

  /// Parses a single OpenAI/PAIOS SSE JSON payload, updating live text,
  /// thoughts, inline tool-call/result pills, resolved chat ID, and trace stats.
  void _applySsePayload(
    String jsonStr, {
    required Stopwatch stopwatch,
    required bool Function() isViewingRequestChat,
    required void Function(String resolvedChatId) onResolvedChatId,
    required int Function() incrementTokenChunks,
    bool isFinal = false,
  }) {
    try {
      final decoded = jsonDecode(jsonStr);
      if (decoded is! Map) return;
      if (decoded['error'] != null) {
        final errObj = decoded['error'];
        String errMsg = 'Request failed';
        if (errObj is Map &&
            errObj['message'] != null &&
            errObj['message'].toString().trim().isNotEmpty) {
          errMsg = errObj['message'].toString().trim();
        } else if (errObj.toString().trim().isNotEmpty) {
          errMsg = errObj.toString().trim();
        }
        throw _RemoteApiException(errMsg);
      }

      final id = _extractPaiosChatId(decoded);
      if (id != null && id.isNotEmpty) {
        onResolvedChatId(id);
      }

      final choices = decoded['choices'];
      String contentChunk = '';
      String reasoningChunk = '';
      bool mutated = false;

      if (choices is List && choices.isNotEmpty) {
        final first = choices.first;
        if (first is Map) {
          final delta = first['delta'];
          final message = first['message'];

          if (delta is Map) {
            final statusRaw = delta['paios_status'];
            if (statusRaw is String &&
                statusRaw.trim().isNotEmpty &&
                isViewingRequestChat()) {
              _status = statusRaw.trim();
              mutated = true;
            }

            final toolCallRaw = delta['paios_tool_call'];
            if (toolCallRaw != null && isViewingRequestChat()) {
              if (_isLoading) {
                _isLoading = false;
              }
              // Discard any stray pre-tool-call stream draft (e.g. a leading `{`)
              // so it does not linger as a ghost AI bubble beside the tool pill.
              _responseText = '';
              _rawStreamContentBuffer = '';
              final toolCallJson =
                  toolCallRaw is String ? toolCallRaw : jsonEncode(toolCallRaw);
              final isDuplicate = _context.isNotEmpty &&
                  _context.last is Map &&
                  _context.last['user'] == 'Gemini' &&
                  _context.last['message'] == toolCallJson;
              if (!isDuplicate) {
                _context = List<dynamic>.from(_context)
                  ..add(<String, dynamic>{
                    'user': 'Gemini',
                    'message': toolCallJson,
                    'time': DateTime.now().millisecondsSinceEpoch,
                    'author': _assistantAuthorLabel,
                  });
                _contextSize = _context.length;
              }
              mutated = true;
            }

            final toolResultRaw = delta['paios_tool_result'];
            if (toolResultRaw != null && isViewingRequestChat()) {
              if (_isLoading) {
                _isLoading = false;
              }
              final resultJson = toolResultRaw is String
                  ? toolResultRaw
                  : jsonEncode(toolResultRaw);
              _context = List<dynamic>.from(_context)
                ..add(<String, dynamic>{
                  'user': 'System',
                  'message': '[TOOL RESULT: $resultJson]',
                  'time': DateTime.now().millisecondsSinceEpoch,
                });
              _contextSize = _context.length;
              _clearTransientSubAgentStatus();
              mutated = true;
            }

            if (delta['content'] != null) {
              contentChunk = delta['content'].toString();
            }
            if (delta['reasoning_content'] != null) {
              reasoningChunk = delta['reasoning_content'].toString();
            } else if (delta['thought'] != null) {
              reasoningChunk = delta['thought'].toString();
            }
          } else if (message is Map) {
            if (message['content'] != null) {
              contentChunk = message['content'].toString();
            }
            if (message['reasoning_content'] != null) {
              reasoningChunk = message['reasoning_content'].toString();
            } else if (message['thought'] != null) {
              reasoningChunk = message['thought'].toString();
            }
          }
        }
      }

      if ((contentChunk.isNotEmpty || reasoningChunk.isNotEmpty) &&
          isViewingRequestChat()) {
        if (_isLoading) {
          _isLoading = false;
        }
        if (contentChunk.isNotEmpty) {
          _clearTransientSubAgentStatus();
          _rawStreamContentBuffer += contentChunk;
          final chunks = incrementTokenChunks();
          _responseTokenCount = chunks;
        }
        if (reasoningChunk.isNotEmpty) {
          _explicitReasoningBuffer += reasoningChunk;
        }
        final split = splitThinkTags(
          _rawStreamContentBuffer,
          isFinal: isFinal,
        );
        _responseText = split.answer;
        final inlineThought = split.thought;
        if (_explicitReasoningBuffer.isNotEmpty && inlineThought.isNotEmpty) {
          _currentThoughtChunk = '$_explicitReasoningBuffer\n$inlineThought';
        } else if (_explicitReasoningBuffer.isNotEmpty) {
          _currentThoughtChunk = _explicitReasoningBuffer;
        } else {
          _currentThoughtChunk = inlineThought;
        }
        _responseGenerationTimeMs = stopwatch.elapsedMilliseconds;
        mutated = true;
      }

      final rawTrace = decoded['paios_trace'];
      if (rawTrace is Map && isViewingRequestChat()) {
        final int? ttftMs = (rawTrace['ttft_ms'] as num?)?.toInt();
        final double? tokPerSec =
            (rawTrace['tokens_per_sec'] as num?)?.toDouble();
        final int? tokenCount = (rawTrace['token_count'] as num?)?.toInt();
        final int? totalMs = (rawTrace['total_ms'] as num?)?.toInt();

        if (tokenCount != null && tokenCount > 0) {
          _responseTokenCount = tokenCount;
        }
        if (totalMs != null && totalMs >= 0) {
          _responseGenerationTimeMs = totalMs;
        }

        if (ttftMs != null || tokPerSec != null || tokenCount != null) {
          final String committedText = _responseText.isNotEmpty
              ? _responseText
              : (rawTrace['committed_text']?.toString() ?? '');
          if (committedText.trim().isNotEmpty ||
              _currentThoughtChunk.trim().isNotEmpty) {
            final nextContext = List<dynamic>.from(_context);
            final bool matchesLast = nextContext.isNotEmpty &&
                nextContext.last is Map &&
                ((nextContext.last as Map)['user'] == 'Gemini' ||
                    (nextContext.last as Map)['user'] == 'Model') &&
                (nextContext.last as Map)['message']?.toString() ==
                    committedText;
            if (matchesLast) {
              final updated = Map<String, dynamic>.from(
                nextContext.last as Map,
              );
              if (ttftMs != null) updated['ttftMs'] = ttftMs;
              if (tokPerSec != null) updated['tokPerSec'] = tokPerSec;
              if (tokenCount != null) updated['tokenCount'] = tokenCount;
              nextContext[nextContext.length - 1] = updated;
            } else {
              nextContext.add(<String, dynamic>{
                'user': 'Gemini',
                'message': committedText,
                'time': (_streamingMessageTime ?? DateTime.now())
                    .millisecondsSinceEpoch,
                'author': _assistantAuthorLabel,
                if (_currentThoughtChunk.trim().isNotEmpty)
                  'thoughtProcess': _currentThoughtChunk.trim(),
                if (ttftMs != null) 'ttftMs': ttftMs,
                if (tokPerSec != null) 'tokPerSec': tokPerSec,
                if (tokenCount != null) 'tokenCount': tokenCount,
              });
            }
            _context = nextContext;
            _contextSize = _context.length;
            mutated = true;
          }
        }
      }

      if (mutated) {
        _safeNotify();
        scrollChatlog(const Duration(milliseconds: 100));
      }
    } on _RemoteApiException {
      rethrow;
    } catch (_) {
      // Ignore malformed/partial SSE keep-alive lines.
    }
  }

  /// Sends the current prompt (and optional base64 image) to
  /// `POST /v1/chat/completions` with `stream: true`, streaming deltas into
  /// `_context` and reloading canonical host chat history on completion.
  Future<void> _generateStreamImpl() async {
    final text = _prompt.text.trim();
    if ((text.isEmpty && _pendingImageBytes == null) || _isGenerating) return;

    final effectivePrompt = text.isNotEmpty ? text : 'Describe this image';
    final attachedBytes = _pendingImageBytes;
    final attachedName = _pendingImageName;
    _pendingImageBytes = null;
    _pendingImageName = null;

    _prompt.clear();
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;

    // Build OpenAI-compatible message history from current context + new prompt
    // before appending the user message to _context.
    final payloadMessages = <Map<String, dynamic>>[];
    for (final item in _context) {
      if (item is! Map) continue;
      final userField = (item['user'] ?? item['role'] ?? '').toString().trim();
      final isUser =
          userField == 'User' || userField.toLowerCase() == 'user';
      final content = (item['message'] ?? item['content'] ?? '').toString();
      if (content.trim().isEmpty) continue;
      payloadMessages.add(<String, dynamic>{
        'role': isUser ? 'user' : 'assistant',
        'content': content,
      });
    }
    if (attachedBytes != null) {
      String mime = 'image/jpeg';
      final lowerName = (attachedName ?? '').toLowerCase();
      if (lowerName.endsWith('.png')) {
        mime = 'image/png';
      } else if (lowerName.endsWith('.webp')) {
        mime = 'image/webp';
      } else if (lowerName.endsWith('.gif')) {
        mime = 'image/gif';
      } else if (lowerName.endsWith('.jpg') || lowerName.endsWith('.jpeg')) {
        mime = 'image/jpeg';
      }
      final dataUri = 'data:$mime;base64,${base64Encode(attachedBytes)}';
      payloadMessages.add(<String, dynamic>{
        'role': 'user',
        'content': <Map<String, dynamic>>[
          <String, dynamic>{'type': 'text', 'text': effectivePrompt},
          <String, dynamic>{
            'type': 'image_url',
            'image_url': <String, dynamic>{'url': dataUri},
          },
        ],
      });
    } else {
      payloadMessages.add(<String, dynamic>{
        'role': 'user',
        'content': effectivePrompt,
      });
    }

    // Immediately create a placeholder chat if starting from the empty state
    // so the sidebar and ChatPage transition out of the mock empty view at once.
    String? tempId;
    if (_currentChat == '0') {
      tempId = 'web_$nowMs';
      _currentChat = tempId;
      _chats[tempId] = <String, dynamic>{
        'id': tempId,
        'name': effectivePrompt,
        'tokens': '0',
        'messageCount': 1,
        'pinned': false,
        'isArchived': false,
        'promptId': 'default',
        'created': nowMs,
        'updated': nowMs,
        'history': '[]',
      };
    }

    // Append user message directly into _context and leave _lastPrompt empty
    // to prevent duplicate user bubbles during streaming.
    _context = List<dynamic>.from(_context)
      ..add(<String, dynamic>{
        'user': 'User',
        'message': effectivePrompt,
        'time': nowMs,
      });
    _contextSize = _context.length;

    final String requestChatId = _currentChat;
    String activeRequestChatId = requestChatId;
    bool isViewingRequestChat() => _currentChat == activeRequestChatId;

    _isGenerating = true;
    _isLoading = true;
    _isError = false;
    _status = '';
    _lastPrompt = '';
    _streamingUserMessageTime = now;
    _streamingMessageTime = now;
    _responseText = '';
    _currentThoughtChunk = '';
    _rawStreamContentBuffer = '';
    _explicitReasoningBuffer = '';
    _responseGenerationTimeMs = 0;
    _responseTokenCount = 0;
    _safeNotify();

    scrollChatlog(const Duration(milliseconds: 120));

    final int streamGen = ++_activeStreamGen;
    StreamHttpResponse? streamResp;
    final stopwatch = Stopwatch()..start();
    String? capturedChatId;
    int tokenChunks = 0;

    void handleResolvedChatId(String resolvedChatId) {
      capturedChatId = resolvedChatId;
      if (resolvedChatId == activeRequestChatId) return;
      final previousTempId = tempId;
      if (previousTempId != null && resolvedChatId != previousTempId) {
        final tempEntry = _chats.remove(previousTempId);
        if (tempEntry != null && !_chats.containsKey(resolvedChatId)) {
          _chats[resolvedChatId] = <String, dynamic>{
            ...tempEntry,
            'id': resolvedChatId,
          };
        }
        tempId = null;
      }
      final viewing = isViewingRequestChat();
      activeRequestChatId = resolvedChatId;
      if (viewing) {
        _currentChat = resolvedChatId;
      }
      _safeNotify();
    }

    try {
      streamResp = await openStreamingRequest(
        method: 'POST',
        url: '$_remoteBaseUrl/v1/chat/completions',
        headers: <String, String>{
          ..._requestHeaders,
          'Content-Type': 'application/json',
          'Accept': 'text/event-stream, application/json',
        },
        body: jsonEncode(<String, dynamic>{
          'model': 'paios-local',
          'messages': payloadMessages,
          'session_id': requestChatId,
          'stream': true,
        }),
      );

      if (_isDisposed || streamGen != _activeStreamGen) {
        streamResp.abort();
        return;
      }
      _activeStreamResponse = streamResp;

      if (streamResp.statusCode == 401) {
        _handleUnauthorized();
        throw const _RemoteApiException('Session expired. Please pair again.');
      }

      if (streamResp.statusCode < 200 || streamResp.statusCode >= 300) {
        final errBody = await streamResp.textStream.join();
        String errText = 'HTTP ${streamResp.statusCode}';
        try {
          final errJson = jsonDecode(errBody);
          if (errJson is Map) {
            final errObj = errJson['error'];
            if (errObj is Map &&
                errObj['message'] != null &&
                errObj['message'].toString().trim().isNotEmpty) {
              errText = errObj['message'].toString().trim();
            } else if (errObj is String && errObj.trim().isNotEmpty) {
              errText = errObj.trim();
            } else if (errJson['message'] != null &&
                errJson['message'].toString().trim().isNotEmpty) {
              errText = errJson['message'].toString().trim();
            } else if (errBody.trim().isNotEmpty) {
              errText = '$errText: ${errBody.trim()}';
            }
          } else if (errBody.trim().isNotEmpty) {
            errText = '$errText: ${errBody.trim()}';
          }
        } catch (_) {
          if (errBody.trim().isNotEmpty) {
            errText = '$errText: ${errBody.trim()}';
          }
        }
        throw _RemoteApiException(errText);
      }

      final rawBuffer = StringBuffer();
      bool sawSseData = false;

      await for (final line
          in streamResp.textStream.transform(const LineSplitter())) {
        if (_isDisposed || streamGen != _activeStreamGen) break;
        rawBuffer.writeln(line);
        final trimmed = line.trim();
        if (trimmed.isEmpty || !trimmed.startsWith('data:')) continue;

        sawSseData = true;
        final dataPayload = trimmed.substring(5).trim();
        if (dataPayload == '[DONE]') {
          break;
        }
        _applySsePayload(
          dataPayload,
          stopwatch: stopwatch,
          isViewingRequestChat: isViewingRequestChat,
          onResolvedChatId: handleResolvedChatId,
          incrementTokenChunks: () => ++tokenChunks,
        );
      }

      if (!sawSseData && rawBuffer.toString().trim().isNotEmpty) {
        _applySsePayload(
          rawBuffer.toString().trim(),
          stopwatch: stopwatch,
          isViewingRequestChat: isViewingRequestChat,
          onResolvedChatId: handleResolvedChatId,
          incrementTokenChunks: () => ++tokenChunks,
          isFinal: true,
        );
      }

      stopwatch.stop();
      _cumulativeGenerationMs += stopwatch.elapsedMilliseconds;
      _cumulativeTokenCount += tokenChunks;

      if (_isDisposed) return;

      final wasCancelled = streamGen != _activeStreamGen;
      if (capturedChatId != null && capturedChatId!.isNotEmpty) {
        handleResolvedChatId(capturedChatId!);
      }

      if (!wasCancelled && isViewingRequestChat()) {
        _isGenerating = false;
        _isLoading = false;
        _status = '';
        _safeNotify();
      }

      if (!wasCancelled) {
        if (isViewingRequestChat() && _currentChat != '0') {
          await _loadChatDetail(_currentChat, scrollToEnd: true);
        }
        unawaited(fetchChats());
        unawaited(_fetchHealth());
      }
    } catch (e) {
      stopwatch.stop();
      if (_isDisposed) return;
      final wasCancelled = streamGen != _activeStreamGen;
      if (!wasCancelled && isViewingRequestChat()) {
        _isGenerating = false;
        _isLoading = false;
        final errorMessage = e is _RemoteApiException
            ? e.message
            : e.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
        _isError = true;
        _status = errorMessage;
        _lastPrompt = '';
        _responseText = '';
        _currentThoughtChunk = '';
        _rawStreamContentBuffer = '';
        _explicitReasoningBuffer = '';
        _streamingUserMessageTime = null;
        _streamingMessageTime = null;
        _safeNotify();
      }
    } finally {
      if (streamGen == _activeStreamGen) {
        _activeStreamResponse = null;
        if (isViewingRequestChat()) {
          _isGenerating = false;
          _isLoading = false;
          if (!_isError) {
            _status = '';
          }
          _lastPrompt = '';
          _responseText = '';
          _currentThoughtChunk = '';
          _rawStreamContentBuffer = '';
          _explicitReasoningBuffer = '';
          _streamingUserMessageTime = null;
          _streamingMessageTime = null;
          _safeNotify();
        } else {
          _clearTransientSubAgentStatus();
        }
      }
      streamResp?.abort();
    }
  }

  /// Aborts the local HTTP stream and posts `action: 'cancel'` to
  /// `/paios/v1/control` so the host halts active generation.
  Future<void> _cancelGenerationImpl() async {
    _activeStreamGen++;
    final resp = _activeStreamResponse;
    _activeStreamResponse = null;
    resp?.abort();
    _isGenerating = false;
    _isLoading = false;
    _status = '';
    _lastPrompt = '';
    _responseText = '';
    _currentThoughtChunk = '';
    _rawStreamContentBuffer = '';
    _explicitReasoningBuffer = '';
    _streamingUserMessageTime = null;
    _streamingMessageTime = null;
    _safeNotify();
    try {
      final resp = await http
          .post(
            Uri.parse('$_remoteBaseUrl/paios/v1/control'),
            headers: <String, String>{
              ..._requestHeaders,
              'Content-Type': 'application/json',
            },
            body: jsonEncode(const <String, dynamic>{'action': 'cancel'}),
          )
          .timeout(const Duration(seconds: 2));
      if (resp.statusCode == 401) {
        _handleUnauthorized();
      }
    } catch (_) {}
  }
}

/// Exception carrying a user-facing error message from the remote PAIOS API.
class _RemoteApiException implements Exception {
  final String message;
  const _RemoteApiException(this.message);

  @override
  String toString() => message;
}
