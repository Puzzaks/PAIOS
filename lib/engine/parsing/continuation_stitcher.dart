import 'package:m3x/m3x.dart';

final RegExp _leadingEllipsisPattern =
    RegExp(r'^\s*(?:\.{2,}|…+|\.\s*\.\s*\.)\s*');
final RegExp _leadingSpeakerPrefixPattern = RegExp(
  r'^\s*(?:PAIOS|Assistant|Gemini)\s*:\s*',
  caseSensitive: false,
);
final RegExp _trailingEllipsisPattern = RegExp(r'(?:\.{3,}|…+)\s*$');
final RegExp _listLinePrefixRegex = RegExp(r'^\s*(?:[-*+]|\d+[.)])\s+');
final RegExp _listItemHeaderRegex = RegExp(
  r'^\s*(?:[-*+]|\d+[.)])\s+(?:\*{1,2}|`)(?:[a-zA-Z0-9_\\-]{1,30}\s+(?:\*{1,2}|`))?([a-zA-Z0-9_\\-]{3,80}):?(?:\*{1,2}|`)\s*:?',
);
final RegExp _trailingPartialListStubLineRegex = RegExp(
  r'^\s*(?:[-*+]|\d+[.)])(?:\s+(?:[*_`~:\s]*|(?:(?:\*{1,2}|`)(?:[a-zA-Z0-9_\\-]{1,30}\s+(?:\*{1,2}|`))?[a-zA-Z0-9_\\-]*))?)?$',
);
final RegExp _trailingBareMarkdownLineRegex = RegExp(
  r'^\s*(?:\*{1,2}|_{1,2}|`{1,2})\s*$',
);
final RegExp _listNumberBeforePeriodRegex = RegExp(r'(?:^|\n)\s*\d+\.$');
final RegExp _wordCharRegex = RegExp(r'[\p{L}\p{N}]', unicode: true);
final RegExp _joinBoundaryCharRegex =
    RegExp(r'[\s,.;:!?\(\)\[\]{}"“”' "'" r'’\-—/…]');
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

/// Returns the number of whitespace-delimited words in [text].
int countWords(String text) =>
    text.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;

/// Returns `true` when [text] ends with a numbered list marker like `1.` on a
/// new line or at the start of the string.
bool isListNumberBeforePeriod(String text) =>
    _listNumberBeforePeriodRegex.hasMatch(text);

/// Strips leading continuation ellipses (`...` / `…`) and trailing whitespace
/// after them before evaluating joins or appending continuation chunks.
String stripLeadingEllipsis(String chunk) {
  if (chunk.isEmpty) return chunk;
  return chunk.replaceFirst(_leadingEllipsisPattern, '');
}

/// Strips a leading echoed speaker prefix (`Assistant:`, `PAIOS:`, `Gemini:`)
/// with optional surrounding whitespace.
String stripLeadingSpeakerPrefix(String text) {
  if (text.isEmpty) return text;
  return text.replaceFirst(_leadingSpeakerPrefixPattern, '');
}

/// Returns true while a streaming round-0 buffer could still turn into a
/// leading speaker prefix (`Assistant:`, `PAIOS:`, `Gemini:`), so callers can
/// defer emitting partial prefix characters and keep streaming monotonic.
bool isPotentialLeadingSpeakerPrefix(String text) {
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
String stripContinuationLeadingNoise(String chunk) {
  if (chunk.isEmpty) return chunk;
  String cleaned = stripLeadingEllipsis(chunk);
  cleaned = stripLeadingSpeakerPrefix(cleaned);
  return stripLeadingEllipsis(cleaned);
}

/// Strips trailing incomplete markdown/list stubs (e.g. `\n*   **`,
/// `\n- **`, `\n*   **paios_`, or bare unclosed list markers) while leaving
/// valid list items, horizontal rules, and code blocks intact.
String scrubTrailingPartialMarkdown(String text) {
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

/// Validates that a suffix-prefix overlap of `len` aligns on a word/punctuation
/// boundary (or completes a `>= 3`-char mid-word cutoff).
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

/// Finds the longest valid overlap (up to `maxLookback` chars) between the
/// suffix of `existing` and the prefix of `incoming`.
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

/// Trims a trailing clause (or verbatim duplicate list item) that repeats an
/// earlier clause in `text` verbatim, leaving open code fences untouched.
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
      if (itemBody.length < 36 || countWords(itemBody) < 6) {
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
      countWords(trailingClause) < minClauseWords ||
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
String stitchContinuation(String existing, String incoming) =>
    stitchContinuationWithMeta(existing, incoming).text;

/// Same as [stitchContinuation], also reporting whether a trailing repetition
/// loop was trimmed during stitching.
({String text, bool trimmedLoop}) stitchContinuationWithMeta(
  String existing,
  String incoming,
) {
  String cleaned = stripLeadingEllipsis(incoming);
  if (existing.isEmpty) {
    final trimmedClean = cleaned.trimLeft();
    if (!trimmedClean.startsWith('{') && !trimmedClean.startsWith('```')) {
      cleaned = stripContinuationLeadingNoise(cleaned);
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
  final bool insideCodeBlock =
      RegExp(r'```').allMatches(existing).length % 2 == 1;

  if (isJsonOrToolDraft) {
    if (insideCodeBlock) {
      cleaned = stripLeadingEllipsis(
        cleaned.replaceFirst(
          RegExp(r'^```(?:json)?\s*', caseSensitive: false),
          '',
        ),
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
    cleaned = stripLeadingEllipsis(
      cleaned.replaceFirst(RegExp(r'^```[a-zA-Z0-9]*\n?'), ''),
    );
    if (cleaned.isEmpty) return (text: existing, trimmedLoop: false);
    final overlap = _findSuffixPrefixOverlap(existing, cleaned);
    if (overlap > 0) {
      return (text: existing + cleaned.substring(overlap), trimmedLoop: false);
    }
    final sep =
        (existing.endsWith('\n') || cleaned.startsWith('\n')) ? '' : '\n';
    return (text: '$existing$sep$cleaned', trimmedLoop: false);
  }

  // Plain prose: strip stray leading speaker prefixes ("PAIOS:", "Assistant:")
  // and trailing standalone continuation ellipsis from existing
  cleaned = stripContinuationLeadingNoise(cleaned);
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
        if (trailingTail.length <= 28 &&
            !RegExp(r'[.!?]').hasMatch(trailingTail)) {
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
        if (countWords(cleaned.substring(0, matchLen)) >= minFullPrefixWords) {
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
({String text, bool detected}) detectAndTrimStutterLoop(String text) {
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

  final repeatedListHeaders = trimRepeatedListHeaders(trimmed);
  if (repeatedListHeaders.detected) {
    return repeatedListHeaders;
  }

  final repeatedClause = _trimRepeatedTrailingClause(trimmed);
  if (repeatedClause.detected) {
    return repeatedClause;
  }

  return (text: text, detected: false);
}

/// Detects repeated bold/backticked list item headers (including escaped
/// underscores like `\_`, optional `paios_` prefix variants, and inline
/// double-bold glitches like `*   **paios **paios\_query\_...:**`) within a
/// single contiguous list, 3+ verbatim full-line list repeats (>= 25 chars)
/// across section boundaries, or whole-list restarts where a later list block
/// repeats 3+ non-generic bold bullet headers from an earlier list block
/// (trimming any short 1-2 line restart intro preceding the repeated block).
({String text, bool detected}) trimRepeatedListHeaders(String text) {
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
