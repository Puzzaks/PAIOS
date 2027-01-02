import 'llama_models.dart';

const List<String> thinkTagLiterals = <String>[
  '<think>',
  '</think>',
  '<thought>',
  '</thought>',
  '<reasoning>',
  '</reasoning>',
  '<|channel>thought',
  '<channel|>',
  '<|begin_of_thought|>',
  '<|end_of_thought|>',
  '<|thought|>',
  '<|/thought|>',
];

const int _maxThinkTagLiteralLen = 20; // '<|begin_of_thought|>'.length

final RegExp thinkTagRegex = RegExp(
  r'<(?:(/)?(?:think|thought|reasoning)>|\|channel>thought[ \t]*\r?\n?|\|begin_of_thought\|>|\|thought\|>|(channel\||\|end_of_thought\||\|/thought\|)>)',
  caseSensitive: false,
);

final RegExp leakedControlTokensRegex = RegExp(
  r'</?untrusted\s+tool\s+output>|<\|im_end\|>|<end_of_turn>|<\|eot_id\|>|<channel\|>|<\|channel>',
  caseSensitive: false,
);

/// Formats chat messages into a ChatML (`<|im_start|>`) prompt when native templating is unavailable.
String fallbackFormatChat(List<Map<String, String>> messages) {
  final buffer = StringBuffer();
  for (final msg in messages) {
    final role = (msg['role'] ?? 'user').trim();
    final content = msg['content'] ?? '';
    buffer.write('<|im_start|>$role\n$content<|im_end|>\n');
  }
  buffer.write('<|im_start|>assistant\n');
  return buffer.toString();
}

/// Removes leaked template/control markers (`<|im_end|>`, `<end_of_turn>`, etc.) from output.
String sanitizeModelOutput(String text) {
  if (text.isEmpty || !text.contains('<')) return text;
  return text.replaceAll(leakedControlTokensRegex, '');
}

/// Splits reasoning blocks (`<think>`, `<thought>`, Gemma 4 channels, etc.) from
/// answer text, holding back partial opening/closing tag prefixes while streaming.
ParsedThinkResult splitThinkTags(
  String raw, {
  required bool isFinal,
  bool startsInsideThink = false,
}) {
  if (raw.isEmpty) {
    return ParsedThinkResult(
      thought: '',
      text: '',
      isInsideThink: startsInsideThink,
    );
  }

  String working = raw;
  if (!isFinal) {
    final int lastLt = working.lastIndexOf('<');
    if (lastLt >= 0 && (working.length - lastLt) < _maxThinkTagLiteralLen) {
      final String tail = working.substring(lastLt).toLowerCase();
      final bool isPartialTag = thinkTagLiterals.any(
        (tag) => tail.length < tag.length && tag.startsWith(tail),
      );
      if (isPartialTag) {
        working = working.substring(0, lastLt);
      }
    }
  }

  final matches = thinkTagRegex.allMatches(working).toList(growable: false);
  if (matches.isEmpty) {
    if (startsInsideThink) {
      return ParsedThinkResult(
        thought: sanitizeModelOutput(working).trim(),
        text: '',
        isInsideThink: true,
      );
    }
    return ParsedThinkResult(
      thought: '',
      text: sanitizeModelOutput(working),
      isInsideThink: false,
    );
  }

  final thoughtBuf = StringBuffer();
  final textBuf = StringBuffer();
  bool inThink = startsInsideThink;
  bool hadCloseTag = false;
  int cursor = 0;

  void appendThought(String segment) {
    if (segment.isEmpty) return;
    if (thoughtBuf.isNotEmpty) {
      final existing = thoughtBuf.toString();
      if (!existing.endsWith('\n') && !segment.startsWith('\n')) {
        thoughtBuf.write('\n\n');
      }
    }
    thoughtBuf.write(segment);
  }

  for (final m in matches) {
    final segment = working.substring(cursor, m.start);
    if (inThink) {
      appendThought(segment);
    } else {
      textBuf.write(segment);
    }

    final bool isClosing = m.group(1) == '/' || m.group(2) != null;
    if (isClosing) {
      hadCloseTag = true;
      if (!inThink && textBuf.isNotEmpty) {
        appendThought(textBuf.toString());
        textBuf.clear();
      }
      inThink = false;
    } else {
      inThink = true;
    }
    cursor = m.end;
  }

  if (cursor < working.length) {
    final tail = working.substring(cursor);
    if (inThink) {
      appendThought(tail);
    } else {
      textBuf.write(tail);
    }
  }

  final String thought = sanitizeModelOutput(thoughtBuf.toString()).trim();
  String text = sanitizeModelOutput(textBuf.toString());
  if (hadCloseTag || startsInsideThink) {
    text = text.trimLeft();
  }

  return ParsedThinkResult(
    thought: thought,
    text: text,
    isInsideThink: inThink,
  );
}

/// Strips all complete or unclosed reasoning tag blocks for single-shot internal prompts.
String stripResidualThinkTags(String raw) {
  final stripped = raw
      .replaceAll(
        RegExp(
          r'<(think|thought|reasoning)>[\s\S]*?</\1>',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(r'<\|channel>thought[\s\S]*?<channel\|>', caseSensitive: false),
        '',
      )
      .replaceAll(
        RegExp(
          r'<\|begin_of_thought\|>[\s\S]*?<\|end_of_thought\|>',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(
          r'<\|thought\|>[\s\S]*?<\|/thought\|>',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(r'<(?:think|thought|reasoning)>[\s\S]*$', caseSensitive: false),
        '',
      )
      .replaceAll(
        RegExp(r'<\|channel>thought[\s\S]*$', caseSensitive: false),
        '',
      )
      .replaceAll(
        RegExp(
          r'<\|(?:begin_of_thought|thought)\|>[\s\S]*$',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(
          r'^[\s\S]*?(?:</(?:think|thought|reasoning)>|<channel\|>|<\|end_of_thought\|>|<\|/thought\|>)',
          caseSensitive: false,
        ),
        '',
      );
  return sanitizeModelOutput(stripped).trim();
}
