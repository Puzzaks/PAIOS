import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/services/mcp_client_service.dart';
import 'package:geminilocal/services/mcp_oauth_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('McpServerConfig auth serialization', () {
    test('legacy fromJson with bearerToken and no authType infers bearer', () {
      final cfg = McpServerConfig.fromJson(const <String, dynamic>{
        'id': 'legacy_srv',
        'name': 'Legacy Server',
        'url': 'https://mcp.example.com/rpc',
        'bearerToken': 'legacy-secret-123',
        'enabled': true,
      });

      expect(cfg.authType, McpAuthType.bearer);
      expect(cfg.bearerToken, 'legacy-secret-123');
      expect(cfg.apiKeyLocation, McpApiKeyLocation.header);
      expect(cfg.hasOAuthToken, isFalse);
    });

    test('legacy fromJson without bearerToken or authType defaults to none', () {
      final cfg = McpServerConfig.fromJson(const <String, dynamic>{
        'id': 'open_srv',
        'name': 'Open Server',
        'url': 'https://mcp.example.com/rpc',
      });

      expect(cfg.authType, McpAuthType.none);
      expect(cfg.bearerToken, isNull);
    });

    test('round-trips none, bearer, apiKey (header & query), and oauth', () {
      final expiresAt = DateTime.utc(2027, 1, 15, 12, 30, 0);
      final configs = <McpServerConfig>[
        const McpServerConfig(
          id: 'srv_none',
          name: 'None',
          url: 'https://none.example.com/mcp',
          authType: McpAuthType.none,
        ),
        const McpServerConfig(
          id: 'srv_bearer',
          name: 'Bearer',
          url: 'https://bearer.example.com/mcp',
          authType: McpAuthType.bearer,
          bearerToken: 'tok-abc',
        ),
        const McpServerConfig(
          id: 'srv_apikey_header',
          name: 'API Key Header',
          url: 'https://header.example.com/mcp',
          authType: McpAuthType.apiKey,
          apiKeyName: 'X-API-Key',
          apiKeyValue: 'hdr-secret',
          apiKeyLocation: McpApiKeyLocation.header,
        ),
        const McpServerConfig(
          id: 'srv_apikey_query',
          name: 'API Key Query',
          url: 'https://query.example.com/mcp?v=2',
          authType: McpAuthType.apiKey,
          apiKeyName: 'api_key',
          apiKeyValue: 'qry-secret',
          apiKeyLocation: McpApiKeyLocation.query,
        ),
        McpServerConfig(
          id: 'srv_oauth',
          name: 'OAuth Server',
          url: 'https://oauth.example.com/mcp',
          authType: McpAuthType.oauth,
          oauthClientId: 'paios-client',
          oauthClientSecret: 'paios-secret',
          oauthAuthorizationEndpoint: 'https://auth.example.com/authorize',
          oauthTokenEndpoint: 'https://auth.example.com/token',
          oauthScope: 'mcp:read mcp:write',
          oauthAccessToken: 'access-xyz',
          oauthRefreshToken: 'refresh-xyz',
          oauthTokenExpiresAt: expiresAt,
        ),
      ];

      for (final original in configs) {
        final decoded = McpServerConfig.fromJson(
          Map<String, dynamic>.from(
            jsonDecode(jsonEncode(original.toJson())) as Map,
          ),
        );
        expect(decoded.id, original.id);
        expect(decoded.name, original.name);
        expect(decoded.url, original.url);
        expect(decoded.authType, original.authType);
        expect(decoded.bearerToken, original.bearerToken);
        expect(decoded.apiKeyName, original.apiKeyName);
        expect(decoded.apiKeyValue, original.apiKeyValue);
        expect(decoded.apiKeyLocation, original.apiKeyLocation);
        expect(decoded.oauthClientId, original.oauthClientId);
        expect(decoded.oauthClientSecret, original.oauthClientSecret);
        expect(
          decoded.oauthAuthorizationEndpoint,
          original.oauthAuthorizationEndpoint,
        );
        expect(decoded.oauthTokenEndpoint, original.oauthTokenEndpoint);
        expect(decoded.oauthScope, original.oauthScope);
        expect(decoded.oauthAccessToken, original.oauthAccessToken);
        expect(decoded.oauthRefreshToken, original.oauthRefreshToken);
        expect(decoded.oauthTokenExpiresAt, original.oauthTokenExpiresAt);
        expect(decoded.hasOAuthToken, original.hasOAuthToken);
      }
    });
  });

  group('McpClientService request building', () {
    test('builds headers and URI for none, bearer, apiKey header/query, oauth',
        () {
      const noneServer = McpServerConfig(
        id: 'n',
        name: 'None',
        url: 'https://example.com/mcp',
        authType: McpAuthType.none,
      );
      final noneHeaders = McpClientService.buildRequestHeaders(noneServer);
      expect(noneHeaders.containsKey('Authorization'), isFalse);
      expect(
        McpClientService.buildRequestUri(noneServer).toString(),
        'https://example.com/mcp',
      );

      const bearerServer = McpServerConfig(
        id: 'b',
        name: 'Bearer',
        url: 'https://example.com/mcp',
        authType: McpAuthType.bearer,
        bearerToken: 'bearer-tok',
      );
      final bearerHeaders = McpClientService.buildRequestHeaders(
        bearerServer,
        sessionId: 'sess-1',
      );
      expect(bearerHeaders['Authorization'], 'Bearer bearer-tok');
      expect(bearerHeaders['mcp-session-id'], 'sess-1');

      const apiKeyHeaderServer = McpServerConfig(
        id: 'ah',
        name: 'ApiKeyHeader',
        url: 'https://example.com/mcp',
        authType: McpAuthType.apiKey,
        apiKeyName: 'api-key',
        apiKeyValue: 'secret',
        apiKeyLocation: McpApiKeyLocation.header,
      );
      final apiKeyHeaders =
          McpClientService.buildRequestHeaders(apiKeyHeaderServer);
      expect(apiKeyHeaders['api-key'], 'secret');
      expect(apiKeyHeaders.containsKey('Authorization'), isFalse);
      expect(
        McpClientService.buildRequestUri(apiKeyHeaderServer).toString(),
        'https://example.com/mcp',
      );

      const apiKeyQueryServer = McpServerConfig(
        id: 'aq',
        name: 'ApiKeyQuery',
        url: 'https://example.com/mcp?env=prod&lang=en',
        authType: McpAuthType.apiKey,
        apiKeyName: 'api_key',
        apiKeyValue: 'secret',
        apiKeyLocation: McpApiKeyLocation.query,
      );
      final queryUri = McpClientService.buildRequestUri(apiKeyQueryServer);
      expect(queryUri.queryParameters['env'], 'prod');
      expect(queryUri.queryParameters['lang'], 'en');
      expect(queryUri.queryParameters['api_key'], 'secret');
      final queryHeaders =
          McpClientService.buildRequestHeaders(apiKeyQueryServer);
      expect(queryHeaders.containsKey('api_key'), isFalse);
      expect(queryHeaders.containsKey('Authorization'), isFalse);

      const oauthServer = McpServerConfig(
        id: 'o',
        name: 'OAuth',
        url: 'https://example.com/mcp',
        authType: McpAuthType.oauth,
        oauthAccessToken: 'oauth-access-token',
      );
      final oauthHeaders = McpClientService.buildRequestHeaders(oauthServer);
      expect(oauthHeaders['Authorization'], 'Bearer oauth-access-token');
    });
  });

  group('McpOAuthService PKCE', () {
    test('computeS256CodeChallenge matches RFC 7636 Appendix B test vector', () {
      const verifier = 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk';
      const expectedChallenge = 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM';
      expect(
        McpOAuthService.computeS256CodeChallenge(verifier),
        expectedChallenge,
      );
    });

    test('generateCodeVerifier returns 64 URL-safe random characters', () {
      final v1 = McpOAuthService.generateCodeVerifier();
      final v2 = McpOAuthService.generateCodeVerifier();
      expect(v1.length, 64);
      expect(v2.length, 64);
      expect(v1, isNot(equals(v2)));
      expect(RegExp(r'^[A-Za-z0-9_-]{64}$').hasMatch(v1), isTrue);
    });
  });

  group('McpOAuthService metadata discovery', () {
    test('discovers standard MCP server via RFC 9728 + RFC 8414', () async {
      final mockClient = MockClient((http.Request request) async {
        final url = request.url.toString();
        if (url == 'https://mcp.example.com/v1/mcp') {
          return http.Response(
            'Unauthorized',
            401,
            headers: const <String, String>{
              'www-authenticate':
                  'Bearer resource_metadata="https://mcp.example.com/.well-known/oauth-protected-resource/v1/mcp", scope="mcp:tools"',
            },
          );
        }
        if (url ==
            'https://mcp.example.com/.well-known/oauth-protected-resource/v1/mcp') {
          return http.Response(
            jsonEncode(const <String, dynamic>{
              'resource': 'https://mcp.example.com/v1/mcp',
              'authorization_servers': <String>['https://auth.example.com'],
              'scopes_supported': <String>['mcp:tools', 'mcp:read'],
            }),
            200,
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }
        if (url ==
            'https://auth.example.com/.well-known/oauth-authorization-server') {
          return http.Response(
            jsonEncode(const <String, dynamic>{
              'issuer': 'https://auth.example.com',
              'authorization_endpoint': 'https://auth.example.com/oauth/auth',
              'token_endpoint': 'https://auth.example.com/oauth/token',
              'registration_endpoint': 'https://auth.example.com/oauth/register',
              'code_challenge_methods_supported': <String>['S256'],
            }),
            200,
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });

      final meta = await McpOAuthService.discoverMetadata(
        'https://mcp.example.com/v1/mcp',
        client: mockClient,
      );

      expect(meta.authorizationEndpoint, 'https://auth.example.com/oauth/auth');
      expect(meta.tokenEndpoint, 'https://auth.example.com/oauth/token');
      expect(
        meta.registrationEndpoint,
        'https://auth.example.com/oauth/register',
      );
      expect(meta.scope, 'mcp:tools');
      expect(meta.supportsPkceS256, isTrue);
      expect(meta.isHomeAssistant, isFalse);
    });

    test('falls back to Home Assistant /auth/providers discovery', () async {
      final mockClient = MockClient((http.Request request) async {
        final url = request.url.toString();
        if (url == 'http://homeassistant.local:8123/mcp_server/sse') {
          return http.Response('Unauthorized', 401);
        }
        if (url == 'http://homeassistant.local:8123/auth/providers') {
          return http.Response(
            jsonEncode(const <String, dynamic>{
              'providers': <Map<String, dynamic>>[
                <String, dynamic>{
                  'name': 'Home Assistant Local',
                  'type': 'homeassistant',
                },
              ],
            }),
            200,
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });

      final meta = await McpOAuthService.discoverMetadata(
        'http://homeassistant.local:8123/mcp_server/sse',
        client: mockClient,
      );

      expect(
        meta.authorizationEndpoint,
        'http://homeassistant.local:8123/auth/authorize',
      );
      expect(
        meta.tokenEndpoint,
        'http://homeassistant.local:8123/auth/token',
      );
      expect(meta.supportsPkceS256, isTrue);
      expect(meta.isHomeAssistant, isTrue);
    });
  });

  group('McpClientService transparent OAuth refresh', () {
    test('proactively refreshes expiring OAuth token before MCP request',
        () async {
      final observedMcpAuth = <String?>[];
      var refreshCount = 0;
      McpServerConfig? persistedUpdate;

      final mockClient = MockClient((http.Request request) async {
        if (request.url.toString() == 'https://auth.example.com/token') {
          refreshCount++;
          expect(request.body, contains('grant_type=refresh_token'));
          expect(request.body, contains('refresh_token=old-refresh'));
          return http.Response(
            jsonEncode(const <String, dynamic>{
              'access_token': 'fresh-access-token',
              'refresh_token': 'new-refresh-token',
              'expires_in': 3600,
            }),
            200,
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }

        observedMcpAuth.add(request.headers['Authorization']);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'jsonrpc': '2.0',
            'id': body['id'],
            'result': const <String, dynamic>{
              'serverInfo': <String, dynamic>{
                'name': 'OAuthMCP',
                'version': '1.0',
              },
            },
          }),
          200,
          headers: const <String, String>{'content-type': 'application/json'},
        );
      });

      final service = McpClientService(
        client: mockClient,
        onServerUpdated: (updated) async {
          persistedUpdate = updated;
        },
      );

      final expiredServer = McpServerConfig(
        id: 'ha',
        name: 'Home Assistant',
        url: 'https://mcp.example.com/mcp',
        authType: McpAuthType.oauth,
        oauthClientId: 'http://127.0.0.1:12345',
        oauthAuthorizationEndpoint: 'https://auth.example.com/authorize',
        oauthTokenEndpoint: 'https://auth.example.com/token',
        oauthAccessToken: 'stale-access-token',
        oauthRefreshToken: 'old-refresh',
        oauthTokenExpiresAt: DateTime.now().subtract(const Duration(minutes: 5)),
      );

      final init = await service.initialize(expiredServer);
      expect(init.serverName, 'OAuthMCP');
      expect(refreshCount, 1);
      expect(observedMcpAuth, isNotEmpty);
      expect(observedMcpAuth, everyElement('Bearer fresh-access-token'));
      expect(persistedUpdate, isNotNull);
      expect(persistedUpdate!.oauthAccessToken, 'fresh-access-token');
      expect(persistedUpdate!.oauthRefreshToken, 'new-refresh-token');
    });

    test('refreshes and retries once when MCP server responds with HTTP 401',
        () async {
      final observedMcpAuth = <String?>[];
      var refreshCount = 0;
      McpServerConfig? persistedUpdate;

      final mockClient = MockClient((http.Request request) async {
        if (request.url.toString() == 'https://auth.example.com/token') {
          refreshCount++;
          return http.Response(
            jsonEncode(const <String, dynamic>{
              'access_token': 'retried-access-token',
              'expires_in': 1800,
            }),
            200,
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }

        final authHeader = request.headers['Authorization'];
        observedMcpAuth.add(authHeader);
        if (authHeader == 'Bearer revoked-token') {
          return http.Response(
            'Token expired',
            401,
            headers: const <String, String>{
              'www-authenticate': 'Bearer error="invalid_token"',
            },
          );
        }

        final body = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'jsonrpc': '2.0',
            'id': body['id'],
            'result': const <String, dynamic>{
              'content': <Map<String, dynamic>>[
                <String, dynamic>{'type': 'text', 'text': 'Lights turned on'},
              ],
            },
          }),
          200,
          headers: const <String, String>{'content-type': 'application/json'},
        );
      });

      final service = McpClientService(
        client: mockClient,
        onServerUpdated: (updated) async {
          persistedUpdate = updated;
        },
      );

      final server = McpServerConfig(
        id: 'ha',
        name: 'Home Assistant',
        url: 'https://mcp.example.com/mcp',
        authType: McpAuthType.oauth,
        oauthClientId: 'paios',
        oauthTokenEndpoint: 'https://auth.example.com/token',
        oauthAccessToken: 'revoked-token',
        oauthRefreshToken: 'keep-refresh-token',
        oauthTokenExpiresAt: DateTime.now().add(const Duration(hours: 1)),
      );

      final output = await service.callTool(
        server,
        toolName: 'turn_on_light',
        arguments: const <String, dynamic>{'entity_id': 'light.desk'},
        sessionId: 'sess-existing',
      );

      expect(output, 'Lights turned on');
      expect(refreshCount, 1);
      expect(
        observedMcpAuth,
        <String?>['Bearer revoked-token', 'Bearer retried-access-token'],
      );
      expect(persistedUpdate, isNotNull);
      expect(persistedUpdate!.oauthAccessToken, 'retried-access-token');
      // Keeps existing refresh token when server omits refresh_token in response.
      expect(persistedUpdate!.oauthRefreshToken, 'keep-refresh-token');
    });
  });
}
