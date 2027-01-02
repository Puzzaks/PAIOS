@file:OptIn(com.google.mlkit.genai.common.ExperimentalGenAiApi::class)

package page.puzzak.geminilocal.model

import android.graphics.Bitmap
import com.google.mlkit.genai.prompt.Content
import com.google.mlkit.genai.prompt.GenerateContentRequest
import com.google.mlkit.genai.prompt.ImagePart
import com.google.mlkit.genai.prompt.PromptPrefix
import com.google.mlkit.genai.prompt.SystemInstruction
import com.google.mlkit.genai.prompt.TextPart
import com.google.mlkit.genai.prompt.content
import com.google.mlkit.genai.prompt.generateContentRequest
import java.util.Locale
import page.puzzak.geminilocal.PaiosModelHelper

typealias ScreenContextTurnState = PaiosModelHelper.ScreenContextTurnState

/**
 * Stateless ML Kit [GenerateContentRequest] builder, native [SystemInstruction] splitter,
 * heuristic token estimator, greeting detector, and screen-context turn TTL helper.
 */
object PaiosRequestBuilder {
    const val MAX_SYSTEM_INSTRUCTION_WORDS = 140
    const val DEFAULT_MAX_OUTPUT_TOKENS = 256
    const val SCREEN_CONTEXT_TTL_TURNS = 3
    private const val MAX_SESSION_ID_LENGTH = 128

    private val SESSION_ID_DISALLOWED_CHARS_REGEX = Regex("[^a-zA-Z0-9_.-]")
    private val WORD_TOKEN_REGEX = Regex("""\S+""")
    private val DYNAMIC_SYSTEM_SECTION_MARKER_REGEX = Regex(
        """^#{2,3}\s*\[(?:GUIDELINES|AVAILABLE TOOLS|CHAT HISTORY|CONTEXTUAL DATA|CURRENT CONTEXT|TOOL|MEMORY)""",
        setOf(RegexOption.IGNORE_CASE, RegexOption.MULTILINE)
    )
    private val LEADING_SYSTEM_INSTRUCTIONS_HEADER_REGEX = Regex(
        """^\s*#{2,3}\s*\[SYSTEM INSTRUCTIONS\]\s*(?:\r?\n|$)""",
        RegexOption.IGNORE_CASE
    )
    private val EDGE_NON_ALNUM_REGEX = Regex("""^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$""")
    private val MULTI_SPACE_REGEX = Regex("""\s+""")
    private val PURE_GREETING_PHRASES = setOf(
        "hi", "hello", "hey", "yo", "sup", "hiya", "howdy", "greetings",
        "hi there", "hello there", "hey there",
        "good morning", "good afternoon", "good evening", "good night", "morning",
        "how are you", "how are you doing", "how's it going", "hows it going",
        "what's up", "whats up",
        "thanks", "thank you", "thx", "ok", "okay", "bye", "goodbye", "see you",
        "привіт", "вітаю", "добрий день", "добрий вечір", "доброго ранку",
        "як справи", "дякую", "бувай"
    )

    /** Sanitizes an optional AICore `sessionId` to safe `[a-zA-Z0-9_.-]` characters capped at 128 chars. */
    fun sanitizeSessionId(raw: String?): String? {
        val trimmed = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val replaced = SESSION_ID_DISALLOWED_CHARS_REGEX.replace(trimmed, "_")
        val normalized = if (replaced == "." || replaced == "..") {
            "session_${replaced.replace('.', '_')}"
        } else {
            replaced
        }
        return normalized.take(MAX_SESSION_ID_LENGTH).takeIf { it.isNotBlank() }
    }

    /** Assembles a [GenerateContentRequest] with optional vision bitmaps (capped at 10), native system instruction splitting, and sampling parameters. */
    fun buildRequest(
        prompt: String,
        instructions: String? = null,
        image: Bitmap? = null,
        maxTokens: Int? = null,
        temperature: Float? = null,
        enableThinking: Boolean = false,
        useNativeSystemInstruction: Boolean = false,
        useThinkingCapability: Boolean = enableThinking,
        candidateCount: Int? = null,
        bitmaps: List<Bitmap>? = null,
        topK: Int? = null,
        seed: Int? = null,
        promptPrefix: PromptPrefix? = null,
        sessionId: String? = null
    ): GenerateContentRequest {
        val cleanInstructions = instructions?.trim()?.takeIf { it.isNotEmpty() }
        val nativeSystemText: String?
        val finalPromptText: String
        if (useNativeSystemInstruction && cleanInstructions != null) {
            val (splitSystem, promptContextPrefix) = splitSystemInstructionForNativePrompt(cleanInstructions)
            nativeSystemText = splitSystem.takeIf { it.isNotEmpty() }
            finalPromptText = if (promptContextPrefix.isNotEmpty()) {
                "$promptContextPrefix\n\n$prompt"
            } else {
                prompt
            }
        } else {
            nativeSystemText = null
            finalPromptText = if (cleanInstructions != null) {
                "$cleanInstructions\n\n$prompt"
            } else {
                prompt
            }
        }
        val shouldThink = enableThinking && useThinkingCapability
        val allBitmaps = buildList {
            if (image != null) add(image)
            if (bitmaps != null) addAll(bitmaps)
        }.take(10)

        val configure: GenerateContentRequest.Builder.() -> Unit = {
            if (maxTokens != null && maxTokens > 0) {
                maxOutputTokens = maxTokens.coerceIn(1, DEFAULT_MAX_OUTPUT_TOKENS)
            } else {
                maxOutputTokens = DEFAULT_MAX_OUTPUT_TOKENS
            }
            if (temperature != null) {
                this.temperature = temperature
            }
            if (topK != null && topK > 0) {
                this.topK = topK
            }
            if (seed != null) {
                this.seed = seed
            }
            if (promptPrefix != null) {
                this.promptPrefix = promptPrefix
            }
            if (candidateCount != null && candidateCount > 0) {
                this.candidateCount = candidateCount
            }
            if (shouldThink) {
                this.enableThinking = true
            }
            val sanitizedSessionId = sanitizeSessionId(sessionId)
            if (sanitizedSessionId != null) {
                this.sessionId = sanitizedSessionId
            }
        }

        return if (allBitmaps.isNotEmpty()) {
            val userContent = content(Content.Role.USER) {
                for (bmp in allBitmaps) {
                    addPart(ImagePart(bmp))
                }
                addPart(TextPart(finalPromptText))
            }
            if (nativeSystemText != null) {
                generateContentRequest(SystemInstruction(nativeSystemText), userContent, configure)
            } else {
                generateContentRequest(userContent, configure)
            }
        } else if (nativeSystemText != null) {
            generateContentRequest(
                SystemInstruction(nativeSystemText),
                TextPart(finalPromptText),
                configure
            )
        } else {
            generateContentRequest(
                TextPart(finalPromptText),
                configure
            )
        }
    }

    private fun isCjkCodePoint(ch: Char): Boolean {
        val code = ch.code
        return (code in 0x4E00..0x9FFF) ||
            (code in 0x3400..0x4DBF) ||
            (code in 0x3040..0x309F) ||
            (code in 0x30A0..0x30FF) ||
            (code in 0xAC00..0xD7AF) ||
            (code in 0xF900..0xFAFF)
    }

    /** Estimates token count heuristically (~1 token per CJK char, ~1 token per 4 non-CJK non-whitespace chars). */
    fun countEstimatedTokens(text: String): Int {
        if (text.isBlank()) return 0
        var cjkCount = 0
        var otherNonWs = 0
        for (ch in text) {
            if (ch.isWhitespace()) continue
            if (isCjkCodePoint(ch)) {
                cjkCount++
            } else {
                otherNonWs++
            }
        }
        return (cjkCount + ((otherNonWs + 3) / 4)).coerceAtLeast(1)
    }

    /** Trims [instructions] to at most [maxWords] whitespace-delimited tokens, returning null if blank. */
    fun trimSystemInstructionToWordLimit(
        instructions: String?,
        maxWords: Int = MAX_SYSTEM_INSTRUCTION_WORDS
    ): String? {
        val trimmed = instructions?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        if (maxWords <= 0) return null
        val matches = WORD_TOKEN_REGEX.findAll(trimmed).take(maxWords + 1).toList()
        if (matches.size <= maxWords) return trimmed
        return trimmed.substring(0, matches[maxWords - 1].range.last + 1).trimEnd()
    }

    /** Splits static persona text (for native `SystemInstruction`, capped at [maxWords]) from dynamic sections prepended to the user prompt. */
    fun splitSystemInstructionForNativePrompt(
        rawInstructions: String,
        maxWords: Int = MAX_SYSTEM_INSTRUCTION_WORDS
    ): Pair<String, String> {
        val trimmedRaw = rawInstructions.trim()
        if (trimmedRaw.isEmpty()) return Pair("", "")

        val markerMatch = DYNAMIC_SYSTEM_SECTION_MARKER_REGEX.find(trimmedRaw)
        val personaPart: String
        var dynamicPart: String
        if (markerMatch != null) {
            personaPart = trimmedRaw
                .substring(0, markerMatch.range.first)
                .replaceFirst(LEADING_SYSTEM_INSTRUCTIONS_HEADER_REGEX, "")
                .trim()
            dynamicPart = trimmedRaw.substring(markerMatch.range.first).trim()
        } else {
            personaPart = trimmedRaw
                .replaceFirst(LEADING_SYSTEM_INSTRUCTIONS_HEADER_REGEX, "")
                .trim()
            dynamicPart = ""
        }

        if (personaPart.isEmpty()) {
            return Pair("", dynamicPart)
        }

        if (maxWords <= 0) {
            val combinedDynamic = if (dynamicPart.isNotEmpty()) {
                "$personaPart\n\n$dynamicPart"
            } else {
                personaPart
            }
            return Pair("", combinedDynamic.trim())
        }

        val matches = WORD_TOKEN_REGEX.findAll(personaPart).take(maxWords + 1).toList()
        val nativeSystem: String
        if (matches.size <= maxWords) {
            nativeSystem = personaPart
        } else {
            nativeSystem = trimSystemInstructionToWordLimit(personaPart, maxWords) ?: ""
            val cutEnd = matches[maxWords - 1].range.last + 1
            val overflow = personaPart.substring(cutEnd).trim()
            if (overflow.isNotEmpty()) {
                dynamicPart = if (dynamicPart.isNotEmpty()) {
                    "$overflow\n\n$dynamicPart"
                } else {
                    overflow
                }
            }
        }

        return Pair(nativeSystem.trim(), dynamicPart.trim())
    }

    /** Returns true if [prompt] is a standalone greeting or brief small-talk phrase (English or Ukrainian). */
    fun isPureGreetingOrSmallTalk(prompt: String): Boolean {
        val normalized = prompt
            .trim()
            .lowercase(Locale.ROOT)
            .replace(EDGE_NON_ALNUM_REGEX, "")
            .replace(MULTI_SPACE_REGEX, " ")
            .trim()
        return normalized.isNotEmpty() && PURE_GREETING_PHRASES.contains(normalized)
    }

    /** Advances the screen-context TTL counter by one turn and reports whether the context should now expire. */
    fun consumeScreenContextTurn(
        turnsRemaining: Int,
        hasContent: Boolean
    ): ScreenContextTurnState {
        if (turnsRemaining <= 0 || !hasContent) {
            return ScreenContextTurnState(
                available = false,
                nextTurnsRemaining = 0,
                shouldExpire = true
            )
        }
        val next = (turnsRemaining - 1).coerceAtLeast(0)
        return ScreenContextTurnState(
            available = true,
            nextTurnsRemaining = next,
            shouldExpire = next == 0
        )
    }
}
