part of 'local_ai_server.dart';

String _extractMessageText(dynamic rawContent) {
  if (rawContent is String) return rawContent;
  if (rawContent is List) {
    final parts = <String>[];
    for (final part in rawContent) {
      if (part is Map && part['text'] != null) {
        parts.add(part['text'].toString());
      }
    }
    return parts.join('\n');
  }
  return rawContent?.toString() ?? '';
}

List<String> _extractImageDataUrisFromContent(dynamic content) {
  if (content is! List) return const <String>[];
  final uris = <String>[];
  for (final part in content) {
    if (part is! Map) continue;
    final type = part['type']?.toString().trim().toLowerCase() ?? '';
    if (type != 'image_url') continue;
    final rawImageUrl = part['image_url'];
    String? url;
    if (rawImageUrl is Map) {
      url = rawImageUrl['url']?.toString().trim();
    } else if (rawImageUrl is String) {
      url = rawImageUrl.trim();
    }
    if (url != null &&
        RegExp(r'^data:image/[a-zA-Z0-9.+-]+;base64,', caseSensitive: false)
            .hasMatch(url)) {
      uris.add(url);
    }
  }
  return uris;
}

Future<String?> _saveDataUriToTempFile(String dataUri) async {
  final match = RegExp(
    r'^data:image/([a-zA-Z0-9.+-]+);base64,(.*)$',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(dataUri.trim());
  if (match == null) return null;
  final rawExt = (match.group(1) ?? 'jpg').toLowerCase();
  final sanitizedExt = rawExt.replaceAll(RegExp(r'[^a-z0-9]'), '');
  final ext = switch (rawExt) {
    'jpeg' || 'jpg' => 'jpg',
    'png' => 'png',
    'webp' => 'webp',
    'gif' => 'gif',
    _ => sanitizedExt.isEmpty ? 'jpg' : sanitizedExt,
  };
  final b64 = (match.group(2) ?? '').replaceAll(RegExp(r'\s+'), '');
  if (b64.isEmpty) return null;
  try {
    final bytes = base64Decode(b64);
    if (bytes.isEmpty) return null;
    final dir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}paios_api_images',
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final file = File(
      '${dir.path}${Platform.pathSeparator}img_${DateTime.now().microsecondsSinceEpoch}.$ext',
    );
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  } catch (_) {
    return null;
  }
}

Future<void> _deleteTempFile(String? path) async {
  if (path == null || path.isEmpty) return;
  try {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {}
}

List<Map<String, dynamic>> _parseOpenAiTools(dynamic rawTools) {
  if (rawTools is! List) return const <Map<String, dynamic>>[];
  final parsed = <Map<String, dynamic>>[];
  for (final item in rawTools) {
    if (item is! Map) continue;
    final fn = item['function'] is Map
        ? Map<String, dynamic>.from(item['function'] as Map)
        : Map<String, dynamic>.from(item);
    final name = fn['name']?.toString().trim() ?? '';
    if (name.isEmpty) continue;
    parsed.add(<String, dynamic>{
      'name': name,
      'description': fn['description']?.toString().trim() ?? '',
      'parameters': fn['parameters'],
    });
  }
  return parsed;
}

String _buildOpenAiToolInstructions(List<Map<String, dynamic>> tools) {
  if (tools.isEmpty) return '';
  final buf = StringBuffer()
    ..writeln('\n\nAvailable functions:')
    ..writeln('To call a function, reply ONLY with JSON: '
        '{"tool_calls":[{"name":"<name>","arguments":{...}}]}');
  for (final t in tools) {
    buf.write('- ${t['name']}');
    final desc = t['description']?.toString() ?? '';
    if (desc.isNotEmpty) buf.write(': $desc');
    if (t['parameters'] != null) {
      buf.write(' | params=${jsonEncode(t['parameters'])}');
    }
    buf.writeln();
  }
  return buf.toString();
}

String _balanceJsonBrackets(String input) {
  final s = input.trim();
  if (s.isEmpty) return s;
  final stack = <String>[];
  bool inString = false;
  bool escaped = false;
  bool sawRoot = false;

  for (int i = 0; i < s.length; i++) {
    final ch = s[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (ch == r'\') {
        escaped = true;
      } else if (ch == '"') {
        inString = false;
      }
      continue;
    }
    if (ch == '"') {
      inString = true;
    } else if (ch == '{') {
      sawRoot = true;
      stack.add('}');
    } else if (ch == '[') {
      sawRoot = true;
      stack.add(']');
    } else if (ch == '}' || ch == ']') {
      if (stack.isNotEmpty && stack.last == ch) {
        stack.removeLast();
        if (sawRoot && stack.isEmpty) {
          final trailing = s.substring(i + 1).trim();
          if (trailing.isEmpty) return s.substring(0, i + 1);
          if (trailing.length <= 2 &&
              RegExp(r'^[\}\]]+$').hasMatch(trailing)) {
            return s.substring(0, i + 1);
          }
          return s;
        }
      }
    }
  }

  if (!inString && sawRoot && stack.isNotEmpty && stack.length <= 2) {
    return '$s${stack.reversed.join()}';
  }
  return s;
}

List<Map<String, dynamic>> _extractOpenAiToolCalls(
  String text,
  Set<String> allowedNames,
) {
  if (allowedNames.isEmpty) return const <Map<String, dynamic>>[];
  var candidate = text.trim();
  if (candidate.startsWith('```')) {
    candidate = candidate
        .replaceFirst(RegExp(r'^```(?:json)?\s*', caseSensitive: false), '')
        .replaceFirst(RegExp(r'\s*```$'), '')
        .trim();
  }
  if (!candidate.startsWith('{') && !candidate.startsWith('[')) {
    return const <Map<String, dynamic>>[];
  }
  try {
    dynamic decoded;
    try {
      decoded = jsonDecode(candidate);
    } on FormatException {
      decoded = jsonDecode(_balanceJsonBrackets(candidate));
    }
    final rawList = <Map<String, dynamic>>[];
    if (decoded is Map) {
      if (decoded['tool_calls'] is List) {
        for (final item in decoded['tool_calls'] as List) {
          if (item is Map) rawList.add(Map<String, dynamic>.from(item));
        }
      } else if (decoded['name'] != null || decoded['tool'] != null) {
        rawList.add(Map<String, dynamic>.from(decoded));
      }
    } else if (decoded is List) {
      for (final item in decoded) {
        if (item is Map) rawList.add(Map<String, dynamic>.from(item));
      }
    }
    final result = <Map<String, dynamic>>[];
    final ts = DateTime.now().millisecondsSinceEpoch;
    for (int i = 0; i < rawList.length; i++) {
      final item = rawList[i];
      final fn = item['function'] is Map
          ? Map<String, dynamic>.from(item['function'] as Map)
          : item;
      final name = (fn['name'] ?? fn['tool'])?.toString().trim() ?? '';
      if (name.isEmpty || !allowedNames.contains(name)) continue;
      final rawArgs = fn['arguments'] ?? fn['args'] ?? const <String, dynamic>{};
      final argsStr = rawArgs is String ? rawArgs : jsonEncode(rawArgs);
      result.add(<String, dynamic>{
        'id': 'call_${ts}_$i',
        'type': 'function',
        'function': <String, dynamic>{
          'name': name,
          'arguments': argsStr,
        },
      });
    }
    return result;
  } catch (_) {
    return const <Map<String, dynamic>>[];
  }
}

bool _looksLikeInternalToolJson(String text) {
  final t = text.trimLeft();
  if (!t.startsWith('{') && !t.startsWith('```')) return false;
  return t.contains('"tool"') ||
      t.contains('"action"') ||
      t.contains('"tool_calls"');
}

const List<String> _leakedControlTokens = <String>[
  '<untrusted tool output>',
  '</untrusted tool output>',
  '<|im_end|>',
  '<end_of_turn>',
  '<|eot_id|>',
  '<channel|>',
  '<|channel>',
];

/// Splits `<think>...</think>`, `<thought>...</thought>`, and Gemma 4
/// `<|channel>thought...<channel|>` blocks out of cumulative model output
/// while stripping leaked wrapper/control tokens. When [isFinal] is false
/// (streaming), partial opening/closing/control tag prefixes at the tail
/// (e.g. `<`, `<th`, `</thi`, `<|channel`, `<channel|`, `<|im_`) are held
/// back so raw tags never flash to clients.
({String content, String reasoning}) _splitThinkTags(
  String fullText, {
  required bool isFinal,
}) {
  if (fullText.isEmpty) {
    return (content: '', reasoning: '');
  }
  final contentBuf = StringBuffer();
  final reasoningBuf = StringBuffer();
  bool inThink = false;
  bool sawThinkTag = false;
  int i = 0;

  while (i < fullText.length) {
    final lt = fullText.indexOf('<', i);
    if (lt == -1) {
      if (inThink) {
        reasoningBuf.write(fullText.substring(i));
      } else {
        contentBuf.write(fullText.substring(i));
      }
      break;
    }

    if (lt > i) {
      if (inThink) {
        reasoningBuf.write(fullText.substring(i, lt));
      } else {
        contentBuf.write(fullText.substring(i, lt));
      }
    }

    final remLower = fullText.substring(lt).toLowerCase();
    if (!inThink) {
      if (remLower.startsWith('<think>')) {
        inThink = true;
        sawThinkTag = true;
        i = lt + 7;
        continue;
      }
      if (remLower.startsWith('<thought>')) {
        inThink = true;
        sawThinkTag = true;
        i = lt + 9;
        continue;
      }
      if (remLower.startsWith('<|channel>thought')) {
        inThink = true;
        sawThinkTag = true;
        i = lt + 17;
        continue;
      }
      if (!isFinal &&
          ('<think>'.startsWith(remLower) ||
              '<thought>'.startsWith(remLower) ||
              '<|channel>thought'.startsWith(remLower))) {
        break;
      }
      int matchedControlLen = 0;
      bool holdBackControl = false;
      for (final token in _leakedControlTokens) {
        if (remLower.startsWith(token)) {
          matchedControlLen = token.length;
          break;
        }
        if (!isFinal && token.startsWith(remLower)) {
          holdBackControl = true;
        }
      }
      if (matchedControlLen > 0) {
        i = lt + matchedControlLen;
        continue;
      }
      if (holdBackControl) {
        break;
      }
      contentBuf.write('<');
      i = lt + 1;
    } else {
      if (remLower.startsWith('</think>')) {
        inThink = false;
        i = lt + 8;
        continue;
      }
      if (remLower.startsWith('</thought>')) {
        inThink = false;
        i = lt + 10;
        continue;
      }
      if (remLower.startsWith('<channel|>')) {
        inThink = false;
        i = lt + 10;
        continue;
      }
      if (!isFinal &&
          ('</think>'.startsWith(remLower) ||
              '</thought>'.startsWith(remLower) ||
              '<channel|>'.startsWith(remLower))) {
        break;
      }
      int matchedControlLen = 0;
      bool holdBackControl = false;
      for (final token in _leakedControlTokens) {
        if (remLower.startsWith(token)) {
          matchedControlLen = token.length;
          break;
        }
        if (!isFinal && token.startsWith(remLower)) {
          holdBackControl = true;
        }
      }
      if (matchedControlLen > 0) {
        i = lt + matchedControlLen;
        continue;
      }
      if (holdBackControl) {
        break;
      }
      reasoningBuf.write('<');
      i = lt + 1;
    }
  }

  final rawContent = contentBuf.toString();
  final rawReasoning = reasoningBuf.toString();
  return (
    content: sawThinkTag ? rawContent.trimLeft() : rawContent,
    reasoning: rawReasoning.trimLeft(),
  );
}
