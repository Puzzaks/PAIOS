import 'dart:math';

/// Default MCP Streamable HTTP protocol version supported by PAIOS.
const String kMcpProtocolVersion = '2025-03-26';

/// Common English stop-words ignored during deterministic MCP lexical matching
/// and orchestrator description generation.
const Set<String> mcpStopWords = <String>{
  'the',
  'and',
  'for',
  'with',
  'from',
  'that',
  'this',
  'what',
  'which',
  'where',
  'when',
  'who',
  'why',
  'how',
  'are',
  'was',
  'were',
  'can',
  'could',
  'would',
  'should',
  'you',
  'your',
  'our',
  'their',
  'have',
  'has',
  'had',
  'not',
  'but',
  'all',
  'any',
  'some',
  'into',
  'about',
  'than',
  'then',
  'them',
  'they',
  'will',
  'just',
  'please',
  'show',
  'tell',
  'give',
  'get',
  'use',
  'of',
  'to',
  'in',
  'on',
  'at',
  'by',
  'is',
  'it',
  'as',
  'an',
  'or',
  'be',
  'do',
  'if',
  'we',
  'my',
  'me',
  'so',
  'no',
  'up',
};

/// Splits an identifier or free-form label on camelCase boundaries and
/// non-alphanumeric delimiters into lowercase tokens.
List<String> tokenizeMcpIdentifier(String text) {
  if (text.trim().isEmpty) return const <String>[];
  // Split camelCase boundaries before lowercasing.
  final separated = text.replaceAllMapped(
    RegExp(r'([a-z0-9])([A-Z])'),
    (m) => '${m.group(1)} ${m.group(2)}',
  );
  return separated
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9]+'))
      .where((t) => t.isNotEmpty)
      .toList();
}

/// Authorization mode for a remote MCP server connection.
enum McpAuthType { none, bearer, apiKey, oauth }

/// Where an API key credential is attached to outgoing MCP HTTP requests.
enum McpApiKeyLocation { header, query }

/// Exception thrown by `McpClientService` on transport, protocol, or JSON-RPC errors.
class McpException implements Exception {
  final String message;
  final int? statusCode;
  final int? rpcCode;
  final String? wwwAuthenticate;

  const McpException(
    this.message, {
    this.statusCode,
    this.rpcCode,
    this.wwwAuthenticate,
  });

  @override
  String toString() => 'McpException: $message';
}

/// Definition of a single MCP tool exposed by a remote MCP server.
class McpToolDefinition {
  final String name;
  final String title;
  final String description;
  final Map<String, dynamic> inputSchema;
  final bool enabled;
  final bool? readOnlyHint;
  final bool? destructiveHint;
  final bool? idempotentHint;

  const McpToolDefinition({
    required this.name,
    this.title = '',
    this.description = '',
    this.inputSchema = const <String, dynamic>{},
    this.enabled = true,
    this.readOnlyHint,
    this.destructiveHint,
    this.idempotentHint,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'title': title,
        'description': description,
        'inputSchema': inputSchema,
        'enabled': enabled,
        if (readOnlyHint != null) 'readOnlyHint': readOnlyHint,
        if (destructiveHint != null) 'destructiveHint': destructiveHint,
        if (idempotentHint != null) 'idempotentHint': idempotentHint,
      };

  factory McpToolDefinition.fromJson(Map<String, dynamic> json) {
    final annotations = json['annotations'];
    final annotationsMap = annotations is Map ? annotations : null;
    final annotationTitle = annotationsMap?['title']?.toString();
    bool? parseHint(String key) {
      final fromAnn = annotationsMap?[key];
      if (fromAnn is bool) return fromAnn;
      final fromTop = json[key];
      if (fromTop is bool) return fromTop;
      return null;
    }

    final rawSchema = json['inputSchema'];
    final schema = rawSchema is Map
        ? Map<String, dynamic>.from(rawSchema)
        : const <String, dynamic>{};

    return McpToolDefinition(
      name: (json['name'] ?? '').toString(),
      title: (json['title'] ?? annotationTitle ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      inputSchema: schema,
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      readOnlyHint: parseHint('readOnlyHint'),
      destructiveHint: parseHint('destructiveHint'),
      idempotentHint: parseHint('idempotentHint'),
    );
  }

  McpToolDefinition copyWith({
    String? name,
    String? title,
    String? description,
    Map<String, dynamic>? inputSchema,
    bool? enabled,
    bool? readOnlyHint,
    bool? destructiveHint,
    bool? idempotentHint,
  }) {
    return McpToolDefinition(
      name: name ?? this.name,
      title: title ?? this.title,
      description: description ?? this.description,
      inputSchema: inputSchema ?? this.inputSchema,
      enabled: enabled ?? this.enabled,
      readOnlyHint: readOnlyHint ?? this.readOnlyHint,
      destructiveHint: destructiveHint ?? this.destructiveHint,
      idempotentHint: idempotentHint ?? this.idempotentHint,
    );
  }

  /// Returns a compact, single-line schema tailored for small on-device models:
  /// `"name(arg1: string, arg2?: integer): <description trimmed to 90 chars>"`
  String toCompactSchemaLine() {
    final rawProps = inputSchema['properties'];
    final rawRequired = inputSchema['required'];
    final requiredKeys = <String>{
      if (rawRequired is List)
        for (final item in rawRequired) item.toString(),
    };

    final args = <String>[];
    if (rawProps is Map) {
      for (final entry in rawProps.entries) {
        final key = entry.key.toString();
        if (key.startsWith(r'$')) continue;
        final propDef = entry.value;
        String typeLabel = 'any';
        if (propDef is Map) {
          final rawEnum = propDef['enum'];
          if (rawEnum is List && rawEnum.isNotEmpty && rawEnum.length <= 8) {
            typeLabel = rawEnum.map((e) => '"$e"').join('|');
          } else {
            final rawType = propDef['type'];
            if (rawType is String && rawType.isNotEmpty) {
              typeLabel = rawType;
            } else if (rawType is List && rawType.isNotEmpty) {
              typeLabel = rawType.map((e) => e.toString()).join('|');
            }
          }
        }
        final optionalMarker = requiredKeys.contains(key) ? '' : '?';
        args.add('$key$optionalMarker: $typeLabel');
      }
    }

    final rawDesc = description.trim().isNotEmpty ? description : title;
    final normalizedDesc =
        rawDesc.replaceAll(RegExp(r'\s+'), ' ').trim();
    final trimmedDesc = normalizedDesc.length <= 90
        ? normalizedDesc
        : '${normalizedDesc.substring(0, 89).trimRight()}…';

    final signature = '$name(${args.join(', ')})';
    if (trimmedDesc.isEmpty) {
      return signature;
    }
    return '$signature: $trimmedDesc';
  }

  /// Sanitizes router-produced arguments against [inputSchema] enum constraints
  /// so small models never fail MCP calls over invalid enum literals (e.g.
  /// passing `"linux"` when an `os` enum only allows `["mac", "other"]`).
  Map<String, dynamic> sanitizeArguments(Map<String, dynamic> rawArgs) {
    final rawProps = inputSchema['properties'];
    if (rawProps is! Map) return Map<String, dynamic>.from(rawArgs);
    final rawRequired = inputSchema['required'];
    final requiredKeys = <String>{
      if (rawRequired is List)
        for (final item in rawRequired) item.toString(),
    };

    const placeholderLiterals = <String>{
      '',
      'default',
      'none',
      'null',
      'n/a',
      'na',
      'unknown',
      'unspecified',
      'auto',
    };

    final cleaned = <String, dynamic>{};
    for (final entry in rawArgs.entries) {
      final key = entry.key;
      final value = entry.value;
      final isRequired = requiredKeys.contains(key);
      if (value == null) continue;
      if (!isRequired && value is String) {
        if (placeholderLiterals.contains(value.trim().toLowerCase())) {
          continue;
        }
      }
      final propDef = rawProps[key];
      if (propDef is Map && propDef['enum'] is List) {
        final allowed = (propDef['enum'] as List);
        if (allowed.contains(value)) {
          cleaned[key] = value;
          continue;
        }
        final lowerVal = value?.toString().trim().toLowerCase();
        dynamic caseMatch;
        dynamic otherFallback;
        for (final candidate in allowed) {
          final candStr = candidate.toString().toLowerCase();
          if (candStr == lowerVal) {
            caseMatch = candidate;
            break;
          }
          if (candStr == 'other') {
            otherFallback = candidate;
          }
        }
        if (caseMatch != null) {
          cleaned[key] = caseMatch;
        } else if (otherFallback != null) {
          cleaned[key] = otherFallback;
        } else if (requiredKeys.contains(key) && allowed.isNotEmpty) {
          cleaned[key] = allowed.first;
        }
        // If optional and no valid enum match, omit so the MCP server uses its default.
        continue;
      }
      cleaned[key] = value;
    }
    return cleaned;
  }
}

/// Persistent configuration and cached tool catalog for a remote MCP server.
class McpServerConfig {
  final String id;
  final String name;
  final String url;
  final McpAuthType authType;
  final String? bearerToken;
  final String? apiKeyName;
  final String? apiKeyValue;
  final McpApiKeyLocation apiKeyLocation;
  final String? oauthClientId;
  final String? oauthClientSecret;
  final String? oauthAuthorizationEndpoint;
  final String? oauthTokenEndpoint;
  final String? oauthScope;
  final String? oauthAccessToken;
  final String? oauthRefreshToken;
  final DateTime? oauthTokenExpiresAt;
  final bool allowInsecureLanHttp;
  final bool enabled;
  final String description;
  final List<McpToolDefinition> tools;
  final DateTime? lastSyncedAt;
  final String? lastError;

  const McpServerConfig({
    required this.id,
    required this.name,
    required this.url,
    McpAuthType? authType,
    this.bearerToken,
    this.apiKeyName,
    this.apiKeyValue,
    this.apiKeyLocation = McpApiKeyLocation.header,
    this.oauthClientId,
    this.oauthClientSecret,
    this.oauthAuthorizationEndpoint,
    this.oauthTokenEndpoint,
    this.oauthScope,
    this.oauthAccessToken,
    this.oauthRefreshToken,
    this.oauthTokenExpiresAt,
    this.allowInsecureLanHttp = false,
    this.enabled = true,
    this.description = '',
    this.tools = const <McpToolDefinition>[],
    this.lastSyncedAt,
    this.lastError,
  }) : authType = authType ??
            (oauthAccessToken != null && oauthAccessToken != ''
                ? McpAuthType.oauth
                : (bearerToken != null && bearerToken != ''
                    ? McpAuthType.bearer
                    : McpAuthType.none));

  /// Whether the stored OAuth access token has passed its expiration timestamp.
  bool get isOAuthTokenExpired =>
      oauthTokenExpiresAt != null &&
      !DateTime.now().isBefore(oauthTokenExpiresAt!);

  /// Whether this server holds a non-empty OAuth refresh token.
  bool get hasOAuthRefreshToken =>
      (oauthRefreshToken ?? '').trim().isNotEmpty;

  /// Whether this server currently holds a usable OAuth access token (non-empty
  /// and either not expired or backed by a refresh token).
  bool get hasOAuthToken =>
      (oauthAccessToken ?? '').trim().isNotEmpty &&
      (!isOAuthTokenExpired || hasOAuthRefreshToken);

  /// Alias for [hasOAuthToken] indicating a valid, non-expired (or refreshable)
  /// OAuth session.
  bool get hasValidOAuthToken => hasOAuthToken;

  /// Tool name exposed to the top-level orchestrator model for this server.
  String get orchestratorToolName =>
      'mcp_${id.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_')}';

  /// Subset of [tools] that are currently enabled.
  List<McpToolDefinition> get enabledTools =>
      tools.where((t) => t.enabled).toList();

  /// Builds a compact, orchestrator-ready description combining [description]
  /// (trimmed to ~100 chars, or fallback `'<name> (<N> tools)'`) with
  /// deduplicated capability keywords extracted from [enabledTools], bounded
  /// cleanly to [maxChars].
  String buildOrchestratorDescription({int maxChars = 180}) {
    if (maxChars <= 0) return '';

    final enabled = enabledTools;
    final normalizedDesc =
        description.replaceAll(RegExp(r'\s+'), ' ').trim();
    final rawBase = normalizedDesc.isNotEmpty
        ? normalizedDesc
        : '$name (${enabled.length} tools)';

    if (enabled.isEmpty) {
      return _boundAtWordBoundary(rawBase, maxChars);
    }

    final baseLimit = min(100, maxChars);
    final base = _boundAtWordBoundary(rawBase, baseLimit);

    final seenPhrases = <String>{};
    final phrases = <String>[];
    for (final tool in enabled) {
      final source = tool.name.trim().isNotEmpty ? tool.name : tool.title;
      final tokens = tokenizeMcpIdentifier(source)
          .where(
            (t) => t.length >= 2 && !mcpStopWords.contains(t),
          )
          .toList();
      if (tokens.isEmpty) continue;
      final phrase = tokens.join(' ');
      if (seenPhrases.add(phrase)) {
        phrases.add(phrase);
      }
    }

    if (phrases.isEmpty) {
      return base;
    }

    final endsWithPunctuation = base.endsWith('.') ||
        base.endsWith('!') ||
        base.endsWith('?') ||
        base.endsWith('…');
    final prefix = endsWithPunctuation ? '$base Topics: ' : '$base. Topics: ';

    final buffer = StringBuffer(prefix);
    var added = 0;
    for (final phrase in phrases) {
      final chunk = added == 0 ? phrase : ', $phrase';
      if (buffer.length + chunk.length > maxChars) {
        break;
      }
      buffer.write(chunk);
      added++;
    }

    return added > 0 ? buffer.toString() : base;
  }

  static String _boundAtWordBoundary(String text, int maxChars) {
    final trimmed = text.trim();
    if (maxChars <= 0) return '';
    if (trimmed.length <= maxChars) return trimmed;
    if (maxChars == 1) return '…';

    final slice = trimmed.substring(0, maxChars - 1).trimRight();
    final lastSpace = slice.lastIndexOf(' ');
    if (lastSpace >= (maxChars * 0.5).floor()) {
      final head = slice.substring(0, lastSpace).trimRight();
      return '$head…';
    }
    return '$slice…';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'url': url,
        'authType': authType.name,
        'bearerToken': bearerToken,
        'apiKeyName': apiKeyName,
        'apiKeyValue': apiKeyValue,
        'apiKeyLocation': apiKeyLocation.name,
        'oauthClientId': oauthClientId,
        'oauthClientSecret': oauthClientSecret,
        'oauthAuthorizationEndpoint': oauthAuthorizationEndpoint,
        'oauthTokenEndpoint': oauthTokenEndpoint,
        'oauthScope': oauthScope,
        'oauthAccessToken': oauthAccessToken,
        'oauthRefreshToken': oauthRefreshToken,
        'oauthTokenExpiresAt': oauthTokenExpiresAt?.toIso8601String(),
        'allowInsecureLanHttp': allowInsecureLanHttp,
        'enabled': enabled,
        'description': description,
        'tools': tools.map((t) => t.toJson()).toList(),
        'lastSyncedAt': lastSyncedAt?.toIso8601String(),
        'lastError': lastError,
      };

  static McpAuthType _parseAuthType(
    dynamic raw,
    String? bearerToken, [
    String? oauthAccessToken,
  ]) {
    final normalized = raw?.toString().trim().toLowerCase();
    if (normalized != null && normalized.isNotEmpty) {
      for (final value in McpAuthType.values) {
        if (value.name.toLowerCase() == normalized) {
          return value;
        }
      }
    }
    if (oauthAccessToken != null && oauthAccessToken.trim().isNotEmpty) {
      return McpAuthType.oauth;
    }
    if (bearerToken != null && bearerToken.trim().isNotEmpty) {
      return McpAuthType.bearer;
    }
    return McpAuthType.none;
  }

  static McpApiKeyLocation _parseApiKeyLocation(dynamic raw) {
    final normalized = raw?.toString().trim().toLowerCase();
    if (normalized != null && normalized.isNotEmpty) {
      for (final value in McpApiKeyLocation.values) {
        if (value.name.toLowerCase() == normalized) {
          return value;
        }
      }
    }
    return McpApiKeyLocation.header;
  }

  factory McpServerConfig.fromJson(Map<String, dynamic> json) {
    final rawTools = json['tools'];
    final parsedTools = <McpToolDefinition>[
      if (rawTools is List)
        for (final item in rawTools)
          if (item is Map)
            McpToolDefinition.fromJson(Map<String, dynamic>.from(item)),
    ];

    final rawSyncedAt = json['lastSyncedAt'];
    DateTime? parsedSyncedAt;
    if (rawSyncedAt is String && rawSyncedAt.isNotEmpty) {
      parsedSyncedAt = DateTime.tryParse(rawSyncedAt);
    }

    final rawOAuthExpiresAt = json['oauthTokenExpiresAt'];
    DateTime? parsedOAuthExpiresAt;
    if (rawOAuthExpiresAt is String && rawOAuthExpiresAt.isNotEmpty) {
      parsedOAuthExpiresAt = DateTime.tryParse(rawOAuthExpiresAt);
    }

    final bearerToken = json['bearerToken']?.toString();
    final oauthAccessToken = json['oauthAccessToken']?.toString();
    final authType = _parseAuthType(
      json['authType'],
      bearerToken,
      oauthAccessToken,
    );
    final apiKeyLocation = _parseApiKeyLocation(json['apiKeyLocation']);

    return McpServerConfig(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      authType: authType,
      bearerToken: bearerToken,
      apiKeyName: json['apiKeyName']?.toString(),
      apiKeyValue: json['apiKeyValue']?.toString(),
      apiKeyLocation: apiKeyLocation,
      oauthClientId: json['oauthClientId']?.toString(),
      oauthClientSecret: json['oauthClientSecret']?.toString(),
      oauthAuthorizationEndpoint:
          json['oauthAuthorizationEndpoint']?.toString(),
      oauthTokenEndpoint: json['oauthTokenEndpoint']?.toString(),
      oauthScope: json['oauthScope']?.toString(),
      oauthAccessToken: oauthAccessToken,
      oauthRefreshToken: json['oauthRefreshToken']?.toString(),
      oauthTokenExpiresAt: parsedOAuthExpiresAt,
      allowInsecureLanHttp: json['allowInsecureLanHttp'] is bool
          ? json['allowInsecureLanHttp'] as bool
          : false,
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      description: (json['description'] ?? '').toString(),
      tools: parsedTools,
      lastSyncedAt: parsedSyncedAt,
      lastError: json['lastError']?.toString(),
    );
  }

  McpServerConfig copyWith({
    String? id,
    String? name,
    String? url,
    McpAuthType? authType,
    String? bearerToken,
    bool clearBearerToken = false,
    String? apiKeyName,
    bool clearApiKeyName = false,
    String? apiKeyValue,
    bool clearApiKeyValue = false,
    McpApiKeyLocation? apiKeyLocation,
    String? oauthClientId,
    bool clearOAuthClientId = false,
    String? oauthClientSecret,
    bool clearOAuthClientSecret = false,
    String? oauthAuthorizationEndpoint,
    bool clearOAuthAuthorizationEndpoint = false,
    String? oauthTokenEndpoint,
    bool clearOAuthTokenEndpoint = false,
    String? oauthScope,
    bool clearOAuthScope = false,
    String? oauthAccessToken,
    bool clearOAuthAccessToken = false,
    String? oauthRefreshToken,
    bool clearOAuthRefreshToken = false,
    DateTime? oauthTokenExpiresAt,
    bool clearOAuthTokenExpiresAt = false,
    bool clearOAuthTokens = false,
    bool? allowInsecureLanHttp,
    bool? enabled,
    String? description,
    List<McpToolDefinition>? tools,
    DateTime? lastSyncedAt,
    bool clearLastSyncedAt = false,
    String? lastError,
    bool clearLastError = false,
  }) {
    return McpServerConfig(
      id: id ?? this.id,
      name: name ?? this.name,
      url: url ?? this.url,
      authType: authType ?? this.authType,
      bearerToken: clearBearerToken ? null : (bearerToken ?? this.bearerToken),
      apiKeyName: clearApiKeyName ? null : (apiKeyName ?? this.apiKeyName),
      apiKeyValue: clearApiKeyValue ? null : (apiKeyValue ?? this.apiKeyValue),
      apiKeyLocation: apiKeyLocation ?? this.apiKeyLocation,
      oauthClientId:
          clearOAuthClientId ? null : (oauthClientId ?? this.oauthClientId),
      oauthClientSecret: clearOAuthClientSecret
          ? null
          : (oauthClientSecret ?? this.oauthClientSecret),
      oauthAuthorizationEndpoint: clearOAuthAuthorizationEndpoint
          ? null
          : (oauthAuthorizationEndpoint ?? this.oauthAuthorizationEndpoint),
      oauthTokenEndpoint: clearOAuthTokenEndpoint
          ? null
          : (oauthTokenEndpoint ?? this.oauthTokenEndpoint),
      oauthScope: clearOAuthScope ? null : (oauthScope ?? this.oauthScope),
      oauthAccessToken: (clearOAuthAccessToken || clearOAuthTokens)
          ? null
          : (oauthAccessToken ?? this.oauthAccessToken),
      oauthRefreshToken: (clearOAuthRefreshToken || clearOAuthTokens)
          ? null
          : (oauthRefreshToken ?? this.oauthRefreshToken),
      oauthTokenExpiresAt: (clearOAuthTokenExpiresAt || clearOAuthTokens)
          ? null
          : (oauthTokenExpiresAt ?? this.oauthTokenExpiresAt),
      allowInsecureLanHttp: allowInsecureLanHttp ?? this.allowInsecureLanHttp,
      enabled: enabled ?? this.enabled,
      description: description ?? this.description,
      tools: tools ?? this.tools,
      lastSyncedAt:
          clearLastSyncedAt ? null : (lastSyncedAt ?? this.lastSyncedAt),
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Result returned by an MCP `initialize` handshake.
class McpInitializeResult {
  final String serverName;
  final String serverVersion;
  final String? instructions;
  final String? sessionId;
  final String protocolVersion;

  const McpInitializeResult({
    required this.serverName,
    this.serverVersion = '',
    this.instructions,
    this.sessionId,
    this.protocolVersion = kMcpProtocolVersion,
  });
}

/// Detailed result returned by `McpClientService.callToolDetailed`.
class McpToolCallResult {
  final String text;
  final bool isError;
  final McpServerConfig updatedServer;
  final String? sessionId;

  const McpToolCallResult({
    required this.text,
    required this.isError,
    required this.updatedServer,
    this.sessionId,
  });
}
