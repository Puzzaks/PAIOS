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

/// Web stub for the local loopback OAuth callback server.
Future<OAuthLoopbackServer> startOAuthLoopbackServer() {
  throw UnsupportedError(
    'Browser OAuth sign-in is only supported in the PAIOS Android app.',
  );
}
