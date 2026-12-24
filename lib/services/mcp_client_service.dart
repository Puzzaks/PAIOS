import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'mcp_oauth_service.dart';

/// Authorization mode for a remote MCP server connection.
enum McpAuthType { none, bearer, apiKey, oauth }

/// Where an API key credential is attached to outgoing MCP HTTP requests.
enum McpApiKeyLocation { header, query }

/// Exception thrown by [McpClientService] on transport, protocol, or JSON-RPC errors.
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
      final tokens = McpClientService._tokenizeIdentifier(source)
          .where(
            (t) =>
                t.length >= 2 && !McpClientService._stopWords.contains(t),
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
    this.protocolVersion = McpClientService.protocolVersion,
  });
}

/// Detailed result returned by [McpClientService.callToolDetailed].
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

/// Pure-Dart Remote MCP (Streamable HTTP `2025-03-26`) client.
///
/// Supports both `application/json` and `text/event-stream` (SSE) responses
/// with `mcp-session-id` propagation and zero `dart:io` dependencies.
class McpClientService {
  static const String protocolVersion = '2025-03-26';

  static const Set<String> _stopWords = <String>{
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

  static const Set<String> _boilerplateKeys = <String>{
    r'$schema',
    'disclaimer',
    'instructions',
    'brand',
    'relatedarticles',
    'categoryguide',
    'installevidence',
    'whymatched',
    'directoryurl',
  };

  static const Set<String> _knownLocaleCodes = <String>{
    'en',
    'de',
    'fr',
    'ja',
    'zh',
    'es',
    'pt',
    'ar',
    'ko',
    'uk',
    'ru',
    'it',
    'nl',
    'pl',
    'tr',
    'vi',
    'hi',
    'id',
    'sv',
    'cs',
    'he',
    'th',
    'da',
    'fi',
    'no',
    'ro',
    'hu',
    'el',
    'bg',
    'sr',
    'hr',
    'sk',
    'sl',
    'lt',
    'lv',
    'et',
    'fa',
    'ur',
    'bn',
    'ta',
    'te',
    'ms',
    'tl',
  };

  static final RegExp _bcp47Pattern =
      RegExp(r'^[a-z]{2}(?:-[a-zA-Z]{2,4})?$');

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

      final location = _extractHeader(response.headers, 'location')?.trim();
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
      final wwwAuth = _extractHeader(response.headers, 'www-authenticate');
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
      final snippet = _safeDecodeBody(response).trim();
      final preview =
          snippet.length > 240 ? '${snippet.substring(0, 240)}…' : snippet;
      throw McpException(
        'HTTP ${response.statusCode} from $uri'
        '${preview.isNotEmpty ? ': $preview' : ''}',
        statusCode: response.statusCode,
        wwwAuthenticate: _extractHeader(response.headers, 'www-authenticate'),
      );
    }

    final returnedSessionId =
        _extractHeader(response.headers, 'mcp-session-id') ?? sessionId;

    final rawBody = _safeDecodeBody(response).trim();
    if (rawBody.isEmpty) {
      return (
        body: <String, dynamic>{},
        sessionId: returnedSessionId,
        server: activeServer,
      );
    }

    final contentType =
        (_extractHeader(response.headers, 'content-type') ?? '').toLowerCase();
    final expectedId = payload['id'];

    final Map<String, dynamic> parsedBody;
    if (contentType.contains('text/event-stream') ||
        _looksLikeSse(rawBody)) {
      parsedBody = _parseSseJsonRpc(rawBody, expectedId: expectedId);
    } else {
      parsedBody = _parsePlainJsonRpc(rawBody, expectedId: expectedId);
    }

    final rpcError = parsedBody['error'];
    if (rpcError is Map) {
      final code = rpcError['code'] is int ? rpcError['code'] as int : null;
      final msg = rpcError['message']?.toString() ?? jsonEncode(rpcError);
      throw McpException(
        'JSON-RPC error${code != null ? ' ($code)' : ''}: $msg',
        rpcCode: code,
      );
    }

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
      final text = _extractToolResultText(result);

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

  static String _extractToolResultText(dynamic result) {
    if (result == null) {
      return '';
    }
    if (result is String) {
      return result;
    }
    if (result is! Map) {
      return jsonEncode(result);
    }

    final content = result['content'];
    if (content is List) {
      final parts = <String>[];
      for (final item in content) {
        if (item is Map) {
          final type = item['type']?.toString();
          if (type == 'text' && item['text'] != null) {
            parts.add(item['text'].toString());
          } else if (item['text'] != null) {
            parts.add(item['text'].toString());
          } else if (type == 'resource' && item['resource'] is Map) {
            final res = item['resource'] as Map;
            if (res['text'] != null) {
              parts.add(res['text'].toString());
            } else if (res['uri'] != null) {
              parts.add(res['uri'].toString());
            }
          } else {
            parts.add(jsonEncode(item));
          }
        } else if (item != null) {
          parts.add(item.toString());
        }
      }
      final joined = parts.where((p) => p.trim().isNotEmpty).join('\n').trim();
      if (joined.isNotEmpty) {
        return joined;
      }
    }

    if (result['structuredContent'] != null) {
      return jsonEncode(result['structuredContent']);
    }
    if (result['text'] != null) {
      return result['text'].toString();
    }
    return jsonEncode(result);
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
    final normalizedPrompt = _tokenizeIdentifier(trimmedPrompt).join(' ');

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

      final namePhrase = _tokenizeIdentifier(server.name).join(' ');
      final idPhrase = _tokenizeIdentifier(server.id).join(' ');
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

      final descTokens = _tokenizeIdentifier(server.description);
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

  static ({double score, Set<String> matchedTokens}) _scoreTool(
    McpToolDefinition tool,
    List<String> queryTokens,
    String normalizedQuery,
  ) {
    double score = 0.0;
    final matchedTokens = <String>{};

    if (queryTokens.isNotEmpty) {
      final nameTokens = _tokenizeIdentifier(tool.name);
      final titleTokens = _tokenizeIdentifier(tool.title);
      final descTokens = _tokenizeIdentifier(tool.description);
      final propTokens = <String>[];
      final rawProps = tool.inputSchema['properties'];
      if (rawProps is Map) {
        for (final key in rawProps.keys) {
          propTokens.addAll(_tokenizeIdentifier(key.toString()));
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
  }) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return '';

    final normalizedLocale = preferredLocale.trim().toLowerCase();
    final primaryLocale = normalizedLocale.contains('-')
        ? normalizedLocale.split('-').first
        : (normalizedLocale.contains('_')
            ? normalizedLocale.split('_').first
            : normalizedLocale);

    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map || decoded is List) {
        final slimmed = _slimJsonValue(
          decoded,
          normalizedLocale: normalizedLocale.isEmpty ? 'en' : normalizedLocale,
          primaryLocale: primaryLocale.isEmpty ? 'en' : primaryLocale,
        );
        return jsonEncode(slimmed);
      }
    } catch (_) {
      // Fall through to plain-text normalization.
    }

    return _collapsePlainTextWhitespace(trimmed);
  }

  static dynamic _slimJsonValue(
    dynamic value, {
    required String normalizedLocale,
    required String primaryLocale,
  }) {
    if (value is List) {
      return value
          .map(
            (e) => _slimJsonValue(
              e,
              normalizedLocale: normalizedLocale,
              primaryLocale: primaryLocale,
            ),
          )
          .toList();
    }

    if (value is Map) {
      final stringKeys = value.keys.map((k) => k.toString()).toList();
      final localeKeyMatches = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = entry.key.toString();
        if (_isLocaleKey(key)) {
          localeKeyMatches[key.toLowerCase().replaceAll('_', '-')] = entry.value;
        }
      }

      if (localeKeyMatches.length >= 3 &&
          localeKeyMatches.length * 2 >= stringKeys.length) {
        final chosen = _pickPreferredLocaleValue(
          localeKeyMatches,
          normalizedLocale: normalizedLocale,
          primaryLocale: primaryLocale,
        );
        return _slimJsonValue(
          chosen,
          normalizedLocale: normalizedLocale,
          primaryLocale: primaryLocale,
        );
      }

      final cleaned = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = entry.key.toString();
        if (_boilerplateKeys.contains(key.toLowerCase())) {
          continue;
        }
        final slimmedVal = _slimJsonValue(
          entry.value,
          normalizedLocale: normalizedLocale,
          primaryLocale: primaryLocale,
        );
        if (slimmedVal == null ||
            (slimmedVal is String && slimmedVal.isEmpty)) {
          continue;
        }
        cleaned[key] = slimmedVal;
      }
      return cleaned;
    }

    if (value is String) {
      return _collapsePlainTextWhitespace(value);
    }

    return value;
  }

  static bool _isLocaleKey(String key) {
    final normalized = key.trim().toLowerCase().replaceAll('_', '-');
    if (normalized.isEmpty) return false;
    if (_knownLocaleCodes.contains(normalized)) return true;
    if (!_bcp47Pattern.hasMatch(normalized)) return false;
    final primary = normalized.split('-').first;
    return _knownLocaleCodes.contains(primary);
  }

  static dynamic _pickPreferredLocaleValue(
    Map<String, dynamic> localeMap, {
    required String normalizedLocale,
    required String primaryLocale,
  }) {
    final fullKey = normalizedLocale.replaceAll('_', '-');
    if (localeMap.containsKey(fullKey)) return localeMap[fullKey];
    if (localeMap.containsKey(primaryLocale)) return localeMap[primaryLocale];
    for (final entry in localeMap.entries) {
      if (entry.key.startsWith('$primaryLocale-')) {
        return entry.value;
      }
    }
    if (localeMap.containsKey('en')) return localeMap['en'];
    for (final entry in localeMap.entries) {
      if (entry.key.startsWith('en-')) {
        return entry.value;
      }
    }
    return localeMap.values.first;
  }

  static String _collapsePlainTextWhitespace(String text) {
    final normalizedNewlines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = normalizedNewlines.split('\n').map((line) {
      return line.replaceAll(RegExp(r'[ \t]{2,}'), ' ').trimRight();
    }).join('\n');
    return lines.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  }

  static String _safeDecodeBody(http.Response response) {
    try {
      return utf8.decode(response.bodyBytes);
    } catch (_) {
      return response.body;
    }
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

  static bool _looksLikeSse(String body) {
    for (final line in body.split('\n')) {
      final trimmed = line.trimLeft();
      if (trimmed.isEmpty) continue;
      return trimmed.startsWith('data:') || trimmed.startsWith('event:');
    }
    return false;
  }

  static Map<String, dynamic> _parsePlainJsonRpc(
    String rawBody, {
    required Object? expectedId,
  }) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(rawBody);
    } catch (e) {
      throw McpException('Invalid JSON-RPC response: $e');
    }

    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }

    if (decoded is List) {
      final maps = <Map<String, dynamic>>[
        for (final item in decoded)
          if (item is Map) Map<String, dynamic>.from(item),
      ];
      final picked = _pickRpcMessage(maps, expectedId: expectedId);
      if (picked != null) return picked;
    }

    throw const McpException('Expected JSON object in JSON-RPC response.');
  }

  static Map<String, dynamic> _parseSseJsonRpc(
    String rawBody, {
    required Object? expectedId,
  }) {
    final candidates = <Map<String, dynamic>>[];
    final dataBuffer = StringBuffer();

    void flushEvent() {
      final eventData = dataBuffer.toString().trim();
      dataBuffer.clear();
      if (eventData.isEmpty) return;
      try {
        final decoded = jsonDecode(eventData);
        if (decoded is Map) {
          candidates.add(Map<String, dynamic>.from(decoded));
        } else if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              candidates.add(Map<String, dynamic>.from(item));
            }
          }
        }
      } catch (_) {
        // Ignore non-JSON SSE events (e.g., heartbeats or status comments).
      }
    }

    for (final rawLine in rawBody.split(RegExp(r'\r?\n'))) {
      if (rawLine.isEmpty) {
        flushEvent();
        continue;
      }
      if (rawLine.startsWith(':')) continue;
      if (rawLine.startsWith('data:')) {
        var value = rawLine.substring(5);
        if (value.startsWith(' ')) {
          value = value.substring(1);
        }
        if (dataBuffer.isNotEmpty) {
          dataBuffer.write('\n');
        }
        dataBuffer.write(value);
      }
    }
    flushEvent();

    final picked = _pickRpcMessage(candidates, expectedId: expectedId);
    if (picked == null) {
      throw const McpException(
        'No JSON-RPC message found in text/event-stream response.',
      );
    }
    return picked;
  }

  static Map<String, dynamic>? _pickRpcMessage(
    List<Map<String, dynamic>> messages, {
    required Object? expectedId,
  }) {
    if (messages.isEmpty) return null;
    if (expectedId != null) {
      for (final msg in messages) {
        if (msg['id'] == expectedId) {
          return msg;
        }
      }
    }
    for (final msg in messages) {
      if (msg.containsKey('result') || msg.containsKey('error')) {
        return msg;
      }
    }
    return messages.last;
  }

  static List<String> _tokenizeQuery(String query) {
    final raw = _tokenizeIdentifier(query);
    final filtered = raw
        .where((token) => token.length >= 2 && !_stopWords.contains(token))
        .toList();
    return filtered.isNotEmpty ? filtered : raw;
  }

  static List<String> _tokenizeIdentifier(String text) {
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
