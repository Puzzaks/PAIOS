import 'package:m3x/m3x.dart';

import 'continuation_stitcher.dart';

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
final RegExp _trailingMarkdownWithTerminalRegex =
    RegExp(r'[.!?…"”’`\)\]。！？][*_]+$');
final RegExp _completeSentenceBoundaryRegex = RegExp(r'[.!?]["”’\)\]*_]*$');
final RegExp _draftToolNameRegex = RegExp(
  r'''["'](?:tool|method)["']\s*:\s*["']([^"']+)["']''',
  caseSensitive: false,
);
final RegExp _draftEmptyArgsRegex = RegExp(
  r'''["'](?:args|arguments|params)["']\s*:\s*\{\s*\}''',
  caseSensitive: false,
);
final RegExp _priorSentenceEndRegex =
    RegExp(r'[.!?。！？]["”’\x27\)\]\*_]*(?=\s+\S)');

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

const Set<String> _danglingPrepositionOrConjunctionWords = {
  'to', 'and', 'or', 'but', 'of', 'with', 'for', 'in', 'on', 'at', 'by',
  'from', 'into', 'about', 'as',
};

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

/// Returns true if [text] ends inside an open code fence (odd number of ``` markers).
bool isInsideCodeBlock(String text) =>
    RegExp(r'```').allMatches(text).length % 2 == 1;

/// Returns `true` when `text` ends at a paragraph break or terminal sentence
/// punctuation (optionally followed by closing quotes/brackets/markdown).
bool endsAtCompleteSentenceBoundary(String text) {
  if (text.endsWith('\n\n') || RegExp(r'\n\s*\n$').hasMatch(text)) {
    return true;
  }
  final trimmed = text.trimRight();
  if (trimmed.isEmpty) return false;
  return _completeSentenceBoundaryRegex.hasMatch(trimmed);
}

/// Returns `true` when a backend finish reason is empty, `null`, or unspecified.
bool isMissingFinishReason(String? reason) {
  final norm = reason?.trim() ?? '';
  if (norm.isEmpty) return true;
  final upper = norm.toUpperCase();
  return upper == 'NULL' ||
      upper == 'UNKNOWN' ||
      upper == 'FINISH_REASON_UNSPECIFIED';
}

/// Returns `true` when a backend finish reason represents a normal `STOP` (`"0"` or `"STOP"`).
bool isStopFinishReason(String? reason) {
  final norm = reason?.trim() ?? '';
  if (norm.isEmpty) return false;
  final upper = norm.toUpperCase();
  return norm == '0' || upper == 'STOP';
}

String _normalizeCutoffToken(String raw) => raw
    .toLowerCase()
    .replaceAll(RegExp(r'''^["'“‘(\[\{*_`]+|["'”’)\]\},;:*_`]+$'''), '');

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

/// Returns `true` when the final word of `text` is a dangling preposition or conjunction.
bool endsWithDanglingPrepositionOrConjunction(String text) {
  final trimmed = text.trimRight();
  if (trimmed.isEmpty) return false;
  final rawWords =
      trimmed.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (rawWords.isEmpty) return false;
  final lastWord = _normalizeCutoffToken(rawWords.last);
  return _danglingPrepositionOrConjunctionWords.contains(lastWord);
}

/// Heuristically checks whether `word` is an adjective/adverb modifier that
/// typically requires a following noun phrase (excluding known noun false positives).
bool _isLikelyTrailingModifier(String word) {
  if (word.length < 3 || !RegExp(r'^[a-z]+$').hasMatch(word)) return false;
  if (_knownTrailingModifiers.contains(word)) return true;
  if (word.length >= 6 && word.endsWith('ous')) return true;
  if (word.length >= 6 && (word.endsWith('ful') || word.endsWith('less'))) {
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

/// Returns `true` if the final line ends with a syntactically complete URL
/// with balanced parentheses and brackets.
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
bool isUnmistakableBrokenCutoff(String trimmed) {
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
    final isDemonstrativeObject = (lastWord == 'that' ||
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

/// Returns `true` when `text` likely stopped mid-clause (broken delimiter,
/// dangling modifier, or trailing transitive `-ing` participle) and warrants
/// auto-continuation.
bool isLikelyMidClauseCutoff(String text) {
  final trimmed = text.trimRight();
  if (trimmed.isEmpty) return false;
  if (isUnmistakableBrokenCutoff(trimmed)) return true;
  final scrubbed = scrubTrailingPartialMarkdown(trimmed).trimRight();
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

/// Trims an unmistakable trailing broken mid-token/mid-clause cutoff at final
/// commit when a prior complete sentence (`>= 25` chars) exists in [text].
/// Preserves readable unpunctuated phrases, numbered/bulleted lists, single
/// sentences, complete texts, code blocks, and tool JSON drafts unchanged.
String trimTrailingIncompleteSentence(String text) {
  final trimmed = text.trimRight();
  if (trimmed.isEmpty) return text;
  if (isInsideCodeBlock(trimmed)) return text;
  if (M3xToolCallParser.looksLikeIncompleteToolCall(trimmed)) return text;
  if (!isUnmistakableBrokenCutoff(trimmed)) return text;

  final matches = _priorSentenceEndRegex.allMatches(trimmed).toList();
  for (int i = matches.length - 1; i >= 0; i--) {
    final candidatePrefix = trimmed.substring(0, matches[i].end).trimRight();
    if (isListNumberBeforePeriod(candidatePrefix)) {
      continue;
    }
    if (candidatePrefix.length >= 25 &&
        !isUnmistakableBrokenCutoff(candidatePrefix)) {
      return candidatePrefix;
    }
  }
  return text;
}

/// Detects an incomplete tool-call JSON draft whose args object is empty even
/// though the target tool requires arguments.
bool isMalformedToolJsonDraft(
  String text, {
  required bool Function(String toolName) toolRequiresArguments,
}) {
  if (!M3xToolCallParser.looksLikeIncompleteToolCall(text)) return false;
  if (_draftEmptyArgsRegex.hasMatch(text)) {
    final match = _draftToolNameRegex.firstMatch(text);
    final toolName = match?.group(1) ?? '';
    if (toolRequiresArguments(toolName)) {
      return true;
    }
  }
  return false;
}

/// Computes the maximum continuation round count for [text] based on whether
/// it is a tool JSON draft, an open code fence, or plain prose.
int computeEffectiveMaxContinuations(
  String text, {
  required int maxToolJsonContinuations,
  required int maxContinuations,
  required int maxProseContinuations,
}) {
  if (M3xToolCallParser.looksLikeIncompleteToolCall(text)) {
    return maxToolJsonContinuations;
  }
  return isInsideCodeBlock(text) ? maxContinuations : maxProseContinuations;
}

/// Pure decision function for whether auto-continuation should run after a
/// generation round finishes with [reason] and accumulated [text].
bool shouldContinueOnDone({
  required String? reason,
  required String text,
  required int continuationCount,
  required int nullReasonCount,
  required int stopCutoffCount,
  required bool forcedFinalSynthesis,
  required bool Function(String toolName) toolRequiresArguments,
  required int maxContinuationChars,
  required int maxToolJsonContinuations,
  required int maxContinuations,
  required int maxProseContinuations,
  required int maxProseHardStopChars,
  required int maxProseSoftStopChars,
  required int maxStopCutoffContinuations,
  required int maxNullReasonContinuations,
  int? lastRoundAddedNonWs,
}) {
  if (text.trim().isEmpty) return false;
  if (text.length >= maxContinuationChars) return false;
  if (lastRoundAddedNonWs != null && lastRoundAddedNonWs <= 0) return false;

  final bool isToolDraft = M3xToolCallParser.looksLikeIncompleteToolCall(text);
  if (isToolDraft &&
      isMalformedToolJsonDraft(
        text,
        toolRequiresArguments: toolRequiresArguments,
      )) {
    return false;
  }
  if (continuationCount >=
      computeEffectiveMaxContinuations(
        text,
        maxToolJsonContinuations: maxToolJsonContinuations,
        maxContinuations: maxContinuations,
        maxProseContinuations: maxProseContinuations,
      )) {
    return false;
  }

  final bool insideCodeBlock = isInsideCodeBlock(text);
  if (!insideCodeBlock && !isToolDraft) {
    if (text.length >= maxProseHardStopChars) {
      return false;
    }
    if (text.length >= maxProseSoftStopChars &&
        endsAtCompleteSentenceBoundary(text)) {
      return false;
    }
  }

  final norm = reason?.trim() ?? '';
  final upper = norm.toUpperCase();
  if (!isMissingFinishReason(norm)) {
    if (norm == '1' ||
        norm == '-100' ||
        upper == 'OTHER' ||
        upper == 'MAX_TOKENS' ||
        upper == 'LIMIT' ||
        upper.contains('MAX_TOKENS') ||
        upper.contains('LIMIT')) {
      return true;
    }
    if (isStopFinishReason(norm)) {
      if (!insideCodeBlock &&
          !isToolDraft &&
          stopCutoffCount < maxStopCutoffContinuations &&
          text.length < maxProseHardStopChars) {
        final trimmed = text.trimRight();
        final hasHardTokenCut =
            _contractionApostropheTailRegex.hasMatch(trimmed) ||
                _openMidClauseTailRegex.hasMatch(trimmed);
        if (hasHardTokenCut) {
          return true;
        }
        final int minWords =
            endsWithDanglingPrepositionOrConjunction(text) ? 2 : 4;
        if (countWords(text) >= minWords && isLikelyMidClauseCutoff(text)) {
          return true;
        }
      }
      return false;
    }
  }

  if (!forcedFinalSynthesis && isToolDraft) {
    return true;
  }

  if (isMissingFinishReason(norm) &&
      nullReasonCount < maxNullReasonContinuations &&
      isLikelyMidClauseCutoff(text)) {
    return true;
  }
  return false;
}
