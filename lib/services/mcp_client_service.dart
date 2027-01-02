import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'mcp/mcp_models.dart';
import 'mcp/mcp_response_codec.dart';
import 'mcp_oauth_service.dart';

export 'mcp/mcp_models.dart';
export 'mcp/mcp_response_codec.dart';

/// Pure-Dart Remote MCP (Streamable HTTP `2025-03-26`) client.
///
/// Supports both `application/json` and `text/event-stream` (SSE) responses
/// with `mcp-session-id` propagation and zero `dart:io` dependencies.
class McpClientService {
  static const String protocolVersion = kMcpProtocolVersion;

  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;
  final Future<void> Function(McpServerConfig updated)? onServerUpdated;
  final Map<String, Future<McpServerConfig?>> _inflightRefreshes =
      <String, Future<McpServerConfig?>>{};
  int _nextRequestId = 1;

  McpClientService({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
    this.onServerUpdated,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null;

  void dispose() {
    if (_ownsClient) {
      _client.close();
    }
  }

  /// Returns `true` if [host] is a loopback address (`localhost`, `127.0.0.0/8`, `::1`).
  static bool isLoopbackHost(String host) {
    final h = host.trim().toLowerCase();
    if (h == 'localhost' || h == '127.0.0.1' || h == '::1' || h == '[::1]') {
      return true;
    }
    if (h.startsWith('127.')) {
      final parts = h.split('.');
      if (parts.length == 4 &&
          parts.every((p) {
            final n = int.tryParse(p);
            return n != null && n >= 0 && n <= 255;
          })) {
        return true;
      }
    }
    return false;
  }

  /// Returns `true` if [host] is an RFC1918 private LAN IP or `.local` mDNS host.
  static bool isPrivateLanHost(String host) {
    final h = host.trim().toLowerCase();
    if (h.endsWith('.local')) return true;
    final parts = h.split('.');
    if (parts.length != 4) return false;
    final octets = parts.map(int.tryParse).toList();
    if (octets.any((o) => o == null || o < 0 || o > 255)) return false;
    final a = octets[0]!;
    final b = octets[1]!;
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    return false;
  }

  /// Returns `true` if sending credentials for [authType] to [rawUrl] would
  /// expose them over plaintext `http://` to a non-loopback host (unless
  /// [allowPrivateLan] is `true` and the host is an RFC1918 / `.local` LAN host).
  static bool isInsecureAuthUrl(
    String rawUrl,
    McpAuthType authType, {
    bool allowPrivateLan = false,
  }) {
    if (authType == McpAuthType.none) return false;
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null) return false;
    if (uri.scheme.toLowerCase() != 'http') return false;
    if (isLoopbackHost(uri.host)) return false;
    if (allowPrivateLan && isPrivateLanHost(uri.host)) return false;
    return true;
  }

  static void _assertTransportSecurity(McpServerConfig server, Uri uri) {
    if (isInsecureAuthUrl(
      uri.toString(),
      server.authType,
      allowPrivateLan: server.allowInsecureLanHttp,
    )) {
      throw McpException(
        'Refusing to send ${server.authType.name} credentials over plaintext HTTP '
        'to ${uri.host}. Use HTTPS or explicitly enable local LAN HTTP for '
        'private network hosts.',
      );
    }
  }

  /// Builds the target request [Uri] for [server], merging query-param API keys
  /// while preserving any existing query parameters on `server.url`.
  static Uri buildRequestUri(McpServerConfig server) {
    final baseUri = Uri.parse(server.url);
    if (server.authType == McpAuthType.apiKey &&
        server.apiKeyLocation == McpApiKeyLocation.query) {
      final keyName = (server.apiKeyName ?? '').trim();
      final keyValue = (server.apiKeyValue ?? '').trim();
      if (keyName.isNotEmpty && keyValue.isNotEmpty) {
        final merged = Map<String, List<String>>.from(
          baseUri.queryParametersAll.map(
            (k, v) => MapEntry(k, List<String>.from(v)),
          ),
        );
        merged[keyName] = <String>[keyValue];
        return baseUri.replace(queryParameters: merged);
      }
    }
    return baseUri;
  }

  /// Builds HTTP headers for an outgoing MCP request, attaching the configured
  /// authorization credential and optional `mcp-session-id`.
  static Map<String, String> buildRequestHeaders(
    McpServerConfig server, {
    String? sessionId,
  }) {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json, text/event-stream',
    };
    switch (server.authType) {
      case McpAuthType.none:
        break;
      case McpAuthType.bearer:
        final token = (server.bearerToken ?? '').trim();
        if (token.isNotEmpty) {
          headers['Authorization'] = 'Bearer $token';
        }
      case McpAuthType.apiKey:
        if (server.apiKeyLocation == McpApiKeyLocation.header) {
          final keyName = (server.apiKeyName ?? '').trim();
          final keyValue = (server.apiKeyValue ?? '').trim();
          if (keyName.isNotEmpty && keyValue.isNotEmpty) {
            headers[keyName] = keyValue;
          }
        }
      case McpAuthType.oauth:
        final token = (server.oauthAccessToken ?? '').trim();
        if (token.isNotEmpty) {
          headers['Authorization'] = 'Bearer $token';
        }
    }
    if (sessionId != null && sessionId.trim().isNotEmpty) {
      headers['mcp-session-id'] = sessionId.trim();
    }
    return headers;
  }

  static bool _canRefreshOAuth(McpServerConfig server) =>
      server.authType == McpAuthType.oauth &&
      (server.oauthRefreshToken ?? '').trim().isNotEmpty &&
      (server.oauthTokenEndpoint ?? '').trim().isNotEmpty;

  static bool _isOAuthTokenExpiringSoon(McpServerConfig server) {
    final expiresAt = server.oauthTokenExpiresAt;
    if (expiresAt == null) return false;
    return DateTime.now().isAfter(
      expiresAt.subtract(const Duration(seconds: 60)),
    );
  }

  /// Refreshes an OAuth access token with per-server single-flight deduplication
  /// so concurrent RPC calls share one refresh request.
  Future<McpServerConfig> _refreshOAuthToken(McpServerConfig server) async {
    final lockKey = server.id.isNotEmpty ? server.id : server.url;
    final existing = _inflightRefreshes[lockKey];
    if (existing != null) {
      final shared = await existing;
      if (shared != null) return shared;
      throw const McpOAuthException('OAuth token refresh failed.');
    }

    final completer = Completer<McpServerConfig?>();
    _inflightRefreshes[lockKey] = completer.future;
    try {
      final refreshed = await McpOAuthService.refreshToken(
        tokenEndpoint: server.oauthTokenEndpoint!.trim(),
        refreshToken: server.oauthRefreshToken!.trim(),
        clientId: server.oauthClientId,
        clientSecret: server.oauthClientSecret,
        authorizationEndpoint: server.oauthAuthorizationEndpoint,
        scope: server.oauthScope,
        client: _client,
      );
      final updated = server.copyWith(
        oauthAccessToken: refreshed.accessToken,
        oauthRefreshToken: refreshed.refreshToken ?? server.oauthRefreshToken,
        oauthTokenExpiresAt: refreshed.expiresAt,
        clearOAuthTokenExpiresAt: refreshed.expiresAt == null,
        oauthScope: refreshed.scope ?? server.oauthScope,
      );
      await onServerUpdated?.call(updated);
      if (!completer.isCompleted) {
        completer.complete(updated);
      }
      return updated;
    } catch (_) {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
      rethrow;
    } finally {
      _inflightRefreshes.remove(lockKey);
    }
  }

  /// Sends an HTTP request following up to 5 redirects while refusing HTTPS->HTTP
  /// downgrades and stripping auth headers on cross-host redirects.
  Future<http.Response> _sendWithRedirects({
    required String method,
    required Uri uri,
    required Map<String, String> headers,
    required McpServerConfig server,
    String? body,
  }) async {
    const int maxRedirects = 5;
    var currentUri = uri;
    var currentHeaders = Map<String, String>.from(headers);

    for (var hop = 0; hop <= maxRedirects; hop++) {
      _assertTransportSecurity(server, currentUri);

      final request = http.Request(method, currentUri)
        ..followRedirects = false
        ..headers.addAll(currentHeaders);
      if (body != null) {
        request.body = body;
      }

      final http.Response response;
      try {
        final streamed = await _client.send(request).timeout(timeout);
        response = await http.Response.fromStream(streamed).timeout(timeout);
      } on TimeoutException {
        throw McpException(
          'MCP request to $currentUri timed out after ${timeout.inSeconds}s.',
        );
      } catch (e) {
        throw McpException('MCP network error calling $currentUri: $e');
      }

      final isRedirect = response.statusCode == 301 ||
          response.statusCode == 302 ||
          response.statusCode == 307 ||
          response.statusCode == 308;
      if (!isRedirect) {
        return response;
      }

      final location =
          McpResponseCodec.extractHeader(response.headers, 'location')?.trim();
      if (location == null || location.isEmpty) {
        return response;
      }
      if (hop == maxRedirects) {
        throw McpException(
          'Too many redirects (>$maxRedirects) calling $uri.',
          statusCode: response.statusCode,
        );
      }

      final nextUri = currentUri.resolve(location);
      final currentScheme = currentUri.scheme.toLowerCase();
      final nextScheme = nextUri.scheme.toLowerCase();

      // Refuse HTTPS -> HTTP downgrades.
      if (currentScheme == 'https' && nextScheme == 'http') {
        throw McpException(
          'Refusing insecure HTTPS to HTTP redirect from $currentUri to $nextUri.',
          statusCode: response.statusCode,
        );
      }

      final sameHost =
          currentUri.host.toLowerCase() == nextUri.host.toLowerCase();
      final allowedSchemeTransition =
          currentScheme == nextScheme ||
          (currentScheme == 'http' && nextScheme == 'https');

      if (!sameHost || !allowedSchemeTransition) {
        currentHeaders.removeWhere(
          (k, _) =>
              k.toLowerCase() == 'authorization' ||
              (server.authType == McpAuthType.apiKey &&
                  server.apiKeyName != null &&
                  k.toLowerCase() == server.apiKeyName!.trim().toLowerCase()),
        );
      }

      currentUri = nextUri;
    }

    throw McpException('Too many redirects calling $uri.');
  }

  /// Sends a JSON-RPC 2.0 POST request to an MCP Streamable HTTP endpoint.
  ///
  /// Handles both `application/json` and `text/event-stream` responses,
  /// explicit redirect preservation, transparent OAuth 2.0 token refresh
  /// (proactive + reactive 401 retry), and `mcp-session-id` propagation.
  Future<({Map<String, dynamic> body, String? sessionId, McpServerConfig server})>
      _postRpc(
    McpServerConfig server,
    Map<String, dynamic> payload, {
    String? sessionId,
    bool hasRetriedAuth = false,
  }) async {
    var activeServer = server;
    if (!hasRetriedAuth &&
        _canRefreshOAuth(activeServer) &&
        (_isOAuthTokenExpiringSoon(activeServer) ||
            !activeServer.hasOAuthToken)) {
      try {
        activeServer = await _refreshOAuthToken(activeServer);
      } on McpOAuthException catch (e) {
        throw McpException(
          'OAuth token refresh failed: ${e.message}',
          statusCode: 401,
        );
      }
    }

    final uri = buildRequestUri(activeServer);
    final headers = buildRequestHeaders(activeServer, sessionId: sessionId);

    final response = await _sendWithRedirects(
      method: 'POST',
      uri: uri,
      headers: headers,
      server: activeServer,
      body: jsonEncode(payload),
    );

    if (response.statusCode == 401 &&
        !hasRetriedAuth &&
        _canRefreshOAuth(activeServer)) {
      final wwwAuth =
          McpResponseCodec.extractHeader(response.headers, 'www-authenticate');
      try {
        activeServer = await _refreshOAuthToken(activeServer);
      } on McpOAuthException catch (e) {
        throw McpException(
          'OAuth token refresh failed: ${e.message}',
          statusCode: 401,
          wwwAuthenticate: wwwAuth,
        );
      }
      return _postRpc(
        activeServer,
        payload,
        sessionId: sessionId,
        hasRetriedAuth: true,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw McpResponseCodec.buildHttpError(
        statusCode: response.statusCode,
        uri: uri,
        rawBody: McpResponseCodec.safeDecodeBody(
          response.bodyBytes,
          response.body,
        ),
        wwwAuthenticate:
            McpResponseCodec.extractHeader(response.headers, 'www-authenticate'),
      );
    }

    final returnedSessionId =
        McpResponseCodec.extractHeader(response.headers, 'mcp-session-id') ??
            sessionId;

    final rawBody = McpResponseCodec.safeDecodeBody(
      response.bodyBytes,
      response.body,
    ).trim();
    if (rawBody.isEmpty) {
      return (
        body: <String, dynamic>{},
        sessionId: returnedSessionId,
        server: activeServer,
      );
    }

    final contentType =
        McpResponseCodec.extractHeader(response.headers, 'content-type') ?? '';
    final expectedId = payload['id'];

    final parsedBody = McpResponseCodec.parseRpcResponse(
      rawBody,
      contentType: contentType,
      expectedId: expectedId,
    );

    return (
      body: parsedBody,
      sessionId: returnedSessionId,
      server: activeServer,
    );
  }

  /// Terminates an MCP Streamable HTTP session via HTTP `DELETE` with
  /// `Mcp-Session-Id`. Errors (e.g., 405 Method Not Allowed) are ignored.
  Future<void> closeSession(McpServerConfig server, String sessionId) async {
    final trimmedSession = sessionId.trim();
    if (trimmedSession.isEmpty) return;
    try {
      final uri = buildRequestUri(server);
      final headers = buildRequestHeaders(server, sessionId: trimmedSession);
      headers['Mcp-Session-Id'] = trimmedSession;
      await _sendWithRedirects(
        method: 'DELETE',
        uri: uri,
        headers: headers,
        server: server,
      );
    } catch (_) {
      // Best-effort session cleanup.
    }
  }

  /// Runs the MCP `initialize` handshake and best-effort `notifications/initialized`.
  Future<({McpInitializeResult init, McpServerConfig server})>
      _initializeInternal(McpServerConfig server) async {
    final payload = <String, dynamic>{
      'jsonrpc': '2.0',
      'id': _nextRequestId++,
      'method': 'initialize',
      'params': <String, dynamic>{
        'protocolVersion': protocolVersion,
        'capabilities': const <String, dynamic>{},
        'clientInfo': const <String, dynamic>{
          'name': 'PAIOS',
          'version': '1.10.3',
        },
      },
    };

    final rpc = await _postRpc(server, payload);

    final result = rpc.body['result'];
    final resultMap = result is Map
        ? Map<String, dynamic>.from(result)
        : const <String, dynamic>{};
    final serverInfo = resultMap['serverInfo'];
    final infoMap = serverInfo is Map
        ? Map<String, dynamic>.from(serverInfo)
        : const <String, dynamic>{};

    final serverName = (infoMap['name'] ?? server.name).toString();
    final serverVersion = (infoMap['version'] ?? '').toString();
    final rawInstructions = resultMap['instructions']?.toString().trim();
    final rawProtocolVersion = resultMap['protocolVersion']?.toString().trim();
    final negotiatedProtocolVersion =
        (rawProtocolVersion != null && rawProtocolVersion.isNotEmpty)
            ? rawProtocolVersion
            : protocolVersion;

    var activeServer = rpc.server;
    var activeSessionId = rpc.sessionId;
    try {
      final notifRpc = await _postRpc(
        activeServer,
        const <String, dynamic>{
          'jsonrpc': '2.0',
          'method': 'notifications/initialized',
        },
        sessionId: activeSessionId,
      );
      activeServer = notifRpc.server;
      activeSessionId = notifRpc.sessionId ?? activeSessionId;
    } catch (_) {
      // Some legacy servers do not handle notifications/initialized; continue.
    }

    return (
      init: McpInitializeResult(
        serverName: serverName,
        serverVersion: serverVersion,
        instructions: (rawInstructions != null && rawInstructions.isNotEmpty)
            ? rawInstructions
            : null,
        sessionId: activeSessionId,
        protocolVersion: negotiatedProtocolVersion,
      ),
      server: activeServer,
    );
  }

  /// Performs the MCP `initialize` handshake and returns server metadata and session ID.
  Future<McpInitializeResult> initialize(McpServerConfig server) async {
    final res = await _initializeInternal(server);
    return res.init;
  }

  /// Initializes the server and discovers its full tool list via `tools/list`,
  /// preserving existing per-tool `enabled` flags when refreshing.
  Future<({McpInitializeResult init, List<McpToolDefinition> tools})>
      discoverServer(McpServerConfig server) async {
    final initRes = await _initializeInternal(server);
    final init = initRes.init;
    var activeServer = initRes.server;
    final existingEnabled = <String, bool>{
      for (final tool in server.tools) tool.name: tool.enabled,
    };

    final discovered = <McpToolDefinition>[];
    String? cursor;
    String? activeSessionId = init.sessionId;
    const int maxPages = 10;

    try {
      for (var page = 0; page < maxPages; page++) {
        final params = <String, dynamic>{
          if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        };
        final payload = <String, dynamic>{
          'jsonrpc': '2.0',
          'id': _nextRequestId++,
          'method': 'tools/list',
          if (params.isNotEmpty) 'params': params,
        };

        final rpc = await _postRpc(
          activeServer,
          payload,
          sessionId: activeSessionId,
        );
        activeServer = rpc.server;
        activeSessionId = rpc.sessionId ?? activeSessionId;

        final result = rpc.body['result'];
        if (result is! Map) break;

        final rawTools = result['tools'];
        if (rawTools is List) {
          for (final entry in rawTools) {
            if (entry is Map) {
              final parsed =
                  McpToolDefinition.fromJson(Map<String, dynamic>.from(entry));
              final preservedEnabled = existingEnabled[parsed.name] ?? true;
              discovered.add(parsed.copyWith(enabled: preservedEnabled));
            }
          }
        }

        final nextCursor = result['nextCursor']?.toString();
        if (nextCursor == null || nextCursor.isEmpty || nextCursor == cursor) {
          break;
        }
        cursor = nextCursor;
      }

      return (init: init, tools: discovered);
    } finally {
      if (activeSessionId != null && activeSessionId.trim().isNotEmpty) {
        await closeSession(activeServer, activeSessionId);
      }
    }
  }

  /// Calls a tool on [server] via `tools/call`, returning structured error
  /// status (`isError`), refreshed [McpServerConfig], and session ID.
  ///
  /// Initializes a session first when [sessionId] is null, and closes that
  /// session via HTTP `DELETE` when [closeSessionOnComplete] is `true`.
  Future<McpToolCallResult> callToolDetailed(
    McpServerConfig server, {
    required String toolName,
    required Map<String, dynamic> arguments,
    String? sessionId,
    bool closeSessionOnComplete = true,
  }) async {
    var activeServer = server;
    String? activeSessionId = sessionId;
    final createdSession = activeSessionId == null;

    try {
      if (createdSession) {
        final initRes = await _initializeInternal(activeServer);
        activeServer = initRes.server;
        activeSessionId = initRes.init.sessionId;
      }

      final payload = <String, dynamic>{
        'jsonrpc': '2.0',
        'id': _nextRequestId++,
        'method': 'tools/call',
        'params': <String, dynamic>{
          'name': toolName,
          'arguments': arguments,
        },
      };

      final rpc = await _postRpc(
        activeServer,
        payload,
        sessionId: activeSessionId,
      );
      activeServer = rpc.server;
      activeSessionId = rpc.sessionId ?? activeSessionId;

      final result = rpc.body['result'];
      final isError = result is Map && result['isError'] == true;
      final text = McpResponseCodec.extractToolResultText(result);

      return McpToolCallResult(
        text: text,
        isError: isError,
        updatedServer: activeServer,
        sessionId: activeSessionId,
      );
    } finally {
      if (createdSession &&
          closeSessionOnComplete &&
          activeSessionId != null &&
          activeSessionId.trim().isNotEmpty) {
        await closeSession(activeServer, activeSessionId);
      }
    }
  }

  /// Calls a tool on [server] via `tools/call`, initializing a session first
  /// when [sessionId] is null, and returns the joined text output.
  Future<String> callTool(
    McpServerConfig server, {
    required String toolName,
    required Map<String, dynamic> arguments,
    String? sessionId,
  }) async {
    final res = await callToolDetailed(
      server,
      toolName: toolName,
      arguments: arguments,
      sessionId: sessionId,
    );
    return res.text;
  }

  /// Deterministically ranks enabled [tools] by keyword/token relevance against
  /// [query] across `name`, `title`, `description`, and `inputSchema.properties`
  /// keys, returning the top `min(maxTools, enabled.length)` tools.
  static List<McpToolDefinition> shortlistTools(
    String query,
    List<McpToolDefinition> tools, {
    int maxTools = 6,
  }) {
    final enabled = tools.where((t) => t.enabled).toList();
    if (enabled.isEmpty || maxTools <= 0) {
      return const <McpToolDefinition>[];
    }

    final queryTokens = _tokenizeQuery(query);
    final normalizedQuery = query.toLowerCase().trim();

    final scored = <({McpToolDefinition tool, double score, int index})>[];
    for (var i = 0; i < enabled.length; i++) {
      final tool = enabled[i];
      final result = _scoreTool(tool, queryTokens, normalizedQuery);
      scored.add((tool: tool, score: result.score, index: i));
    }

    scored.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      if (cmp != 0) return cmp;
      return a.index.compareTo(b.index);
    });

    final count = min(maxTools, enabled.length);
    return scored.take(count).map((entry) => entry.tool).toList();
  }

  /// 0ms deterministic lexical pre-router that matches [userPrompt] against
  /// enabled [servers] (with at least one enabled tool).
  ///
  /// Uses a strict threshold to avoid false positives on general-knowledge
  /// prompts: returns the best server only when either the server's `name`/`id`
  /// is mentioned directly (`>= 10.0`), OR at least 2 distinct non-stopword
  /// query tokens match with score `>= 8.0` (and a clear lead `>= 2.0` over any
  /// qualifying runner-up).
  static McpServerConfig? matchBestServerHint(
    String userPrompt,
    List<McpServerConfig> servers,
  ) {
    final trimmedPrompt = userPrompt.trim();
    if (trimmedPrompt.isEmpty) return null;

    final candidates =
        servers.where((s) => s.enabled && s.enabledTools.isNotEmpty).toList();
    if (candidates.isEmpty) return null;

    final queryTokens = _tokenizeQuery(trimmedPrompt);
    if (queryTokens.isEmpty) return null;
    final uniqueQueryTokens = queryTokens.toSet().toList();
    final normalizedPrompt = tokenizeMcpIdentifier(trimmedPrompt).join(' ');

    final scored = <({
      McpServerConfig server,
      double score,
      bool qualifies,
      int index,
    })>[];

    for (var i = 0; i < candidates.length; i++) {
      final server = candidates[i];
      double score = 0.0;
      bool directNameMatch = false;
      final matchedTokens = <String>{};

      final namePhrase = tokenizeMcpIdentifier(server.name).join(' ');
      final idPhrase = tokenizeMcpIdentifier(server.id).join(' ');
      final compactName = namePhrase.replaceAll(' ', '');
      final compactId = idPhrase.replaceAll(' ', '');

      if ((namePhrase.length >= 3 &&
              _containsWholePhrase(normalizedPrompt, namePhrase)) ||
          (idPhrase.length >= 3 &&
              _containsWholePhrase(normalizedPrompt, idPhrase)) ||
          (compactName.length >= 4 &&
              _containsWholePhrase(normalizedPrompt, compactName)) ||
          (compactId.length >= 4 &&
              _containsWholePhrase(normalizedPrompt, compactId))) {
        directNameMatch = true;
        score += 10.0;
      }

      final descTokens = tokenizeMcpIdentifier(server.description);
      if (descTokens.isNotEmpty) {
        for (final qToken in uniqueQueryTokens) {
          final matchScore =
              _matchTokenList(qToken, descTokens, exact: 2.5, partial: 1.0);
          if (matchScore > 0) {
            score += matchScore;
            matchedTokens.add(qToken);
          }
        }
      }

      final toolScores =
          <({double score, Set<String> matchedTokens})>[];
      for (final tool in server.enabledTools) {
        final toolScore =
            _scoreTool(tool, uniqueQueryTokens, normalizedPrompt);
        if (toolScore.score > 0) {
          toolScores.add(toolScore);
        }
      }
      toolScores.sort((a, b) => b.score.compareTo(a.score));

      for (final topTool in toolScores.take(2)) {
        score += topTool.score;
        matchedTokens.addAll(topTool.matchedTokens);
      }

      final qualifies = directNameMatch ||
          (matchedTokens.length >= 2 && score >= 8.0);
      scored.add((
        server: server,
        score: score,
        qualifies: qualifies,
        index: i,
      ));
    }

    final qualifying = scored.where((e) => e.qualifies).toList();
    if (qualifying.isEmpty) return null;

    qualifying.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      if (cmp != 0) return cmp;
      return a.index.compareTo(b.index);
    });

    final best = qualifying.first;
    if (qualifying.length >= 2) {
      final runnerUp = qualifying[1];
      if (best.score - runnerUp.score < 2.0) {
        return null;
      }
    }

    return best.server;
  }

  /// Detects an explicit `@<handle>` server mention anywhere in [userPrompt]
  /// (requiring start-of-string or whitespace before `@` so email addresses
  /// such as `user@example.com` are ignored).
  ///
  /// Matches case-insensitively against enabled servers' `id`, slugified
  /// `name`, or `orchestratorToolName` (`mcp_<id>`). When `@<handle>` appears
  /// at the start of [userPrompt], strips the token cleanly; when it appears
  /// mid-sentence (preceded by non-whitespace text), drops only the `@` prefix
  /// so the sentence stays grammatically intact.
  static ({McpServerConfig server, String strippedPrompt})?
      parseExplicitServerMention(
    String userPrompt,
    List<McpServerConfig> servers,
  ) {
    final trimmedPrompt = userPrompt.trim();
    if (trimmedPrompt.isEmpty) return null;

    final enabledServers = servers.where((s) => s.enabled).toList();
    if (enabledServers.isEmpty) return null;

    final mentionRegex = RegExp(r'(?:^|\s)@([a-zA-Z0-9][a-zA-Z0-9_-]*)');
    for (final match in mentionRegex.allMatches(userPrompt)) {
      final rawHandle = match.group(1);
      if (rawHandle == null || rawHandle.isEmpty) continue;

      final handleLower = rawHandle.toLowerCase();
      final handleCompact = handleLower.replaceAll(RegExp(r'[^a-z0-9]'), '');

      for (final server in enabledServers) {
        if (_matchesServerHandle(server, handleLower, handleCompact)) {
          final atIndex = userPrompt.indexOf('@', match.start);
          final before = userPrompt.substring(0, atIndex);
          final after = userPrompt.substring(match.end);
          final isLeadingMention = before.trim().isEmpty;
          final rawStripped =
              isLeadingMention ? after : '$before$rawHandle$after';
          final stripped = rawStripped
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim();
          return (
            server: server,
            strippedPrompt: stripped.isNotEmpty ? stripped : trimmedPrompt,
          );
        }
      }
    }

    return null;
  }

  /// Matches a `@handle` mention against a server's ID, slugified name, or tool alias.
  static bool _matchesServerHandle(
    McpServerConfig server,
    String handleLower,
    String handleCompact,
  ) {
    final idLower = server.id.trim().toLowerCase();
    final idCompact = idLower.replaceAll(RegExp(r'[^a-z0-9]'), '');
    final nameLower = server.name.trim().toLowerCase();
    final nameSlugUnderscore = nameLower
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final nameSlugHyphen = nameSlugUnderscore.replaceAll('_', '-');
    final nameCompact = nameLower.replaceAll(RegExp(r'[^a-z0-9]'), '');
    final toolNameLower = server.orchestratorToolName.toLowerCase();

    if (handleLower == idLower ||
        handleLower == toolNameLower ||
        handleLower == nameSlugUnderscore ||
        handleLower == nameSlugHyphen) {
      return true;
    }
    if (handleCompact.isNotEmpty &&
        (handleCompact == idCompact || handleCompact == nameCompact)) {
      return true;
    }
    return false;
  }

  /// Scores a tool's relevance against `queryTokens` across name, title, schema, and description.
  static ({double score, Set<String> matchedTokens}) _scoreTool(
    McpToolDefinition tool,
    List<String> queryTokens,
    String normalizedQuery,
  ) {
    double score = 0.0;
    final matchedTokens = <String>{};

    if (queryTokens.isNotEmpty) {
      final nameTokens = tokenizeMcpIdentifier(tool.name);
      final titleTokens = tokenizeMcpIdentifier(tool.title);
      final descTokens = tokenizeMcpIdentifier(tool.description);
      final propTokens = <String>[];
      final rawProps = tool.inputSchema['properties'];
      if (rawProps is Map) {
        for (final key in rawProps.keys) {
          propTokens.addAll(tokenizeMcpIdentifier(key.toString()));
        }
      }

      if (normalizedQuery.isNotEmpty &&
          tool.name.toLowerCase() == normalizedQuery) {
        score += 12.0;
      }

      for (final qToken in queryTokens) {
        final nameScore =
            _matchTokenList(qToken, nameTokens, exact: 6.0, partial: 3.0);
        final titleScore =
            _matchTokenList(qToken, titleTokens, exact: 4.0, partial: 2.0);
        final propScore =
            _matchTokenList(qToken, propTokens, exact: 3.0, partial: 1.5);
        final descScore =
            _matchTokenList(qToken, descTokens, exact: 2.0, partial: 1.0);
        final tokenScore = nameScore + titleScore + propScore + descScore;
        if (tokenScore > 0) {
          score += tokenScore;
          matchedTokens.add(qToken);
        }
      }
    }

    return (score: score, matchedTokens: matchedTokens);
  }

  static bool _containsWholePhrase(
    String normalizedHaystack,
    String normalizedNeedle,
  ) {
    if (normalizedHaystack.isEmpty || normalizedNeedle.isEmpty) return false;
    return ' $normalizedHaystack '.contains(' $normalizedNeedle ');
  }

  /// Compacts raw MCP tool output by stripping boilerplate metadata keys
  /// (`$schema`, `disclaimer`, `instructions`, `brand`), collapsing multi-language
  /// JSON maps (>= 3 BCP-47 keys) to [preferredLocale] (or `'en'`), and
  /// normalizing whitespace.
  static String slimMcpResponse(
    String rawText, {
    String preferredLocale = 'en',
  }) =>
      McpResponseCodec.slimMcpResponse(
        rawText,
        preferredLocale: preferredLocale,
      );

  static List<String> _tokenizeQuery(String query) {
    final raw = tokenizeMcpIdentifier(query);
    final filtered = raw
        .where((token) => token.length >= 2 && !mcpStopWords.contains(token))
        .toList();
    return filtered.isNotEmpty ? filtered : raw;
  }

  static double _matchTokenList(
    String queryToken,
    List<String> fieldTokens, {
    required double exact,
    required double partial,
  }) {
    double best = 0.0;
    for (final token in fieldTokens) {
      if (token == queryToken) {
        return exact;
      }
      if (queryToken.length >= 3 &&
          token.length >= 3 &&
          (token.startsWith(queryToken) || queryToken.startsWith(token))) {
        if (partial > best) {
          best = partial;
        }
      }
    }
    return best;
  }
}
