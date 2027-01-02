import 'dart:convert';

import 'package:m3x/m3x.dart';

final RegExp _ctrlToolCallPrefixRegex = RegExp(
  r'<ctrl\d+>\s*call:([a-zA-Z0-9_.:-]+)\s*\{',
  caseSensitive: false,
);
final RegExp _strayCtrlTagRegex = RegExp(
  r'<ctrl\d+>',
  caseSensitive: false,
);
final RegExp _strayResponseTokensRegex = RegExp(
  r'</?untrusted[\s_]tool[\s_]output>|<channel\|>|<\|channel>|<\|im_end\|>|<end_of_turn>|<\|turn>|<turn\|>|<\|call>|<call\|>',
  caseSensitive: false,
);
final RegExp _qwenToolCallBlockRegex = RegExp(
  r'<tool_call>\s*(\{[\s\S]*?\})\s*</tool_call>',
  caseSensitive: false,
);
final RegExp _gemmaNativeToolCallPrefixRegex = RegExp(
  r'(?:^|[\s>`])(?:<\|call>\s*)?call:([a-zA-Z0-9_.:-]+)\s*\{',
  caseSensitive: false,
);

/// Quirk B: malformed JSON only counts as a broken tool call when it carries a tool marker.
final RegExp _toolCallMarkerRegex = RegExp(
  r'''["'](?:tool|function|tool_calls)["']\s*:|["']action["']\s*:\s*["']tool_call["']''',
  caseSensitive: false,
);

const Set<String> _bareToolArgKeys = <String>{
  'request',
  'query',
  'arguments',
  'args',
  'params',
  'tool_name',
  'action',
};

final RegExp _pureGreetingTrailingPunctuation = RegExp(r'[!.,?~…]+$');
final RegExp _openingJsonFenceSuffix =
    RegExp(r'```(?:json)?\s*$', caseSensitive: false);
final RegExp _closingFencePrefix = RegExp(r'^\s*```');
const Set<String> _pureGreetings = {
  'hi',
  'hello',
  'hey',
  'heyo',
  'sup',
  'greetings',
  'привіт',
  'добрий день',
};

/// Strips leaked model control tokens (`<channel|>`, `<end_of_turn>`, etc.)
/// and collapses excess blank lines before committing a response to history.
String sanitizeCommittedResponse(String text) {
  if (text.isEmpty) return '';
  return text
      .replaceAll(_strayResponseTokensRegex, '')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

/// Removes inline `<ctrlN>call:...{...}` tool-call blocks and stray control
/// tokens from thought-process text before displaying or storing it.
String sanitizeThoughtChunk(String input) {
  if (input.isEmpty) return '';
  final out = StringBuffer();
  int cursor = 0;
  for (final match in _ctrlToolCallPrefixRegex.allMatches(input)) {
    if (match.start < cursor) continue;
    final openBrace = match.end - 1;
    final closeBrace = findBalancedBraceEnd(input, openBrace);
    if (closeBrace == -1) continue;
    out.write(input.substring(cursor, match.start));
    int after = closeBrace + 1;
    final tailMatch = RegExp(r'^\s*<ctrl\d+>', caseSensitive: false)
        .firstMatch(input.substring(after));
    if (tailMatch != null) {
      after += tailMatch.end;
    }
    cursor = after;
  }
  out.write(input.substring(cursor));
  return out
      .toString()
      .replaceAll(_strayCtrlTagRegex, '')
      .replaceAll(_strayResponseTokensRegex, '')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

/// Returns `true` if `text` contains a JSON key indicative of a tool call.
bool hasToolCallMarker(String text) => _toolCallMarkerRegex.hasMatch(text);

/// Finds the matching closing `}` index for the `{` at `startIdx`, respecting
/// single/double-quoted strings and backslash escapes; returns `-1` if unclosed.
int findBalancedBraceEnd(String text, int startIdx) {
  int depth = 0;
  bool inString = false;
  int stringQuote = 0;
  bool escapeNext = false;

  for (int i = startIdx; i < text.length; i++) {
    final code = text.codeUnitAt(i);
    if (inString) {
      if (escapeNext) {
        escapeNext = false;
        continue;
      }
      if (code == 0x5C /* '\' */) {
        escapeNext = true;
        continue;
      }
      if (code == stringQuote) {
        inString = false;
        stringQuote = 0;
      }
      continue;
    }
    if (code == 0x22 /* '"' */ || code == 0x27 /* "'" */) {
      inString = true;
      stringQuote = code;
    } else if (code == 0x7B /* '{' */) {
      depth++;
    } else if (code == 0x7D /* '}' */) {
      depth--;
      if (depth == 0) {
        return i;
      }
    }
  }
  return -1;
}

/// Converts relaxed JS/Gemma object syntax (single quotes, unquoted keys,
/// trailing commas) into strict JSON for `jsonDecode`.
String normalizeCtrlObjectToJson(String rawObj) {
  final out = StringBuffer();
  int i = 0;
  while (i < rawObj.length) {
    final ch = rawObj[i];
    if (ch == '"' || ch == "'") {
      final quote = ch;
      out.write('"');
      i++;
      bool escaped = false;
      while (i < rawObj.length) {
        final c = rawObj[i];
        if (escaped) {
          out.write(c);
          escaped = false;
        } else if (c == r'\') {
          out.write(c);
          escaped = true;
        } else if (c == quote) {
          out.write('"');
          i++;
          break;
        } else if (quote == "'" && c == '"') {
          out.write(r'\"');
        } else {
          out.write(c);
        }
        i++;
      }
      continue;
    }
    if (RegExp(r'[A-Za-z_]').hasMatch(ch)) {
      final prevNonWs = _lastNonWhitespaceChar(out);
      if (prevNonWs == '{' || prevNonWs == ',') {
        int end = i + 1;
        while (end < rawObj.length &&
            RegExp(r'[A-Za-z0-9_]').hasMatch(rawObj[end])) {
          end++;
        }
        int afterWs = end;
        while (afterWs < rawObj.length &&
            (rawObj[afterWs] == ' ' ||
                rawObj[afterWs] == '\t' ||
                rawObj[afterWs] == '\n' ||
                rawObj[afterWs] == '\r')) {
          afterWs++;
        }
        if (afterWs < rawObj.length && rawObj[afterWs] == ':') {
          out.write('"');
          out.write(rawObj.substring(i, end));
          out.write('"');
          i = end;
          continue;
        }
      }
    }
    out.write(ch);
    i++;
  }
  return out.toString().replaceAll(RegExp(r',\s*([}\]])'), r'$1');
}

String? _lastNonWhitespaceChar(StringBuffer buf) {
  final s = buf.toString();
  for (int i = s.length - 1; i >= 0; i--) {
    final c = s[i];
    if (c != ' ' && c != '\t' && c != '\n' && c != '\r') {
      return c;
    }
  }
  return null;
}

/// Maps legacy/alias tool names (e.g. `about_paios`) to their canonical IDs.
String canonicalizeToolName(String rawName) {
  final norm = rawName.trim();
  switch (norm.toLowerCase()) {
    case 'about_paios':
    case 'paios_info':
    case 'get_paios_info':
      return 'query_aicore_documentation';
    default:
      return norm;
  }
}

dynamic _canonicalizeSignatureValue(dynamic value) {
  if (value is String) {
    return value.trim();
  }
  if (value is Map) {
    final sortedKeys = value.keys.map((k) => k.toString()).toList()..sort();
    return <String, dynamic>{
      for (final key in sortedKeys)
        key: _canonicalizeSignatureValue(value[key]),
    };
  }
  if (value is List) {
    return value.map(_canonicalizeSignatureValue).toList();
  }
  return value;
}

/// Produces a deterministic deduplication key (`app|tool|sortedJsonArgs`) for
/// preventing duplicate tool invocations within a single turn.
String canonicalToolSignature(
  String tool,
  String? app,
  Map<String, dynamic> args,
) {
  final normTool = canonicalizeToolName(tool).toLowerCase();
  final normApp = (app ?? '').trim().toLowerCase();
  final canonicalArgs = _canonicalizeSignatureValue(args);
  return '$normApp|$normTool|${jsonEncode(canonicalArgs)}';
}

/// Returns `true` when `text` appears to be a malformed or bare-argument
/// tool-call JSON block rather than user-facing prose.
bool looksLikeInvalidToolJson(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return false;

  // Catch bare tool-argument JSON leaked without a "tool" key, e.g.
  // `{ "request": "search tech news 5 minutes ago" }`.
  String candidate = trimmed;
  if (candidate.startsWith('```')) {
    candidate = candidate
        .replaceFirst(RegExp(r'^```[a-zA-Z]*\s*'), '')
        .replaceFirst(RegExp(r'\s*```$'), '')
        .trim();
  }
  if (candidate.startsWith('{') &&
      candidate.endsWith('}') &&
      candidate.length <= 500) {
    try {
      final decoded = jsonDecode(candidate);
      if (decoded is Map &&
          decoded.isNotEmpty &&
          decoded.keys.every(
            (k) => _bareToolArgKeys.contains(k.toString().toLowerCase()),
          )) {
        return true;
      }
    } catch (_) {
      // Fall through to marker-based checks.
    }
  }

  if (!hasToolCallMarker(text)) return false;
  if (M3xToolCallParser.looksLikeIncompleteToolCall(text)) return true;
  if (!trimmed.startsWith('{') && !trimmed.startsWith('```')) return false;
  return RegExp(
    r'''["'](?:tool|method)["']\s*:|["']action["']\s*:\s*["']tool(?:_)?call["']''',
    caseSensitive: false,
  ).hasMatch(trimmed);
}

/// Returns `true` when `userPrompt` is a short standalone greeting (used to
/// suppress accidental tool calls emitted on `"hi"` / `"hello"`).
bool isPureGreeting(String userPrompt) {
  final normalized = userPrompt
      .trim()
      .toLowerCase()
      .replaceAll(_pureGreetingTrailingPunctuation, '')
      .trim();
  return _pureGreetings.contains(normalized);
}

/// Strips an accidental trailing JSON tool-call block (complete or truncated)
/// when conversational or refusal prose precedes it. Returns `null` if no
/// such block with preceding prose is present.
String? stripGreetingAccidentalToolBlock(String text) {
  for (int i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) != 0x7B /* '{' */) continue;

    final endIdx = findBalancedBraceEnd(text, i);
    final bool isToolJson = endIdx != -1
        ? M3xToolCallParser.extract(text.substring(i, endIdx + 1)) != null
        : M3xToolCallParser.looksLikeIncompleteToolCall(text.substring(i));
    if (!isToolJson) {
      if (endIdx != -1) i = endIdx;
      continue;
    }

    int blockStart = i;
    final fenceMatch =
        _openingJsonFenceSuffix.firstMatch(text.substring(0, i));
    if (fenceMatch != null) {
      blockStart = fenceMatch.start;
    }

    final before = text.substring(0, blockStart).trimRight();
    if (before.isEmpty) {
      return null;
    }

    if (endIdx == -1) {
      return before;
    }

    int blockEnd = endIdx + 1;
    final closeFence = _closingFencePrefix.firstMatch(text.substring(blockEnd));
    if (closeFence != null) {
      blockEnd += closeFence.end;
    }
    final after = text.substring(blockEnd).trimLeft();
    return after.isEmpty ? before : '$before\n\n$after'.trim();
  }
  return null;
}

/// Normalizes a native model tool name and arguments into the canonical
/// `{'tool': ..., 'app': ..., 'arguments': ...}` map expected by the runner.
Map<String, dynamic>? buildNativeToolCallMap(
  String rawName,
  Map<String, dynamic> argsMap, {
  String? explicitApp,
  required bool Function(String toolName) isKnownTool,
}) {
  String toolName =
      rawName.contains(':') ? rawName.split(':').last.trim() : rawName.trim();
  if (toolName.isEmpty) return null;
  String? appName = explicitApp?.trim();
  if ((appName == null || appName.isEmpty) &&
      toolName.contains('.') &&
      !isKnownTool(toolName)) {
    final parts = toolName.split('.');
    if (parts.length == 2 && isKnownTool(parts[1])) {
      appName = parts[0];
      toolName = parts[1];
    }
  }
  return <String, dynamic>{
    'tool': toolName,
    if (appName != null && appName.isNotEmpty) 'app': appName,
    'arguments': argsMap,
  };
}

/// Extracts a Gemini Nano `<ctrlN>call:toolName{...}` tool invocation if present.
Map<String, dynamic>? extractCtrlToolCall(
  String text, {
  required bool Function(String toolName) isKnownTool,
}) {
  for (final match in _ctrlToolCallPrefixRegex.allMatches(text)) {
    final rawName = match.group(1)?.trim() ?? '';
    if (rawName.isEmpty) continue;
    final openBrace = match.end - 1;
    final closeBrace = findBalancedBraceEnd(text, openBrace);
    if (closeBrace == -1) continue;
    final rawArgs = text.substring(openBrace, closeBrace + 1);
    Map<String, dynamic>? argsMap;
    try {
      final decoded = jsonDecode(rawArgs);
      if (decoded is Map) {
        argsMap = Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    if (argsMap == null) {
      try {
        final normalized = normalizeCtrlObjectToJson(rawArgs);
        final decoded = jsonDecode(normalized);
        if (decoded is Map) {
          argsMap = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    if (argsMap == null) continue;

    final built = buildNativeToolCallMap(
      rawName,
      argsMap,
      isKnownTool: isKnownTool,
    );
    if (built != null) return built;
  }
  return null;
}

/// Extracts native small-model tool calls emitted in Qwen/Hermes
/// `<tool_call>{...}</tool_call>` or Gemma 4 `call:name{...}` formats.
Map<String, dynamic>? extractNativeSmallModelToolCall(
  String text, {
  required bool Function(String toolName) isKnownTool,
}) {
  // 1. Qwen / Hermes native <tool_call>{...}</tool_call> JSON blocks
  for (final match in _qwenToolCallBlockRegex.allMatches(text)) {
    final rawJson = match.group(1)?.trim() ?? '';
    if (rawJson.isEmpty) continue;
    dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (_) {
      try {
        decoded = jsonDecode(normalizeCtrlObjectToJson(rawJson));
      } catch (_) {}
    }
    if (decoded is! Map) continue;
    final map = Map<String, dynamic>.from(decoded);
    String? rawName = (map['name'] ?? map['tool'])?.toString().trim();
    dynamic rawArgs = map['arguments'] ?? map['args'] ?? map['parameters'];
    if ((rawName == null || rawName.isEmpty) && map['function'] is Map) {
      final fn = Map<String, dynamic>.from(map['function'] as Map);
      rawName = fn['name']?.toString().trim();
      rawArgs ??= fn['arguments'] ?? fn['args'] ?? fn['parameters'];
    }
    if (rawName == null || rawName.isEmpty) continue;
    Map<String, dynamic> argsMap = <String, dynamic>{};
    if (rawArgs is Map) {
      argsMap = Map<String, dynamic>.from(rawArgs);
    } else if (rawArgs is String && rawArgs.trim().isNotEmpty) {
      try {
        final parsedArgs = jsonDecode(rawArgs.trim());
        if (parsedArgs is Map) {
          argsMap = Map<String, dynamic>.from(parsedArgs);
        }
      } catch (_) {}
    }
    final built = buildNativeToolCallMap(
      rawName,
      argsMap,
      explicitApp: map['app']?.toString(),
      isKnownTool: isKnownTool,
    );
    if (built != null) return built;
  }

  // 2. Gemma 4 native call:name{...} or <|call>call:name{...}<call|> blocks
  for (final match in _gemmaNativeToolCallPrefixRegex.allMatches(text)) {
    final rawName = match.group(1)?.trim() ?? '';
    if (rawName.isEmpty) continue;
    final openBrace = match.end - 1;
    final closeBrace = findBalancedBraceEnd(text, openBrace);
    if (closeBrace == -1) continue;
    final rawArgs = text
        .substring(openBrace, closeBrace + 1)
        .replaceAll('<|"|>', '"');
    Map<String, dynamic>? argsMap;
    try {
      final decoded = jsonDecode(rawArgs);
      if (decoded is Map) {
        argsMap = Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    if (argsMap == null) {
      try {
        final normalized = normalizeCtrlObjectToJson(rawArgs);
        final decoded = jsonDecode(normalized);
        if (decoded is Map) {
          argsMap = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    if (argsMap == null) continue;
    final built = buildNativeToolCallMap(
      rawName,
      argsMap,
      isKnownTool: isKnownTool,
    );
    if (built != null) return built;
  }

  return null;
}

/// Returns `true` when a tool error reflects transport/availability failure
/// rather than a recoverable argument validation error.
bool isInfrastructureToolError(String message) {
  final low = message.toLowerCase();
  return low.contains('is not running') ||
      low.contains('timed out') ||
      low.contains('timeout') ||
      low.contains('not implemented') ||
      low.contains('headless_overlay_required') ||
      low.contains('mesh communication error') ||
      low.contains('no response from contentprovider') ||
      low.contains('disabled in paios settings') ||
      low.contains('connection failed') ||
      low.contains('connection refused') ||
      low.contains('connection error') ||
      low.contains('failed to connect');
}

/// Extracts an error message from a tool result map that returned
/// `found: false` or `success: false` alongside a non-empty `error` string.
String? extractSoftToolError(Map<String, dynamic>? resultMap) {
  if (resultMap == null) return null;
  if ((resultMap['found'] == false || resultMap['success'] == false) &&
      resultMap['error'] != null) {
    final msg = resultMap['error'].toString().trim();
    if (msg.isNotEmpty) return msg;
  }
  return null;
}

/// Returns `true` when a synthesis response raw-echoes internal `[TOOL RESULT:`
/// markers or key/value fields instead of natural prose.
bool looksLikeUnformattedToolEcho(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return true;
  if (trimmed.contains('[TOOL RESULT:')) return true;
  if (RegExp(r"^The tool '[^']+' from '[^']+' returned:", caseSensitive: false)
      .hasMatch(trimmed)) {
    return true;
  }
  if (RegExp(r'\bfound\s*:\s*true\b', caseSensitive: false).hasMatch(trimmed) &&
      RegExp(r'\b(extract|description|url|details)\s*:', caseSensitive: false)
          .hasMatch(trimmed)) {
    return true;
  }
  return false;
}

/// Returns `true` when the model claims "everything is normal" / "no incidents"
/// even though the preceding tool call failed.
bool looksLikeHallucinatedNormalOnError(
  String text, {
  required bool lastToolFailed,
}) {
  if (!lastToolFailed) return false;
  final low = text.toLowerCase();
  return low.contains('no incidents') ||
      low.contains('no active incidents') ||
      low.contains('no ongoing incidents') ||
      low.contains('everything is normal') ||
      low.contains('all systems are operational');
}

/// Formats a compact retry hint instructing the model to fix arguments or
/// call a prerequisite discovery tool after a recoverable tool failure.
String buildRecoverableErrorHint(String toolName, String errorMessage) {
  return 'Tool call "$toolName" failed: $errorMessage. '
      'Inspect the available tool schemas and retry once with valid parameters '
      '(or call a prerequisite discovery/list tool first if an identifier is missing), '
      'or explain the issue clearly if it cannot be resolved.';
}
