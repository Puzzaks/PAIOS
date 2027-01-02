import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Manages Server-Sent Events (SSE) subscriber streams, periodic keepalives,
/// event broadcasting, and clean shutdown for `PaiosLocalAiServer`.
class ServerSseHub {
  final Set<HttpResponse> _subscribers = <HttpResponse>{};
  Timer? _keepaliveTimer;

  int get subscriberCount => _subscribers.length;

  void _removeSubscriber(HttpResponse response) {
    _subscribers.remove(response);
    if (_subscribers.isEmpty) {
      _keepaliveTimer?.cancel();
      _keepaliveTimer = null;
    }
  }

  /// Starts a shared 25s SSE heartbeat timer while at least one subscriber is connected.
  void _ensureKeepaliveTimer() {
    if (_keepaliveTimer != null || _subscribers.isEmpty) return;
    _keepaliveTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (_subscribers.isEmpty) {
        _keepaliveTimer?.cancel();
        _keepaliveTimer = null;
        return;
      }
      final dead = <HttpResponse>[];
      for (final sub in _subscribers.toList()) {
        try {
          sub.add(utf8.encode(': keepalive\n\n'));
        } catch (_) {
          dead.add(sub);
        }
      }
      for (final sub in dead) {
        _removeSubscriber(sub);
      }
    });
  }

  /// Sends periodic SSE comment keepalives (`: keepalive\n\n`) while an
  /// inference request is waiting on long prefill / TTFT so Web UI and OpenAI
  /// clients do not time out before the first token arrives.
  Timer startStreamKeepalive(
    HttpResponse response,
    bool Function() isClosed,
  ) {
    return Timer.periodic(const Duration(seconds: 8), (timer) {
      if (isClosed()) {
        timer.cancel();
        return;
      }
      try {
        response.add(utf8.encode(': keepalive\n\n'));
        unawaited(response.flush().catchError((_) {}));
      } catch (_) {
        timer.cancel();
      }
    });
  }

  /// Upgrades an incoming `/paios/v1/events` request into a persistent SSE stream.
  Future<void> handleEvents(
    HttpRequest request, {
    required void Function(HttpRequest request) applyCorsHeaders,
  }) async {
    final response = request.response;
    applyCorsHeaders(request);
    response.statusCode = HttpStatus.ok;
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/event-stream; charset=utf-8',
    );
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    response.headers.set(HttpHeaders.connectionHeader, 'keep-alive');
    response.headers.set(HttpHeaders.contentEncodingHeader, 'identity');
    response.bufferOutput = false;

    _subscribers.add(response);
    _ensureKeepaliveTimer();

    response.done.then(
      (_) => _removeSubscriber(response),
      onError: (_) => _removeSubscriber(response),
    );

    try {
      response.add(utf8.encode('event: connected\ndata: {"ok":true}\n\n'));
    } catch (_) {
      _removeSubscriber(response);
      try {
        await response.close();
      } catch (_) {}
    }
  }

  /// Broadcasts a named SSE event with JSON payload to all active subscribers.
  void broadcastEvent(String event, Map<String, dynamic> data) {
    if (_subscribers.isEmpty) return;
    final bytes = utf8.encode('event: $event\ndata: ${jsonEncode(data)}\n\n');
    final dead = <HttpResponse>[];
    for (final sub in _subscribers.toList()) {
      try {
        sub.add(bytes);
      } catch (_) {
        dead.add(sub);
      }
    }
    for (final sub in dead) {
      _removeSubscriber(sub);
    }
  }

  /// Notifies connected clients that the server is waiting for the phone app
  /// to return to the foreground.
  void notifyWakeWaiting({required String clientLabel}) {
    broadcastEvent('wake_waiting', <String, dynamic>{
      'waiting': true,
      'client': clientLabel,
    });
  }

  /// Cancels the keepalive timer and closes all active SSE subscriber streams.
  Future<void> closeAll() async {
    _keepaliveTimer?.cancel();
    _keepaliveTimer = null;
    final subscribers = _subscribers.toList();
    _subscribers.clear();
    for (final sub in subscribers) {
      try {
        await sub.close();
      } catch (_) {}
    }
  }
}
