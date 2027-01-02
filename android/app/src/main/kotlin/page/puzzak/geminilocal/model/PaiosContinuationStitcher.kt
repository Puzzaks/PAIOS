package page.puzzak.geminilocal.model

import java.util.Locale
import page.puzzak.geminilocal.PaiosModelHelper

typealias ContinuationPrompt = PaiosModelHelper.ContinuationPrompt

/**
 * Stateless continuation prompt assembly, suffix-prefix overlap stitching, truncation/cutoff
 * heuristics, trailing incomplete sentence trimming, and repetition/stutter guards for multi-round
 * Gemini Nano output. Safe to invoke from any thread.
 */
object PaiosContinuationStitcher {
    const val MAX_OVERLAY_CONTINUATIONS = 6
    const val MAX_TOOL_JSON_CONTINUATIONS = 2
    const val MAX_OVERLAY_ACCUMULATED_CHARS = 12000
    const val MAX_CONTINUATION_TAIL_CHARS = 450
    const val MAX_CONTINUATION_OVERLAP_CHARS = 240
    const val MID_WORD_BACKOFF_MAX_CHARS = 28
    const val MAX_STOP_CUTOFF_RETRIES = 2
    const val MAX_STOP_CUTOFF_RESCUE_CHARS = 2400

    private const val MIN_EARLIER_LOOP_REPEAT_CHARS = 40
    private const val MIN_EARLIER_LOOP_REPEAT_WORDS = 6
    private const val MIN_LIST_ITEM_REPEAT_CHARS = 36
    private const val MIN_COMPLETE_PREFIX_FOR_TRIM_CHARS = 25

    private val CONTINUATION_DUPLICATE_FENCE_REGEX = Regex("""^```[a-zA-Z0-9]*\r?\n?""")
    private val SENTENCE_BOUNDARY_AFTER_PUNCT_REGEX = Regex("""[.!?。！？]["”’'\)\]\*_]*\s+""")
    private val SENTENCE_END_BEFORE_WHITESPACE_REGEX = Regex("""[.!?。！？]["”’'\)\]\*_]*(?=\s+\S)""")
    private val LIST_NUMBER_BEFORE_PERIOD_REGEX = Regex("""(?:^|\r?\n)\s*(?:[-*+]\s+|#{1,6}\s+)?[*_]*\d+\.[*_]*$""")
    private val LIST_ITEM_LINE_PREFIX_REGEX = Regex("""^\s*(?:[-*+]|\d+[.)])\s+""")
    private val TOOL_SPEC_LINE_REGEX = Regex("""^\s*-\s+([a-zA-Z0-9_.:-]+)\s*(?:\(app:\s*"([^"]+)"\))?\s*:""")
    private val LEADING_CONTINUATION_ELLIPSIS_REGEX = Regex("""^(?:\s*(?:…+|\.{2,}|\.(?:\s+\.){1,}))+\s*""")
    private val TRAILING_CONTINUATION_ELLIPSIS_REGEX = Regex("""(?:\s*(?:…+|\.{2,}|\.(?:\s+\.){1,}))+\s*$""")
    private val CONTRACTION_TRAILING_APOSTROPHE_REGEX = Regex("""[A-Za-z0-9]['’]$""")
    private val TERMINAL_PUNCTUATION_REGEX = Regex("""[.!?…"\x27”’`\)\]。！？]+$""")
    private val TRAILING_MARKDOWN_WITH_TERMINAL_REGEX = Regex("""[.!?…"\x27”’`\)\]。！？][*_]+$""")
    private val OPEN_MID_CLAUSE_TAIL_REGEX = Regex("""[,;:\-—(\[\{]$""")
    private val WHITESPACE_SPLIT_REGEX = Regex("""\s+""")
    private val MULTI_SPACE_REGEX = Regex("""\s+""")
    private val LEADING_PAIOS_PREFIX_REGEX = Regex("""^\s*(?:PAIOS|Assistant):\s*""", RegexOption.IGNORE_CASE)
    private val TOOL_KEY_PRESENT_REGEX = Regex("""["'](?:tool|name|method|action)["']\s*:""", RegexOption.IGNORE_CASE)
    private val TOOL_SECONDARY_KEY_PRESENT_REGEX = Regex(
        """["'](?:args|arguments|parameters|params|app|description)["']\s*:""",
        RegexOption.IGNORE_CASE
    )
    private val JSON_DRAFT_TOOL_START_REGEX = Regex(
        """^\{\s*["'](?:tool|name|method|action)["']\s*:""",
        RegexOption.IGNORE_CASE
    )
    private val JSON_DRAFT_PROSE_BEFORE_TOOL_REGEX = Regex(
        """^[\s\S]{1,120}?(\{\s*["'](?:tool|name|method|action)["']\s*:)""",
        RegexOption.IGNORE_CASE
    )

    private val DANGLING_TAIL_WORDS = setOf(
        "to", "and", "or", "but", "of", "the", "a", "an", "with", "for",
        "in", "on", "at", "by", "from", "into", "about", "as", "that",
        "which", "who", "your", "its", "their", "this", "these", "those",
        "my", "our", "is", "are", "was", "were", "can", "will", "would",
        "should", "could", "may", "might"
    )

    private val STRICT_TRAILING_DETERMINERS = setOf(
        "the", "a", "an", "your", "its", "their", "my", "our"
    )

    private val SHORT_DANGLING_PREPOSITIONS_CONJUNCTIONS = setOf(
        "for", "to", "with", "of", "in", "on", "at", "by", "from", "into",
        "and", "or", "but"
    )

    private val TRANSITIVE_TRAILING_PARTICIPLES = setOf(
        "ensuring", "including", "providing", "creating", "making",
        "requiring", "involving", "preventing", "maintaining", "developing",
        "building", "allowing", "enabling", "using"
    )

    private val PARTICIPLE_PRECEDING_TRIGGERS = setOf(
        "and", "or", "while", "by", "for", "of", "without", "to"
    )

    private val NON_PARTICIPLE_ING_WORDS = setOf(
        "thing", "something", "anything", "nothing", "everything",
        "morning", "evening", "spring", "string", "ceiling",
        "feeling", "meaning", "meeting", "during"
    )

    private val NEGATION_AUXILIARIES = setOf(
        "do", "does", "did", "will", "would", "can", "could", "should",
        "may", "might", "must", "is", "are", "was", "were", "have", "has", "had"
    )

    private val PRE_MODIFIER_TRIGGERS = setOf(
        "a", "an", "the", "of", "with", "for", "in", "on", "at", "by",
        "from", "into", "about", "as", "to", "your", "its", "their",
        "my", "our", "this", "these", "those"
    )

    private val EXPLICIT_MODIFIER_ADJECTIVES = setOf(
        "new", "old", "major", "minor", "main", "key", "own", "same",
        "other", "next", "global", "local", "digital", "personal",
        "general", "special", "complex", "modern", "future", "human",
        "rapid", "deep", "wide", "broad", "strong", "high", "low",
        "long", "short", "large", "small", "full", "real", "certain",
        "severe", "extreme", "likely", "common", "single", "double",
        "multiple", "entire", "whole", "several", "many", "various",
        "further", "more", "less", "such"
    )

    private val MODIFIER_NOUN_EXCLUSIONS = setOf(
        "student", "parent", "client", "patient", "agent", "event",
        "moment", "content", "comment", "percent", "library", "factory",
        "history", "memory", "story", "theory", "category", "territory",
        "hundred", "united"
    )

    /** Normalizes a raw finish-reason token, returning null for blank, `"NULL"`, `"UNKNOWN"`, or unspecified values. */
    fun normalizeFinishReason(raw: Any?): String? {
        val trimmed = raw?.toString()?.trim() ?: return null
        if (trimmed.isEmpty()) return null
        val upper = trimmed.uppercase(Locale.ROOT)
        if (upper == "NULL" || upper == "UNKNOWN" || upper == "FINISH_REASON_UNSPECIFIED") {
            return null
        }
        return trimmed
    }

    private fun isLikelyTrailingModifier(word: String): Boolean {
        if (word.length < 3) return false
        if (EXPLICIT_MODIFIER_ADJECTIVES.contains(word)) return true
        if (word.endsWith("ment") || MODIFIER_NOUN_EXCLUSIONS.contains(word)) return false
        return (word.length >= 5 && word.endsWith("ed") && !word.endsWith("eed")) ||
            word.endsWith("tial") ||
            word.endsWith("cial") ||
            word.endsWith("ical") ||
            word.endsWith("ant") ||
            word.endsWith("ent") ||
            word.endsWith("ous") ||
            word.endsWith("ive") ||
            word.endsWith("ful") ||
            word.endsWith("less") ||
            word.endsWith("ary") ||
            word.endsWith("ory") ||
            (word.length >= 7 && (word.endsWith("able") || word.endsWith("ible")))
    }

    /** Returns true if [text] appears cut off mid-clause, mid-contraction, or on a dangling modifier/preposition. */
    fun isTruncationHeuristic(text: String, finishReasonRaw: Any? = null): Boolean {
        val trimmed = text.trimEnd()
        if (trimmed.isEmpty()) return false
        if (OPEN_MID_CLAUSE_TAIL_REGEX.containsMatchIn(trimmed)) return true
        if (CONTRACTION_TRAILING_APOSTROPHE_REGEX.containsMatchIn(trimmed)) return true
        if (TRAILING_MARKDOWN_WITH_TERMINAL_REGEX.containsMatchIn(trimmed)) return false
        if (TERMINAL_PUNCTUATION_REGEX.containsMatchIn(trimmed)) return false
        if (PaiosToolCallExtractor.looksLikeIncompleteToolCall(trimmed)) return false

        val tokens = trimmed.split(WHITESPACE_SPLIT_REGEX).filter { it.isNotEmpty() }
        if (tokens.isEmpty()) return false
        val lastWord = tokens.last().trim { !it.isLetterOrDigit() }.lowercase(Locale.ROOT)
        if (lastWord.isEmpty()) return false

        val prevWord = if (tokens.size >= 2) {
            tokens[tokens.size - 2].trim { !it.isLetterOrDigit() }.lowercase(Locale.ROOT)
        } else {
            ""
        }
        val prevPrevWord = if (tokens.size >= 3) {
            tokens[tokens.size - 3].trim { !it.isLetterOrDigit() }.lowercase(Locale.ROOT)
        } else {
            ""
        }

        if (TRANSITIVE_TRAILING_PARTICIPLES.contains(lastWord)) {
            return true
        }
        if (tokens.size >= 2 &&
            lastWord.length >= 5 &&
            lastWord.endsWith("ing") &&
            !NON_PARTICIPLE_ING_WORDS.contains(lastWord) &&
            PARTICIPLE_PRECEDING_TRIGGERS.contains(prevWord)
        ) {
            return true
        }
        if (tokens.size >= 3 &&
            lastWord.length >= 5 &&
            lastWord.endsWith("ing") &&
            !NON_PARTICIPLE_ING_WORDS.contains(lastWord) &&
            (PRE_MODIFIER_TRIGGERS.contains(prevPrevWord) || PARTICIPLE_PRECEDING_TRIGGERS.contains(prevPrevWord)) &&
            isLikelyTrailingModifier(prevWord)
        ) {
            return true
        }
        if (tokens.size >= 2 && lastWord == "not" && NEGATION_AUXILIARIES.contains(prevWord)) {
            return true
        }

        if (tokens.size <= 3) {
            return STRICT_TRAILING_DETERMINERS.contains(lastWord) ||
                (tokens.size >= 2 && SHORT_DANGLING_PREPOSITIONS_CONJUNCTIONS.contains(lastWord))
        }
        if (DANGLING_TAIL_WORDS.contains(lastWord)) {
            return true
        }
        if (PRE_MODIFIER_TRIGGERS.contains(prevWord) && isLikelyTrailingModifier(lastWord)) {
            return true
        }
        return false
    }

    private fun isMeaningfulClauseForStutter(candidate: String): Boolean {
        val trimmed = candidate.trim()
        if (candidate.length < 12 || trimmed.length < 10) return false
        var alnumCount = 0
        val distinctChars = HashSet<Char>()
        for (ch in trimmed) {
            if (ch.isLetterOrDigit()) {
                alnumCount++
            }
            if (!ch.isWhitespace()) {
                distinctChars.add(ch.lowercaseChar())
            }
        }
        return alnumCount >= 6 && distinctChars.size >= 4
    }

    private fun countWords(text: String): Int =
        text.trim().split(WHITESPACE_SPLIT_REGEX).count { tok ->
            tok.any { it.isLetterOrDigit() }
        }

    private fun containsVerbatimAtBoundary(haystack: String, needle: String): Boolean {
        if (needle.isEmpty() || haystack.length < needle.length) return false
        var idx = haystack.indexOf(needle, ignoreCase = true)
        while (idx >= 0) {
            val boundaryBefore = idx == 0 || !haystack[idx - 1].isLetterOrDigit()
            val endIdx = idx + needle.length
            val boundaryAfter = endIdx == haystack.length || !haystack[endIdx].isLetterOrDigit()
            if (boundaryBefore && boundaryAfter) {
                return true
            }
            idx = haystack.indexOf(needle, idx + 1, ignoreCase = true)
        }
        return false
    }

    /** Returns the cut index before a trailing prose clause or list item repeated verbatim earlier in [text], or `-1`. */
    private fun findTrailingEarlierSentenceRepeatCutIndex(text: String): Int {
        val trimmed = text.trimEnd()
        if (trimmed.length < MIN_LIST_ITEM_REPEAT_CHARS * 2) return -1

        // 1. Inspect the final non-blank line if it is a list item: never false-trigger on shared
        // list prefixes (e.g. "1. PAIOS provides tools for ..." / "2. PAIOS provides tools for ...");
        // only cut when the ENTIRE list item body (>= 36 chars, >= 6 words) is repeated verbatim.
        val lastNewlineIdx = trimmed.lastIndexOf('\n')
        if (lastNewlineIdx >= 0) {
            val lastLine = trimmed.substring(lastNewlineIdx + 1).trim()
            if (LIST_ITEM_LINE_PREFIX_REGEX.containsMatchIn(lastLine)) {
                val itemBody = lastLine.replaceFirst(LIST_ITEM_LINE_PREFIX_REGEX, "").trim()
                if (itemBody.length >= MIN_LIST_ITEM_REPEAT_CHARS &&
                    countWords(itemBody) >= MIN_EARLIER_LOOP_REPEAT_WORDS &&
                    isMeaningfulClauseForStutter(itemBody)
                ) {
                    val earlierPrefix = trimmed.substring(0, lastNewlineIdx)
                    if (containsVerbatimAtBoundary(earlierPrefix, itemBody)) {
                        return earlierPrefix.trimEnd().length
                    }
                }
                return -1
            }
        }

        // 2. For prose, inspect ONLY the final trailing sentence/clause after the last sentence boundary.
        val lastMatch = SENTENCE_BOUNDARY_AFTER_PUNCT_REGEX.findAll(trimmed).lastOrNull { match ->
            val prefix = trimmed.substring(0, match.range.last + 1).trimEnd()
            prefix.length >= MIN_COMPLETE_PREFIX_FOR_TRIM_CHARS &&
                !LIST_NUMBER_BEFORE_PERIOD_REGEX.containsMatchIn(prefix)
        } ?: return -1

        val clauseStart = lastMatch.range.last + 1
        if (clauseStart >= trimmed.length) return -1
        val prefixWithSpace = trimmed.substring(0, clauseStart)
        val sentenceEndIdx = prefixWithSpace.trimEnd().length
        if (sentenceEndIdx < MIN_EARLIER_LOOP_REPEAT_CHARS) return -1

        val trailingClause = trimmed.substring(clauseStart).trim()
        if (LIST_ITEM_LINE_PREFIX_REGEX.containsMatchIn(trailingClause)) {
            val itemBody = trailingClause.replaceFirst(LIST_ITEM_LINE_PREFIX_REGEX, "").trim()
            if (itemBody.length >= MIN_LIST_ITEM_REPEAT_CHARS &&
                countWords(itemBody) >= MIN_EARLIER_LOOP_REPEAT_WORDS &&
                isMeaningfulClauseForStutter(itemBody) &&
                containsVerbatimAtBoundary(prefixWithSpace, itemBody)
            ) {
                return sentenceEndIdx
            }
            return -1
        }

        val trailingWords = countWords(trailingClause)
        if (trailingClause.length >= MIN_EARLIER_LOOP_REPEAT_CHARS &&
            trailingWords >= MIN_EARLIER_LOOP_REPEAT_WORDS
        ) {
            val minSeed = trailingClause.substring(0, MIN_EARLIER_LOOP_REPEAT_CHARS)
            if (isMeaningfulClauseForStutter(minSeed)) {
                var seedIdx = prefixWithSpace.indexOf(minSeed, ignoreCase = true)
                while (seedIdx >= 0) {
                    val atBoundary = seedIdx == 0 || !prefixWithSpace[seedIdx - 1].isLetterOrDigit()
                    if (atBoundary) {
                        var matchLen = MIN_EARLIER_LOOP_REPEAT_CHARS
                        while (seedIdx + matchLen < prefixWithSpace.length &&
                            matchLen < trailingClause.length &&
                            prefixWithSpace[seedIdx + matchLen].equals(trailingClause[matchLen], ignoreCase = true)
                        ) {
                            matchLen++
                        }
                        val matched = trailingClause.substring(0, matchLen).trimEnd()
                        if (matched.length >= MIN_EARLIER_LOOP_REPEAT_CHARS &&
                            countWords(matched) >= MIN_EARLIER_LOOP_REPEAT_WORDS
                        ) {
                            return sentenceEndIdx
                        }
                    }
                    seedIdx = prefixWithSpace.indexOf(minSeed, seedIdx + 1, ignoreCase = true)
                }
            }
        } else if (trailingClause.length >= 24 &&
            trailingWords >= 4 &&
            isMeaningfulClauseForStutter(trailingClause) &&
            containsVerbatimAtBoundary(prefixWithSpace, trailingClause)
        ) {
            return sentenceEndIdx
        }
        return -1
    }

    /** Strips a leading continuation prefix when it verbatim-repeats an earlier clause or list item in [base]. */
    private fun stripEarlierRepeatedPrefix(base: String, next: String): String {
        val trimmedNext = next.trimStart()
        if (LIST_ITEM_LINE_PREFIX_REGEX.containsMatchIn(trimmedNext)) {
            val firstLine = trimmedNext.lineSequence().firstOrNull()?.trim().orEmpty()
            val itemBody = firstLine.replaceFirst(LIST_ITEM_LINE_PREFIX_REGEX, "").trim()
            if (itemBody.length >= MIN_LIST_ITEM_REPEAT_CHARS &&
                countWords(itemBody) >= MIN_EARLIER_LOOP_REPEAT_WORDS &&
                isMeaningfulClauseForStutter(itemBody) &&
                containsVerbatimAtBoundary(base, itemBody)
            ) {
                return trimmedNext.substring(firstLine.length).trimStart()
            }
            return next
        }
        if (trimmedNext.length < MIN_EARLIER_LOOP_REPEAT_CHARS ||
            base.length < MIN_EARLIER_LOOP_REPEAT_CHARS
        ) {
            return next
        }
        val seed = trimmedNext.substring(0, MIN_EARLIER_LOOP_REPEAT_CHARS)
        if (!isMeaningfulClauseForStutter(seed)) return next

        var bestMatchLen = 0
        var searchIdx = base.indexOf(seed, ignoreCase = true)
        while (searchIdx >= 0) {
            val atBoundary = searchIdx == 0 || !base[searchIdx - 1].isLetterOrDigit()
            if (atBoundary) {
                var len = MIN_EARLIER_LOOP_REPEAT_CHARS
                while (searchIdx + len < base.length &&
                    len < trimmedNext.length &&
                    base[searchIdx + len].equals(trimmedNext[len], ignoreCase = true)
                ) {
                    len++
                }
                if (len < trimmedNext.length &&
                    trimmedNext[len - 1].isLetterOrDigit() &&
                    trimmedNext[len].isLetterOrDigit()
                ) {
                    while (len > MIN_EARLIER_LOOP_REPEAT_CHARS && trimmedNext[len - 1].isLetterOrDigit()) {
                        len--
                    }
                }
                if (len > bestMatchLen) {
                    bestMatchLen = len
                }
            }
            searchIdx = base.indexOf(seed, searchIdx + 1, ignoreCase = true)
        }

        if (bestMatchLen < MIN_EARLIER_LOOP_REPEAT_CHARS) return next
        val matchedPrefix = trimmedNext.substring(0, bestMatchLen).trimEnd()
        if (matchedPrefix.length < MIN_EARLIER_LOOP_REPEAT_CHARS ||
            countWords(matchedPrefix) < MIN_EARLIER_LOOP_REPEAT_WORDS
        ) {
            return next
        }
        val remainder = trimmedNext.substring(bestMatchLen).trimStart()
        if (remainder.isEmpty()) {
            return ""
        }
        val baseTrimmedEnd = base.trimEnd()
        val baseEndsAtSentence = TERMINAL_PUNCTUATION_REGEX.containsMatchIn(baseTrimmedEnd) ||
            TRAILING_MARKDOWN_WITH_TERMINAL_REGEX.containsMatchIn(baseTrimmedEnd)
        val matchedEndsAtSentence = TERMINAL_PUNCTUATION_REGEX.containsMatchIn(matchedPrefix) ||
            TRAILING_MARKDOWN_WITH_TERMINAL_REGEX.containsMatchIn(matchedPrefix)
        return if (!baseEndsAtSentence || matchedEndsAtSentence) {
            remainder
        } else {
            next
        }
    }

    /** Trims a repeated trailing clause or unmistakable mid-clause cutoff back to the last complete sentence. */
    fun trimTrailingIncompleteSentence(text: String): String {
        val trimmed = text.trimEnd()
        if (trimmed.isBlank()) return text
        if (Regex("```").findAll(trimmed).count() % 2 == 1) return text
        if (PaiosToolCallExtractor.looksLikeIncompleteToolCall(trimmed)) return text

        val repeatedCutIdx = findTrailingEarlierSentenceRepeatCutIndex(trimmed)
        if (repeatedCutIdx >= MIN_COMPLETE_PREFIX_FOR_TRIM_CHARS) {
            val deduped = trimmed.substring(0, repeatedCutIdx).trimEnd()
            if (deduped.length >= MIN_COMPLETE_PREFIX_FOR_TRIM_CHARS &&
                !LIST_NUMBER_BEFORE_PERIOD_REGEX.containsMatchIn(deduped) &&
                !isTruncationHeuristic(deduped)
            ) {
                return deduped
            }
        }

        // Only trim unmistakable mid-token / mid-clause cutoffs; never delete readable finished
        // phrases or list items merely because they lack a trailing period.
        if (!isTruncationHeuristic(trimmed)) return text

        val matches = SENTENCE_END_BEFORE_WHITESPACE_REGEX.findAll(trimmed).toList()
        for (idx in matches.indices.reversed()) {
            val match = matches[idx]
            val candidatePrefix = trimmed.substring(0, match.range.last + 1).trimEnd()
            if (candidatePrefix.length < MIN_COMPLETE_PREFIX_FOR_TRIM_CHARS) continue
            if (LIST_NUMBER_BEFORE_PERIOD_REGEX.containsMatchIn(candidatePrefix)) continue
            if (!isTruncationHeuristic(candidatePrefix)) {
                return candidatePrefix
            }
        }
        return text
    }

    /** Detects 3x consecutive clause loops or trailing verbatim repeats indicating continuation stutter. */
    fun hasContinuationStutter(text: String): Boolean {
        if (findTrailingEarlierSentenceRepeatCutIndex(text) > 0) {
            return true
        }
        val normalizedTail = text.trim().replace(MULTI_SPACE_REGEX, " ")
        if (normalizedTail.length < 36) return false
        val tail = if (normalizedTail.length > 600) {
            normalizedTail.substring(normalizedTail.length - 600)
        } else {
            normalizedTail
        }
        val tailWithSpace = "$tail "
        val n = tail.length
        val maxPatternLen = minOf(160, tailWithSpace.length / 3)
        for (len in 12..maxPatternLen) {
            val maxStart = tailWithSpace.length - len * 3
            for (start in maxStart downTo 0) {
                if (tailWithSpace[start] != tailWithSpace[start + len] ||
                    tailWithSpace[start] != tailWithSpace[start + len * 2]
                ) {
                    continue
                }
                if (!tailWithSpace.regionMatches(start, tailWithSpace, start + len, len)) continue
                if (!tailWithSpace.regionMatches(start, tailWithSpace, start + len * 2, len)) continue
                val candidate = tailWithSpace.substring(start, start + len)
                if (isMeaningfulClauseForStutter(candidate)) {
                    return true
                }
            }
            val maxPunctStart = n - len * 2 - 12
            for (start in maxPunctStart downTo 0) {
                if (!tail.regionMatches(start, tail, start + len, len)) continue
                val candidate = tail.substring(start, start + len)
                val trimmedEnd = candidate.trimEnd(',', '.', ';', ':', ' ')
                if (trimmedEnd.length >= 12 &&
                    start + len * 2 + trimmedEnd.length <= n &&
                    tail.regionMatches(start, tail, start + len * 2, trimmedEnd.length) &&
                    isMeaningfulClauseForStutter(trimmedEnd)
                ) {
                    return true
                }
            }
        }
        return false
    }

    /** Decides whether another continuation round should run based on finish reason, length/round caps, and stutter guards. */
    fun shouldContinuePartialResponse(
        finishReason: String?,
        partialText: String,
        continuationCount: Int,
        lastRoundAddedChars: Int,
        isNanoV4: Boolean,
        maxContinuations: Int = MAX_OVERLAY_CONTINUATIONS,
        maxAccumulatedChars: Int = MAX_OVERLAY_ACCUMULATED_CHARS,
        nullReasonRetryCount: Int = 0,
        stopCutoffRetryCount: Int = 0,
        isToolDraft: Boolean = false
    ): Boolean {
        if (continuationCount >= maxContinuations) return false
        if (partialText.isBlank()) return false
        if (partialText.length >= maxAccumulatedChars) return false
        if (continuationCount > 0 && lastRoundAddedChars <= 0) return false
        if (hasContinuationStutter(partialText)) return false

        val normalized = normalizeFinishReason(finishReason)?.uppercase(Locale.ROOT)
        if (isToolDraft) {
            if (continuationCount >= MAX_TOOL_JSON_CONTINUATIONS) return false
            if (normalized == null) return true
            if (normalized == "0" || normalized == "STOP") return false
            return normalized == "1" ||
                normalized == "-100" ||
                normalized == "MAX_TOKENS" ||
                normalized == "LIMIT" ||
                normalized == "OTHER" ||
                normalized.contains("MAX_TOKENS") ||
                normalized.contains("LIMIT")
        }

        if (normalized != null) {
            if (normalized == "1" ||
                normalized == "-100" ||
                normalized == "MAX_TOKENS" ||
                normalized == "LIMIT" ||
                normalized == "OTHER" ||
                normalized.contains("MAX_TOKENS") ||
                normalized.contains("LIMIT")
            ) {
                return true
            }
            if (normalized == "0" || normalized == "STOP") {
                return stopCutoffRetryCount < MAX_STOP_CUTOFF_RETRIES &&
                    partialText.length < MAX_STOP_CUTOFF_RESCUE_CHARS &&
                    isTruncationHeuristic(partialText)
            }
        }

        if (normalized == null && nullReasonRetryCount < 2) {
            return isTruncationHeuristic(partialText)
        }
        return false
    }

    /** Slices the trailing [maxChars] of [text], advancing to a whitespace boundary to avoid mid-word splits. */
    fun boundTailAtBoundary(text: String, maxChars: Int = MAX_CONTINUATION_TAIL_CHARS): String {
        if (maxChars <= 0) return ""
        if (text.length <= maxChars) return text
        val sliceStart = text.length - maxChars
        val tail = text.substring(sliceStart)
        val searchLimit = (tail.length / 3).coerceAtMost(96)
        for (i in 0 until searchLimit) {
            val ch = tail[i]
            if (ch == '\n' || ch == ' ' || ch == '\t') {
                var nextIdx = i + 1
                while (nextIdx < tail.length && (tail[nextIdx] == ' ' || tail[nextIdx] == '\t')) {
                    nextIdx++
                }
                if (nextIdx < tail.length) {
                    return tail.substring(nextIdx)
                }
            }
        }
        return tail
    }

    private fun boundHeadAtBoundary(text: String, maxChars: Int): String {
        val trimmed = text.trim()
        if (maxChars <= 0 || trimmed.isEmpty()) return ""
        if (trimmed.length <= maxChars) return trimmed
        val cut = trimmed.substring(0, maxChars)
        val lastSpace = cut.lastIndexOfAny(charArrayOf(' ', '\n', '\t'))
        val clean = if (lastSpace >= (maxChars * 0.6).toInt()) {
            cut.substring(0, lastSpace).trimEnd()
        } else {
            cut.trimEnd()
        }
        return clean
    }

    fun stripLeadingContinuationEllipsis(text: String): String {
        if (text.isEmpty()) return text
        return text.replaceFirst(LEADING_CONTINUATION_ELLIPSIS_REGEX, "")
    }

    fun stripLeadingAssistantLabel(text: String): String {
        if (text.isEmpty()) return text
        return text.replaceFirst(LEADING_PAIOS_PREFIX_REGEX, "")
    }

    private fun hasUnclosedJsonString(text: String): Boolean {
        var inDoubleQuote = false
        var escaped = false
        for (ch in text) {
            if (escaped) {
                escaped = false
            } else if (inDoubleQuote) {
                if (ch == '\\') {
                    escaped = true
                } else if (ch == '"') {
                    inDoubleQuote = false
                }
            } else if (ch == '"') {
                inDoubleQuote = true
            }
        }
        return inDoubleQuote
    }

    internal fun isDefaultPaiosSelfIntroPersona(persona: String): Boolean {
        val normalized = persona.trim().lowercase(Locale.ROOT)
        if (normalized.isEmpty()) return true
        if (normalized == "you are paios." || normalized == "you are paios") return true
        return (normalized.contains("you are paios") || normalized.contains("you are %appname%")) &&
            (normalized.contains("assistant") || normalized.contains("puzzak") || normalized.contains("on-device"))
    }

    /** Extracts a compact `app (tool1, tool2)` summary from a mesh tools prompt for continuation anchoring. */
    fun extractCompactToolsSummary(meshToolsPrompt: String, maxChars: Int = 550): String? {
        if (meshToolsPrompt.isBlank()) return null
        val grouped = LinkedHashMap<String, MutableList<String>>()
        for (rawLine in meshToolsPrompt.lineSequence()) {
            val match = TOOL_SPEC_LINE_REGEX.find(rawLine) ?: continue
            val toolName = match.groupValues[1].trim()
            if (toolName.isEmpty()) continue
            val appName = match.groupValues[2].trim().ifEmpty { "paios" }
            val list = grouped.getOrPut(appName) { mutableListOf() }
            if (!list.contains(toolName)) {
                list.add(toolName)
            }
        }
        if (grouped.isEmpty()) return null
        val formatted = grouped.entries.joinToString("; ") { (app, tools) ->
            "$app (${tools.joinToString(", ")})"
        }
        return boundHeadAtBoundary(formatted, maxChars).takeIf { it.isNotBlank() }
    }

    /** Builds the system/user continuation prompt anchored to [partialText]'s tail (handling prose vs JSON tool drafts). */
    fun buildOverlayContinuationPrompt(
        originalQuestion: String,
        partialText: String,
        personaAnchor: String? = null,
        languageCode: String? = null,
        maxTailChars: Int = MAX_CONTINUATION_TAIL_CHARS,
        isJsonDraft: Boolean = false,
        maxQuestionChars: Int = 220,
        toolsSummary: String? = null
    ): ContinuationPrompt {
        val boundedTail = boundTailAtBoundary(partialText, maxTailChars)
        if (isJsonDraft) {
            val openString = hasUnclosedJsonString(boundedTail)
            val sysBlock = buildString {
                append("## [CONTINUATION]\n")
                append("Partial JSON tail:\n")
                append(boundedTail)
                if (openString) {
                    append("\nComplete ONLY the remaining JSON characters from the exact end (close the open string quote and braces). Do not restart or add markdown.")
                } else {
                    append("\nComplete ONLY the remaining JSON characters from the exact end to close the JSON object. Do not restart or add markdown.")
                }
            }
            return ContinuationPrompt(instructions = sysBlock, userPrompt = "Continue.")
        }

        val boundedPersona = personaAnchor
            ?.takeUnless { isDefaultPaiosSelfIntroPersona(it) }
            ?.let { boundHeadAtBoundary(it, 240) }
            .orEmpty()
        val boundedQuestion = boundHeadAtBoundary(originalQuestion, maxQuestionChars)
        val boundedToolsSummary = toolsSummary
            ?.replace(MULTI_SPACE_REGEX, " ")
            ?.trim()
            ?.let { boundHeadAtBoundary(it, 550) }
            .orEmpty()
        val trailingWordToken = if (boundedTail.isNotEmpty() && boundedTail.last().isLetterOrDigit()) {
            var start = boundedTail.length
            while (start > 0 && !boundedTail[start - 1].isWhitespace()) {
                start--
            }
            boundedTail.substring(start).takeIf { it.isNotEmpty() && it.length <= MID_WORD_BACKOFF_MAX_CHARS }
        } else {
            null
        }
        val trimmedLang = languageCode?.trim().orEmpty()

        val sysBlock = buildString {
            append("## [CONTINUATION]\n")
            if (boundedPersona.isNotEmpty()) {
                append("Style: $boundedPersona\n")
            }
            if (trimmedLang.isNotEmpty()) {
                append("Language: $trimmedLang.\n")
            }
            if (boundedToolsSummary.isNotEmpty()) {
                append("Available tools/apps: $boundedToolsSummary\n")
            }
            if (boundedQuestion.isNotEmpty()) {
                val singleLineTopic = boundedQuestion.replace(MULTI_SPACE_REGEX, " ").trim()
                append("Topic: \"$singleLineTopic\"\n")
            }
            append("Partial answer tail:\n")
            append(boundedTail)
            append("\nContinue the answer seamlessly from the exact end without repeating earlier items or restarting your introduction.")
            if (trailingWordToken != null) {
                append(" If '$trailingWordToken' was cut mid-word, complete or rewrite it cleanly without spaces.")
            }
            append(" Do NOT prepend an ellipsis (...) or repeat earlier sentences.")
        }
        val anchorTail = boundTailAtBoundary(boundedTail, 160).trim()
        val userAnchorPrompt = if (anchorTail.isNotEmpty()) {
            "Continue the text below immediately after the final word without repeating any part of it:\n\n\"...$anchorTail\""
        } else {
            "Continue."
        }
        return ContinuationPrompt(instructions = sysBlock, userPrompt = userAnchorPrompt)
    }

    private fun countUnclosedJsonBraces(text: String): Int {
        var depth = 0
        var quote: Char? = null
        var escaped = false
        for (ch in text) {
            if (escaped) {
                escaped = false
                continue
            }
            if (quote != null) {
                if (ch == '\\') {
                    escaped = true
                } else if (ch == quote) {
                    quote = null
                }
                continue
            }
            when (ch) {
                '"', '\'' -> quote = ch
                '{' -> depth++
                '}' -> if (depth > 0) depth--
            }
        }
        return depth
    }

    /** Finds the longest suffix of [base] matching a prefix of [next] up to [MAX_CONTINUATION_OVERLAP_CHARS]. */
    private fun findSuffixPrefixOverlap(
        base: String,
        next: String,
        allowSingleClosingOverlap: Boolean = false
    ): Int {
        val maxOverlap = minOf(MAX_CONTINUATION_OVERLAP_CHARS, base.length, next.length)
        for (len in maxOverlap downTo 2) {
            val ignoreCase = len >= 8
            if (base.regionMatches(base.length - len, next, 0, len, ignoreCase = ignoreCase)) {
                val boundaryBefore = base.length == len || !base[base.length - len - 1].isLetterOrDigit()
                val boundaryAfterNext = next.length == len || !next[len].isLetterOrDigit()
                val validMatch = when {
                    len >= 8 -> true
                    len >= 3 -> boundaryBefore
                    else -> boundaryBefore && boundaryAfterNext
                }
                if (validMatch) {
                    return len
                }
            }
        }
        if (allowSingleClosingOverlap && base.isNotEmpty() && next.isNotEmpty()) {
            if (base.last() == '"' && next.first() == '"' && !base.endsWith("\\\"")) {
                return 1
            }
            if (base.last() == '}' && next.first() == '}') {
                var leadingCloses = 0
                while (leadingCloses < next.length && next[leadingCloses] == '}') {
                    leadingCloses++
                }
                val unclosed = countUnclosedJsonBraces(base)
                if (unclosed == 0 || leadingCloses > unclosed) {
                    return 1
                }
            }
        }
        return 0
    }

    /** Stitches [incoming] onto [existing], removing echoed overlaps, duplicate code fences, ellipses, and repeated clauses. */
    fun stitchOverlayContinuation(existing: String, incoming: String): String {
        if (incoming.isEmpty()) return existing
        if (existing.isEmpty()) return incoming

        var next = stripLeadingContinuationEllipsis(incoming)
        if (next.isEmpty()) return existing
        next = stripLeadingAssistantLabel(next)
        if (next.isEmpty()) return existing

        val trimmedExistingLeft = existing.trimStart()
        val isJsonDraft = PaiosToolCallExtractor.looksLikeIncompleteToolCall(existing) ||
            trimmedExistingLeft.startsWith("{") ||
            trimmedExistingLeft.startsWith("```json", ignoreCase = true) ||
            (TOOL_KEY_PRESENT_REGEX.containsMatchIn(trimmedExistingLeft) &&
                TOOL_SECONDARY_KEY_PRESENT_REGEX.containsMatchIn(trimmedExistingLeft))

        if (isJsonDraft) {
            next = stripLeadingAssistantLabel(next)
            next = next.replaceFirst(CONTINUATION_DUPLICATE_FENCE_REGEX, "")
            val proseBeforeTool = JSON_DRAFT_PROSE_BEFORE_TOOL_REGEX.find(next)
            if (proseBeforeTool != null) {
                val braceIdx = proseBeforeTool.groups[1]?.range?.first ?: -1
                if (braceIdx > 0) {
                    next = next.substring(braceIdx)
                }
            }
            if (next.isEmpty()) return existing
        }

        val base = if (isJsonDraft) {
            existing
        } else {
            existing.replaceFirst(TRAILING_CONTINUATION_ELLIPSIS_REGEX, "")
        }
        if (base.isEmpty()) return next

        val openCodeFence = Regex("```").findAll(base).count() % 2 == 1
        if (openCodeFence) {
            next = next.replaceFirst(CONTINUATION_DUPLICATE_FENCE_REGEX, "")
            if (next.isEmpty()) return existing
        }

        var stitchedBase = base
        if (isJsonDraft) {
            val trimmedNextStart = next.trimStart()
            if (JSON_DRAFT_TOOL_START_REGEX.containsMatchIn(trimmedNextStart)) {
                val restartOverlap = findSuffixPrefixOverlap(
                    stitchedBase,
                    trimmedNextStart,
                    allowSingleClosingOverlap = true
                )
                if (restartOverlap > 0) {
                    val remainder = trimmedNextStart.substring(restartOverlap)
                    return if (remainder.isEmpty()) existing else stitchedBase + remainder
                }
                if (PaiosToolCallExtractor.extractToolCallJson(trimmedNextStart, allowTruncatedRepair = false) != null ||
                    trimmedNextStart.length > stitchedBase.length
                ) {
                    return trimmedNextStart
                }
            }
        }

        // Trim exact suffix-prefix overlap (up to 240 chars) if the model echoed the tail
        var overlapLen = findSuffixPrefixOverlap(
            stitchedBase,
            next,
            allowSingleClosingOverlap = isJsonDraft
        )
        if (overlapLen == 0 && stitchedBase.last().isWhitespace()) {
            val trimmedBase = stitchedBase.trimEnd()
            if (trimmedBase.isNotEmpty()) {
                val trimmedOverlap = findSuffixPrefixOverlap(
                    trimmedBase,
                    next,
                    allowSingleClosingOverlap = isJsonDraft
                )
                if (trimmedOverlap > 0) {
                    stitchedBase = trimmedBase
                    overlapLen = trimmedOverlap
                }
            }
        }
        if (overlapLen > 0) {
            next = next.substring(overlapLen)
        }
        var strippedEllipsisAfterOverlap = false
        if (!isJsonDraft && overlapLen > 0) {
            val afterEllipsis = stripLeadingContinuationEllipsis(next)
            if (afterEllipsis != next) {
                next = afterEllipsis
                strippedEllipsisAfterOverlap = true
            }
        }
        if (!isJsonDraft && overlapLen == 0 && !openCodeFence) {
            val baseTrimmedEnd = stitchedBase.trimEnd()
            val baseEndsAtSentence = TERMINAL_PUNCTUATION_REGEX.containsMatchIn(baseTrimmedEnd) ||
                TRAILING_MARKDOWN_WITH_TERMINAL_REGEX.containsMatchIn(baseTrimmedEnd)
            if (baseEndsAtSentence) {
                val afterEarlierPrefix = stripEarlierRepeatedPrefix(stitchedBase, next)
                if (afterEarlierPrefix.isEmpty()) {
                    return baseTrimmedEnd
                }
                next = afterEarlierPrefix
            }
        }
        if (next.isEmpty()) return existing

        if (isJsonDraft) {
            return stitchedBase + next
        }

        if (overlapLen > 0 && !strippedEllipsisAfterOverlap) {
            val joinedOverlap = stitchedBase + next
            if (!openCodeFence) {
                val cutIdx = findTrailingEarlierSentenceRepeatCutIndex(joinedOverlap)
                if (cutIdx > 0) {
                    return joinedOverlap.substring(0, cutIdx).trimEnd()
                }
            }
            return joinedOverlap
        }

        val lastChar = stitchedBase.last()
        val firstChar = next.first()
        val endsWithSpace = lastChar.isWhitespace()
        val startsWithSpace = firstChar.isWhitespace()
        val endsWithJoiningPunct = lastChar == '\'' || lastChar == '’' ||
            lastChar == '(' || lastChar == '[' || lastChar == '{' ||
            lastChar == '"' || lastChar == '“' || lastChar == '-' ||
            lastChar == '—' || lastChar == '/'
        val startsWithPunctuation = firstChar == ',' || firstChar == '.' ||
            firstChar == '!' || firstChar == '?' || firstChar == ';' ||
            firstChar == ':' || firstChar == ')' || firstChar == ']' ||
            firstChar == '}' || firstChar == '\'' || firstChar == '’' ||
            firstChar == '"' || firstChar == '”' || firstChar == '%'

        val separator = if (openCodeFence) {
            if (endsWithSpace || startsWithSpace) "" else "\n"
        } else if (endsWithSpace || startsWithSpace || endsWithJoiningPunct || startsWithPunctuation) {
            ""
        } else {
            " "
        }

        val stitchedResult = stitchedBase + separator + next
        if (!openCodeFence) {
            val cutIdx = findTrailingEarlierSentenceRepeatCutIndex(stitchedResult)
            if (cutIdx > 0) {
                return stitchedResult.substring(0, cutIdx).trimEnd()
            }
        }
        return stitchedResult
    }
}
