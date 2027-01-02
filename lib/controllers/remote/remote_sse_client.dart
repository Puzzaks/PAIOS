part of '../remote_paios_controller.dart';

/// Persistent Server-Sent Events (`/paios/v1/events`) listener with automatic
/// 3-second reconnect backoff for `RemotePaiosController`.
extension _RemoteSseClient on RemotePaiosController {
  // ---------------------------------------------------------------------------
  // Instant SSE Sync (/paios/v1/events)
  // ---------------------------------------------------------------------------

  /// Opens a persistent SSE subscription to `/paios/v1/events`, guarding
  /// callbacks with `_sseConnectionGen` and scheduling reconnect on disconnect.
  Future<void> _connectSseEvents() async {
    if (_isDisposed) return;
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = null;

    final int gen = ++_sseConnectionGen;
    unawaited(_sseSubscription?.cancel());
    _sseSubscription = null;
    _sseResponse?.abort();
    _sseResponse = null;
    _sseConnected = false;

    StreamHttpResponse? response;
    try {
      response = await openStreamingRequest(
        method: 'GET',
        url: '$_remoteBaseUrl/paios/v1/events',
        headers: <String, String>{
          ..._requestHeaders,
          'Accept': 'text/event-stream',
          'Cache-Control': 'no-cache',
        },
      );
      if (_isDisposed || gen != _sseConnectionGen) {
        response.abort();
        return;
      }

      if (response.statusCode == 401) {
        response.abort();
        if (gen == _sseConnectionGen) {
          _handleUnauthorized();
        }
        return;
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        response.abort();
        if (gen == _sseConnectionGen) {
          _sseResponse = null;
          _sseConnected = false;
          _scheduleSseReconnect();
        }
        return;
      }

      _sseResponse = response;
      _sseConnected = true;

      String currentEvent = '';
      final List<String> dataLines = <String>[];

      _sseSubscription = response.textStream
          .transform(const LineSplitter())
          .listen(
            (String line) {
              if (_isDisposed || gen != _sseConnectionGen) return;
              if (line.isEmpty) {
                if (currentEvent.isNotEmpty || dataLines.isNotEmpty) {
                  _handleSseEvent(currentEvent, dataLines.join('\n'));
                }
                currentEvent = '';
                dataLines.clear();
                return;
              }
              if (line.startsWith(':')) return;
              if (line.startsWith('event:')) {
                currentEvent = line.substring(6).trim();
              } else if (line.startsWith('data:')) {
                var payload = line.substring(5);
                if (payload.startsWith(' ')) {
                  payload = payload.substring(1);
                }
                dataLines.add(payload);
              }
            },
            onError: (_) {
              if (gen != _sseConnectionGen) return;
              _sseConnected = false;
              _sseSubscription = null;
              _sseResponse?.abort();
              _sseResponse = null;
              _scheduleSseReconnect();
            },
            onDone: () {
              if (gen != _sseConnectionGen) return;
              _sseConnected = false;
              _sseSubscription = null;
              _sseResponse?.abort();
              _sseResponse = null;
              _scheduleSseReconnect();
            },
            cancelOnError: true,
          );
    } catch (_) {
      response?.abort();
      if (gen == _sseConnectionGen) {
        _sseResponse?.abort();
        _sseResponse = null;
        _sseSubscription = null;
        _sseConnected = false;
        _scheduleSseReconnect();
      }
    }
  }

  /// Dispatches parsed SSE events (`config_changed`, `wake_waiting`,
  /// `chat_updated`) to refresh config, status, or active chat history.
  void _handleSseEvent(String eventName, String dataStr) {
    if (_isDisposed) return;
    if (eventName == 'config_changed') {
      unawaited(_fetchConfig());
      return;
    }
    if (eventName == 'wake_waiting') {
      if (_isGenerating) {
        _status = 'Waiting for PAIOS to open on phone…';
        _safeNotify();
      }
      return;
    }
    if (eventName != 'chat_updated') return;

    String? chatId;
    if (dataStr.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(dataStr);
        if (decoded is Map) {
          final rawId = decoded['chatId'] ??
              decoded['chat_id'] ??
              decoded['id'] ??
              decoded['chatKey'];
          if (rawId != null) {
            final trimmed = rawId.toString().trim();
            if (trimmed.isNotEmpty) {
              chatId = trimmed;
            }
          }
        }
      } catch (_) {}
    }

    if (!_isGenerating) {
      unawaited(fetchChats());
      if (_currentChat != '0' &&
          (chatId == null || chatId.isEmpty || chatId == _currentChat)) {
        unawaited(_refreshActiveChatSilently(_currentChat));
      }
    }
  }

  /// Schedules a single 3-second delayed SSE reconnect attempt while paired.
  void _scheduleSseReconnect() {
    if (_isDisposed || _requiresPairing) return;
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = Timer(const Duration(seconds: 3), () {
      _sseReconnectTimer = null;
      if (!_isDisposed && !_requiresPairing && !_sseConnected) {
        unawaited(_connectSseEvents());
      }
    });
  }
}
