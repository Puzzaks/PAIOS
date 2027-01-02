import 'dart:convert';

import 'mcp_models.dart';

/// Stateless JSON-RPC 2.0, Server-Sent Events (SSE), and MCP response codec
/// helpers (parsing, content-block flattening, error formatting, and response
/// slimming).
abstract final class McpResponseCodec {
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

  /// Decodes UTF-8 response bytes, falling back to [fallbackBody] if malformed.
  static String safeDecodeBody(List<int> bodyBytes, String fallbackBody) {
    try {
      return utf8.decode(bodyBytes);
    } catch (_) {
      return fallbackBody;
    }
  }

  /// Case-insensitively extracts a header value from [headers].
  static String? extractHeader(Map<String, String> headers, String name) {
    final target = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == target) {
        return entry.value;
      }
    }
    return null;
  }

  /// Formats a non-2xx HTTP response into an [McpException] with a bounded
  /// preview of [rawBody].
  static McpException buildHttpError({
    required int statusCode,
    required Uri uri,
    required String rawBody,
    String? wwwAuthenticate,
  }) {
    final snippet = rawBody.trim();
    final preview =
        snippet.length > 240 ? '${snippet.substring(0, 240)}…' : snippet;
    return McpException(
      'HTTP $statusCode from $uri'
      '${preview.isNotEmpty ? ': $preview' : ''}',
      statusCode: statusCode,
      wwwAuthenticate: wwwAuthenticate,
    );
  }

  /// Parses an MCP HTTP response body as either `text/event-stream` (SSE) or
  /// plain JSON-RPC 2.0, and throws [McpException] if a JSON-RPC `error` object
  /// is present.
  static Map<String, dynamic> parseRpcResponse(
    String rawBody, {
    required String contentType,
    required Object? expectedId,
  }) {
    final normalizedType = contentType.toLowerCase();
    final Map<String, dynamic> parsedBody;
    if (normalizedType.contains('text/event-stream') ||
        looksLikeSse(rawBody)) {
      parsedBody = parseSseJsonRpc(rawBody, expectedId: expectedId);
    } else {
      parsedBody = parsePlainJsonRpc(rawBody, expectedId: expectedId);
    }
    throwIfRpcError(parsedBody);
    return parsedBody;
  }

  /// Throws an [McpException] if [parsedBody] contains a JSON-RPC `error` map.
  static void throwIfRpcError(Map<String, dynamic> parsedBody) {
    final rpcError = parsedBody['error'];
    if (rpcError is Map) {
      final code = rpcError['code'] is int ? rpcError['code'] as int : null;
      final msg = rpcError['message']?.toString() ?? jsonEncode(rpcError);
      throw McpException(
        'JSON-RPC error${code != null ? ' ($code)' : ''}: $msg',
        rpcCode: code,
      );
    }
  }

  /// Heuristic check for whether [body] is formatted as a Server-Sent Events
  /// stream.
  static bool looksLikeSse(String body) {
    for (final line in body.split('\n')) {
      final trimmed = line.trimLeft();
      if (trimmed.isEmpty) continue;
      return trimmed.startsWith('data:') || trimmed.startsWith('event:');
    }
    return false;
  }

  /// Parses a plain JSON-RPC 2.0 object or batch array response.
  static Map<String, dynamic> parsePlainJsonRpc(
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
      final picked = pickRpcMessage(maps, expectedId: expectedId);
      if (picked != null) return picked;
    }

    throw const McpException('Expected JSON object in JSON-RPC response.');
  }

  /// Parses an SSE (`text/event-stream`) payload and selects the matching
  /// JSON-RPC message.
  static Map<String, dynamic> parseSseJsonRpc(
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

    final picked = pickRpcMessage(candidates, expectedId: expectedId);
    if (picked == null) {
      throw const McpException(
        'No JSON-RPC message found in text/event-stream response.',
      );
    }
    return picked;
  }

  /// Selects the most relevant JSON-RPC message from [messages], preferring
  /// an exact [expectedId] match, then any `result`/`error` envelope, then the
  /// last message.
  static Map<String, dynamic>? pickRpcMessage(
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

  /// Flattens an MCP `tools/call` `result` object (including `content` blocks,
  /// `structuredContent`, or raw strings) into a single plain-text payload.
  static String extractToolResultText(dynamic result) {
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

  /// Recursively strips boilerplate keys, collapses >= 3-key locale maps to the preferred
  /// locale, and normalizes whitespace inside JSON payloads.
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

  /// Selects the best value from a locale-keyed map (exact -> primary -> prefix -> `en` -> first).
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
    final normalizedNewlines =
        text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = normalizedNewlines.split('\n').map((line) {
      return line.replaceAll(RegExp(r'[ \t]{2,}'), ' ').trimRight();
    }).join('\n');
    return lines.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  }
}
