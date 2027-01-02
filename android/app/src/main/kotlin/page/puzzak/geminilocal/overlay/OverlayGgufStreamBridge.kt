package page.puzzak.geminilocal.overlay

import android.app.Activity
import android.util.Log
import android.widget.TextView
import java.util.Locale
import kotlin.coroutines.resume
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import page.puzzak.geminilocal.*

/** Result of a single streaming inference attempt (either completed text or a failure with any partial output). */
sealed class StreamAttemptResult {
    data class Completed(
        val text: String,
        val handledToolCall: Boolean,
        val finishReason: String? = null
    ) : StreamAttemptResult()

    data class Failed(val error: Throwable, val partialText: String) : StreamAttemptResult()
}

/** Parsed split of raw local-GGUF output into thinking trace, user-visible answer text, and open-think state. */
data class ParsedGgufThinkResult(
    val thought: String,
    val text: String,
    val isInsideThink: Boolean
)

/**
 * Local GGUF (`llama.cpp`) chat prompt builder, `<think>`/`<thought>`/`<|channel>thought` tag
 * splitter, streaming token callback bridge, and one-shot GGUF helper.
 */
class OverlayGgufStreamBridge(
    private val activity: Activity,
    private val activityScope: CoroutineScope,
    private val state: OverlayState,
    private val bubbleRenderer: OverlayBubbleRenderer,
    private val speechController: OverlaySpeechController,
    private val onScrollToBottom: () -> Unit
) {
    companion object {
        private const val TAG = "MeshOverlayActivity"

        private val GGUF_THINK_TAG_LITERALS = listOf(
            "<think>",
            "</think>",
            "<thought>",
            "</thought>",
            "<|channel>thought",
            "<channel|>"
        )
        private const val MAX_GGUF_THINK_TAG_LITERAL_LEN = 17
        private val GGUF_THINK_TAG_REGEX = Regex(
            """<(?:(/)?(?:think|thought)>|\|channel>thought[ \t]*\r?\n?|(channel\|)>)""",
            RegexOption.IGNORE_CASE
        )
        private val GGUF_LEAKED_CONTROL_TOKENS_REGEX = Regex(
            """</?untrusted\s+tool\s+output>|<\|im_end\|>|<end_of_turn>|<\|eot_id\|>|<channel\|>|<\|channel>""",
            RegexOption.IGNORE_CASE
        )
    }

    /** Strips leaked GGUF chat-template control tokens (e.g. `<|im_end|>`, `<end_of_turn>`) from output text. */
    fun sanitizeLocalGgufOutput(text: String): String {
        if (text.isEmpty() || !text.contains('<')) return text
        return GGUF_LEAKED_CONTROL_TOKENS_REGEX.replace(text, "")
    }

    /** Splits `<think>`/`<thought>`/`<|channel>thought` blocks from visible text, suppressing partial trailing tags mid-stream. */
    fun splitLocalGgufThinkTags(
        raw: String,
        isFinal: Boolean,
        startsInsideThink: Boolean = false
    ): ParsedGgufThinkResult {
        if (raw.isEmpty()) {
            return ParsedGgufThinkResult("", "", startsInsideThink)
        }
        var working = raw
        if (!isFinal) {
            val lastLt = working.lastIndexOf('<')
            if (lastLt >= 0 && (working.length - lastLt) < MAX_GGUF_THINK_TAG_LITERAL_LEN) {
                val tail = working.substring(lastLt).lowercase(Locale.ROOT)
                val isPartialTag = GGUF_THINK_TAG_LITERALS.any { tag ->
                    tail.length < tag.length && tag.startsWith(tail)
                }
                if (isPartialTag) {
                    working = working.substring(0, lastLt)
                }
            }
        }

        val matches = GGUF_THINK_TAG_REGEX.findAll(working).toList()
        if (matches.isEmpty()) {
            return if (startsInsideThink) {
                ParsedGgufThinkResult(
                    thought = sanitizeLocalGgufOutput(working).trim(),
                    text = "",
                    isInsideThink = true
                )
            } else {
                ParsedGgufThinkResult(
                    thought = "",
                    text = sanitizeLocalGgufOutput(working),
                    isInsideThink = false
                )
            }
        }

        val thoughtBuf = StringBuilder()
        val textBuf = StringBuilder()
        var inThink = startsInsideThink
        var hadCloseTag = false
        var cursor = 0

        fun appendThought(segment: String) {
            if (segment.isEmpty()) return
            if (thoughtBuf.isNotEmpty()) {
                val endsNewline = thoughtBuf[thoughtBuf.length - 1] == '\n'
                if (!endsNewline && !segment.startsWith('\n')) {
                    thoughtBuf.append("\n\n")
                }
            }
            thoughtBuf.append(segment)
        }

        for (m in matches) {
            val segment = working.substring(cursor, m.range.first)
            if (inThink) {
                appendThought(segment)
            } else {
                textBuf.append(segment)
            }
            val isClosing = m.groupValues[1] == "/" || m.groupValues[2].isNotEmpty()
            if (isClosing) {
                hadCloseTag = true
                if (!inThink && textBuf.isNotEmpty()) {
                    appendThought(textBuf.toString())
                    textBuf.setLength(0)
                }
                inThink = false
            } else {
                inThink = true
            }
            cursor = m.range.last + 1
        }

        if (cursor < working.length) {
            val tail = working.substring(cursor)
            if (inThink) {
                appendThought(tail)
            } else {
                textBuf.append(tail)
            }
        }

        val thought = sanitizeLocalGgufOutput(thoughtBuf.toString()).trim()
        var text = sanitizeLocalGgufOutput(textBuf.toString())
        if (hadCloseTag || startsInsideThink) {
            text = text.trimStart()
        }
        return ParsedGgufThinkResult(thought = thought, text = text, isInsideThink = inThink)
    }

    /** Selects the most recent `(role, content)` chat turns within [maxTurns] and [maxChars] for GGUF prompt formatting. */
    fun recentLocalGgufHistoryTurns(
        maxTurns: Int = 10,
        maxChars: Int = 3600
    ): List<Pair<String, String>> {
        if (state.sessionChatTurns.isEmpty()) return emptyList()
        val selected = mutableListOf<Pair<String, String>>()
        var usedChars = 0
        for (i in state.sessionChatTurns.indices.reversed()) {
            if (selected.size >= maxTurns) break
            val turn = state.sessionChatTurns[i]
            val turnLen = turn.second.length
            if (selected.isNotEmpty() && usedChars + turnLen > maxChars) break
            selected.add(turn)
            usedChars += turnLen
        }
        return selected.asReversed()
    }

    /** Formats system, history, and user turns via the loaded GGUF chat template and pre-closes or enters thinking tags. */
    fun buildLocalGgufChatPrompt(
        systemBlock: String,
        historyTurns: List<Pair<String, String>>,
        userPrompt: String,
        enableThinking: Boolean
    ): Pair<String, Boolean> {
        val roles = mutableListOf<String>()
        val contents = mutableListOf<String>()
        if (systemBlock.isNotBlank()) {
            roles.add("system")
            contents.add(systemBlock)
        }
        for ((role, content) in historyTurns) {
            if (content.isNotBlank()) {
                roles.add(role)
                contents.add(content)
            }
        }
        roles.add("user")
        contents.add(userPrompt)

        var formatted = PaiosLlamaRuntime.formatChat(roles.toTypedArray(), contents.toTypedArray())
        val supportsThinking = PaiosLlamaRuntime.loadedSupportsThinking
        val trimmedRight = formatted.trimEnd()
        val startsInsideThink: Boolean
        if (supportsThinking && !enableThinking) {
            formatted = when {
                trimmedRight.endsWith("<think>") -> "$formatted</think>\n"
                trimmedRight.endsWith("<|channel>thought") -> "$formatted<channel|>\n"
                else -> "$formatted<think>\n</think>\n"
            }
            startsInsideThink = false
        } else if (enableThinking) {
            startsInsideThink = trimmedRight.endsWith("<think>") ||
                trimmedRight.endsWith("<|channel>thought")
        } else {
            startsInsideThink = false
        }
        return Pair(formatted, startsInsideThink)
    }

    /** Streams tokens from [PaiosLlamaRuntime] into [bubbleViews] on the main thread, detecting tool calls and TTS chunks. */
    suspend fun executeLocalGgufStreamAttempt(
        systemBlock: String,
        historyTurns: List<Pair<String, String>>,
        userPrompt: String,
        temperatureValue: Float,
        turnId: Long,
        aiBubbleView: TextView,
        bubbleViews: AiBubbleViews,
        maxTokens: Int = 1024,
        enableThinking: Boolean = PaiosModelHelper.getEnableThinking(activity, defaultValue = false),
        allowToolDetection: Boolean = true,
        seqId: Int = 0
    ): StreamAttemptResult {
        val loaded = PaiosLlamaRuntime.ensureModelLoadedFromPrefs(activity.applicationContext)
        if (!loaded) {
            return StreamAttemptResult.Failed(
                IllegalStateException("Could not load the configured local GGUF model."),
                ""
            )
        }
        val (formattedPrompt, startsInsideThink) = try {
            buildLocalGgufChatPrompt(
                systemBlock = systemBlock,
                historyTurns = historyTurns,
                userPrompt = userPrompt,
                enableThinking = enableThinking
            )
        } catch (t: Throwable) {
            return StreamAttemptResult.Failed(t, "")
        }

        val streamLock = Any()
        val rawBuffer = StringBuilder()
        var handledToolCall = false

        return suspendCancellableCoroutine { cont ->
            cont.invokeOnCancellation {
                PaiosLlamaRuntime.cancelGeneration()
            }
            val callback = object : PaiosLlamaBridge.StreamCallback {
                override fun onToken(token: String) {
                    if (token.isEmpty()) return
                    val rawSnapshot = synchronized(streamLock) {
                        rawBuffer.append(token)
                        rawBuffer.toString()
                    }
                    val parsed = splitLocalGgufThinkTags(
                        raw = rawSnapshot,
                        isFinal = false,
                        startsInsideThink = startsInsideThink
                    )
                    activityScope.launch(Dispatchers.Main) {
                        if (state.overlayTurnSequence != turnId || state.isDismissing) return@launch
                        val cleanAnswer = PaiosModelHelper.stripControlToolTags(
                            PaiosModelHelper.stripLeadingAssistantLabel(parsed.text)
                        )
                        if (allowToolDetection) {
                            val toolCall = PaiosModelHelper.extractToolCallJson(
                                parsed.text,
                                allowTruncatedRepair = false
                            )?.toJsonObject()
                            val isToolPending = PaiosModelHelper.looksLikeIncompleteToolCall(parsed.text)
                            if (toolCall != null || isToolPending) {
                                handledToolCall = true
                                bubbleViews.hideThought()
                                val desc = bubbleRenderer.formatToolChipLabel(toolCall, parsed.text)
                                bubbleRenderer.applyToolChipStyle(aiBubbleView, desc)
                                onScrollToBottom()
                                return@launch
                            }
                        }
                        if (!handledToolCall) {
                            if (parsed.thought.isNotBlank()) {
                                bubbleViews.updateThought(
                                    parsed.thought,
                                    isStillThinking = parsed.isInsideThink || cleanAnswer.isBlank()
                                )
                            }
                            if (cleanAnswer.isNotBlank()) {
                                bubbleViews.collapseThoughtIfAuto()
                                aiBubbleView.text = bubbleRenderer.formatMarkdownToSpannable(cleanAnswer)
                                speechController.feedOverlayStreamingTts(turnId, bubbleViews, cleanAnswer)
                            }
                        }
                        onScrollToBottom()
                    }
                }

                override fun onDone(promptTokens: Int, genTokens: Int, ttftMs: Long, tps: Double) {
                    val rawSnapshot = synchronized(streamLock) { rawBuffer.toString() }
                    val parsed = splitLocalGgufThinkTags(
                        raw = rawSnapshot,
                        isFinal = true,
                        startsInsideThink = startsInsideThink
                    )
                    val promotedToolCall = if (allowToolDetection &&
                        parsed.text.isBlank() &&
                        parsed.thought.isNotBlank()
                    ) {
                        PaiosModelHelper.extractToolCallJson(parsed.thought)
                    } else {
                        null
                    }
                    val finalText = when {
                        promotedToolCall != null -> {
                            handledToolCall = true
                            promotedToolCall.toJsonObject().toString()
                        }
                        allowToolDetection && PaiosModelHelper.extractToolCallJson(
                            parsed.text,
                            allowTruncatedRepair = false
                        ) != null -> {
                            handledToolCall = true
                            parsed.text
                        }
                        else -> PaiosModelHelper.stripLeadingAssistantLabel(parsed.text)
                    }
                    activityScope.launch(Dispatchers.Main) {
                        if (state.overlayTurnSequence == turnId && !state.isDismissing) {
                            if (handledToolCall) {
                                bubbleViews.hideThought()
                                val desc = bubbleRenderer.formatToolChipLabel(
                                    promotedToolCall?.toJsonObject()
                                        ?: PaiosModelHelper.extractToolCallJson(finalText)?.toJsonObject(),
                                    finalText
                                )
                                bubbleRenderer.applyToolChipStyle(aiBubbleView, desc)
                            } else if (parsed.thought.isNotBlank()) {
                                bubbleViews.updateThought(parsed.thought, isStillThinking = false)
                                if (finalText.isNotBlank()) {
                                    bubbleViews.collapseThoughtIfAuto()
                                }
                            } else {
                                bubbleViews.hideThought()
                            }
                        }
                    }
                    if (cont.isActive) {
                        cont.resume(StreamAttemptResult.Completed(finalText, handledToolCall, "stop"))
                    }
                }

                override fun onError(error: String) {
                    val rawSnapshot = synchronized(streamLock) { rawBuffer.toString() }
                    val parsed = splitLocalGgufThinkTags(
                        raw = rawSnapshot,
                        isFinal = true,
                        startsInsideThink = startsInsideThink
                    )
                    if (cont.isActive) {
                        cont.resume(StreamAttemptResult.Failed(RuntimeException(error), parsed.text))
                    }
                }
            }

            PaiosLlamaRuntime.streamGenerate(
                context = activity.applicationContext,
                prompt = formattedPrompt,
                maxTokens = maxTokens,
                temperature = temperatureValue,
                seqId = seqId,
                callback = callback
            )
        }
    }

    /** Runs a non-thinking one-shot GGUF generation on secondary sequence `seqId = 1` and returns trimmed output text. */
    suspend fun runLocalGgufOneShot(
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int = 256,
        temperatureValue: Float = 0.2f
    ): String {
        val loaded = PaiosLlamaRuntime.ensureModelLoadedFromPrefs(activity.applicationContext)
        if (!loaded) return ""
        val (formattedPrompt, startsInsideThink) = try {
            buildLocalGgufChatPrompt(
                systemBlock = systemPrompt,
                historyTurns = emptyList(),
                userPrompt = userPrompt,
                enableThinking = false
            )
        } catch (t: Throwable) {
            Log.w(TAG, "runLocalGgufOneShot formatChat failed: ${t.message}")
            return ""
        }
        val rawBuffer = StringBuilder()
        return suspendCancellableCoroutine { cont ->
            cont.invokeOnCancellation {
                PaiosLlamaRuntime.cancelGeneration()
            }
            PaiosLlamaRuntime.streamGenerate(
                context = activity.applicationContext,
                prompt = formattedPrompt,
                maxTokens = maxTokens,
                temperature = temperatureValue,
                seqId = 1,
                callback = object : PaiosLlamaBridge.StreamCallback {
                    override fun onToken(token: String) {
                        rawBuffer.append(token)
                    }

                    override fun onDone(promptTokens: Int, genTokens: Int, ttftMs: Long, tps: Double) {
                        val parsed = splitLocalGgufThinkTags(
                            raw = rawBuffer.toString(),
                            isFinal = true,
                            startsInsideThink = startsInsideThink
                        )
                        if (cont.isActive) {
                            cont.resume(parsed.text.trim())
                        }
                    }

                    override fun onError(error: String) {
                        if (cont.isActive) {
                            cont.resume("")
                        }
                    }
                }
            )
        }
    }
}
