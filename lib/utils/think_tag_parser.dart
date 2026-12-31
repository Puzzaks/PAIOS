/// Pure-Dart parser for splitting inline LLM reasoning tags (`<think>`,
/// `<thought>`, Gemma 4 `<|channel>thought...<channel|>`) from assistant output
/// and stripping leaked chat-template control tokens.
///
/// Strictly free of Flutter and `dart:io` imports so it can be shared across
/// native services, UI widgets, and Flutter Web controllers.
library;

/// Result of splitting inline reasoning from visible assistant output.
typedef ThinkSplitResult = ({String thought, String answer});

/// Lowercase chat-template control tokens that local LLMs (Gemma 4, Qwen,
/// Llama 3, etc.) occasionally leak into assistant output streams.
const List<String> leakedControlTokens = <String>[
  '<untrusted tool output>',
  '</untrusted tool output>',
  '<|im_end|>',
  '<end_of_turn>',
  '<|eot_id|>',
  '<|turn>',
  '<turn|>',
  '<channel|>',
  '<|channel>',
];

({int matchedLength, bool holdBack}) _matchLeakedControlToken(
  String remLower, {
  required bool isFinal,
}) {
  bool holdBack = false;
  for (final token in leakedControlTokens) {
    if (remLower.startsWith(token)) {
      return (matchedLength: token.length, holdBack: false);
    }
    if (!isFinal && token.startsWith(remLower)) {
      holdBack = true;
    }
  }
  return (matchedLength: 0, holdBack: holdBack);
}

/// Removes leaked LLM control tokens from [text] case-insensitively.
///
/// When [isFinal] is `false` (mid-stream), a trailing `<...` fragment that
/// could still complete into a known control token is held back until more
/// characters arrive.
String stripLeakedControlTokens(
  String text, {
  bool isFinal = true,
}) {
  if (text.isEmpty) {
    return '';
  }

  final out = StringBuffer();
  int i = 0;

  while (i < text.length) {
    final lt = text.indexOf('<', i);
    if (lt == -1) {
      out.write(text.substring(i));
      break;
    }

    if (lt > i) {
      out.write(text.substring(i, lt));
    }

    final remLower = text.substring(lt).toLowerCase();
    final match = _matchLeakedControlToken(remLower, isFinal: isFinal);
    if (match.matchedLength > 0) {
      i = lt + match.matchedLength;
      continue;
    }
    if (match.holdBack) {
      break;
    }

    out.write('<');
    i = lt + 1;
  }

  return out.toString();
}

/// Splits inline reasoning blocks from visible assistant [fullText] while
/// stripping leaked control tokens.
///
/// Supports:
/// - `<think>...</think>`
/// - `<thought>...</thought>`
/// - Gemma 4 `<|channel>thought...<channel|>`
/// - Unclosed reasoning blocks (everything after the open tag goes to `thought`)
///
/// When [isFinal] is `false` (mid-stream), trailing partial tag prefixes (such
/// as `<thi`, `</thi`, `<|channel>`, `<channel`, or partial control tokens) are
/// held back rather than flashed to the UI.
ThinkSplitResult splitThinkTags(
  String fullText, {
  bool isFinal = true,
}) {
  if (fullText.isEmpty) {
    return (thought: '', answer: '');
  }

  final answerBuf = StringBuffer();
  final thoughtBuf = StringBuffer();
  bool inThink = false;
  bool sawThinkTag = false;
  int i = 0;

  while (i < fullText.length) {
    final lt = fullText.indexOf('<', i);
    if (lt == -1) {
      if (inThink) {
        thoughtBuf.write(fullText.substring(i));
      } else {
        answerBuf.write(fullText.substring(i));
      }
      break;
    }

    if (lt > i) {
      if (inThink) {
        thoughtBuf.write(fullText.substring(i, lt));
      } else {
        answerBuf.write(fullText.substring(i, lt));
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

      final match = _matchLeakedControlToken(remLower, isFinal: isFinal);
      if (match.matchedLength > 0) {
        i = lt + match.matchedLength;
        continue;
      }
      if (match.holdBack) {
        break;
      }

      answerBuf.write('<');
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

      final match = _matchLeakedControlToken(remLower, isFinal: isFinal);
      if (match.matchedLength > 0) {
        i = lt + match.matchedLength;
        continue;
      }
      if (match.holdBack) {
        break;
      }

      thoughtBuf.write('<');
      i = lt + 1;
    }
  }

  final rawAnswer = answerBuf.toString();
  final rawThought = thoughtBuf.toString();
  return (
    thought: rawThought.trimLeft(),
    answer: sawThinkTag ? rawAnswer.trimLeft() : rawAnswer,
  );
}
