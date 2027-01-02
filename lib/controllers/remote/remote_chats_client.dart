part of '../remote_paios_controller.dart';

/// Remote chat list polling, history decoding, and active-chat selection for
/// `RemotePaiosController`.
extension _RemoteChatsClient on RemotePaiosController {
  // ---------------------------------------------------------------------------
  // Chat List & Selection
  // ---------------------------------------------------------------------------

  /// Fetches chat summaries from `GET /paios/v1/chats`, preserving any locally
  /// cached history strings for unchanged chat IDs.
  Future<void> _fetchChatsImpl() async {
    if (_isChatsPollInFlight) return;
    _isChatsPollInFlight = true;
    try {
      final resp = await http
          .get(
            Uri.parse('$_remoteBaseUrl/paios/v1/chats'),
            headers: _requestHeaders,
          )
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode == 401) {
        _handleUnauthorized();
        return;
      }
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        dynamic rawList;
        if (decoded is List) {
          rawList = decoded;
        } else if (decoded is Map) {
          rawList = decoded['chats'] ?? decoded['data'] ?? decoded['items'];
        }
        if (rawList is List) {
          final updatedMap = <String, Map<String, dynamic>>{};
          for (final entry in rawList) {
            if (entry is! Map) continue;
            final map = Map<String, dynamic>.from(entry);
            final id = (map['id'] ?? map['key'] ?? map['chatKey'] ?? '')
                .toString()
                .trim();
            if (id.isEmpty || id == '0' || id == 'testing') continue;

            final rawName =
                (map['name'] ?? map['title'] ?? 'Untitled Chat').toString().trim();
            final count = (map['messageCount'] as num?)?.toInt() ??
                (map['count'] as num?)?.toInt() ??
                0;
            final created = (map['created'] ?? '').toString().trim();
            final updated =
                (map['updated'] ?? map['created'] ?? '').toString().trim();
            final existingHistory = _chats[id]?['history'];

            updatedMap[id] = <String, dynamic>{
              'id': id,
              'name': rawName.isEmpty ? 'Untitled Chat' : rawName,
              'tokens': (map['tokens'] ?? '0').toString(),
              'messageCount': count,
              'pinned': map['pinned'] == true,
              'isArchived': map['isArchived'] == true,
              'promptId': (map['promptId'] ?? '').toString(),
              'created': created,
              'updated': updated,
              'history': existingHistory ?? '[]',
            };
          }

          _chats
            ..clear()
            ..addAll(updatedMap);
          _safeNotify();
        }
      }
    } catch (_) {
    } finally {
      _isChatsPollInFlight = false;
    }
  }

  /// Normalizes a raw host history payload (JSON string or list) into message
  /// maps, splitting inline `<think>` tags into `thoughtProcess` on model turns.
  List<Map<String, dynamic>> _decodeHistoryList(dynamic rawHistory) {
    dynamic candidate = rawHistory;
    if (rawHistory is String && rawHistory.trim().isNotEmpty) {
      try {
        candidate = jsonDecode(rawHistory);
      } catch (_) {
        return <Map<String, dynamic>>[];
      }
    }
    if (candidate is! List) return <Map<String, dynamic>>[];

    final result = <Map<String, dynamic>>[];
    for (final item in candidate) {
      if (item is! Map) continue;
      final copy = Map<String, dynamic>.from(item);
      final userField = (copy['user'] ?? copy['role'] ?? '').toString().trim();
      final isUser =
          userField == 'User' || userField.toLowerCase() == 'user';
      copy['user'] = isUser
          ? 'User'
          : (userField.isEmpty ? 'Model' : userField);
      final rawMessage = (copy['message'] ?? copy['content'] ?? '').toString();
      if (copy['time'] == null && copy['timestamp'] != null) {
        copy['time'] = copy['timestamp'];
      }
      if (copy['author'] == null || copy['author'].toString().trim().isEmpty) {
        copy['author'] = isUser ? 'User' : _assistantAuthorLabel;
      }
      final thought = copy['thoughtProcess'] ??
          copy['thoughts'] ??
          copy['reasoning_content'] ??
          copy['thought'];
      if (thought != null && thought.toString().trim().isNotEmpty) {
        copy['thoughtProcess'] = thought.toString();
      }
      if (!isUser && rawMessage.isNotEmpty) {
        final split = splitThinkTags(rawMessage, isFinal: true);
        copy['message'] = split.answer;
        if (split.thought.trim().isNotEmpty) {
          final existingThought =
              (copy['thoughtProcess'] ?? '').toString().trim();
          if (existingThought.isEmpty) {
            copy['thoughtProcess'] = split.thought.trim();
          }
        }
      } else {
        copy['message'] = rawMessage;
      }
      final imageUrl = copy['imageUrl'] ?? copy['image_url'];
      if (imageUrl != null && imageUrl.toString().trim().isNotEmpty) {
        copy['imageUrl'] = imageUrl.toString().trim();
      }
      result.add(copy);
    }
    return result;
  }

  /// Switches to `chatId` (cancelling any active stream) and loads its detail.
  Future<void> _selectChatImpl(String chatId) async {
    if (_isGenerating) {
      await cancelGeneration();
    }
    _currentChat = chatId;
    _isError = false;
    _isLoading = false;
    _isGenerating = false;
    _lastPrompt = '';
    _responseText = '';
    _currentThoughtChunk = '';
    _rawStreamContentBuffer = '';
    _explicitReasoningBuffer = '';
    _streamingMessageTime = null;
    _streamingUserMessageTime = null;
    _context = <dynamic>[];
    _contextSize = 0;
    _safeNotify();

    await _loadChatDetail(chatId, scrollToEnd: true);
  }

  /// Coalesces silent refreshes for `chatId` triggered by SSE `chat_updated`
  /// events so overlapping HTTP requests queue instead of racing.
  Future<void> _refreshActiveChatSilently(String chatId) async {
    if (_isGenerating || _currentChat != chatId) return;
    if (_isSyncingActiveChat) {
      _pendingSilentRefreshChatId = chatId;
      return;
    }
    _isSyncingActiveChat = true;
    try {
      await _loadChatDetail(chatId, scrollToEnd: false);
    } finally {
      _isSyncingActiveChat = false;
      final pending = _pendingSilentRefreshChatId;
      _pendingSilentRefreshChatId = null;
      if (pending != null &&
          !_isDisposed &&
          !_isGenerating &&
          _currentChat == pending) {
        unawaited(_refreshActiveChatSilently(pending));
      }
    }
  }

  /// Fetches full message history for `chatId` (`GET /paios/v1/chats/:id`) and
  /// updates `_context` and `_chats` if `chatId` is still selected.
  Future<void> _loadChatDetail(
    String chatId, {
    required bool scrollToEnd,
  }) async {
    try {
      final encodedId = Uri.encodeComponent(chatId);
      final resp = await http
          .get(
            Uri.parse('$_remoteBaseUrl/paios/v1/chats/$encodedId'),
            headers: _requestHeaders,
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode == 401) {
        _handleUnauthorized();
        return;
      }
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          final chatObj = map['chat'] is Map
              ? Map<String, dynamic>.from(map['chat'] as Map)
              : map;
          final rawHistory =
              chatObj['history'] ?? map['history'] ?? map['messages'];
          final parsedHistory = _decodeHistoryList(rawHistory);

          if (_isDisposed || _currentChat != chatId) return;

          final previousCount = _context.length;
          _context = parsedHistory;
          _contextSize = parsedHistory.length;

          final existing = _chats[chatId];
          _chats[chatId] = <String, dynamic>{
            'id': chatId,
            'name': (chatObj['name'] ??
                    chatObj['title'] ??
                    existing?['name'] ??
                    'Untitled Chat')
                .toString()
                .trim(),
            'tokens': (chatObj['tokens'] ?? existing?['tokens'] ?? '0')
                .toString(),
            'messageCount': (chatObj['messageCount'] as num?)?.toInt() ??
                parsedHistory.length,
            'pinned': chatObj['pinned'] == true || existing?['pinned'] == true,
            'isArchived': chatObj['isArchived'] == true ||
                existing?['isArchived'] == true,
            'promptId':
                (chatObj['promptId'] ?? existing?['promptId'] ?? '').toString(),
            'created':
                (chatObj['created'] ?? existing?['created'] ?? '').toString(),
            'updated': (chatObj['updated'] ??
                    chatObj['created'] ??
                    existing?['updated'] ??
                    '')
                .toString(),
            'history': jsonEncode(parsedHistory),
          };

          _safeNotify();

          if (scrollToEnd || parsedHistory.length > previousCount) {
            scrollChatlog(
              scrollToEnd ? Duration.zero : const Duration(milliseconds: 180),
            );
          }
        }
      }
    } catch (_) {}
  }

  /// Resets remote controller state to a fresh unsaved chat (`'0'`).
  void _startNewChatImpl() {
    if (_isGenerating) {
      unawaited(cancelGeneration());
    }
    _currentChat = '0';
    _context = <dynamic>[];
    _contextSize = 0;
    _responseText = '';
    _currentThoughtChunk = '';
    _rawStreamContentBuffer = '';
    _explicitReasoningBuffer = '';
    _lastPrompt = '';
    _isError = false;
    _isLoading = false;
    _isGenerating = false;
    _streamingMessageTime = null;
    _streamingUserMessageTime = null;
    _safeNotify();
  }
}
