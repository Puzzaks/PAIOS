part of '../engine.dart';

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

String _sanitizeCommittedResponse(String text) {
  if (text.isEmpty) return '';
  return text
      .replaceAll(_strayResponseTokensRegex, '')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

String _sanitizeThoughtChunk(String input) {
  if (input.isEmpty) return '';
  final out = StringBuffer();
  int cursor = 0;
  for (final match in _ctrlToolCallPrefixRegex.allMatches(input)) {
    if (match.start < cursor) continue;
    final openBrace = match.end - 1;
    final closeBrace = _findBalancedBraceEnd(input, openBrace);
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

final RegExp _leadingEllipsisPattern =
    RegExp(r'^\s*(?:\.{2,}|…+|\.\s*\.\s*\.)\s*');
final RegExp _leadingSpeakerPrefixPattern = RegExp(
  r'^\s*(?:PAIOS|Assistant|Gemini)\s*:\s*',
  caseSensitive: false,
);
final RegExp _trailingEllipsisPattern =
    RegExp(r'(?:\.{3,}|…+)\s*$');
final RegExp _listLinePrefixRegex =
    RegExp(r'^\s*(?:[-*+]|\d+[.)])\s+');
final RegExp _listItemHeaderRegex = RegExp(
  r'^\s*(?:[-*+]|\d+[.)])\s+(?:\*{1,2}|`)(?:[a-zA-Z0-9_\\-]{1,30}\s+(?:\*{1,2}|`))?([a-zA-Z0-9_\\-]{3,80}):?(?:\*{1,2}|`)\s*:?',
);
final RegExp _trailingPartialListStubLineRegex = RegExp(
  r'^\s*(?:[-*+]|\d+[.)])(?:\s+(?:[*_`~:\s]*|(?:(?:\*{1,2}|`)(?:[a-zA-Z0-9_\\-]{1,30}\s+(?:\*{1,2}|`))?[a-zA-Z0-9_\\-]*))?)?$',
);
final RegExp _trailingBareMarkdownLineRegex = RegExp(
  r'^\s*(?:\*{1,2}|_{1,2}|`{1,2})\s*$',
);
final RegExp _listNumberBeforePeriodRegex =
    RegExp(r'(?:^|\n)\s*\d+\.$');
final RegExp _wordCharRegex = RegExp(r'[\p{L}\p{N}]', unicode: true);
final RegExp _joinBoundaryCharRegex =
    RegExp(r'[\s,.;:!?\(\)\[\]{}"“”' "'" r'’\-—/…]');

/// Strips leading continuation ellipses (`...` / `…`) and trailing whitespace
/// after them before evaluating joins or appending continuation chunks.
String _stripLeadingEllipsis(String chunk) {
  if (chunk.isEmpty) return chunk;
  return chunk.replaceFirst(_leadingEllipsisPattern, '');
}

/// Strips a leading echoed speaker prefix (`Assistant:`, `PAIOS:`, `Gemini:`)
/// with optional surrounding whitespace.
String _stripLeadingSpeakerPrefix(String text) {
  if (text.isEmpty) return text;
  return text.replaceFirst(_leadingSpeakerPrefixPattern, '');
}

/// Returns true while a streaming round-0 buffer could still turn into a
/// leading speaker prefix (`Assistant:`, `PAIOS:`, `Gemini:`), so callers can
/// defer emitting partial prefix characters and keep streaming monotonic.
bool _isPotentialLeadingSpeakerPrefix(String text) {
  final trimmed = text.trimLeft().toLowerCase();
  if (trimmed.isEmpty) return true;
  const labels = <String>['assistant:', 'paios:', 'gemini:'];
  for (final label in labels) {
    if (label.startsWith(trimmed)) return true;
  }
  return RegExp(r'^(?:assistant|paios|gemini)\s+$').hasMatch(trimmed);
}

/// Strips stray leading speaker prefixes (`PAIOS:`, `Assistant:`, `Gemini:`)
/// and surrounding continuation ellipses from plain-prose continuation chunks.
String _stripContinuationLeadingNoise(String chunk) {
  if (chunk.isEmpty) return chunk;
  String cleaned = _stripLeadingEllipsis(chunk);
  cleaned = _stripLeadingSpeakerPrefix(cleaned);
  return _stripLeadingEllipsis(cleaned);
}

/// Strips trailing incomplete markdown/list stubs (e.g. `\n*   **`,
/// `\n- **`, `\n*   **paios_`, or bare unclosed list markers) while leaving
/// valid list items, horizontal rules, and code blocks intact.
String _scrubTrailingPartialMarkdown(String text) {
  final trimmed = text.trimRight();
  if (trimmed.isEmpty) return text;
  if (RegExp(r'```').allMatches(trimmed).length % 2 == 1) return text;

  final lines = trimmed.split('\n');
  int end = lines.length;
  while (end > 1) {
    final line = lines[end - 1];
    if (line.trim().isEmpty) {
      end--;
      continue;
    }
    if (_trailingPartialListStubLineRegex.hasMatch(line) ||
        _trailingBareMarkdownLineRegex.hasMatch(line)) {
      end--;
      continue;
    }
    break;
  }
  if (end == lines.length) return text;
  final scrubbed = lines.sublist(0, end).join('\n').trimRight();
  return scrubbed.isEmpty ? text : scrubbed;
}

bool _isValidSuffixPrefixOverlap(
  String existing,
  String incoming,
  int len,
) {
  if (len <= 0) return false;
  if (len >= 8) return true;
  final startIdx = existing.length - len;
  final startsAtBoundary =
      startIdx == 0 || _joinBoundaryCharRegex.hasMatch(existing[startIdx - 1]);
  if (!startsAtBoundary) return false;

  final endsAtBoundary = len == incoming.length ||
      _joinBoundaryCharRegex.hasMatch(incoming[len]) ||
      _joinBoundaryCharRegex.hasMatch(incoming[len - 1]);
  if (endsAtBoundary) return true;

  // Mid-word cutoff completion: e.g. existing ends with "Yud" (len >= 3) and
  // incoming starts with "Yudkowsky" so "Yud" + "kowsky" => "Yudkowsky".
  final isMidWordCompletion = len >= 3 &&
      _wordCharRegex.hasMatch(existing[existing.length - 1]) &&
      len < incoming.length &&
      _wordCharRegex.hasMatch(incoming[len]);
  return isMidWordCompletion;
}

int _findSuffixPrefixOverlap(
  String existing,
  String incoming, {
  int maxLookback = 240,
}) {
  final limit = existing.length < incoming.length
      ? existing.length
      : incoming.length;
  final maxLen = limit < maxLookback ? limit : maxLookback;
  for (int len = maxLen; len >= 1; len--) {
    final suffix = existing.substring(existing.length - len);
    if (incoming.startsWith(suffix) &&
        _isValidSuffixPrefixOverlap(existing, incoming, len)) {
      return len;
    }
  }
  return 0;
}

({String text, bool detected}) _trimRepeatedTrailingClause(
  String text, {
  int minClauseChars = 40,
  int minClauseWords = 6,
}) {
  final trimmed = text.trimRight();
  if (trimmed.length < 72) {
    return (text: text, detected: false);
  }
  if (RegExp(r'```').allMatches(trimmed).length % 2 == 1) {
    return (text: text, detected: false);
  }

  // Numbered/bulleted list lines frequently share prefixes (e.g.
  // "1. PAIOS provides tools for ..."). Skip trimming unless the ENTIRE item
  // body (>= 36 chars, >= 6 words) is repeated verbatim on an earlier line.
  final lastNewlineIdx = trimmed.lastIndexOf('\n');
  if (lastNewlineIdx >= 0) {
    final lastLine = trimmed.substring(lastNewlineIdx + 1);
    if (_listLinePrefixRegex.hasMatch(lastLine)) {
      final itemBody = lastLine.replaceFirst(_listLinePrefixRegex, '').trim();
      if (itemBody.length < 36 || _countWords(itemBody) < 6) {
        return (text: text, detected: false);
      }
      final beforeLastLine = trimmed.substring(0, lastNewlineIdx).trimRight();
      final duplicatedItem = beforeLastLine.split('\n').any((line) {
        final priorBody = line.replaceFirst(_listLinePrefixRegex, '').trim();
        return priorBody == itemBody;
      });
      if (duplicatedItem) {
        return (text: beforeLastLine, detected: true);
      }
      return (text: text, detected: false);
    }
  }

  final boundaryMatches = RegExp(
    r'[.!?。！？]["”’\x27\)\]\*_]*\s+',
  ).allMatches(trimmed).where((m) {
    final prefix = trimmed.substring(0, m.end).trimRight();
    return !_listNumberBeforePeriodRegex.hasMatch(prefix);
  }).toList();
  if (boundaryMatches.isEmpty) {
    return (text: text, detected: false);
  }
  final lastMatch = boundaryMatches.last;
  final String beforeBoundary =
      trimmed.substring(0, lastMatch.end).trimRight();
  final String trailingClause = trimmed.substring(lastMatch.end).trim();
  if (trailingClause.isEmpty ||
      _listLinePrefixRegex.hasMatch(trailingClause) ||
      trailingClause.length < minClauseChars ||
      _countWords(trailingClause) < minClauseWords ||
      beforeBoundary.length < minClauseChars) {
    return (text: text, detected: false);
  }

  int searchFrom = 0;
  while (searchFrom <= beforeBoundary.length - trailingClause.length) {
    final int idx = beforeBoundary.indexOf(trailingClause, searchFrom);
    if (idx < 0) break;
    final bool startsAtBoundary =
        idx == 0 || _joinBoundaryCharRegex.hasMatch(beforeBoundary[idx - 1]);
    if (startsAtBoundary) {
      return (text: beforeBoundary, detected: true);
    }
    searchFrom = idx + 1;
  }
  return (text: text, detected: false);
}

/// Stitches [incoming] onto [existing] across auto-continuation boundaries,
/// normalizing ellipses, deduplicating suffix/prefix overlaps and repeated
/// trailing clauses, and joining mid-word cutoffs seamlessly.
String _stitchContinuation(String existing, String incoming) =>
    _stitchContinuationWithMeta(existing, incoming).text;

({String text, bool trimmedLoop}) _stitchContinuationWithMeta(
  String existing,
  String incoming,
) {
  String cleaned = _stripLeadingEllipsis(incoming);
  if (existing.isEmpty) {
    final trimmedClean = cleaned.trimLeft();
    if (!trimmedClean.startsWith('{') && !trimmedClean.startsWith('```')) {
      cleaned = _stripContinuationLeadingNoise(cleaned);
    }
    return (text: cleaned, trimmedLoop: false);
  }
  if (cleaned.isEmpty) return (text: existing, trimmedLoop: false);

  final trimmedExistingLeft = existing.trimLeft();
  final bool isJsonOrToolDraft = trimmedExistingLeft.startsWith('{') ||
      trimmedExistingLeft.startsWith('```json') ||
      RegExp(r'^```(?:json)?\s*\{', caseSensitive: false)
          .hasMatch(trimmedExistingLeft) ||
      M3xToolCallParser.looksLikeIncompleteToolCall(existing);
  final bool insideCodeBlock = RegExp(r'```').allMatches(existing).length % 2 == 1;

  if (isJsonOrToolDraft) {
    if (insideCodeBlock) {
      cleaned = _stripLeadingEllipsis(
        cleaned.replaceFirst(RegExp(r'^```(?:json)?\s*', caseSensitive: false), ''),
      );
    }
    if (cleaned.isEmpty) return (text: existing, trimmedLoop: false);
    final overlap = _findSuffixPrefixOverlap(existing, cleaned);
    if (overlap >= 4) {
      return (text: existing + cleaned.substring(overlap), trimmedLoop: false);
    }
    return (text: existing + cleaned, trimmedLoop: false);
  }

  if (insideCodeBlock) {
    cleaned = _stripLeadingEllipsis(
      cleaned.replaceFirst(RegExp(r'^```[a-zA-Z0-9]*\n?'), ''),
    );
    if (cleaned.isEmpty) return (text: existing, trimmedLoop: false);
    final overlap = _findSuffixPrefixOverlap(existing, cleaned);
    if (overlap > 0) {
      return (text: existing + cleaned.substring(overlap), trimmedLoop: false);
    }
    final sep = (existing.endsWith('\n') || cleaned.startsWith('\n')) ? '' : '\n';
    return (text: '$existing$sep$cleaned', trimmedLoop: false);
  }

  // Plain prose: strip stray leading speaker prefixes ("PAIOS:", "Assistant:")
  // and trailing standalone continuation ellipsis from existing
  cleaned = _stripContinuationLeadingNoise(cleaned);
  if (cleaned.isEmpty) return (text: existing, trimmedLoop: false);

  final String baseExisting = existing.replaceFirst(_trailingEllipsisPattern, '');
  if (baseExisting.isEmpty) return (text: cleaned, trimmedLoop: false);

  // 1. Direct suffix-prefix overlap check
  final int directOverlap = _findSuffixPrefixOverlap(baseExisting, cleaned);
  if (directOverlap > 0) {
    final remainder = cleaned.substring(directOverlap);
    if (remainder.isEmpty) return (text: baseExisting, trimmedLoop: false);
    final joined = baseExisting + remainder;
    final clauseTrim = _trimRepeatedTrailingClause(joined);
    return (text: clauseTrim.text, trimmedLoop: clauseTrim.detected);
  }

  // 2. Trailing-space-trimmed suffix-prefix overlap (e.g. "...to " + "...to\n5.0")
  final String trimmedBase = baseExisting.trimRight();
  if (trimmedBase.length < baseExisting.length && trimmedBase.isNotEmpty) {
    final int trimmedOverlap = _findSuffixPrefixOverlap(trimmedBase, cleaned);
    if (trimmedOverlap > 0) {
      final remainder = cleaned.substring(trimmedOverlap);
      if (remainder.isEmpty) return (text: baseExisting, trimmedLoop: false);
      final joined = RegExp(r'^\s').hasMatch(remainder)
          ? trimmedBase + remainder
          : baseExisting + remainder;
      final clauseTrim = _trimRepeatedTrailingClause(joined);
      return (text: clauseTrim.text, trimmedLoop: clauseTrim.detected);
    }
  }

  final String existingLastLine = baseExisting.split('\n').last;
  final bool continuingListItem =
      _listLinePrefixRegex.hasMatch(cleaned) ||
          _listLinePrefixRegex.hasMatch(existingLastLine);

  // 3. Repeated trailing clause / sentence rollback within last 280 chars (>= 18 chars)
  // Skip for list items so parallel list items sharing a prefix are never mangled;
  // full verbatim duplicate list items are still caught by _trimRepeatedTrailingClause.
  const int minClauseMatch = 18;
  bool strippedPrefix = false;
  if (!continuingListItem &&
      cleaned.length >= minClauseMatch &&
      baseExisting.length >= minClauseMatch) {
    final int windowStart =
        baseExisting.length > 280 ? baseExisting.length - 280 : 0;
    final String probe = cleaned.substring(0, minClauseMatch);
    int searchFrom = baseExisting.length - minClauseMatch;
    while (searchFrom >= windowStart) {
      final int idx = baseExisting.lastIndexOf(probe, searchFrom);
      if (idx < windowStart) break;
      final bool startsAtBoundary =
          idx == 0 || _joinBoundaryCharRegex.hasMatch(baseExisting[idx - 1]);
      if (startsAtBoundary) {
        int matchLen = minClauseMatch;
        final int maxMatch = (baseExisting.length - idx) < cleaned.length
            ? (baseExisting.length - idx)
            : cleaned.length;
        while (matchLen < maxMatch &&
            matchLen < 240 &&
            baseExisting[idx + matchLen] == cleaned[matchLen]) {
          matchLen++;
        }
        final String trailingTail = baseExisting.substring(idx + matchLen);
        if (trailingTail.length <= 28 && !RegExp(r'[.!?]').hasMatch(trailingTail)) {
          final joined = baseExisting.substring(0, idx) + cleaned;
          final clauseTrim = _trimRepeatedTrailingClause(joined);
          return (text: clauseTrim.text, trimmedLoop: clauseTrim.detected);
        }
        final String deduped = cleaned.substring(matchLen).trimLeft();
        if (deduped.isEmpty) return (text: baseExisting, trimmedLoop: true);
        cleaned = deduped;
        strippedPrefix = true;
        break;
      }
      searchFrom = idx - 1;
    }
  }

  // 3b. Earlier-sentence prefix deduplication across full baseExisting
  // (>= 40 chars AND >= 6 words, skipping list items).
  const int minFullPrefixMatch = 40;
  const int minFullPrefixWords = 6;
  if (!strippedPrefix &&
      !continuingListItem &&
      cleaned.length >= minFullPrefixMatch &&
      baseExisting.length >= minFullPrefixMatch) {
    final String probe = cleaned.substring(0, minFullPrefixMatch);
    int searchFrom = baseExisting.length - minFullPrefixMatch;
    while (searchFrom >= 0) {
      final int idx = baseExisting.lastIndexOf(probe, searchFrom);
      if (idx < 0) break;
      final bool startsAtBoundary =
          idx == 0 || _joinBoundaryCharRegex.hasMatch(baseExisting[idx - 1]);
      if (startsAtBoundary) {
        int matchLen = minFullPrefixMatch;
        final int maxMatch = (baseExisting.length - idx) < cleaned.length
            ? (baseExisting.length - idx)
            : cleaned.length;
        while (matchLen < maxMatch &&
            baseExisting[idx + matchLen] == cleaned[matchLen]) {
          matchLen++;
        }
        if (_countWords(cleaned.substring(0, matchLen)) >= minFullPrefixWords) {
          final String deduped = cleaned.substring(matchLen).trimLeft();
          if (deduped.isEmpty) return (text: baseExisting, trimmedLoop: true);
          cleaned = deduped;
          break;
        }
      }
      searchFrom = idx - 1;
    }
  }

  // 4. Plain prose boundary join
  final String lastChar = baseExisting[baseExisting.length - 1];
  final String firstChar = cleaned[0];
  final bool endsWithBoundary =
      lastChar == ' ' || lastChar == '\n' || lastChar == '\t';
  final bool startsWithBoundary =
      firstChar == ' ' || firstChar == '\n' || firstChar == '\t';
  final bool endsWithJoiningPunct = lastChar == "'" ||
      lastChar == '’' ||
      lastChar == '(' ||
      lastChar == '[' ||
      lastChar == '{' ||
      lastChar == '"' ||
      lastChar == '“' ||
      lastChar == '-' ||
      lastChar == '—' ||
      lastChar == '/';
  final bool startsWithDecimal = RegExp(r'^\.\d').hasMatch(cleaned);
  final bool startsWithPunct =
      !startsWithDecimal && ',.;:!?)]:"\'’”%'.contains(firstChar);

  final String joined = (!endsWithBoundary &&
          !startsWithBoundary &&
          !endsWithJoiningPunct &&
          !startsWithPunct)
      ? '$baseExisting $cleaned'
      : '$baseExisting$cleaned';
  final clauseTrim = _trimRepeatedTrailingClause(joined);
  return (text: clauseTrim.text, trimmedLoop: clauseTrim.detected);
}

/// Detects a trailing stutter/repetition loop (3+ consecutive repeats of a
/// >=12-char phrase or multi-word sequence like `"and...that"`, or a trailing
/// clause `>= 24` chars after a sentence boundary that duplicates an earlier
/// clause in the message) and trims back cleanly.
({String text, bool detected}) _detectAndTrimStutterLoop(String text) {
  final trimmed = text.trimRight();
  if (trimmed.length < 24) return (text: text, detected: false);
  if (RegExp(r'```').allMatches(trimmed).length % 2 == 1) {
    return (text: text, detected: false);
  }

  final windowStart = trimmed.length > 600 ? trimmed.length - 600 : 0;
  final tailWindow = trimmed.substring(windowStart);

  final longRepeat = RegExp(
    r'(.{12,160}?)(?:\s*\1){2,}$',
    dotAll: true,
  ).firstMatch(tailWindow);
  if (longRepeat != null) {
    final unit = longRepeat.group(1)!;
    if (RegExp(r'[\p{L}]', unicode: true).allMatches(unit).length >= 2) {
      return (
        text: trimmed.substring(0, windowStart + longRepeat.start) + unit,
        detected: true,
      );
    }
  }

  final shortWordRepeat = RegExp(
    r'([\p{L}\p{N}]+(?:(?:\.{2,}|…|\s+|[,;:\-]+)[\p{L}\p{N}]+)+)(?:[\s,;:\-…]*\1){2,}$',
    unicode: true,
    caseSensitive: false,
  ).firstMatch(tailWindow);
  if (shortWordRepeat != null) {
    final unit = shortWordRepeat.group(1)!;
    if (unit.length >= 6 &&
        RegExp(r'[\p{L}]', unicode: true).allMatches(unit).length >= 2) {
      return (
        text: trimmed.substring(0, windowStart + shortWordRepeat.start) + unit,
        detected: true,
      );
    }
  }

  final repeatedListHeaders = _trimRepeatedListHeaders(trimmed);
  if (repeatedListHeaders.detected) {
    return repeatedListHeaders;
  }

  final repeatedClause = _trimRepeatedTrailingClause(trimmed);
  if (repeatedClause.detected) {
    return repeatedClause;
  }

  return (text: text, detected: false);
}

final RegExp _multiWhitespaceRegex = RegExp(r'\s+');
final RegExp _listBlockBoldLabelRegex = RegExp(
  r'^\s*(?:[-*+]|\d+[.)])\s+\*\*([^*\n]{2,80}?)\*\*',
);
final RegExp _boldLinkLabelRegex = RegExp(r'^\[([^\]]+)\]\([^)]+\):?$');
final RegExp _trailingColonsRegex = RegExp(r':+$');
const Set<String> _genericComparisonListLabels = {
  'strengths',
  'limitations',
  'weaknesses',
  'pros',
  'cons',
  'best for',
  'features',
  'key features',
  'overview',
  'pricing',
  'price',
  'platforms',
  'platform',
  'summary',
  'use cases',
  'tagline',
  'categories',
  'category',
  'license',
  'hardware',
  'download',
  'article',
  'notes',
  'requirements',
  'support',
  'compatibility',
  'performance',
  'setup',
  'installation',
};

/// Detects repeated bold/backticked list item headers (including escaped
/// underscores like `\_`, optional `paios_` prefix variants, and inline
/// double-bold glitches like `*   **paios **paios\_query\_...:**`) within a
/// single contiguous list, 3+ verbatim full-line list repeats (>= 25 chars)
/// across section boundaries, or whole-list restarts where a later list block
/// repeats 3+ non-generic bold bullet headers from an earlier list block
/// (trimming any short 1-2 line restart intro preceding the repeated block).
({String text, bool detected}) _trimRepeatedListHeaders(String text) {
  final lines = text.split('\n');
  if (lines.length < 2) return (text: text, detected: false);

  final seenExact = <String>{};
  final seenBase = <String>{};
  final seenFullLines = <String>{};
  final earlierBlockLabels = <String>{};
  final currentBlockLabels = <String>{};
  final currentBlockRepeatedLabels = <String>{};
  final interveningProseLines = <int>[];
  bool hasSeenCompletedListBlock = false;
  int? currentBlockFirstListLine;
  int? currentBlockFirstRepeatLine;
  int? firstWithinListRepeatLine;
  int? firstCrossSectionRepeatLine;
  int? firstBlockRestartTrimLine;
  int crossSectionRepeatCount = 0;
  bool sawIndentedSubItem = false;
  final numberedListLineRegex = RegExp(r'^\s*\d+[.)]\s+');

  for (int i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.trim().isEmpty) continue;

    final bool isListLine = _listLinePrefixRegex.hasMatch(line);
    if (!isListLine) {
      if (!_trailingPartialListStubLineRegex.hasMatch(line)) {
        seenExact.clear();
        seenBase.clear();
        sawIndentedSubItem = false;
        if (currentBlockLabels.isNotEmpty) {
          earlierBlockLabels.addAll(currentBlockLabels);
          currentBlockLabels.clear();
          currentBlockRepeatedLabels.clear();
          currentBlockFirstListLine = null;
          currentBlockFirstRepeatLine = null;
          hasSeenCompletedListBlock = true;
          interveningProseLines.clear();
        }
        if (hasSeenCompletedListBlock) {
          interveningProseLines.add(i);
        }
      }
      continue;
    }

    final int lineIndent = line.length - line.trimLeft().length;
    final bool isOuterNumbered =
        lineIndent == 0 && numberedListLineRegex.hasMatch(line);
    if (lineIndent > 0) {
      sawIndentedSubItem = true;
    } else if (isOuterNumbered || sawIndentedSubItem) {
      seenExact.clear();
      seenBase.clear();
      sawIndentedSubItem = false;
    }

    currentBlockFirstListLine ??= i;

    final normalizedFullLine = line
        .replaceFirst(_listLinePrefixRegex, '')
        .replaceAll(r'\_', '_')
        .replaceAll(r'\-', '-')
        .replaceAll(_multiWhitespaceRegex, ' ')
        .trim()
        .toLowerCase();
    if (normalizedFullLine.length >= 25) {
      if (seenFullLines.contains(normalizedFullLine)) {
        firstCrossSectionRepeatLine ??= i;
        crossSectionRepeatCount++;
      } else {
        seenFullLines.add(normalizedFullLine);
      }
    }

    final boldMatch = _listBlockBoldLabelRegex.firstMatch(line);
    if (boldMatch != null) {
      var rawLabel = boldMatch.group(1)!.trim();
      final mdLinkMatch = _boldLinkLabelRegex.firstMatch(rawLabel);
      if (mdLinkMatch != null) {
        rawLabel = mdLinkMatch.group(1)!;
      }
      final normalizedBold = rawLabel
          .replaceAll(_trailingColonsRegex, '')
          .replaceAll(r'\_', '_')
          .replaceAll(r'\-', '-')
          .replaceAll(_multiWhitespaceRegex, ' ')
          .trim()
          .toLowerCase();
      if (normalizedBold.length >= 2) {
        currentBlockLabels.add(normalizedBold);
        if (!_genericComparisonListLabels.contains(normalizedBold) &&
            earlierBlockLabels.contains(normalizedBold)) {
          currentBlockRepeatedLabels.add(normalizedBold);
          currentBlockFirstRepeatLine ??= i;
          if (currentBlockRepeatedLabels.length >= 3 &&
              firstBlockRestartTrimLine == null) {
            int candidateTrim = currentBlockFirstRepeatLine;
            if (currentBlockFirstRepeatLine == currentBlockFirstListLine &&
                interveningProseLines.isNotEmpty &&
                interveningProseLines.length <= 2) {
              final introTotalChars = interveningProseLines.fold<int>(
                0,
                (sum, idx) => sum + lines[idx].trim().length,
              );
              if (introTotalChars <= 260) {
                candidateTrim = interveningProseLines.first;
              }
            }
            firstBlockRestartTrimLine = candidateTrim;
          }
        }
      }
    }

    final match = _listItemHeaderRegex.firstMatch(line);
    if (match == null) continue;

    final rawHeader = match.group(1)!;
    final normalized = rawHeader
        .replaceAll(_trailingColonsRegex, '')
        .replaceAll(r'\_', '_')
        .replaceAll(r'\-', '-')
        .replaceAll(_multiWhitespaceRegex, ' ')
        .trim()
        .toLowerCase();
    final base = normalized.startsWith('paios_') &&
            normalized.length > 'paios_'.length + 2
        ? normalized.substring('paios_'.length)
        : normalized;

    if (_genericComparisonListLabels.contains(normalized) ||
        _genericComparisonListLabels.contains(base)) {
      continue;
    }

    final bool isExactRepeat = seenExact.contains(normalized);
    final bool isBaseRepeat = seenBase.contains(base);
    if (isExactRepeat || isBaseRepeat) {
      firstWithinListRepeatLine ??= i;
    } else {
      seenExact.add(normalized);
      seenBase.add(base);
    }
  }

  int? trimLine = firstWithinListRepeatLine;
  if (firstCrossSectionRepeatLine != null && crossSectionRepeatCount >= 3) {
    if (trimLine == null || firstCrossSectionRepeatLine < trimLine) {
      trimLine = firstCrossSectionRepeatLine;
    }
  }
  if (firstBlockRestartTrimLine != null) {
    if (trimLine == null || firstBlockRestartTrimLine < trimLine) {
      trimLine = firstBlockRestartTrimLine;
    }
  }

  if (trimLine != null && trimLine > 0) {
    final kept = lines.sublist(0, trimLine).join('\n').trimRight();
    if (kept.isNotEmpty) {
      return (text: kept, detected: true);
    }
  }

  return (text: text, detected: false);
}

/// Quirk B: malformed JSON only counts as a broken tool call when it carries a tool marker.
final RegExp _toolCallMarkerRegex = RegExp(
  r'''["'](?:tool|function|tool_calls)["']\s*:|["']action["']\s*:\s*["']tool_call["']''',
  caseSensitive: false,
);
bool _hasToolCallMarker(String text) => _toolCallMarkerRegex.hasMatch(text);

const Set<String> _bareToolArgKeys = <String>{
  'request',
  'query',
  'arguments',
  'args',
  'params',
  'tool_name',
  'action',
};


final RegExp _openMidClauseTailRegex = RegExp(r'[,;:\-—(\[\{]$');
final RegExp _contractionApostropheTailRegex = RegExp(r"[A-Za-z0-9]['’]$");
final RegExp _midIdentifierUnderscoreTailRegex =
    RegExp(r'[\p{L}\p{N}]_$', unicode: true);
final RegExp _unclosedBracketUrlTailRegex =
    RegExp(r'\[https?://[^\]]*$', caseSensitive: false);
final RegExp _unclosedMarkdownLinkUrlTailRegex =
    RegExp(r'\]\(https?[^\)]*$', caseSensitive: false);
final RegExp _unclosedOpenParenUrlTailRegex =
    RegExp(r'\(https?://[^\)]*$', caseSensitive: false);
final RegExp _completeTrailingUrlRegex = RegExp(
  r'''(?:^|\s)https?://(?:[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+|localhost)(?::\d+)?(?:[/?#][^\s()\[\]<>"'`]*[A-Za-z0-9#])?$''',
  caseSensitive: false,
);
final RegExp _terminalPunctTailRegex = RegExp(r'[.!?…"”’`\)\]。！？]$|"$');
final RegExp _trailingMarkdownWithTerminalRegex = RegExp(r'[.!?…"”’`\)\]。！？][*_]+$');
final RegExp _completeSentenceBoundaryRegex = RegExp(r'[.!?]["”’\)\]*_]*$');
final RegExp _draftToolNameRegex = RegExp(
  r'''["'](?:tool|method)["']\s*:\s*["']([^"']+)["']''',
  caseSensitive: false,
);
final RegExp _draftEmptyArgsRegex = RegExp(
  r'''["'](?:args|arguments|params)["']\s*:\s*\{\s*\}''',
  caseSensitive: false,
);


bool _endsAtCompleteSentenceBoundary(String text) {
  if (text.endsWith('\n\n') || RegExp(r'\n\s*\n$').hasMatch(text)) {
    return true;
  }
  final trimmed = text.trimRight();
  if (trimmed.isEmpty) return false;
  return _completeSentenceBoundaryRegex.hasMatch(trimmed);
}

bool _isMissingFinishReason(String? reason) {
  final norm = reason?.trim() ?? '';
  if (norm.isEmpty) return true;
  final upper = norm.toUpperCase();
  return upper == 'NULL' || upper == 'UNKNOWN' || upper == 'FINISH_REASON_UNSPECIFIED';
}

bool _isStopFinishReason(String? reason) {
  final norm = reason?.trim() ?? '';
  if (norm.isEmpty) return false;
  final upper = norm.toUpperCase();
  return norm == '0' || upper == 'STOP';
}

int _countWords(String text) =>
    text.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;

const Set<String> _danglingTailWords = {
  'to', 'and', 'or', 'but', 'of', 'the', 'a', 'an', 'with', 'for', 'in',
  'on', 'at', 'by', 'from', 'into', 'about', 'as', 'that', 'which', 'who',
  'your', 'its', 'their', 'this', 'these', 'those', 'my', 'our', 'is', 'are',
  'was', 'were', 'can', 'will', 'would', 'should', 'could', 'may', 'might',
};

const Set<String> _transitiveIngTailWords = {
  'ensuring', 'including', 'providing', 'creating', 'making', 'requiring',
  'involving', 'preventing', 'maintaining', 'developing', 'building',
  'allowing', 'enabling', 'reducing', 'increasing', 'supporting',
  'addressing', 'protecting', 'achieving', 'aligning', 'explaining',
  'illustrating', 'highlighting', 'leading', 'showing', 'demonstrating',
  'offering', 'using', 'trying', 'seeking', 'getting', 'taking', 'giving',
  'finding', 'keeping', 'holding', 'leaving', 'bringing',
};

const Set<String> _ingLeadInWords = {
  'and', 'or', 'while', 'by', 'for', 'of', 'without', 'to', 'before',
  'after',
};

const Set<String> _nonCutoffIngWords = {
  'morning', 'evening', 'nothing', 'something', 'anything', 'everything',
  'thing', 'being', 'feeling', 'meaning', 'missing', 'helping', 'asking',
  'waiting', 'listening', 'coming', 'going', 'working', 'happening',
  'existing', 'remaining', 'pending', 'lasting', 'willing', 'sharing',
  'caring', 'understanding', 'looking', 'talking', 'speaking', 'playing',
  'sleeping', 'running', 'walking', 'living', 'dying', 'ending', 'starting',
  'beginning', 'changing', 'growing', 'moving', 'standing', 'sitting',
  'falling', 'rising', 'raining', 'snowing', 'driving', 'traveling',
  'learning', 'studying', 'relaxing', 'resting', 'celebrating', 'improving',
  'recovering',
};

bool _isLikelyTrailingIngParticiple(
  String lastWord,
  String penultWord,
) {
  if (!lastWord.endsWith('ing') || !RegExp(r'^[a-z]+$').hasMatch(lastWord)) {
    return false;
  }
  if (_nonCutoffIngWords.contains(lastWord)) return false;
  if (_transitiveIngTailWords.contains(lastWord)) return true;
  return lastWord.length >= 6 && _ingLeadInWords.contains(penultWord);
}

const Set<String> _danglingPrepositionOrConjunctionWords = {
  'to', 'and', 'or', 'but', 'of', 'with', 'for', 'in', 'on', 'at', 'by',
  'from', 'into', 'about', 'as',
};

bool _endsWithDanglingPrepositionOrConjunction(String text) {
  final trimmed = text.trimRight();
  if (trimmed.isEmpty) return false;
  final rawWords =
      trimmed.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (rawWords.isEmpty) return false;
  final lastWord = _normalizeCutoffToken(rawWords.last);
  return _danglingPrepositionOrConjunctionWords.contains(lastWord);
}

const Set<String> _prepositionsBeforeDemonstrative = {
  'with', 'for', 'of', 'in', 'on', 'at', 'by', 'from', 'into', 'about',
  'to', 'like', 'after', 'before', 'without', 'under', 'over', 'between',
  'through',
};

const Set<String> _modifierLeadInWords = {
  'with', 'for', 'in', 'on', 'at', 'by', 'from', 'into', 'of', 'to',
  'the', 'a', 'an', 'their', 'its', 'our', 'your', 'some', 'such',
};

const Set<String> _knownTrailingModifiers = {
  'advanced', 'potential', 'modern', 'high', 'low', 'new', 'further',
  'certain', 'extreme', 'major', 'minor', 'critical', 'specific',
  'similar', 'various', 'several', 'multiple', 'complex', 'large', 'small',
  'strong', 'weak', 'wide', 'broad', 'narrow', 'direct', 'indirect',
  'proper', 'primary', 'secondary', 'unique', 'entire', 'exact',
  'accurate', 'precise', 'heavy', 'unsafe', 'dangerous', 'serious',
  'severe', 'significant', 'important', 'artificial', 'unintended',
  'unexpected', 'sophisticated', 'autonomous', 'intelligent',
  'superintelligent', 'global', 'digital', 'physical', 'mental', 'social',
  'medical', 'legal', 'moral', 'ethical', 'economic', 'political',
  'technical', 'practical', 'scientific', 'environmental',
  'computational', 'additional', 'existing', 'emerging', 'growing',
  'increasing', 'developing', 'evolving', 'underlying', 'surrounding',
  'remaining', 'following', 'preceding', 'leading', 'fundamental',
  'essential', 'vital', 'crucial', 'necessary', 'possible', 'unlikely',
  'available', 'effective', 'efficient', 'reliable', 'recent', 'current',
  'previous', 'next', 'different', 'highly', 'extremely', 'increasingly',
  'particularly', 'especially', 'potentially', 'significantly',
  'relatively', 'completely', 'fully', 'partially', 'rapidly', 'newly',
  'widely', 'closely', 'strongly', 'deeply', 'unusually', 'unexpectedly',
  'critically', 'severely', 'heavily', 'broadly',
};

const Set<String> _nonModifierAlNouns = {
  'animal', 'hospital', 'capital', 'journal', 'festival', 'terminal',
  'general', 'material', 'mineral', 'individual', 'official', 'original',
  'crystal', 'arrival', 'survival', 'removal', 'approval', 'proposal',
  'refusal', 'disposal', 'betrayal', 'portrayal', 'funeral', 'cathedral',
  'scandal', 'sandal', 'mammal', 'manual', 'signal', 'casual', 'visual',
};

const Set<String> _nonModifierIcNouns = {
  'public', 'classic', 'critic', 'fabric', 'plastic', 'static', 'metric',
  'clinic', 'picnic', 'traffic', 'garlic', 'tropic', 'mosaic', 'tunic',
  'relic', 'attic', 'comic', 'topic', 'music', 'logic', 'magic', 'panic',
  'basic',
};

const Set<String> _nonModifierIveNouns = {
  'native', 'motive', 'archive', 'detective', 'narrative', 'objective',
  'directive', 'adjective', 'executive', 'initiative', 'alternative',
  'perspective', 'representative', 'incentive',
};

const Set<String> _nonModifierBleNouns = {
  'vegetable', 'syllable', 'parable', 'variable', 'portable', 'timetable',
  'turntable', 'constable', 'mandible', 'crucible',
};

const Set<String> _nonModifierRyNouns = {
  'library', 'january', 'february', 'summary', 'history', 'factory',
  'category', 'century', 'country', 'victory', 'mystery', 'battery',
  'gallery', 'surgery', 'delivery', 'recovery', 'discovery', 'scenery',
  'grocery', 'bakery', 'salary', 'glossary', 'boundary', 'dictionary',
  'vocabulary', 'secretary', 'commentary', 'documentary', 'anniversary',
  'territory', 'directory', 'inventory', 'laboratory', 'dormitory',
  'observatory', 'trajectory', 'accessory', 'memory', 'theory',
};

const Set<String> _nonModifierNtNouns = {
  'moment', 'present', 'client', 'student', 'parent', 'patient', 'percent',
  'incident', 'accident', 'resident', 'president', 'assistant', 'merchant',
  'servant', 'restaurant', 'elephant', 'account', 'amount', 'extent',
  'intent', 'consent', 'content', 'talent', 'contestant', 'participant',
  'consultant', 'accountant', 'defendant', 'applicant', 'inhabitant',
  'immigrant', 'sergeant', 'lieutenant', 'peasant', 'tenant', 'tyrant',
  'infant', 'mutant', 'pendant', 'quadrant', 'remnant', 'covenant',
  'solvent', 'agent', 'opponent', 'component', 'exponent', 'recipient',
  'coefficient', 'ingredient', 'nutrient', 'gradient', 'quotient', 'orient',
  'torrent', 'garment', 'segment', 'fragment',
};

String _normalizeCutoffToken(String raw) => raw
    .toLowerCase()
    .replaceAll(RegExp(r'''^["'“‘(\[\{*_`]+|["'”’)\]\},;:*_`]+$'''), '');

bool _isLikelyTrailingModifier(String word) {
  if (word.length < 3 || !RegExp(r'^[a-z]+$').hasMatch(word)) return false;
  if (_knownTrailingModifiers.contains(word)) return true;
  if (word.length >= 6 && word.endsWith('ous')) return true;
  if (word.length >= 6 &&
      (word.endsWith('ful') || word.endsWith('less'))) {
    return true;
  }
  if (word.length >= 6 &&
      word.endsWith('ed') &&
      !word.endsWith('eed') &&
      word != 'hundred') {
    return true;
  }
  if (word.length >= 7 &&
      word.endsWith('al') &&
      !_nonModifierAlNouns.contains(word)) {
    return true;
  }
  if (word.length >= 6 &&
      word.endsWith('ic') &&
      !_nonModifierIcNouns.contains(word)) {
    return true;
  }
  if (word.length >= 6 &&
      word.endsWith('ive') &&
      !_nonModifierIveNouns.contains(word)) {
    return true;
  }
  if (word.length >= 7 &&
      (word.endsWith('able') || word.endsWith('ible')) &&
      !_nonModifierBleNouns.contains(word)) {
    return true;
  }
  if (word.length >= 7 &&
      (word.endsWith('ary') || word.endsWith('ory')) &&
      !_nonModifierRyNouns.contains(word)) {
    return true;
  }
  if (word.length >= 6 &&
      (word.endsWith('ant') || word.endsWith('ent')) &&
      !word.endsWith('ment') &&
      !_nonModifierNtNouns.contains(word)) {
    return true;
  }
  return false;
}

bool _endsWithCompleteUrl(String trimmed) {
  final lastNewline = trimmed.lastIndexOf('\n');
  final lastLine =
      lastNewline == -1 ? trimmed : trimmed.substring(lastNewline + 1);
  if (!_completeTrailingUrlRegex.hasMatch(lastLine)) return false;
  int openParens = 0;
  int openBrackets = 0;
  for (int i = 0; i < lastLine.length; i++) {
    switch (lastLine.codeUnitAt(i)) {
      case 0x28: // '('
        openParens++;
        break;
      case 0x29: // ')'
        if (openParens > 0) openParens--;
        break;
      case 0x5B: // '['
        openBrackets++;
        break;
      case 0x5D: // ']'
        if (openBrackets > 0) openBrackets--;
        break;
    }
  }
  return openParens == 0 && openBrackets == 0;
}

/// Returns `true` only for unmistakable broken mid-token/mid-clause cutoffs
/// (trailing delimiter/open bracket, dangling contraction apostrophe, or
/// dangling conjunction/determiner/preposition/auxiliary). Used by
/// [trimTrailingIncompleteSentence] so readable finished phrases and list
/// items are never silently erased at commit time.
bool _isUnmistakableBrokenCutoff(String trimmed) {
  if (trimmed.isEmpty) return false;
  if (_openMidClauseTailRegex.hasMatch(trimmed)) return true;
  if (_contractionApostropheTailRegex.hasMatch(trimmed)) return true;
  if (_midIdentifierUnderscoreTailRegex.hasMatch(trimmed)) return true;

  final lastNewline = trimmed.lastIndexOf('\n');
  final lastLine =
      lastNewline == -1 ? trimmed : trimmed.substring(lastNewline + 1);
  if (!lastLine.contains('```')) {
    var backtickCount = 0;
    for (var i = 0; i < lastLine.length; i++) {
      if (lastLine.codeUnitAt(i) == 0x60) {
        backtickCount++;
      }
    }
    if (backtickCount.isOdd) return true;
  }
  if (_unclosedBracketUrlTailRegex.hasMatch(lastLine)) return true;
  if (_unclosedMarkdownLinkUrlTailRegex.hasMatch(lastLine)) return true;
  if (_unclosedOpenParenUrlTailRegex.hasMatch(lastLine)) return true;

  if (_trailingMarkdownWithTerminalRegex.hasMatch(trimmed)) return false;
  if (_terminalPunctTailRegex.hasMatch(trimmed)) return false;
  if (_endsWithCompleteUrl(trimmed)) return false;

  final rawWords =
      trimmed.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (rawWords.length < 2) return false;

  final lastWord = _normalizeCutoffToken(rawWords.last);
  final penultWord = _normalizeCutoffToken(rawWords[rawWords.length - 2]);
  if (_danglingTailWords.contains(lastWord)) {
    final isDemonstrativeObject =
        (lastWord == 'that' ||
            lastWord == 'this' ||
            lastWord == 'these' ||
            lastWord == 'those') &&
        _prepositionsBeforeDemonstrative.contains(penultWord);
    if (!isDemonstrativeObject) {
      return true;
    }
  }
  return false;
}

bool _isLikelyMidClauseCutoff(String text) {
  final trimmed = text.trimRight();
  if (trimmed.isEmpty) return false;
  if (_isUnmistakableBrokenCutoff(trimmed)) return true;
  final scrubbed = AIEngine.scrubTrailingPartialMarkdown(trimmed).trimRight();
  if (scrubbed.isNotEmpty && scrubbed != trimmed) return true;
  final strippedTail = scrubbed.replaceAll(RegExp(r'[\*_`]+$'), '').trimRight();
  if (strippedTail.endsWith(':') && strippedTail.length >= 20) return true;
  if (_trailingMarkdownWithTerminalRegex.hasMatch(trimmed)) return false;
  if (_terminalPunctTailRegex.hasMatch(trimmed)) return false;
  if (_endsWithCompleteUrl(trimmed)) return false;

  final rawWords =
      trimmed.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (rawWords.length < 4) return false;

  final lastWord = _normalizeCutoffToken(rawWords.last);
  final penultWord = _normalizeCutoffToken(rawWords[rawWords.length - 2]);

  if (_modifierLeadInWords.contains(penultWord) &&
      _isLikelyTrailingModifier(lastWord)) {
    return true;
  }

  if (_isLikelyTrailingIngParticiple(lastWord, penultWord)) {
    return true;
  }

  return false;
}

final RegExp _priorSentenceEndRegex =
    RegExp(r'[.!?。！？]["”’\x27\)\]\*_]*(?=\s+\S)');

/// Trims an unmistakable trailing broken mid-token/mid-clause cutoff at final
/// commit when a prior complete sentence (`>= 25` chars) exists in [text].
/// Preserves readable unpunctuated phrases, numbered/bulleted lists, single
/// sentences, complete texts, code blocks, and tool JSON drafts unchanged.
String _trimTrailingIncompleteSentence(String text) {
  final trimmed = text.trimRight();
  if (trimmed.isEmpty) return text;
  if (RegExp(r'```').allMatches(trimmed).length % 2 == 1) return text;
  if (M3xToolCallParser.looksLikeIncompleteToolCall(trimmed)) return text;
  if (!_isUnmistakableBrokenCutoff(trimmed)) return text;

  final matches = _priorSentenceEndRegex.allMatches(trimmed).toList();
  for (int i = matches.length - 1; i >= 0; i--) {
    final candidatePrefix =
        trimmed.substring(0, matches[i].end).trimRight();
    if (_listNumberBeforePeriodRegex.hasMatch(candidatePrefix)) {
      continue;
    }
    if (candidatePrefix.length >= 25 &&
        !_isUnmistakableBrokenCutoff(candidatePrefix)) {
      return candidatePrefix;
    }
  }
  return text;
}


final RegExp _pureGreetingTrailingPunctuation =
    RegExp(r'[!.,?~…]+$');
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


int _findBalancedBraceEnd(String text, int startIdx) {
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


String _normalizeCtrlObjectToJson(String rawObj) {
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


String _canonicalizeToolName(String rawName) {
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

String _canonicalToolSignature(
  String tool,
  String? app,
  Map<String, dynamic> args,
) {
  final normTool = _canonicalizeToolName(tool).toLowerCase();
  final normApp = (app ?? '').trim().toLowerCase();
  final canonicalArgs = _canonicalizeSignatureValue(args);
  return '$normApp|$normTool|${jsonEncode(canonicalArgs)}';
}


extension AIEngineToolParsing on AIEngine {
  /// Returns true if [text] ends inside an open code fence (odd number of ``` markers).
  bool _isInsideCodeBlock(String text) {
    return RegExp(r'```').allMatches(text).length % 2 == 1;
  }

  bool _looksLikeInvalidToolJson(String text) {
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

    if (!AIEngine.hasToolCallMarker(text)) return false;
    if (M3xToolCallParser.looksLikeIncompleteToolCall(text)) return true;
    if (!trimmed.startsWith('{') && !trimmed.startsWith('```')) return false;
    return RegExp(
      r'''["'](?:tool|method)["']\s*:|["']action["']\s*:\s*["']tool(?:_)?call["']''',
      caseSensitive: false,
    ).hasMatch(trimmed);
  }

  bool _toolRequiresArguments(String toolName) {
    final normalized = toolName.trim();
    if (normalized.isEmpty) return false;
    final tool = toolRegistry.get(normalized);
    if (tool != null) {
      final req = tool.parameters['required'];
      if (req is List && req.isNotEmpty) return true;
      final props = tool.parameters['properties'];
      if (req == null && props is Map && props.isNotEmpty) return true;
      return false;
    }
    final mod = InternalToolsService.moduleForTool(normalized);
    if (mod != null) {
      for (final spec in mod.tools) {
        if (spec.name == normalized.toLowerCase()) {
          final req = spec.parameters['required'];
          if (req is List && req.isNotEmpty) return true;
          final props = spec.parameters['properties'];
          if (req == null && props is Map && props.isNotEmpty) return true;
          return false;
        }
      }
    }
    return false;
  }

  bool _isMalformedToolJsonDraft(String text) {
    if (!M3xToolCallParser.looksLikeIncompleteToolCall(text)) return false;
    if (_draftEmptyArgsRegex.hasMatch(text)) {
      final match = _draftToolNameRegex.firstMatch(text);
      final toolName = match?.group(1) ?? '';
      if (_toolRequiresArguments(toolName)) {
        return true;
      }
    }
    return false;
  }

  int effectiveMaxContinuationsFor(String text) {
    if (M3xToolCallParser.looksLikeIncompleteToolCall(text)) {
      return AIEngine.maxToolJsonContinuations;
    }
    return _isInsideCodeBlock(text) ? AIEngine.maxContinuations : AIEngine.maxProseContinuations;
  }

  @visibleForTesting
  bool shouldContinueOnDoneForTest(
    String? reason,
    String text, {
    int? lastRoundAddedNonWs,
    int? continuationCount,
    int? nullReasonCount,
    int? stopCutoffCount,
    bool? isSynthesis,
  }) =>
      _shouldContinueOnDone(
        reason,
        text,
        lastRoundAddedNonWs: lastRoundAddedNonWs,
        continuationCountOverride: continuationCount,
        nullReasonCountOverride: nullReasonCount,
        stopCutoffCountOverride: stopCutoffCount,
        isSynthesisOverride: isSynthesis,
      );

  bool _shouldContinueOnDone(
    String? reason,
    String text, {
    int? lastRoundAddedNonWs,
    int? continuationCountOverride,
    int? nullReasonCountOverride,
    int? stopCutoffCountOverride,
    bool? isSynthesisOverride,
  }) {
    final effectiveCount = continuationCountOverride ?? _continuationCount;
    final effectiveNullCount = nullReasonCountOverride ?? _nullReasonContinuationCount;
    final effectiveStopCutoffCount =
        stopCutoffCountOverride ?? _stopCutoffContinuationCount;
    if (text.trim().isEmpty) return false;
    if (text.length >= AIEngine.maxContinuationChars) return false;
    if (lastRoundAddedNonWs != null && lastRoundAddedNonWs <= 0) return false;

    final bool isToolDraft = M3xToolCallParser.looksLikeIncompleteToolCall(text);
    if (isToolDraft && _isMalformedToolJsonDraft(text)) {
      return false;
    }
    if (effectiveCount >= effectiveMaxContinuationsFor(text)) {
      return false;
    }

    final bool insideCodeBlock = _isInsideCodeBlock(text);
    if (!insideCodeBlock && !isToolDraft) {
      if (text.length >= AIEngine.maxProseHardStopChars) {
        return false;
      }
      if (text.length >= AIEngine.maxProseSoftStopChars &&
          _endsAtCompleteSentenceBoundary(text)) {
        return false;
      }
    }

    final norm = reason?.trim() ?? '';
    final upper = norm.toUpperCase();
    if (!_isMissingFinishReason(norm)) {
      if (norm == "1" ||
          norm == "-100" ||
          upper == "OTHER" ||
          upper == "MAX_TOKENS" ||
          upper == "LIMIT" ||
          upper.contains("MAX_TOKENS") ||
          upper.contains("LIMIT")) {
        return true;
      }
      if (_isStopFinishReason(norm)) {
        if (!insideCodeBlock &&
            !isToolDraft &&
            effectiveStopCutoffCount < AIEngine.maxStopCutoffContinuations &&
            text.length < AIEngine.maxProseHardStopChars) {
          final trimmed = text.trimRight();
          final hasHardTokenCut =
              _contractionApostropheTailRegex.hasMatch(trimmed) ||
                  _openMidClauseTailRegex.hasMatch(trimmed);
          if (hasHardTokenCut) {
            return true;
          }
          final int minWords =
              _endsWithDanglingPrepositionOrConjunction(text) ? 2 : 4;
          if (_countWords(text) >= minWords &&
              AIEngine.isLikelyMidClauseCutoff(text)) {
            return true;
          }
        }
        return false;
      }
    }

    if (!_forcedFinalSynthesis && isToolDraft) {
      return true;
    }

    if (_isMissingFinishReason(norm) &&
        effectiveNullCount < AIEngine.maxNullReasonContinuations &&
        AIEngine.isLikelyMidClauseCutoff(text)) {
      return true;
    }
    return false;
  }

  bool _isPureGreeting(String userPrompt) {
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
  String? _stripGreetingAccidentalToolBlock(String text) {
    for (int i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) != 0x7B /* '{' */) continue;

      final endIdx = _findBalancedBraceEnd(text, i);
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
      final closeFence =
          _closingFencePrefix.firstMatch(text.substring(blockEnd));
      if (closeFence != null) {
        blockEnd += closeFence.end;
      }
      final after = text.substring(blockEnd).trimLeft();
      return after.isEmpty ? before : '$before\n\n$after'.trim();
    }
    return null;
  }

  Map<String, dynamic>? _extractCtrlToolCall(String text) {
    for (final match in _ctrlToolCallPrefixRegex.allMatches(text)) {
      final rawName = match.group(1)?.trim() ?? '';
      if (rawName.isEmpty) continue;
      final openBrace = match.end - 1;
      final closeBrace = _findBalancedBraceEnd(text, openBrace);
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
          final normalized = _normalizeCtrlObjectToJson(rawArgs);
          final decoded = jsonDecode(normalized);
          if (decoded is Map) {
            argsMap = Map<String, dynamic>.from(decoded);
          }
        } catch (_) {}
      }
      if (argsMap == null) continue;

      String toolName =
          rawName.contains(':') ? rawName.split(':').last.trim() : rawName;
      String? appName;
      if (toolName.contains('.') &&
          toolRegistry.get(toolName) == null &&
          InternalToolsService.moduleForTool(toolName) == null) {
        final parts = toolName.split('.');
        if (parts.length == 2 &&
            (toolRegistry.get(parts[1]) != null ||
                InternalToolsService.moduleForTool(parts[1]) != null)) {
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
    return null;
  }

  Map<String, dynamic>? _buildNativeToolCallMap(
    String rawName,
    Map<String, dynamic> argsMap, {
    String? explicitApp,
  }) {
    String toolName =
        rawName.contains(':') ? rawName.split(':').last.trim() : rawName.trim();
    if (toolName.isEmpty) return null;
    String? appName = explicitApp?.trim();
    if ((appName == null || appName.isEmpty) &&
        toolName.contains('.') &&
        toolRegistry.get(toolName) == null &&
        InternalToolsService.moduleForTool(toolName) == null) {
      final parts = toolName.split('.');
      if (parts.length == 2 &&
          (toolRegistry.get(parts[1]) != null ||
              InternalToolsService.moduleForTool(parts[1]) != null)) {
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

  Map<String, dynamic>? _extractNativeSmallModelToolCall(String text) {
    // 1. Qwen / Hermes native <tool_call>{...}</tool_call> JSON blocks
    for (final match in _qwenToolCallBlockRegex.allMatches(text)) {
      final rawJson = match.group(1)?.trim() ?? '';
      if (rawJson.isEmpty) continue;
      dynamic decoded;
      try {
        decoded = jsonDecode(rawJson);
      } catch (_) {
        try {
          decoded = jsonDecode(_normalizeCtrlObjectToJson(rawJson));
        } catch (_) {}
      }
      if (decoded is! Map) continue;
      final map = Map<String, dynamic>.from(decoded);
      String? rawName =
          (map['name'] ?? map['tool'])?.toString().trim();
      dynamic rawArgs =
          map['arguments'] ?? map['args'] ?? map['parameters'];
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
      final built = _buildNativeToolCallMap(
        rawName,
        argsMap,
        explicitApp: map['app']?.toString(),
      );
      if (built != null) return built;
    }

    // 2. Gemma 4 native call:name{...} or <|call>call:name{...}<call|> blocks
    for (final match in _gemmaNativeToolCallPrefixRegex.allMatches(text)) {
      final rawName = match.group(1)?.trim() ?? '';
      if (rawName.isEmpty) continue;
      final openBrace = match.end - 1;
      final closeBrace = _findBalancedBraceEnd(text, openBrace);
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
          final normalized = _normalizeCtrlObjectToJson(rawArgs);
          final decoded = jsonDecode(normalized);
          if (decoded is Map) {
            argsMap = Map<String, dynamic>.from(decoded);
          }
        } catch (_) {}
      }
      if (argsMap == null) continue;
      final built = _buildNativeToolCallMap(rawName, argsMap);
      if (built != null) return built;
    }

    return null;
  }

  Map<String, dynamic>? _extractToolCall(
    String text, {
    required String userPrompt,
    bool mutateResponseOnGreeting = true,
  }) {
    if (_isPureGreeting(userPrompt)) {
      final sanitized = _stripGreetingAccidentalToolBlock(text);
      if (sanitized != null) {
        if (mutateResponseOnGreeting) {
          responseText = sanitized;
          _combinedResponse = sanitized;
        }
        return null;
      }
    }
    return M3xToolCallParser.extract(text) ??
        _extractCtrlToolCall(text) ??
        _extractNativeSmallModelToolCall(text);
  }

  bool _isInfrastructureToolError(String message) {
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

  String? _extractSoftToolError(Map<String, dynamic>? resultMap) {
    if (resultMap == null) return null;
    if ((resultMap['found'] == false || resultMap['success'] == false) &&
        resultMap['error'] != null) {
      final msg = resultMap['error'].toString().trim();
      if (msg.isNotEmpty) return msg;
    }
    return null;
  }

  bool _looksLikeUnformattedToolEcho(String text) {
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

  bool _looksLikeHallucinatedNormalOnError(String text) {
    if (!_lastToolFailed) return false;
    final low = text.toLowerCase();
    return low.contains('no incidents') ||
        low.contains('no active incidents') ||
        low.contains('no ongoing incidents') ||
        low.contains('everything is normal') ||
        low.contains('all systems are operational');
  }

  String _formatReadableToolSummary(String toolName, dynamic decoded) {
    return InternalToolsService.formatResultForSynthesis(toolName, decoded);
  }

  String _buildRecoverableErrorHint(String toolName, String errorMessage) {
    return 'Tool call "$toolName" failed: $errorMessage. '
        'Inspect the available tool schemas and retry once with valid parameters '
        '(or call a prerequisite discovery/list tool first if an identifier is missing), '
        'or explain the issue clearly if it cannot be resolved.';
  }

  String _dictValueOrFallback(String key, String fallback) {
    final direct = dict.tryValue(key);
    if (direct != null && direct.isNotEmpty) {
      return direct;
    }
    final val = dict.value(key);
    if (val.isEmpty ||
        val == "Loading..." ||
        val == key ||
        val.startsWith("!!!") ||
        val.startsWith("!")) {
      return fallback;
    }
    return val;
  }

  String _buildIncompleteToolFallback() {
    if (_lastToolFailed && _lastToolErrorText.isNotEmpty) {
      final appLabel = _lastToolCall?.app?.trim();
      final hasInfraApp =
          _lastToolErrorIsInfra && appLabel != null && appLabel.isNotEmpty;
      final scope = hasInfraApp ? " from '$appLabel'" : '';
      final fallback = "Unable to retrieve live data$scope: $_lastToolErrorText";
      final raw = _dictValueOrFallback('tool_fallback_infra_error', fallback);
      return raw
          .replaceAll('{app}', hasInfraApp ? appLabel : 'the connected app')
          .replaceAll('{error}', _lastToolErrorText);
    }
    if (_lastToolResultPayload.isNotEmpty) {
      try {
        final decoded = jsonDecode(_lastToolResultPayload);
        return _formatReadableToolSummary(_lastToolCall?.tool ?? '', decoded);
      } catch (_) {
        final toolName = _lastToolCall?.tool.trim() ?? '';
        final toolLabel = toolName.isNotEmpty ? toolName : 'the requested action';
        final fallback =
            "Completed $toolLabel, but could not format the response.";
        final raw =
            _dictValueOrFallback('tool_fallback_partial_error', fallback);
        return raw.replaceAll('{tool}', toolLabel);
      }
    }
    return _dictValueOrFallback(
      'tool_fallback_invalid_request',
      "The assistant could not complete a valid tool request for this query. Please try rephrasing or try again.",
    );
  }

  String _resolveEffectiveToolApp(M3xToolCall call) {
    final matchedTool = toolRegistry.get(call.tool);
    return (call.app != null && call.app!.isNotEmpty)
        ? ((call.app!.contains('.') || matchedTool == null)
            ? call.app!
            : (matchedTool.packageName ?? call.app!))
        : (matchedTool?.packageName ?? matchedTool?.app ?? _selfPackageId);
  }

}
