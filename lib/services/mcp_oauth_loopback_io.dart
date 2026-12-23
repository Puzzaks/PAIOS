import 'dart:async';
import 'dart:convert';
import 'dart:io';

typedef OAuthLoopbackRequest = ({
  Uri uri,
  Future<void> Function(int statusCode, String htmlBody) respond,
});

typedef OAuthLoopbackServer = ({
  int port,
  Future<OAuthLoopbackRequest> Function({required Duration timeout})
      waitForCallback,
  Future<void> Function() close,
});

/// Starts an ephemeral loopback HTTP server on `127.0.0.1` for OAuth callbacks.
Future<OAuthLoopbackServer> startOAuthLoopbackServer() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final callbackCompleter = Completer<OAuthLoopbackRequest>();

  final subscription = server.listen(
    (HttpRequest request) async {
      final path = request.uri.path;
      if (path == '/favicon.ico') {
        request.response.statusCode = HttpStatus.noContent;
        await request.response.close();
        return;
      }
      if (path != '/oauth/callback' || callbackCompleter.isCompleted) {
        request.response.statusCode = HttpStatus.notFound;
        request.response.write('Not found');
        await request.response.close();
        return;
      }

      callbackCompleter.complete((
        uri: request.uri,
        respond: (int statusCode, String htmlBody) async {
          try {
            request.response.statusCode = statusCode;
            request.response.headers.contentType =
                ContentType('text', 'html', charset: 'utf-8');
            request.response.headers.set('cache-control', 'no-store');
            request.response.add(utf8.encode(htmlBody));
            await request.response.flush();
          } finally {
            await request.response.close();
          }
        },
      ));
    },
    onError: (Object error, StackTrace stack) {
      if (!callbackCompleter.isCompleted) {
        callbackCompleter.completeError(error, stack);
      }
    },
    onDone: () {
      if (!callbackCompleter.isCompleted) {
        callbackCompleter.completeError(
          StateError('OAuth callback server closed before receiving callback.'),
        );
      }
    },
  );

  return (
    port: server.port,
    waitForCallback: ({required Duration timeout}) =>
        callbackCompleter.future.timeout(timeout),
    close: () async {
      await subscription.cancel();
      await server.close(force: true);
    },
  );
}
