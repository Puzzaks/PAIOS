import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'mcp_oauth_loopback_stub.dart'
    if (dart.library.io) 'mcp_oauth_loopback_io.dart' as loopback;

/// Exception thrown by [McpOAuthService] during discovery, authorization, or refresh.
class McpOAuthException implements Exception {
  final String message;

  const McpOAuthException(this.message);

  @override
  String toString() => 'McpOAuthException: $message';
}

/// Discovered OAuth 2.0 server metadata for a remote MCP server.
class McpOAuthMetadata {
  final String authorizationEndpoint;
  final String tokenEndpoint;
  final String? registrationEndpoint;
  final String? scope;
  final bool supportsPkceS256;
  final bool isHomeAssistant;

  const McpOAuthMetadata({
    required this.authorizationEndpoint,
    required this.tokenEndpoint,
    this.registrationEndpoint,
    this.scope,
    this.supportsPkceS256 = true,
    this.isHomeAssistant = false,
  });
}

/// Token payload returned by OAuth 2.0 authorization code exchange or refresh.
class McpOAuthTokenResult {
  final String accessToken;
  final String? refreshToken;
  final DateTime? expiresAt;
  final String? clientId;
  final String? clientSecret;
  final String authorizationEndpoint;
  final String tokenEndpoint;
  final String? scope;
  final bool isEphemeralClient;

  const McpOAuthTokenResult({
    required this.accessToken,
    this.refreshToken,
    this.expiresAt,
    this.clientId,
    this.clientSecret,
    required this.authorizationEndpoint,
    required this.tokenEndpoint,
    this.scope,
    this.isEphemeralClient = false,
  });
}

/// Pure-Dart OAuth 2.0 PKCE + RFC 9728 / RFC 8414 / RFC 7591 + Home Assistant
/// authorization service for remote MCP servers.
class McpOAuthService {
  static const String _urlSafeChars =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  static const Duration _httpTimeout = Duration(seconds: 15);
  static const Duration _callbackTimeout = Duration(minutes: 3);

  static final List<int> _sha256InitialHashes = _deriveSha256InitialHashes();
  static final List<int> _sha256RoundConstants = _deriveSha256RoundConstants();

  /// Generates a 64-character URL-safe PKCE `code_verifier` using [Random.secure].
  static String generateCodeVerifier() => _randomUrlSafeString(64);

  /// Computes the RFC 7636 `S256` `code_challenge` for [verifier].
  static String computeS256CodeChallenge(String verifier) {
    final digest = _sha256(utf8.encode(verifier));
    return base64UrlEncode(digest).replaceAll('=', '');
  }

  /// Returns `true` if [clientId] is an ephemeral loopback URL
  /// (`http://127.0.0.1:...` or `http://localhost:...`) generated for a
  /// one-time loopback redirect port.
  static bool isEphemeralLoopbackClientId(String? clientId) {
    final trimmed = (clientId ?? '').trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme.toLowerCase() != 'http') return false;
    final host = uri.host.toLowerCase();
    return host == '127.0.0.1' || host == 'localhost' || host == '::1';
  }

  /// Discovers OAuth 2.0 endpoints for [mcpUrl] using:
  /// 1. `401` `WWW-Authenticate` probe (`resource_metadata` & `scope`)
  /// 2. RFC 9728 Protected Resource Metadata
  /// 3. RFC 8414 Authorization Server Metadata / OpenID Connect Discovery
  /// 4. Home Assistant `/auth/providers` smart fallback
  static Future<McpOAuthMetadata> discoverMetadata(
    String mcpUrl, {
    http.Client? client,
  }) async {
    final parsed = Uri.tryParse(mcpUrl.trim());
    if (parsed == null || !parsed.hasScheme || parsed.host.trim().isEmpty) {
      throw McpOAuthException('Invalid MCP server URL: $mcpUrl');
    }

    final httpClient = client ?? http.Client();
    final ownsClient = client == null;
    try {
      final origin = _originOf(parsed);
      final normalizedPath = _trimTrailingSlashes(parsed.path);

      // Step 1: Probe MCP endpoint for 401 WWW-Authenticate hints.
      String? hintedResourceMetadataUrl;
      String? discoveredScope;

      final probeResponse = await _probeMcpEndpoint(parsed, httpClient);
      if (probeResponse != null) {
        final wwwAuth =
            _extractHeader(probeResponse.headers, 'www-authenticate');
        if (wwwAuth != null && wwwAuth.isNotEmpty) {
          final parsedHint = _parseWwwAuthenticate(wwwAuth);
          if (parsedHint.resourceMetadata != null) {
            hintedResourceMetadataUrl = parsed
                .resolve(parsedHint.resourceMetadata!)
                .toString();
          }
          if (parsedHint.scope != null && parsedHint.scope!.isNotEmpty) {
            discoveredScope = parsedHint.scope;
          }
        }
      }

      // Step 2: RFC 9728 Protected Resource Metadata.
      final prmCandidates = <String>[];
      void addPrmCandidate(String candidate) {
        if (candidate.isNotEmpty && !prmCandidates.contains(candidate)) {
          prmCandidates.add(candidate);
        }
      }

      if (hintedResourceMetadataUrl != null) {
        addPrmCandidate(hintedResourceMetadataUrl);
      }
      if (normalizedPath.isNotEmpty) {
        addPrmCandidate(
          '$origin/.well-known/oauth-protected-resource$normalizedPath',
        );
      }
      addPrmCandidate('$origin/.well-known/oauth-protected-resource');

      String authServerUrl = origin;
      for (final candidate in prmCandidates) {
        final doc = await _getJsonMap(Uri.parse(candidate), httpClient);
        if (doc == null) continue;

        final authServers = doc['authorization_servers'];
        if (authServers is List) {
          for (final item in authServers) {
            final serverStr = item?.toString().trim() ?? '';
            if (serverStr.isNotEmpty) {
              authServerUrl = serverStr;
              break;
            }
          }
        }

        if (discoveredScope == null) {
          final scopes = doc['scopes_supported'];
          if (scopes is List) {
            final joined = scopes
                .map((s) => s?.toString().trim() ?? '')
                .where((s) => s.isNotEmpty)
                .join(' ');
            if (joined.isNotEmpty) {
              discoveredScope = joined;
            }
          }
        }

        if (doc.containsKey('authorization_servers') ||
            doc.containsKey('resource')) {
          break;
        }
      }

      // Step 3: RFC 8414 Authorization Server Metadata / OIDC Discovery.
      final authUri = Uri.tryParse(authServerUrl) ?? parsed;
      final authOrigin = _originOf(authUri);
      final authPath = _trimTrailingSlashes(authUri.path);

      final asCandidates = <String>[];
      void addAsCandidate(String candidate) {
        if (candidate.isNotEmpty && !asCandidates.contains(candidate)) {
          asCandidates.add(candidate);
        }
      }

      if (authPath.isNotEmpty) {
        addAsCandidate(
          '$authOrigin/.well-known/oauth-authorization-server$authPath',
        );
      }
      addAsCandidate('$authOrigin/.well-known/oauth-authorization-server');
      if (authPath.isNotEmpty) {
        addAsCandidate('$authOrigin/.well-known/openid-configuration$authPath');
        addAsCandidate('$authOrigin$authPath/.well-known/openid-configuration');
      }
      addAsCandidate('$authOrigin/.well-known/openid-configuration');

      for (final candidate in asCandidates) {
        final doc = await _getJsonMap(Uri.parse(candidate), httpClient);
        if (doc == null) continue;

        final authEndpoint = doc['authorization_endpoint']?.toString().trim();
        final tokenEndpoint = doc['token_endpoint']?.toString().trim();
        if (authEndpoint != null &&
            authEndpoint.isNotEmpty &&
            tokenEndpoint != null &&
            tokenEndpoint.isNotEmpty) {
          final regEndpoint = doc['registration_endpoint']?.toString().trim();
          final pkceMethods = doc['code_challenge_methods_supported'];
          bool supportsS256 = true;
          if (pkceMethods is List && pkceMethods.isNotEmpty) {
            supportsS256 = pkceMethods
                .any((m) => m.toString().trim().toUpperCase() == 'S256');
          }
          return McpOAuthMetadata(
            authorizationEndpoint: authEndpoint,
            tokenEndpoint: tokenEndpoint,
            registrationEndpoint:
                (regEndpoint != null && regEndpoint.isNotEmpty)
                    ? regEndpoint
                    : null,
            scope: discoveredScope,
            supportsPkceS256: supportsS256,
            isHomeAssistant: false,
          );
        }
      }

      // Step 4: Home Assistant smart fallback.
      final haProvidersDoc = await _getJsonMap(
        Uri.parse('$origin/auth/providers'),
        httpClient,
      );
      if (haProvidersDoc != null && haProvidersDoc.containsKey('providers')) {
        return McpOAuthMetadata(
          authorizationEndpoint: '$origin/auth/authorize',
          tokenEndpoint: '$origin/auth/token',
          scope: discoveredScope,
          supportsPkceS256: true,
          isHomeAssistant: true,
        );
      }

      final lowerPath = parsed.path.toLowerCase();
      if (lowerPath.contains('/mcp_server') || lowerPath.contains('/api/mcp')) {
        try {
          final haProbe = await httpClient
              .get(Uri.parse('$origin/auth/authorize'))
              .timeout(_httpTimeout);
          if (haProbe.statusCode != 404 &&
              haProbe.statusCode >= 200 &&
              haProbe.statusCode < 500) {
            return McpOAuthMetadata(
              authorizationEndpoint: '$origin/auth/authorize',
              tokenEndpoint: '$origin/auth/token',
              scope: discoveredScope,
              supportsPkceS256: true,
              isHomeAssistant: true,
            );
          }
        } catch (_) {
          // Ignore probe errors and fall through to error below.
        }
      }

      throw McpOAuthException(
        'Could not auto-discover OAuth 2.0 endpoints for $origin. '
        'Enter the Authorization and Token URLs manually under Advanced OAuth settings.',
      );
    } finally {
      if (ownsClient) {
        httpClient.close();
      }
    }
  }

  /// Performs browser-based OAuth 2.0 Authorization Code + PKCE sign-in using
  /// an ephemeral `127.0.0.1` loopback callback listener.
  static Future<McpOAuthTokenResult> authorize({
    required String mcpUrl,
    String? clientId,
    String? clientSecret,
    String? authorizationEndpoint,
    String? tokenEndpoint,
    String? scope,
    http.Client? client,
  }) async {
    if (kIsWeb) {
      throw const McpOAuthException(
        'Browser OAuth sign-in is only supported in the PAIOS Android app.',
      );
    }

    final httpClient = client ?? http.Client();
    final ownsClient = client == null;
    try {
      var resolvedAuthEndpoint = (authorizationEndpoint ?? '').trim();
      var resolvedTokenEndpoint = (tokenEndpoint ?? '').trim();
      McpOAuthMetadata? metadata;

      if (resolvedAuthEndpoint.isEmpty || resolvedTokenEndpoint.isEmpty) {
        metadata = await discoverMetadata(mcpUrl, client: httpClient);
        if (resolvedAuthEndpoint.isEmpty) {
          resolvedAuthEndpoint = metadata.authorizationEndpoint;
        }
        if (resolvedTokenEndpoint.isEmpty) {
          resolvedTokenEndpoint = metadata.tokenEndpoint;
        }
      }

      if (metadata != null && !metadata.supportsPkceS256) {
        throw const McpOAuthException(
          'OAuth server does not support PKCE S256. Refusing to downgrade to insecure authorization without PKCE.',
        );
      }

      final trimmedScope = (scope ?? '').trim();
      final effectiveScope =
          trimmedScope.isNotEmpty ? trimmedScope : metadata?.scope;

      final loopbackServer = await loopback.startOAuthLoopbackServer();
      final redirectUri =
          'http://127.0.0.1:${loopbackServer.port}/oauth/callback';

      String effectiveClientId;
      bool isEphemeralClient = false;
      String? effectiveClientSecret =
          (clientSecret != null && clientSecret.trim().isNotEmpty)
              ? clientSecret.trim()
              : null;

      try {
        final trimmedClientId = (clientId ?? '').trim();
        if (trimmedClientId.isNotEmpty) {
          effectiveClientId = trimmedClientId;
          isEphemeralClient = isEphemeralLoopbackClientId(trimmedClientId);
        } else if (metadata?.registrationEndpoint != null &&
            metadata!.registrationEndpoint!.trim().isNotEmpty) {
          isEphemeralClient = true;
          final registered = await _registerDynamicClient(
            registrationEndpoint: metadata.registrationEndpoint!.trim(),
            redirectUri: redirectUri,
            client: httpClient,
          );
          if (registered != null && registered.clientId.isNotEmpty) {
            effectiveClientId = registered.clientId;
            if (effectiveClientSecret == null &&
                registered.clientSecret != null &&
                registered.clientSecret!.isNotEmpty) {
              effectiveClientSecret = registered.clientSecret;
            }
          } else {
            effectiveClientId = 'http://127.0.0.1:${loopbackServer.port}';
          }
        } else {
          // Valid Home Assistant IndieAuth client_id matching redirectUri.
          isEphemeralClient = true;
          effectiveClientId = 'http://127.0.0.1:${loopbackServer.port}';
        }

        final state = _randomUrlSafeString(32);
        final codeVerifier = generateCodeVerifier();
        final codeChallenge = computeS256CodeChallenge(codeVerifier);

        final baseAuthUri = Uri.parse(resolvedAuthEndpoint);
        final authParams = Map<String, String>.from(baseAuthUri.queryParameters);
        authParams['response_type'] = 'code';
        authParams['client_id'] = effectiveClientId;
        authParams['redirect_uri'] = redirectUri;
        authParams['state'] = state;
        authParams['code_challenge'] = codeChallenge;
        authParams['code_challenge_method'] = 'S256';
        if (effectiveScope != null && effectiveScope.isNotEmpty) {
          authParams['scope'] = effectiveScope;
        }
        final authUri = baseAuthUri.replace(queryParameters: authParams);

        final callbackFuture =
            loopbackServer.waitForCallback(timeout: _callbackTimeout);

        final launched = await launchUrl(
          authUri,
          mode: LaunchMode.externalApplication,
        );
        if (!launched) {
          throw const McpOAuthException(
            'Could not launch the browser for OAuth sign-in.',
          );
        }

        final loopback.OAuthLoopbackRequest callback;
        try {
          callback = await callbackFuture;
        } on TimeoutException {
          throw const McpOAuthException(
            'OAuth sign-in timed out waiting for browser callback.',
          );
        }

        final params = callback.uri.queryParameters;
        final error = params['error']?.trim();
        final errorDescription = params['error_description']?.trim();
        final returnedState = params['state']?.trim();
        final code = params['code']?.trim();

        if (error != null && error.isNotEmpty) {
          final detail = (errorDescription != null &&
                  errorDescription.isNotEmpty)
              ? errorDescription
              : error;
          await callback.respond(
            200,
            _buildCallbackHtml(
              success: false,
              title: 'Sign-in cancelled',
              message: detail,
            ),
          );
          throw McpOAuthException('OAuth authorization error: $detail');
        }

        if (returnedState != state) {
          await callback.respond(
            200,
            _buildCallbackHtml(
              success: false,
              title: 'Verification failed',
              message: 'OAuth state did not match. Return to PAIOS and retry.',
            ),
          );
          throw const McpOAuthException(
            'OAuth state mismatch. Please try signing in again.',
          );
        }

        if (code == null || code.isEmpty) {
          await callback.respond(
            200,
            _buildCallbackHtml(
              success: false,
              title: 'Sign-in incomplete',
              message: 'No authorization code was returned by the server.',
            ),
          );
          throw const McpOAuthException(
            'OAuth callback did not include an authorization code.',
          );
        }

        await callback.respond(
          200,
          _buildCallbackHtml(
            success: true,
            title: 'Signed in to PAIOS',
            message: 'Authorization complete. Returning you to PAIOS…',
          ),
        );

        // Exchange authorization code for tokens.
        final form = <String, String>{
          'grant_type': 'authorization_code',
          'code': code,
          'redirect_uri': redirectUri,
          'client_id': effectiveClientId,
          'code_verifier': codeVerifier,
          if (effectiveClientSecret != null && effectiveClientSecret.isNotEmpty)
            'client_secret': effectiveClientSecret,
        };

        return await _postTokenRequest(
          tokenEndpoint: resolvedTokenEndpoint,
          authorizationEndpoint: resolvedAuthEndpoint,
          form: form,
          clientId: effectiveClientId,
          clientSecret: effectiveClientSecret,
          fallbackScope: effectiveScope,
          isEphemeralClient: isEphemeralClient,
          client: httpClient,
        );
      } finally {
        await loopbackServer.close();
      }
    } finally {
      if (ownsClient) {
        httpClient.close();
      }
    }
  }

  /// Refreshes an OAuth 2.0 access token using [refreshToken].
  static Future<McpOAuthTokenResult> refreshToken({
    required String tokenEndpoint,
    required String refreshToken,
    String? clientId,
    String? clientSecret,
    String? authorizationEndpoint,
    String? scope,
    http.Client? client,
  }) async {
    final trimmedEndpoint = tokenEndpoint.trim();
    final trimmedRefresh = refreshToken.trim();
    if (trimmedEndpoint.isEmpty) {
      throw const McpOAuthException('OAuth token endpoint is required.');
    }
    if (trimmedRefresh.isEmpty) {
      throw const McpOAuthException('OAuth refresh token is required.');
    }

    final httpClient = client ?? http.Client();
    final ownsClient = client == null;
    try {
      final trimmedClientId = (clientId ?? '').trim();
      final trimmedClientSecret = (clientSecret ?? '').trim();
      final trimmedScope = (scope ?? '').trim();

      final form = <String, String>{
        'grant_type': 'refresh_token',
        'refresh_token': trimmedRefresh,
        if (trimmedClientId.isNotEmpty) 'client_id': trimmedClientId,
        if (trimmedClientSecret.isNotEmpty)
          'client_secret': trimmedClientSecret,
        if (trimmedScope.isNotEmpty) 'scope': trimmedScope,
      };

      return await _postTokenRequest(
        tokenEndpoint: trimmedEndpoint,
        authorizationEndpoint: (authorizationEndpoint ?? '').trim(),
        form: form,
        clientId: trimmedClientId.isNotEmpty ? trimmedClientId : null,
        clientSecret: trimmedClientSecret.isNotEmpty ? trimmedClientSecret : null,
        fallbackRefreshToken: trimmedRefresh,
        fallbackScope: trimmedScope.isNotEmpty ? trimmedScope : null,
        client: httpClient,
      );
    } finally {
      if (ownsClient) {
        httpClient.close();
      }
    }
  }

  /// Posts a form-encoded OAuth 2.0 token request and parses JSON or legacy query-string replies.
  static Future<McpOAuthTokenResult> _postTokenRequest({
    required String tokenEndpoint,
    required String authorizationEndpoint,
    required Map<String, String> form,
    required http.Client client,
    String? clientId,
    String? clientSecret,
    String? fallbackRefreshToken,
    String? fallbackScope,
    bool isEphemeralClient = false,
  }) async {
    final uri = Uri.tryParse(tokenEndpoint);
    if (uri == null || !uri.hasScheme || uri.host.trim().isEmpty) {
      throw McpOAuthException('Invalid OAuth token endpoint: $tokenEndpoint');
    }

    final encodedForm = form.entries
        .map(
          (e) =>
              '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
        )
        .join('&');

    final http.Response response;
    try {
      response = await client
          .post(
            uri,
            headers: const <String, String>{
              'Content-Type': 'application/x-www-form-urlencoded',
              'Accept': 'application/json',
            },
            body: encodedForm,
          )
          .timeout(_httpTimeout);
    } on TimeoutException {
      throw McpOAuthException('OAuth token request timed out for $uri.');
    } catch (e) {
      throw McpOAuthException('OAuth token request failed: $e');
    }

    final rawBody = _safeDecodeBody(response).trim();
    Map<String, dynamic>? decoded;
    if (rawBody.isNotEmpty) {
      try {
        final obj = jsonDecode(rawBody);
        if (obj is Map) {
          decoded = Map<String, dynamic>.from(obj);
        }
      } catch (_) {
        // Some legacy OAuth providers return form-encoded token responses.
        if (rawBody.contains('access_token=')) {
          decoded = Map<String, dynamic>.from(Uri.splitQueryString(rawBody));
        }
      }
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final errDesc = decoded?['error_description']?.toString().trim();
      final errCode = decoded?['error']?.toString().trim();
      final detail = (errDesc != null && errDesc.isNotEmpty)
          ? errDesc
          : ((errCode != null && errCode.isNotEmpty)
              ? errCode
              : (rawBody.length > 200 ? '${rawBody.substring(0, 200)}…' : rawBody));
      throw McpOAuthException(
        'OAuth token exchange failed (HTTP ${response.statusCode})'
        '${detail.isNotEmpty ? ': $detail' : ''}',
      );
    }

    if (decoded == null) {
      throw const McpOAuthException('Invalid token response from OAuth server.');
    }

    final accessToken = decoded['access_token']?.toString().trim() ?? '';
    if (accessToken.isEmpty) {
      throw const McpOAuthException(
        'OAuth server response did not include an access_token.',
      );
    }

    final rawRefresh = decoded['refresh_token']?.toString().trim();
    final effectiveRefresh = (rawRefresh != null && rawRefresh.isNotEmpty)
        ? rawRefresh
        : fallbackRefreshToken;

    DateTime? expiresAt;
    final rawExpiresIn = decoded['expires_in'];
    int? expiresInSeconds;
    if (rawExpiresIn is num) {
      expiresInSeconds = rawExpiresIn.toInt();
    } else if (rawExpiresIn is String) {
      expiresInSeconds = int.tryParse(rawExpiresIn.trim());
    }
    if (expiresInSeconds != null && expiresInSeconds > 0) {
      expiresAt = DateTime.now().add(Duration(seconds: expiresInSeconds));
    }

    final rawScope = decoded['scope']?.toString().trim();
    final effectiveScope =
        (rawScope != null && rawScope.isNotEmpty) ? rawScope : fallbackScope;

    return McpOAuthTokenResult(
      accessToken: accessToken,
      refreshToken: effectiveRefresh,
      expiresAt: expiresAt,
      clientId: clientId,
      clientSecret: clientSecret,
      authorizationEndpoint: authorizationEndpoint,
      tokenEndpoint: tokenEndpoint,
      scope: effectiveScope,
      isEphemeralClient: isEphemeralClient,
    );
  }

  /// Performs RFC 7591 Dynamic Client Registration for a public PKCE client (`token_endpoint_auth_method: none`).
  static Future<({String clientId, String? clientSecret})?>
      _registerDynamicClient({
    required String registrationEndpoint,
    required String redirectUri,
    required http.Client client,
  }) async {
    final uri = Uri.tryParse(registrationEndpoint);
    if (uri == null || !uri.hasScheme || uri.host.trim().isEmpty) {
      return null;
    }
    try {
      final response = await client
          .post(
            uri,
            headers: const <String, String>{
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(<String, dynamic>{
              'client_name': 'PAIOS',
              'redirect_uris': <String>[redirectUri],
              'grant_types': <String>['authorization_code', 'refresh_token'],
              'response_types': <String>['code'],
              'token_endpoint_auth_method': 'none',
            }),
          )
          .timeout(_httpTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final decoded = jsonDecode(_safeDecodeBody(response));
      if (decoded is! Map) return null;
      final clientId = decoded['client_id']?.toString().trim() ?? '';
      if (clientId.isEmpty) return null;
      final clientSecret = decoded['client_secret']?.toString().trim();
      return (
        clientId: clientId,
        clientSecret:
            (clientSecret != null && clientSecret.isNotEmpty)
                ? clientSecret
                : null,
      );
    } catch (_) {
      return null;
    }
  }

  /// Probes the MCP endpoint with unauthenticated POST then GET to elicit a `401 WWW-Authenticate` header.
  static Future<http.Response?> _probeMcpEndpoint(
    Uri uri,
    http.Client client,
  ) async {
    try {
      final postResponse = await client
          .post(
            uri,
            headers: const <String, String>{
              'Content-Type': 'application/json',
              'Accept': 'application/json, text/event-stream',
            },
            body: jsonEncode(const <String, dynamic>{
              'jsonrpc': '2.0',
              'id': 0,
              'method': 'initialize',
              'params': <String, dynamic>{
                'protocolVersion': '2025-03-26',
                'capabilities': <String, dynamic>{},
                'clientInfo': <String, dynamic>{
                  'name': 'PAIOS',
                  'version': '1.10.3',
                },
              },
            }),
          )
          .timeout(_httpTimeout);
      if (postResponse.statusCode == 401 ||
          _extractHeader(postResponse.headers, 'www-authenticate') != null) {
        return postResponse;
      }
    } catch (_) {
      // Fall through to GET probe.
    }

    try {
      final getResponse = await client
          .get(
            uri,
            headers: const <String, String>{
              'Accept': 'application/json, text/event-stream',
            },
          )
          .timeout(_httpTimeout);
      if (getResponse.statusCode == 401 ||
          _extractHeader(getResponse.headers, 'www-authenticate') != null) {
        return getResponse;
      }
    } catch (_) {}

    return null;
  }

  static Future<Map<String, dynamic>?> _getJsonMap(
    Uri uri,
    http.Client client,
  ) async {
    try {
      final response = await client
          .get(
            uri,
            headers: const <String, String>{
              'Accept': 'application/json',
            },
          )
          .timeout(_httpTimeout);
      if (response.statusCode != 200) return null;
      final decoded = jsonDecode(_safeDecodeBody(response));
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // Ignore unreachable or non-JSON discovery endpoints.
    }
    return null;
  }

  /// Extracts `resource_metadata` and `scope` parameters from a `WWW-Authenticate` challenge header.
  static ({String? resourceMetadata, String? scope}) _parseWwwAuthenticate(
    String header,
  ) {
    String? extractParam(String name) {
      final quoted = RegExp(
        '$name\\s*=\\s*"([^"]+)"',
        caseSensitive: false,
      ).firstMatch(header);
      if (quoted != null) {
        final val = quoted.group(1)?.trim();
        if (val != null && val.isNotEmpty) return val;
      }
      final bare = RegExp(
        '$name\\s*=\\s*([^\\s,]+)',
        caseSensitive: false,
      ).firstMatch(header);
      final val = bare?.group(1)?.trim();
      return (val != null && val.isNotEmpty) ? val : null;
    }

    return (
      resourceMetadata: extractParam('resource_metadata'),
      scope: extractParam('scope'),
    );
  }

  static String _originOf(Uri uri) {
    final isDefaultPort = !uri.hasPort ||
        (uri.scheme == 'https' && uri.port == 443) ||
        (uri.scheme == 'http' && uri.port == 80);
    return isDefaultPort
        ? '${uri.scheme}://${uri.host}'
        : '${uri.scheme}://${uri.host}:${uri.port}';
  }

  static String _trimTrailingSlashes(String path) {
    var result = path.trim();
    while (result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  static String? _extractHeader(Map<String, String> headers, String name) {
    final target = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == target) {
        return entry.value;
      }
    }
    return null;
  }

  static String _safeDecodeBody(http.Response response) {
    try {
      return utf8.decode(response.bodyBytes);
    } catch (_) {
      return response.body;
    }
  }

  static String _randomUrlSafeString(int length) {
    final rng = Random.secure();
    final chars = List<int>.generate(
      length,
      (_) => _urlSafeChars.codeUnitAt(rng.nextInt(_urlSafeChars.length)),
    );
    return String.fromCharCodes(chars);
  }

  static String _escapeHtml(String raw) => raw
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  /// Builds the loopback callback HTML page that auto-redirects back to `paios://oauth/done`.
  static String _buildCallbackHtml({
    required bool success,
    required String title,
    required String message,
  }) {
    final accent = success ? '#7C83FF' : '#F87171';
    final badge = success ? '&#10003;' : '!';
    final safeTitle = _escapeHtml(title);
    final safeMessage = _escapeHtml(message);
    return '<!DOCTYPE html>'
        '<html lang="en"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        '<title>$safeTitle</title>'
        '<style>'
        'body{margin:0;min-height:100vh;display:flex;align-items:center;'
        'justify-content:center;background:#101218;color:#ECEEF5;'
        'font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif;}'
        '.card{max-width:360px;width:88%;padding:28px 24px;border-radius:20px;'
        'background:#1A1D27;text-align:center;box-shadow:0 12px 32px rgba(0,0,0,.45);}'
        '.icon{width:52px;height:52px;margin:0 auto 16px;border-radius:50%;'
        'display:flex;align-items:center;justify-content:center;font-size:24px;'
        'font-weight:700;background:$accent;color:#0E1016;}'
        'h1{margin:0 0 8px;font-size:20px;font-weight:600;}'
        'p{margin:0 0 22px;font-size:14px;line-height:1.45;color:#B4BAC8;}'
        'a.btn{display:inline-block;padding:12px 24px;border-radius:999px;'
        'background:$accent;color:#0E1016;font-weight:600;font-size:14px;'
        'text-decoration:none;}'
        '</style></head><body><div class="card">'
        '<div class="icon">$badge</div>'
        '<h1>$safeTitle</h1>'
        '<p>$safeMessage</p>'
        '<a class="btn" href="paios://oauth/done">Return to PAIOS</a>'
        '</div>'
        "<script>setTimeout(function(){window.location.href='paios://oauth/done';}, 150);</script>"
        '</body></html>';
  }

  /// Derives the 8 initial hash words (`floor(frac(sqrt(prime)) * 2^32)`)
  /// using exact integer square roots.
  static List<int> _deriveSha256InitialHashes() {
    const primes = <int>[2, 3, 5, 7, 11, 13, 17, 19];
    final mask = BigInt.from(0xffffffff);
    return List<int>.unmodifiable(
      primes.map((p) {
        final scaled = BigInt.from(p) << 64;
        return (_bigIntSqrt(scaled) & mask).toInt();
      }),
    );
  }

  /// Derives the 64 round constants (`floor(frac(cbrt(prime)) * 2^32)`)
  /// using exact integer cube roots.
  static List<int> _deriveSha256RoundConstants() {
    final primes = <int>[];
    var candidate = 2;
    while (primes.length < 64) {
      var isPrime = true;
      for (var d = 2; d * d <= candidate; d++) {
        if (candidate % d == 0) {
          isPrime = false;
          break;
        }
      }
      if (isPrime) primes.add(candidate);
      candidate++;
    }
    final mask = BigInt.from(0xffffffff);
    return List<int>.unmodifiable(
      primes.map((p) {
        final scaled = BigInt.from(p) << 96;
        return (_bigIntCbrt(scaled) & mask).toInt();
      }),
    );
  }

  static BigInt _bigIntSqrt(BigInt n) {
    var x = BigInt.one << ((n.bitLength + 1) >> 1);
    while (true) {
      final y = (x + n ~/ x) >> 1;
      if (y >= x) return x;
      x = y;
    }
  }

  static BigInt _bigIntCbrt(BigInt n) {
    final two = BigInt.from(2);
    final three = BigInt.from(3);
    var x = BigInt.one << ((n.bitLength + 2) ~/ 3);
    while (true) {
      final y = (two * x + n ~/ (x * x)) ~/ three;
      if (y >= x) return x;
      x = y;
    }
  }

  static int _rotr32(int value, int shift) {
    final u = value & 0xffffffff;
    return ((u >>> shift) | ((u << (32 - shift)) & 0xffffffff)) & 0xffffffff;
  }

  /// Pure-Dart RFC 6234 SHA-256 digest (web-safe 32-bit math).
  static Uint8List _sha256(List<int> input) {
    final msgLen = input.length;
    final bitLen = msgLen * 8;
    final rem = (msgLen + 9) % 64;
    final padZeros = rem == 0 ? 0 : 64 - rem;
    final padded = Uint8List(msgLen + 1 + padZeros + 8);
    for (var i = 0; i < msgLen; i++) {
      padded[i] = input[i] & 0xff;
    }
    padded[msgLen] = 0x80;

    final highBits = bitLen ~/ 4294967296;
    final lowBits = bitLen & 0xffffffff;
    final lenOffset = padded.length - 8;
    padded[lenOffset] = (highBits >>> 24) & 0xff;
    padded[lenOffset + 1] = (highBits >>> 16) & 0xff;
    padded[lenOffset + 2] = (highBits >>> 8) & 0xff;
    padded[lenOffset + 3] = highBits & 0xff;
    padded[lenOffset + 4] = (lowBits >>> 24) & 0xff;
    padded[lenOffset + 5] = (lowBits >>> 16) & 0xff;
    padded[lenOffset + 6] = (lowBits >>> 8) & 0xff;
    padded[lenOffset + 7] = lowBits & 0xff;

    var h0 = _sha256InitialHashes[0];
    var h1 = _sha256InitialHashes[1];
    var h2 = _sha256InitialHashes[2];
    var h3 = _sha256InitialHashes[3];
    var h4 = _sha256InitialHashes[4];
    var h5 = _sha256InitialHashes[5];
    var h6 = _sha256InitialHashes[6];
    var h7 = _sha256InitialHashes[7];

    final w = Uint32List(64);
    for (var offset = 0; offset < padded.length; offset += 64) {
      for (var i = 0; i < 16; i++) {
        final j = offset + i * 4;
        w[i] = ((padded[j] << 24) |
                (padded[j + 1] << 16) |
                (padded[j + 2] << 8) |
                padded[j + 3]) &
            0xffffffff;
      }
      for (var i = 16; i < 64; i++) {
        final w15 = w[i - 15];
        final w2 = w[i - 2];
        final s0 = _rotr32(w15, 7) ^ _rotr32(w15, 18) ^ (w15 >>> 3);
        final s1 = _rotr32(w2, 17) ^ _rotr32(w2, 19) ^ (w2 >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
      }

      var a = h0;
      var b = h1;
      var c = h2;
      var d = h3;
      var e = h4;
      var f = h5;
      var g = h6;
      var h = h7;

      for (var i = 0; i < 64; i++) {
        final sigma1 = _rotr32(e, 6) ^ _rotr32(e, 11) ^ _rotr32(e, 25);
        final ch = (e & f) ^ ((~e & 0xffffffff) & g);
        final temp1 =
            (h + sigma1 + ch + _sha256RoundConstants[i] + w[i]) & 0xffffffff;
        final sigma0 = _rotr32(a, 2) ^ _rotr32(a, 13) ^ _rotr32(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (sigma0 + maj) & 0xffffffff;

        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xffffffff;
      }

      h0 = (h0 + a) & 0xffffffff;
      h1 = (h1 + b) & 0xffffffff;
      h2 = (h2 + c) & 0xffffffff;
      h3 = (h3 + d) & 0xffffffff;
      h4 = (h4 + e) & 0xffffffff;
      h5 = (h5 + f) & 0xffffffff;
      h6 = (h6 + g) & 0xffffffff;
      h7 = (h7 + h) & 0xffffffff;
    }

    final digest = Uint8List(32);
    final words = <int>[h0, h1, h2, h3, h4, h5, h6, h7];
    for (var i = 0; i < 8; i++) {
      final word = words[i];
      digest[i * 4] = (word >>> 24) & 0xff;
      digest[i * 4 + 1] = (word >>> 16) & 0xff;
      digest[i * 4 + 2] = (word >>> 8) & 0xff;
      digest[i * 4 + 3] = word & 0xff;
    }
    return digest;
  }
}
