@file:OptIn(com.google.mlkit.genai.common.ExperimentalGenAiApi::class)

package page.puzzak.geminilocal.overlay

import android.app.Activity
import android.graphics.Bitmap
import android.util.Log
import android.view.View
import android.widget.ProgressBar
import android.widget.TextView
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.common.FunctionCall
import com.google.mlkit.genai.common.StreamingCallback
import com.google.mlkit.genai.prompt.GenerateContentRequest
import com.google.mlkit.genai.prompt.GenerateContentResponse
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import page.puzzak.geminilocal.*

/**
 * Orchestrates interactive streaming turns (`startInteractiveStreaming`), Gemini Nano & local GGUF
 * client lifecycle, policy-check fallbacks, auto-continuation loops, and tool-free fallback retries.
 */
class OverlayInferenceOrchestrator(
    private val activity: Activity,
    private val activityScope: CoroutineScope,
    private val state: OverlayState,
    private val translations: OverlayTranslations,
    private val themeAndPrefs: OverlayThemeAndPrefs,
    private val assistContextStore: OverlayAssistContextStore,
    private val bubbleRenderer: OverlayBubbleRenderer,
    private val speechController: OverlaySpeechController,
    private val ggufStreamBridge: OverlayGgufStreamBridge,
    private val getProgressBar: () -> ProgressBar?,
    private val onUpdateSendButtonUi: (Boolean) -> Unit,
    private val onUpdateVisionControlsVisibility: () -> Unit,
    private val onUpdateContextBadge: () -> Unit,
    private val onRenderAttachedImagesPreview: () -> Unit,
    private val onScrollToBottom: () -> Unit,
    private val onGetMeshToolSchemaPrompt: suspend (Boolean) -> String,
    private val onLaunchToolSynthesis: (
        userPrompt: String,
        toolBubble: TextView,
        toolName: String,
        appName: String,
        description: String,
        arguments: JSONObject,
        personaSystemPrompt: String,
        turnId: Long,
        submittedViaVoice: Boolean
    ) -> Unit,
    private val onSchedulePostTurnVisualSummary: (Bitmap, String, String, Long) -> Unit
) {
    companion object {
        private const val TAG = "MeshOverlayActivity"
    }

    @Volatile
    private var cachedResolvedClient: PaiosModelHelper.ResolvedModelClient? = null
    private val modelClientLock = Any()

    /** Returns a cached `AVAILABLE` AICore client matching current prefs, resolving and closing stale clients on change. */
    suspend fun getOverlayResolvedClient(): PaiosModelHelper.ResolvedModelClient {
        val stage = PaiosModelHelper.getModelReleaseStage(activity)
        val pref = PaiosModelHelper.getModelPreference(activity)
        val existing = synchronized(modelClientLock) { cachedResolvedClient }
        if (existing != null &&
            existing.requestedStage == stage &&
            existing.requestedPreference == pref &&
            existing.statusCode == FeatureStatus.AVAILABLE
        ) {
            return existing
        }
        val fresh = PaiosModelHelper.resolveClient(
            requestedStage = stage,
            requestedPreference = pref,
            allowDownloadable = false
        )
        val oldModel = synchronized(modelClientLock) {
            val prev = cachedResolvedClient?.model
            cachedResolvedClient = fresh
            if (prev !== fresh.model) prev else null
        }
        if (oldModel != null) {
            runCatching { oldModel.close() }
        }
        return fresh
    }

    /** Closes and clears the cached AICore [GenerativeModel] client; safe to call from any thread. */
    fun closeCachedClient() {
        val oldModel = synchronized(modelClientLock) {
            val prev = cachedResolvedClient?.model
            cachedResolvedClient = null
            prev
        }
        if (oldModel != null) {
            runCatching { oldModel.close() }
        }
    }

    private fun shouldEnableOverlayThinking(resolved: PaiosModelHelper.ResolvedModelClient): Boolean {
        if (!resolved.capabilities.isThinkingModeAvailable) return false
        if (resolved.capabilities.isNanoV4 || resolved.capabilities.isThinkingModeAvailable) {
            return true
        }
        return PaiosModelHelper.getEnableThinking(activity, defaultValue = false)
    }

    /** Builds a deterministic per-overlay-session AICore `sessionId` that rotates on variant or persona change. */
    private fun buildOverlaySessionId(
        resolved: PaiosModelHelper.ResolvedModelClient,
        personaSystemPrompt: String
    ): String {
        val rawCallId = state.callId.toString().trim().ifEmpty { "default" }
        val fingerprint = "${resolved.activeStage}|${resolved.activePreference}|$personaSystemPrompt"
        var hash = 5381L
        for (ch in fingerprint) {
            hash = (((hash shl 5) + hash) + ch.code.toLong()) and 0xFFFFFFFFL
        }
        val shortHash = hash.toString(16).padStart(8, '0')
        return "overlay_${rawCallId}_$shortHash"
    }

    private fun isSessionUnsupportedError(e: Throwable): Boolean {
        if (e is UnsupportedOperationException || e is NoSuchMethodError) return true
        val msg = e.message?.lowercase(Locale.ROOT).orEmpty()
        return msg.contains("session") ||
            (msg.contains("unsupported") && msg.contains("cache"))
    }

    private fun stripSessionId(request: GenerateContentRequest): GenerateContentRequest {
        val contents = request.contents
        if (contents.isEmpty() || request.sessionId == null) return request
        return runCatching {
            GenerateContentRequest.Builder(contents).apply {
                request.systemInstruction?.let { systemInstruction = it }
                temperature = request.temperature
                seed = request.seed
                topK = request.topK
                topP = request.topP
                candidateCount = request.candidateCount
                maxOutputTokens = request.maxOutputTokens
                request.promptPrefix?.let { promptPrefix = it }
                request.cachedContextName?.let { cachedContextName = it }
                enableThinking = request.enableThinking
                request.dynamicTools?.takeIf { it.isNotEmpty() }?.let { dynamicTools = it }
            }.build()
        }.getOrElse { request }
    }

    /** Runs a one-shot headless RPC inference, retrying without passive context if AICore triggers a policy check. */
    suspend fun generateOneShotWithPolicyFallback(
        resolved: PaiosModelHelper.ResolvedModelClient,
        promptText: String,
        extraContextData: String,
        bitmap: Bitmap?
    ): GenerateContentResponse {
        val effectivePrompt = if (extraContextData.isNotBlank()) {
            "$promptText\n\nContext:\n$extraContextData"
        } else {
            promptText
        }
        val request = PaiosModelHelper.buildRequest(
            prompt = effectivePrompt,
            instructions = null,
            image = bitmap,
            maxTokens = null,
            temperature = null,
            enableThinking = false,
            useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
            useThinkingCapability = false
        )
        return try {
            PaiosModelHelper.inferenceMutex.withLock {
                resolved.model.generateContent(request)
            }
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            if (extraContextData.isNotBlank() && PaiosModelHelper.isPolicyCheckException(e)) {
                Log.w(TAG, "[POLICY FALLBACK RETRY] Headless RPC retrying without passive context")
                val fallbackRequest = PaiosModelHelper.buildRequest(
                    prompt = promptText,
                    instructions = null,
                    image = bitmap,
                    maxTokens = null,
                    temperature = null,
                    enableThinking = false,
                    useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
                    useThinkingCapability = false
                )
                PaiosModelHelper.inferenceMutex.withLock {
                    resolved.model.generateContent(fallbackRequest)
                }
            } else {
                throw e
            }
        }
    }

    /** Runs a short one-shot helper call (GGUF or AICore) with busy backoff, policy fallback, and cooperative yield checks. */
    suspend fun runOneShotModelCall(
        promptPrefixText: String,
        userText: String,
        bitmap: Bitmap? = null,
        maxTokens: Int = 160,
        temperatureValue: Float = 0.2f,
        shouldYield: (() -> Boolean)? = null
    ): String = withContext(Dispatchers.IO) {
        if (bitmap == null && themeAndPrefs.isLocalGgufBackendActive()) {
            return@withContext ggufStreamBridge.runLocalGgufOneShot(
                systemPrompt = promptPrefixText,
                userPrompt = userText,
                maxTokens = maxTokens.coerceIn(1, 512),
                temperatureValue = temperatureValue
            )
        }
        val resolved = getOverlayResolvedClient()
        val cleanPrefix = PaiosModelHelper.trimSystemInstructionToWordLimit(promptPrefixText)
        val clampedTokens = maxTokens.coerceIn(1, 256)
        var activeRequest = PaiosModelHelper.buildRequest(
            prompt = userText,
            instructions = cleanPrefix,
            image = bitmap,
            maxTokens = clampedTokens,
            temperature = temperatureValue,
            enableThinking = false,
            useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
            useThinkingCapability = false,
            candidateCount = 1
        )
        var retriedPolicyFallback = false

        val retryDelaysMs = longArrayOf(200L, 450L, 800L)
        var attempt = 0
        while (attempt <= retryDelaysMs.size) {
            if (shouldYield?.invoke() == true) return@withContext ""
            try {
                val response = PaiosModelHelper.inferenceMutex.withLock {
                    resolved.model.generateContent(activeRequest)
                }
                return@withContext response.candidates.firstOrNull()?.text?.trim().orEmpty()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (PaiosModelHelper.isBusyException(e) && attempt < retryDelaysMs.size && shouldYield?.invoke() != true) {
                    val waitMs = retryDelaysMs[attempt]
                    Log.w(TAG, "One-shot model call busy (-101), retry ${attempt + 1}/${retryDelaysMs.size} after ${waitMs}ms")
                    delay(waitMs)
                    attempt++
                } else if (PaiosModelHelper.isPolicyCheckException(e) &&
                    !retriedPolicyFallback &&
                    bitmap == null &&
                    cleanPrefix != null &&
                    shouldYield?.invoke() != true
                ) {
                    retriedPolicyFallback = true
                    Log.w(TAG, "[POLICY FALLBACK RETRY] One-shot call retrying without prefix instructions")
                    activeRequest = PaiosModelHelper.buildRequest(
                        prompt = userText,
                        instructions = null,
                        image = null,
                        maxTokens = clampedTokens,
                        temperature = temperatureValue,
                        enableThinking = false,
                        useNativeSystemInstruction = false,
                        useThinkingCapability = false,
                        candidateCount = 1
                    )
                } else {
                    Log.w(TAG, "One-shot model call failed: ${e.message}")
                    return@withContext ""
                }
            }
        }
        ""
    }

    /** Resolves the display author name for assistant messages (active GGUF model name or Gemini Nano version). */
    fun resolveOverlayAuthorLabel(
        resolved: PaiosModelHelper.ResolvedModelClient? = null
    ): String {
        if (themeAndPrefs.isLocalGgufBackendActive()) {
            return PaiosLlamaRuntime.activeModelDisplayName(activity.applicationContext)
        }
        val client = resolved ?: synchronized(modelClientLock) { cachedResolvedClient }
        return if (client != null) {
            PaiosModelHelper.formatNanoAuthor(
                baseModelName = client.capabilities.baseModelName,
                isNanoV4 = client.capabilities.isNanoV4
            )
        } else {
            "Gemini Nano"
        }
    }

    /** Advances the turn sequence, cancels active streaming/tool jobs and TTS, and resets the send button UI. */
    fun stopActiveGeneration() {
        state.overlayTurnSequence++
        state.activeStreamJob?.cancel()
        state.activeStreamJob = null
        state.toolSynthesisJob?.cancel()
        state.toolSynthesisJob = null
        PaiosLlamaRuntime.cancelGeneration()
        if (speechController.isOverlaySpeaking) {
            speechController.stopOverlayTts()
        }
        getProgressBar()?.visibility = View.GONE
        onUpdateSendButtonUi(false)
    }

    private fun boundOverlaySnippet(text: String, maxChars: Int): String {
        val trimmed = text.trim()
        if (maxChars <= 0 || trimmed.isEmpty() || trimmed.length <= maxChars) return trimmed
        val cut = trimmed.substring(0, maxChars)
        val lastBreak = cut.lastIndexOfAny(charArrayOf('\n', ' '))
        val clean = if (lastBreak >= (maxChars * 0.6).toInt()) {
            cut.substring(0, lastBreak).trimEnd()
        } else {
            cut.trimEnd()
        }
        return "$clean..."
    }

    /** Assembles the structured interactive system prompt (persona, time/locale, guidelines, tools, visual memory, history). */
    private fun buildInteractiveSystemBlock(
        personaSystemPrompt: String,
        addTime: Boolean,
        shareLocale: Boolean,
        appLang: String,
        hasAnySessionImage: Boolean,
        visualMemorySnapshot: String,
        historySnapshot: String,
        meshToolsPrompt: String,
        includeVisualMemoryBlock: Boolean,
        includeTools: Boolean,
        isCompactBudget: Boolean = false
    ): String = buildString {
        val effectivePersona = if (isCompactBudget) {
            PaiosModelHelper.trimSystemInstructionToWordLimit(personaSystemPrompt, 120).orEmpty()
        } else {
            personaSystemPrompt
        }
        val effectiveVisualMemory = if (isCompactBudget) {
            boundOverlaySnippet(visualMemorySnapshot, 300)
        } else {
            visualMemorySnapshot
        }
        val historyCharLimit = if (isCompactBudget) 1400 else 2400

        if (effectivePersona.isNotBlank()) {
            append("## [SYSTEM INSTRUCTIONS]\n")
            append(effectivePersona)
            append("\n\n")
        }

        if (addTime || shareLocale) {
            append("### [CONTEXTUAL DATA]\n")
            if (addTime) {
                val timeStr = SimpleDateFormat("dd/MM/yyyy HH:mm:ss", Locale.getDefault()).format(Date())
                append(" - Current Time: $timeStr\n")
            }
            if (shareLocale) {
                append(" - Language: $appLang\n")
            }
            append("\n")
        }

        append("## [GUIDELINES]\n")
        if (effectivePersona.isNotBlank()) {
            append(" - Follow the active persona instructions above.\n")
        }
        append(" - Respond naturally, clearly, and completely.\n")
        append(" - Stay truthful; say when you do not know something instead of guessing.\n")
        append(" - Reply directly without prepending \"PAIOS:\" or \"Assistant:\".\n")
        if (hasAnySessionImage) {
            append(" - Inspect and answer directly from the attached image.\n")
        }
        if (shareLocale) {
            append(" - Respond in $appLang unless the user asks for another language.\n")
        }
        if (addTime) {
            append(" - Use Current Time from [CONTEXTUAL DATA] when the user asks about the current date or time.\n")
        }

        if (includeTools && meshToolsPrompt.isNotBlank()) {
            append("\n")
            append(meshToolsPrompt)
        }

        if (includeVisualMemoryBlock && effectiveVisualMemory.isNotBlank()) {
            append("\n\n### [VISUAL CONTEXT MEMORY]\n")
            append(effectiveVisualMemory)
        }

        if (historySnapshot.isNotBlank()) {
            append("\n\n### [CHAT HISTORY]\n")
            append(historySnapshot.takeLast(historyCharLimit))
        }
    }.trim()

    /** Executes one AICore streaming attempt (thinking callback or token flow) with single-shot busy retry and live UI updates. */
    private suspend fun executeInteractiveStreamAttempt(
        resolved: PaiosModelHelper.ResolvedModelClient,
        request: GenerateContentRequest,
        useThinking: Boolean,
        turnId: Long,
        aiBubbleView: TextView,
        bubbleViews: AiBubbleViews,
        prefixText: String = ""
    ): StreamAttemptResult {
        var activeRequest = request
        var retriedBusy = false
        var retriedWithoutSession = false
        while (true) {
            var streamedText = ""
            var handledToolCall = false
            var lastFinishReason: String? = null
            try {
                if (useThinking) {
                    val streamLock = Any()
                    val textBuffer = StringBuilder()
                    val thoughtBuffer = StringBuilder()

                    val finalResponse = PaiosModelHelper.inferenceMutex.withLock {
                        resolved.model.generateContent(
                            activeRequest,
                            object : StreamingCallback {
                                override fun onNewThought(thought: String) {
                                    if (thought.isEmpty()) return
                                    synchronized(streamLock) {
                                        thoughtBuffer.append(thought)
                                    }
                                    activityScope.launch(Dispatchers.Main) {
                                        if (state.overlayTurnSequence != turnId || state.isDismissing || handledToolCall) return@launch
                                        val snapshotThought: String
                                        val hasAnswer: Boolean
                                        synchronized(streamLock) {
                                            snapshotThought = thoughtBuffer.toString()
                                            hasAnswer = textBuffer.isNotEmpty()
                                        }
                                        val displayThought = PaiosModelHelper.stripControlToolTags(snapshotThought)
                                        if (displayThought.isNotBlank()) {
                                            bubbleViews.updateThought(displayThought, isStillThinking = !hasAnswer)
                                        } else {
                                            bubbleViews.hideThought()
                                        }
                                        onScrollToBottom()
                                    }
                                }

                                override fun onNewText(text: String) {
                                    if (text.isEmpty()) return
                                    synchronized(streamLock) {
                                        textBuffer.append(text)
                                    }
                                    activityScope.launch(Dispatchers.Main) {
                                        if (state.overlayTurnSequence != turnId || state.isDismissing) return@launch
                                        val snapshotText = synchronized(streamLock) { textBuffer.toString() }
                                        streamedText = snapshotText
                                        val displayText = if (prefixText.isNotEmpty()) {
                                            PaiosModelHelper.stitchOverlayContinuation(prefixText, snapshotText)
                                        } else {
                                            snapshotText
                                        }
                                        val toolCall = PaiosModelHelper.extractToolCallJson(
                                            displayText,
                                            allowTruncatedRepair = false
                                        )?.toJsonObject()
                                        val isToolCallPending = PaiosModelHelper.looksLikeIncompleteToolCall(displayText)
                                        if (toolCall != null || isToolCallPending) {
                                            handledToolCall = true
                                        }
                                        if (handledToolCall) {
                                            bubbleViews.hideThought()
                                            val desc = bubbleRenderer.formatToolChipLabel(toolCall, displayText)
                                            bubbleRenderer.applyToolChipStyle(aiBubbleView, desc)
                                        } else {
                                            val cleanDisplay = PaiosModelHelper.stripControlToolTags(
                                                PaiosModelHelper.stripLeadingAssistantLabel(displayText)
                                            )
                                            if (cleanDisplay.isNotBlank()) {
                                                bubbleViews.collapseThoughtIfAuto()
                                                aiBubbleView.text = bubbleRenderer.formatMarkdownToSpannable(cleanDisplay)
                                                speechController.feedOverlayStreamingTts(turnId, bubbleViews, cleanDisplay)
                                            }
                                        }
                                        onScrollToBottom()
                                    }
                                }

                                override fun onNewFunctionCall(functionCall: FunctionCall) {
                                    val jsonText = PaiosModelHelper.functionCallToJsonObject(functionCall).toString()
                                    synchronized(streamLock) {
                                        textBuffer.append(jsonText)
                                    }
                                    activityScope.launch(Dispatchers.Main) {
                                        if (state.overlayTurnSequence != turnId || state.isDismissing) return@launch
                                        val snapshotText = synchronized(streamLock) { textBuffer.toString() }
                                        streamedText = snapshotText
                                        handledToolCall = true
                                        bubbleViews.hideThought()
                                        val toolCall = PaiosModelHelper.extractToolCallJson(
                                            snapshotText,
                                            allowTruncatedRepair = false
                                        )?.toJsonObject()
                                        val desc = bubbleRenderer.formatToolChipLabel(toolCall, snapshotText)
                                        bubbleRenderer.applyToolChipStyle(aiBubbleView, desc)
                                        onScrollToBottom()
                                    }
                                }
                            }
                        )
                    }

                    val candidate = finalResponse.candidates.firstOrNull()
                    val rawFinalText = synchronized(streamLock) { textBuffer.toString() }
                        .ifEmpty {
                            candidate?.text?.takeIf { it.isNotEmpty() }
                                ?: candidate?.functionCalls?.firstOrNull()?.let {
                                    PaiosModelHelper.functionCallToJsonObject(it).toString()
                                }
                                ?: ""
                        }
                    val rawFinalThought = synchronized(streamLock) { thoughtBuffer.toString() }
                        .ifEmpty { finalResponse.thoughtProcess.joinToString("") { it.text } }
                    lastFinishReason = PaiosModelHelper.normalizeFinishReason(
                        candidate?.finishReason
                    )
                    val promotedToolCall = if (rawFinalText.isBlank() && rawFinalThought.isNotBlank()) {
                        PaiosModelHelper.extractToolCallJson(rawFinalThought)
                    } else {
                        null
                    }
                    val finalText = if (promotedToolCall != null) {
                        handledToolCall = true
                        promotedToolCall.toJsonObject().toString()
                    } else if (!handledToolCall) {
                        PaiosModelHelper.stripLeadingAssistantLabel(rawFinalText)
                    } else {
                        rawFinalText
                    }
                    val finalThought = PaiosModelHelper.stripControlToolTags(rawFinalThought)
                    streamedText = finalText

                    withContext(Dispatchers.Main) {
                        if (state.overlayTurnSequence == turnId && !state.isDismissing) {
                            if (handledToolCall) {
                                bubbleViews.hideThought()
                                val desc = bubbleRenderer.formatToolChipLabel(
                                    promotedToolCall?.toJsonObject()
                                        ?: PaiosModelHelper.extractToolCallJson(finalText)?.toJsonObject(),
                                    finalText
                                )
                                bubbleRenderer.applyToolChipStyle(aiBubbleView, desc)
                            } else if (finalThought.isNotBlank()) {
                                bubbleViews.updateThought(finalThought, isStillThinking = false)
                                if (finalText.isNotBlank()) {
                                    bubbleViews.collapseThoughtIfAuto()
                                }
                            } else {
                                bubbleViews.hideThought()
                            }
                        }
                    }
                    return StreamAttemptResult.Completed(streamedText, handledToolCall, lastFinishReason)
                } else {
                    var streamError: Throwable? = null
                    PaiosModelHelper.inferenceMutex.withLock {
                        resolved.model.generateContentStream(activeRequest)
                            .onEach { chunk ->
                                val candidate = chunk.candidates.firstOrNull()
                                val piece = candidate?.text?.takeIf { it.isNotEmpty() }
                                    ?: candidate?.functionCalls?.firstOrNull()?.let {
                                        PaiosModelHelper.functionCallToJsonObject(it).toString()
                                    }
                                    ?: ""
                                val chunkReason = PaiosModelHelper.normalizeFinishReason(candidate?.finishReason)
                                if (chunkReason != null) {
                                    lastFinishReason = chunkReason
                                }
                                streamedText += piece
                                val displayText = if (prefixText.isNotEmpty()) {
                                    PaiosModelHelper.stitchOverlayContinuation(prefixText, streamedText)
                                } else {
                                    streamedText
                                }
                                val toolCall = PaiosModelHelper.extractToolCallJson(
                                    displayText,
                                    allowTruncatedRepair = false
                                )?.toJsonObject()
                                val isToolCallPending = PaiosModelHelper.looksLikeIncompleteToolCall(displayText)
                                if (toolCall != null || isToolCallPending) {
                                    handledToolCall = true
                                }
                                withContext(Dispatchers.Main) {
                                    if (state.overlayTurnSequence != turnId || state.isDismissing) return@withContext
                                    if (handledToolCall) {
                                        bubbleViews.hideThought()
                                        val desc = bubbleRenderer.formatToolChipLabel(toolCall, displayText)
                                        bubbleRenderer.applyToolChipStyle(aiBubbleView, desc)
                                    } else {
                                        val cleanDisplay = PaiosModelHelper.stripControlToolTags(
                                            PaiosModelHelper.stripLeadingAssistantLabel(displayText)
                                        )
                                        if (cleanDisplay.isNotBlank()) {
                                            aiBubbleView.text = bubbleRenderer.formatMarkdownToSpannable(cleanDisplay)
                                            speechController.feedOverlayStreamingTts(turnId, bubbleViews, cleanDisplay)
                                        }
                                    }
                                    onScrollToBottom()
                                }
                            }
                            .catch { e ->
                                if (e is CancellationException) throw e
                                streamError = e
                            }
                            .collect {}
                    }

                    val failure = streamError
                    if (failure != null) {
                        if (!retriedWithoutSession &&
                            streamedText.isBlank() &&
                            activeRequest.sessionId != null &&
                            isSessionUnsupportedError(failure)
                        ) {
                            retriedWithoutSession = true
                            Log.w(
                                TAG,
                                "[AICoreSession] Overlay session caching unsupported; retrying without sessionId: ${failure.message}"
                            )
                            activeRequest = stripSessionId(activeRequest)
                            continue
                        }
                        if (!retriedBusy && streamedText.isBlank() && PaiosModelHelper.isBusyException(failure)) {
                            retriedBusy = true
                            val waitMs = PaiosModelHelper.extractRetryDelayMs(failure) ?: 300L
                            Log.w(TAG, "[OVERLAY BUSY RETRY] Waiting ${waitMs}ms before 1-shot retry")
                            delay(waitMs)
                            continue
                        }
                        return StreamAttemptResult.Failed(failure, streamedText)
                    }
                    val finalOutText = if (!handledToolCall && prefixText.isEmpty()) {
                        PaiosModelHelper.stripLeadingAssistantLabel(streamedText)
                    } else {
                        streamedText
                    }
                    return StreamAttemptResult.Completed(finalOutText, handledToolCall, lastFinishReason)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                if (!retriedWithoutSession &&
                    streamedText.isBlank() &&
                    activeRequest.sessionId != null &&
                    isSessionUnsupportedError(e)
                ) {
                    retriedWithoutSession = true
                    Log.w(
                        TAG,
                        "[AICoreSession] Overlay session caching unsupported; retrying without sessionId: ${e.message}"
                    )
                    activeRequest = stripSessionId(activeRequest)
                    continue
                }
                if (!retriedBusy && streamedText.isBlank() && PaiosModelHelper.isBusyException(e)) {
                    retriedBusy = true
                    val waitMs = PaiosModelHelper.extractRetryDelayMs(e) ?: 300L
                    Log.w(TAG, "[OVERLAY BUSY RETRY] Waiting ${waitMs}ms before 1-shot retry")
                    delay(waitMs)
                    continue
                }
                return StreamAttemptResult.Failed(e, streamedText)
            }
        }
    }

    /** Starts an interactive user turn on [Dispatchers.IO], handling GGUF/AICore routing, policy fallbacks, and auto-continuation. */
    fun startInteractiveStreaming(userPrompt: String, submittedViaVoice: Boolean = false) {
        if (speechController.isOverlaySpeaking) {
            speechController.stopOverlayTts()
        }
        state.activeStreamJob?.cancel()
        state.toolSynthesisJob?.cancel()
        state.visualSummaryJob?.cancel()
        PaiosLlamaRuntime.cancelGeneration()
        if (state.activeTurnIdPendingTtlConsume > 0L) {
            // Cancelled mid-turn for a retry; don't prematurely burn screen TTL.
            state.activeTurnIdPendingTtlConsume = -1L
        }
        val turnId = ++state.overlayTurnSequence

        val userBitmapsSnapshot = state.userBitmaps.toList()
        val hasUserPhotos = userBitmapsSnapshot.isNotEmpty()
        val isPureGreeting = !hasUserPhotos && PaiosModelHelper.isPureGreetingOrSmallTalk(userPrompt)
        val hasScreenToolThisTurn = assistContextStore.hasActivePendingScreenContext()
        state.activeTurnIdPendingTtlConsume = if (hasScreenToolThisTurn) turnId else -1L
        val effectiveBitmaps = userBitmapsSnapshot
        bubbleRenderer.addUserMessageBubble(userPrompt, images = effectiveBitmaps)
        state.currentBitmap = null
        state.userBitmaps.clear()
        state.attachedBitmaps.clear()
        onRenderAttachedImagesPreview()

        // Record user message in session message list
        val userMsg = JSONObject().apply {
            put("user", "User")
            put("message", userPrompt)
            put("time", System.currentTimeMillis().toString())
        }
        state.sessionMessages.add(userMsg)

        val bubbleViews = bubbleRenderer.addAiThinkingBubble(translations.tr("assistant_thinking"))
        val aiBubbleView = bubbleViews.answerView
        speechController.resetStreamingTtsForTurn(
            turnId = turnId,
            bubbleViews = bubbleViews,
            enabled = submittedViaVoice && speechController.isSpeechAvailable
        )
        getProgressBar()?.visibility = View.VISIBLE
        onUpdateSendButtonUi(true)

        val visualMemorySnapshot = if (hasUserPhotos || isPureGreeting || state.activeSessionBitmaps.isEmpty()) {
            ""
        } else {
            state.activeVisualNote.ifBlank { state.visualContextMemory }
        }
        val historySnapshot = state.conversationHistoryPrompt
        val ggufHistoryTurnsSnapshot = ggufStreamBridge.recentLocalGgufHistoryTurns()

        state.activeStreamJob = activityScope.launch(Dispatchers.IO) {
            val personaSystemPrompt = themeAndPrefs.resolveActivePersonaContent()
            val addTime = themeAndPrefs.isAddCurrentTimeEnabled()
            val shareLocale = themeAndPrefs.isShareLocaleEnabled()
            val appLang = translations.tr("current_language")
            val meshToolsPrompt = onGetMeshToolSchemaPrompt(hasScreenToolThisTurn)
            val temperatureValue = themeAndPrefs.resolveTemperatureSetting()
            val sessionBitmapsSnapshot = state.activeSessionBitmaps.toList()
            val hasUserVisualMemory = !hasUserPhotos && sessionBitmapsSnapshot.isNotEmpty() && visualMemorySnapshot.isNotBlank()
            val hasAnySessionImage = hasUserPhotos || sessionBitmapsSnapshot.isNotEmpty()

            fun formatCleanUserTurn(hasImage: Boolean): String = if (hasImage) {
                "[Image attached to this message]\nUser's request: $userPrompt"
            } else {
                "User's request: $userPrompt"
            }

            try {
                var useLocalGguf = themeAndPrefs.isLocalGgufBackendActive()
                var resolvedOrNull: PaiosModelHelper.ResolvedModelClient? = null
                if (!useLocalGguf) {
                    val candidateResolved = getOverlayResolvedClient()
                    if (candidateResolved.statusCode != FeatureStatus.AVAILABLE && themeAndPrefs.hasValidConfiguredGgufModel()) {
                        state.aicoreUnavailableFallback = true
                        useLocalGguf = true
                        withContext(Dispatchers.Main) {
                            onUpdateVisionControlsVisibility()
                            onUpdateContextBadge()
                        }
                    } else {
                        resolvedOrNull = candidateResolved
                    }
                }

                if (useLocalGguf) {
                    val ggufSystemBlock = buildInteractiveSystemBlock(
                        personaSystemPrompt = personaSystemPrompt,
                        addTime = addTime,
                        shareLocale = shareLocale,
                        appLang = appLang,
                        hasAnySessionImage = false,
                        visualMemorySnapshot = "",
                        historySnapshot = "",
                        meshToolsPrompt = meshToolsPrompt,
                        includeVisualMemoryBlock = false,
                        includeTools = true,
                        isCompactBudget = false
                    )
                    val ggufResult = ggufStreamBridge.executeLocalGgufStreamAttempt(
                        systemBlock = ggufSystemBlock,
                        historyTurns = ggufHistoryTurnsSnapshot,
                        userPrompt = userPrompt,
                        temperatureValue = temperatureValue,
                        turnId = turnId,
                        aiBubbleView = aiBubbleView,
                        bubbleViews = bubbleViews,
                        enableThinking = PaiosModelHelper.getEnableThinking(activity, defaultValue = false),
                        allowToolDetection = true
                    )
                    when (ggufResult) {
                        is StreamAttemptResult.Completed -> {
                            handleCompletedInteractiveTurn(
                                streamedText = ggufResult.text,
                                handledToolCall = ggufResult.handledToolCall,
                                userPrompt = userPrompt,
                                personaSystemPrompt = personaSystemPrompt,
                                historySnapshot = historySnapshot,
                                userBitmapsSnapshot = emptyList(),
                                effectiveBitmaps = emptyList(),
                                aiBubbleView = aiBubbleView,
                                bubbleViews = bubbleViews,
                                temperatureValue = temperatureValue,
                                turnId = turnId,
                                submittedViaVoice = submittedViaVoice
                            )
                        }
                        is StreamAttemptResult.Failed -> {
                            val err = ggufResult.error
                            val partial = ggufResult.partialText
                            Log.e(TAG, "[GGUF STREAM ERROR] ${err.message}", err)
                            withContext(Dispatchers.Main) {
                                getProgressBar()?.visibility = View.GONE
                                bubbleViews.hideThought()
                                val errMsg = err.message?.takeIf { it.isNotBlank() } ?: translations.resolveEmptyResponseFallback()
                                val errText = if (partial.isBlank()) errMsg else "$partial\n\n*$errMsg*"
                                aiBubbleView.text = bubbleRenderer.formatMarkdownToSpannable(errText)
                                if (state.activeTurnIdPendingTtlConsume == turnId) {
                                    state.activeTurnIdPendingTtlConsume = -1L
                                }
                            }
                        }
                    }
                    return@launch
                }

                val resolved = resolvedOrNull ?: getOverlayResolvedClient()
                val isCompactBudget = !resolved.capabilities.isNanoV4 && !resolved.capabilities.isThinkingModeAvailable
                val fullSystemBlock = buildInteractiveSystemBlock(
                    personaSystemPrompt = personaSystemPrompt,
                    addTime = addTime,
                    shareLocale = shareLocale,
                    appLang = appLang,
                    hasAnySessionImage = hasAnySessionImage,
                    visualMemorySnapshot = visualMemorySnapshot,
                    historySnapshot = historySnapshot,
                    meshToolsPrompt = meshToolsPrompt,
                    includeVisualMemoryBlock = hasUserVisualMemory,
                    includeTools = true,
                    isCompactBudget = isCompactBudget
                )
                val useThinking = shouldEnableOverlayThinking(resolved)
                val primaryBitmaps = if (hasUserPhotos) userBitmapsSnapshot else sessionBitmapsSnapshot
                val persistentUserBitmaps = primaryBitmaps
                val overlaySessionId = buildOverlaySessionId(resolved, personaSystemPrompt)

                // Primary attempt: matches ChatPage framing (clean TextPart + structured SystemInstruction, maxTokens = null)
                val primaryRequest = PaiosModelHelper.buildRequest(
                    prompt = formatCleanUserTurn(primaryBitmaps.isNotEmpty()),
                    instructions = fullSystemBlock.takeIf { it.isNotBlank() },
                    bitmaps = primaryBitmaps,
                    maxTokens = null,
                    temperature = temperatureValue,
                    enableThinking = useThinking,
                    useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
                    useThinkingCapability = resolved.capabilities.isThinkingModeAvailable,
                    candidateCount = 1,
                    sessionId = overlaySessionId
                )

                var attemptResult = executeInteractiveStreamAttempt(
                    resolved = resolved,
                    request = primaryRequest,
                    useThinking = useThinking,
                    turnId = turnId,
                    aiBubbleView = aiBubbleView,
                    bubbleViews = bubbleViews
                )

                // Tier 1 policy fallback: strip optional visual memory & bound SystemInstruction <= 140 words
                if (attemptResult is StreamAttemptResult.Failed &&
                    attemptResult.partialText.isBlank() &&
                    PaiosModelHelper.isPolicyCheckException(attemptResult.error) &&
                    (hasUserVisualMemory || useThinking || !resolved.capabilities.isSystemPromptAvailable || fullSystemBlock.length > 600)
                ) {
                    Log.w(
                        TAG,
                        "[POLICY FALLBACK RETRY] Tier 1: stripping passive context & bounding SystemInstruction"
                    )
                    withContext(Dispatchers.Main) {
                        bubbleViews.hideThought()
                    }
                    val boundedPersona = PaiosModelHelper.trimSystemInstructionToWordLimit(personaSystemPrompt)
                    val tier1Prompt = buildString {
                        val supplementary = buildInteractiveSystemBlock(
                            personaSystemPrompt = "",
                            addTime = addTime,
                            shareLocale = shareLocale,
                            appLang = appLang,
                            hasAnySessionImage = persistentUserBitmaps.isNotEmpty(),
                            visualMemorySnapshot = "",
                            historySnapshot = historySnapshot,
                            meshToolsPrompt = meshToolsPrompt,
                            includeVisualMemoryBlock = false,
                            includeTools = true,
                            isCompactBudget = isCompactBudget
                        )
                        if (supplementary.isNotBlank()) {
                            append(supplementary)
                            append("\n\n")
                        }
                        append(formatCleanUserTurn(persistentUserBitmaps.isNotEmpty()))
                    }
                    val tier1Request = PaiosModelHelper.buildRequest(
                        prompt = tier1Prompt,
                        instructions = boundedPersona,
                        bitmaps = persistentUserBitmaps,
                        maxTokens = null,
                        temperature = temperatureValue,
                        enableThinking = false,
                        useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
                        useThinkingCapability = false,
                        candidateCount = 1,
                        sessionId = overlaySessionId
                    )
                    attemptResult = executeInteractiveStreamAttempt(
                        resolved = resolved,
                        request = tier1Request,
                        useThinking = false,
                        turnId = turnId,
                        aiBubbleView = aiBubbleView,
                        bubbleViews = bubbleViews
                    )
                }

                // Tier 2 policy fallback: bare minimal prompt (no instructions, no tools, no history, no passive images)
                if (attemptResult is StreamAttemptResult.Failed &&
                    attemptResult.partialText.isBlank() &&
                    PaiosModelHelper.isPolicyCheckException(attemptResult.error)
                ) {
                    Log.w(TAG, "[POLICY FALLBACK RETRY] Tier 2: retrying with bare minimal user prompt")
                    withContext(Dispatchers.Main) {
                        bubbleViews.hideThought()
                    }
                    val bareBitmaps = if (hasUserPhotos) userBitmapsSnapshot else emptyList()
                    val tier2Request = PaiosModelHelper.buildRequest(
                        prompt = formatCleanUserTurn(bareBitmaps.isNotEmpty()),
                        instructions = null,
                        bitmaps = bareBitmaps,
                        maxTokens = null,
                        temperature = temperatureValue,
                        enableThinking = false,
                        useNativeSystemInstruction = false,
                        useThinkingCapability = false,
                        candidateCount = 1
                    )
                    attemptResult = executeInteractiveStreamAttempt(
                        resolved = resolved,
                        request = tier2Request,
                        useThinking = false,
                        turnId = turnId,
                        aiBubbleView = aiBubbleView,
                        bubbleViews = bubbleViews
                    )
                }

                when (val finalAttempt = attemptResult) {
                    is StreamAttemptResult.Completed -> {
                        var accumulatedText = finalAttempt.text
                        var currentFinishReason = finalAttempt.finishReason
                        var currentHandledTool = finalAttempt.handledToolCall
                        var continuationCount = 0
                        var nullReasonRetryCount = 0
                        var stopCutoffRetryCount = 0
                        var lastRoundAddedNonWs = accumulatedText.count { !it.isWhitespace() }

                        while (state.overlayTurnSequence == turnId &&
                            !state.isDismissing &&
                            PaiosModelHelper.extractToolCallJson(
                                accumulatedText,
                                allowTruncatedRepair = false
                            ) == null
                        ) {
                            val incompleteTool = PaiosModelHelper.looksLikeIncompleteToolCall(accumulatedText)
                            val shouldContinue = PaiosModelHelper.shouldContinuePartialResponse(
                                finishReason = currentFinishReason,
                                partialText = accumulatedText,
                                continuationCount = continuationCount,
                                lastRoundAddedChars = lastRoundAddedNonWs,
                                isNanoV4 = resolved.capabilities.isNanoV4,
                                nullReasonRetryCount = nullReasonRetryCount,
                                stopCutoffRetryCount = stopCutoffRetryCount,
                                isToolDraft = incompleteTool
                            )

                            if (!shouldContinue) break

                            val normFinishReason = PaiosModelHelper.normalizeFinishReason(currentFinishReason)
                                ?.uppercase(Locale.ROOT)
                            if (!incompleteTool) {
                                if (normFinishReason == null) {
                                    nullReasonRetryCount++
                                } else if (normFinishReason == "0" || normFinishReason == "STOP") {
                                    stopCutoffRetryCount++
                                }
                            }
                            continuationCount++
                            Log.i(
                                TAG,
                                "[OVERLAY AUTO-CONTINUE #$continuationCount] reason=$currentFinishReason nanoV4=${resolved.capabilities.isNanoV4} chars=${accumulatedText.length}"
                            )
                            withContext(Dispatchers.Main) {
                                if (state.overlayTurnSequence == turnId && !state.isDismissing) {
                                    getProgressBar()?.visibility = View.VISIBLE
                                }
                            }

                            val compactToolsSummary = if (!incompleteTool) {
                                PaiosModelHelper.extractCompactToolsSummary(meshToolsPrompt)
                            } else {
                                null
                            }
                            val contSpec = PaiosModelHelper.buildOverlayContinuationPrompt(
                                originalQuestion = userPrompt,
                                partialText = accumulatedText,
                                personaAnchor = personaSystemPrompt,
                                languageCode = if (shareLocale) appLang else null,
                                isJsonDraft = incompleteTool,
                                toolsSummary = compactToolsSummary
                            )
                            val contRequest = PaiosModelHelper.buildRequest(
                                prompt = contSpec.userPrompt,
                                instructions = contSpec.instructions,
                                image = null,
                                maxTokens = null,
                                temperature = temperatureValue,
                                enableThinking = false,
                                useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
                                useThinkingCapability = false,
                                candidateCount = 1,
                                sessionId = overlaySessionId
                            )
                            val contResult = executeInteractiveStreamAttempt(
                                resolved = resolved,
                                request = contRequest,
                                useThinking = false,
                                turnId = turnId,
                                aiBubbleView = aiBubbleView,
                                bubbleViews = bubbleViews,
                                prefixText = accumulatedText
                            )
                            when (contResult) {
                                is StreamAttemptResult.Completed -> {
                                    val prevNonWs = accumulatedText.count { !it.isWhitespace() }
                                    val stitched = PaiosModelHelper.stitchOverlayContinuation(
                                        accumulatedText,
                                        contResult.text
                                    )
                                    lastRoundAddedNonWs = stitched.count { !it.isWhitespace() } - prevNonWs
                                    accumulatedText = stitched
                                    currentFinishReason = contResult.finishReason
                                    currentHandledTool = contResult.handledToolCall
                                }
                                is StreamAttemptResult.Failed -> {
                                    Log.w(
                                        TAG,
                                        "[OVERLAY AUTO-CONTINUE #$continuationCount] failed: ${contResult.error.message}"
                                    )
                                    if (contResult.partialText.isNotBlank()) {
                                        accumulatedText = PaiosModelHelper.stitchOverlayContinuation(
                                            accumulatedText,
                                            contResult.partialText
                                        )
                                    }
                                    break
                                }
                            }
                        }

                        val outcome = handleCompletedInteractiveTurn(
                            streamedText = accumulatedText,
                            handledToolCall = currentHandledTool,
                            userPrompt = userPrompt,
                            personaSystemPrompt = personaSystemPrompt,
                            historySnapshot = historySnapshot,
                            userBitmapsSnapshot = userBitmapsSnapshot,
                            effectiveBitmaps = effectiveBitmaps,
                            aiBubbleView = aiBubbleView,
                            bubbleViews = bubbleViews,
                            temperatureValue = temperatureValue,
                            turnId = turnId,
                            submittedViaVoice = submittedViaVoice
                        )
                        val turnBitmap = state.activeSessionBitmaps.firstOrNull()
                        if (outcome.first && turnBitmap != null && state.overlayTurnSequence == turnId && !state.isDismissing) {
                            onSchedulePostTurnVisualSummary(turnBitmap, userPrompt, outcome.second, turnId)
                        }
                    }
                    is StreamAttemptResult.Failed -> {
                        val err = finalAttempt.error
                        val partial = finalAttempt.partialText
                        Log.e(TAG, "[STREAM ERROR] ${err.message}", err)
                        if (PaiosModelHelper.isPolicyCheckException(err)) {
                            // Ensure failed passive/session context cannot poison future turns
                            state.contextData = ""
                            if (!hasUserPhotos) {
                                state.activeSessionBitmaps.clear()
                            }
                        }
                        withContext(Dispatchers.Main) {
                            getProgressBar()?.visibility = View.GONE
                            bubbleViews.hideThought()
                            val errMsg = if (PaiosModelHelper.isPolicyCheckException(err)) {
                                translations.resolvePolicyCheckFallbackMessage()
                            } else {
                                err.message?.takeIf { it.isNotBlank() } ?: translations.resolveEmptyResponseFallback()
                            }
                            val errText = if (partial.isBlank()) errMsg else "$partial\n\n*$errMsg*"
                            aiBubbleView.text = bubbleRenderer.formatMarkdownToSpannable(errText)
                            if (state.activeTurnIdPendingTtlConsume == turnId) {
                                state.activeTurnIdPendingTtlConsume = -1L
                            }
                        }
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.e(TAG, "[STREAM INIT ERROR] ${e.message}", e)
                if (PaiosModelHelper.isPolicyCheckException(e)) {
                    state.contextData = ""
                    if (!hasUserPhotos) {
                        state.activeSessionBitmaps.clear()
                    }
                }
                withContext(Dispatchers.Main) {
                    getProgressBar()?.visibility = View.GONE
                    bubbleViews.hideThought()
                    val errMsg = if (PaiosModelHelper.isPolicyCheckException(e)) {
                        translations.resolvePolicyCheckFallbackMessage()
                    } else {
                        e.message?.takeIf { it.isNotBlank() } ?: translations.resolveEmptyResponseFallback()
                    }
                    aiBubbleView.text = bubbleRenderer.formatMarkdownToSpannable(errMsg)
                    if (state.activeTurnIdPendingTtlConsume == turnId) {
                        state.activeTurnIdPendingTtlConsume = -1L
                    }
                }
            } finally {
                withContext(Dispatchers.Main + NonCancellable) {
                    if (state.toolSynthesisJob?.isActive != true) {
                        onUpdateSendButtonUi(false)
                    }
                }
            }
        }
    }

    /** Finalizes a completed turn: dispatches tool calls, runs tool-free/empty fallbacks, or persists history and triggers TTS. */
    private suspend fun handleCompletedInteractiveTurn(
        streamedText: String,
        handledToolCall: Boolean,
        userPrompt: String,
        personaSystemPrompt: String,
        historySnapshot: String,
        userBitmapsSnapshot: List<Bitmap>,
        effectiveBitmaps: List<Bitmap>,
        aiBubbleView: TextView,
        bubbleViews: AiBubbleViews,
        temperatureValue: Float,
        turnId: Long,
        submittedViaVoice: Boolean = false
    ): Pair<Boolean, String> {
        val finalToolCall = PaiosModelHelper.extractToolCallJson(streamedText)?.toJsonObject()
        if (finalToolCall != null) {
            val tool = finalToolCall.optString("tool", "").trim()
                .ifEmpty { finalToolCall.optString("name", "").trim() }
                .ifEmpty { finalToolCall.optString("method", "").trim() }
            val app = finalToolCall.optString("app", "").trim().ifEmpty { "paios" }
            val args = finalToolCall.optJSONObject("args")
                ?: finalToolCall.optJSONObject("arguments")
                ?: finalToolCall.optJSONObject("parameters")
                ?: finalToolCall.optJSONObject("params")
                ?: JSONObject()
            val desc = bubbleRenderer.formatToolChipLabel(finalToolCall, streamedText)

            val toolCallMsg = JSONObject().apply {
                put("user", "Gemini")
                put("author", resolveOverlayAuthorLabel())
                put("message", streamedText)
                put("time", System.currentTimeMillis().toString())
            }

            val shouldProceed = withContext(Dispatchers.Main) {
                if (state.overlayTurnSequence != turnId || state.isDismissing) {
                    false
                } else {
                    state.sessionMessages.add(toolCallMsg)
                    bubbleViews.hideThought()
                    true
                }
            }
            if (!shouldProceed) {
                return Pair(false, "")
            }
            onLaunchToolSynthesis(
                userPrompt,
                aiBubbleView,
                tool,
                app,
                desc,
                args,
                personaSystemPrompt,
                turnId,
                submittedViaVoice
            )
            return Pair(false, "")
        }

        if (handledToolCall || PaiosModelHelper.looksLikeIncompleteToolCall(streamedText)) {
            Log.w(TAG, "[STREAM INCOMPLETE TOOL] Unparseable tool draft; running tool-free fallback attempt")
            val isScreenToolDraft = streamedText.contains(
                InternalToolsHelper.TOOL_INSPECT_SCREEN,
                ignoreCase = true
            )
            withContext(Dispatchers.Main) {
                bubbleRenderer.restoreAiBubbleStyle(bubbleViews)
                getProgressBar()?.visibility = View.VISIBLE
            }
            val fallbackOutcome = runToolFreeFallbackAttempt(
                userPrompt = userPrompt,
                personaSystemPrompt = personaSystemPrompt,
                historySnapshot = historySnapshot,
                userBitmapsSnapshot = userBitmapsSnapshot,
                aiBubbleView = aiBubbleView,
                bubbleViews = bubbleViews,
                temperatureValue = temperatureValue,
                turnId = turnId,
                submittedViaVoice = submittedViaVoice,
                emptyFallbackMessage = translations.trWithFallback(
                    "tool_fallback_invalid_request",
                    "The assistant could not complete a valid tool request for this query. Please try rephrasing or try again."
                ),
                forceOverrideOnError = true
            )
            withContext(Dispatchers.Main) {
                if (isScreenToolDraft) {
                    // Preserve pendingScreenBitmap across retries when inspect_screen failed to complete
                    if (state.activeTurnIdPendingTtlConsume == turnId) {
                        state.activeTurnIdPendingTtlConsume = -1L
                    }
                } else {
                    assistContextStore.consumePendingScreenTurnIfNeeded(turnId)
                }
            }
            return fallbackOutcome
        }

        val cleanStreamedText = PaiosModelHelper.trimTrailingIncompleteSentence(
            PaiosModelHelper.stripControlToolTags(
                PaiosModelHelper.stripLeadingAssistantLabel(streamedText)
            )
        )

        if (cleanStreamedText.isBlank()) {
            val emptyOutcome = runEmptyStreamFallback(
                userPrompt = userPrompt,
                personaSystemPrompt = personaSystemPrompt,
                historySnapshot = historySnapshot,
                userBitmapsSnapshot = userBitmapsSnapshot,
                aiBubbleView = aiBubbleView,
                bubbleViews = bubbleViews,
                temperatureValue = temperatureValue,
                turnId = turnId,
                submittedViaVoice = submittedViaVoice
            )
            withContext(Dispatchers.Main) {
                if (state.activeTurnIdPendingTtlConsume == turnId) {
                    state.activeTurnIdPendingTtlConsume = -1L
                }
            }
            return emptyOutcome
        }

        if (userBitmapsSnapshot.isNotEmpty()) {
            state.activeSessionBitmaps.clear()
            state.activeSessionBitmaps.addAll(userBitmapsSnapshot)
        }

        withContext(Dispatchers.Main) {
            if (state.overlayTurnSequence != turnId || state.isDismissing) return@withContext
            getProgressBar()?.visibility = View.GONE
            if (cleanStreamedText != streamedText) {
                aiBubbleView.text = bubbleRenderer.formatMarkdownToSpannable(cleanStreamedText)
            }
            state.conversationHistoryPrompt += "\nUser: $userPrompt\nAssistant: $cleanStreamedText\n"
            state.sessionChatTurns.add("user" to userPrompt)
            state.sessionChatTurns.add("assistant" to cleanStreamedText)
            state.lastResponseText = cleanStreamedText
            if (effectiveBitmaps.isNotEmpty() || state.activeSessionBitmaps.isNotEmpty()) {
                state.visualContextMemory = cleanStreamedText.take(1200)
            }
            val aiMsg = JSONObject().apply {
                put("user", "Gemini")
                put("author", resolveOverlayAuthorLabel())
                put("message", cleanStreamedText)
                put("time", System.currentTimeMillis().toString())
            }
            state.sessionMessages.add(aiMsg)
            speechController.bindCompletedBubbleSpeech(
                bubbleViews = bubbleViews,
                responseText = cleanStreamedText,
                autoSpeak = submittedViaVoice && state.overlayTurnSequence == turnId,
                turnId = turnId
            )
            assistContextStore.consumePendingScreenTurnIfNeeded(turnId)
        }
        val shouldSummarize = userBitmapsSnapshot.isNotEmpty() &&
            state.activeSessionBitmaps.isNotEmpty() &&
            state.overlayTurnSequence == turnId
        return Pair(shouldSummarize, if (shouldSummarize) cleanStreamedText else "")
    }

    private suspend fun runEmptyStreamFallback(
        userPrompt: String,
        personaSystemPrompt: String,
        historySnapshot: String,
        userBitmapsSnapshot: List<Bitmap>,
        aiBubbleView: TextView,
        bubbleViews: AiBubbleViews,
        temperatureValue: Float,
        turnId: Long,
        submittedViaVoice: Boolean = false
    ): Pair<Boolean, String> = runToolFreeFallbackAttempt(
        userPrompt = userPrompt,
        personaSystemPrompt = personaSystemPrompt,
        historySnapshot = historySnapshot,
        userBitmapsSnapshot = userBitmapsSnapshot,
        aiBubbleView = aiBubbleView,
        bubbleViews = bubbleViews,
        temperatureValue = temperatureValue,
        turnId = turnId,
        submittedViaVoice = submittedViaVoice,
        emptyFallbackMessage = translations.resolveEmptyResponseFallback(),
        forceOverrideOnError = false
    )

    /** Retries once without tool schemas (and with bare-prompt policy fallback + auto-continuation) when a tool draft or stream fails. */
    private suspend fun runToolFreeFallbackAttempt(
        userPrompt: String,
        personaSystemPrompt: String,
        historySnapshot: String,
        userBitmapsSnapshot: List<Bitmap>,
        aiBubbleView: TextView,
        bubbleViews: AiBubbleViews,
        temperatureValue: Float,
        turnId: Long,
        submittedViaVoice: Boolean = false,
        emptyFallbackMessage: String,
        forceOverrideOnError: Boolean
    ): Pair<Boolean, String> {
        val hasUserPhotos = userBitmapsSnapshot.isNotEmpty()
        withContext(Dispatchers.Main) {
            if (state.overlayTurnSequence == turnId && !state.isDismissing) {
                speechController.resetStreamingTtsForTurn(
                    turnId = turnId,
                    bubbleViews = bubbleViews,
                    enabled = submittedViaVoice && speechController.isSpeechAvailable
                )
            }
        }
        Log.w(TAG, "[TOOL-FREE FALLBACK] Retrying once without tool schemas (hasUserPhotos=$hasUserPhotos)")
        val retryInstructions = buildString {
            val boundedPersona = PaiosModelHelper.trimSystemInstructionToWordLimit(personaSystemPrompt)
            if (!boundedPersona.isNullOrBlank()) {
                append(boundedPersona)
            }
            if (isNotEmpty()) append("\n\n")
            append("## [GUIDELINES]\n")
            append(" - Reply directly without prepending \"PAIOS:\" or \"Assistant:\".")
            if (!hasUserPhotos && historySnapshot.isNotBlank()) {
                append("\n\n### [CHAT HISTORY]\n")
                append(historySnapshot.takeLast(1200))
            }
        }.takeIf { it.isNotBlank() }

        val retryPrompt = if (hasUserPhotos) {
            "[Image attached to this message]\nUser's request: $userPrompt"
        } else {
            "User's request: $userPrompt"
        }

        var retryText = ""
        var retryError: Throwable? = null
        var lastFinishReason: String? = null
        try {
            if (themeAndPrefs.isLocalGgufBackendActive()) {
                val ggufFallback = ggufStreamBridge.executeLocalGgufStreamAttempt(
                    systemBlock = retryInstructions.orEmpty(),
                    historyTurns = emptyList(),
                    userPrompt = userPrompt,
                    temperatureValue = temperatureValue,
                    turnId = turnId,
                    aiBubbleView = aiBubbleView,
                    bubbleViews = bubbleViews,
                    enableThinking = false,
                    allowToolDetection = false
                )
                when (ggufFallback) {
                    is StreamAttemptResult.Completed -> retryText = ggufFallback.text
                    is StreamAttemptResult.Failed -> {
                        retryText = ggufFallback.partialText
                        retryError = ggufFallback.error
                    }
                }
            } else {
                val resolved = getOverlayResolvedClient()
                val retryBitmaps = if (hasUserPhotos) userBitmapsSnapshot else emptyList()
                val retryRequest = PaiosModelHelper.buildRequest(
                    prompt = retryPrompt,
                    instructions = retryInstructions,
                    bitmaps = retryBitmaps,
                    maxTokens = null,
                    temperature = temperatureValue,
                    enableThinking = false,
                    useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
                    useThinkingCapability = false,
                    candidateCount = 1
                )
                PaiosModelHelper.inferenceMutex.withLock {
                    resolved.model.generateContentStream(retryRequest)
                        .onEach { chunk ->
                            val candidate = chunk.candidates.firstOrNull()
                            val piece = candidate?.text ?: ""
                            val chunkReason = PaiosModelHelper.normalizeFinishReason(candidate?.finishReason)
                            if (chunkReason != null) {
                                lastFinishReason = chunkReason
                            }
                            retryText += piece
                            val cleanPreview = PaiosModelHelper.stripControlToolTags(
                                PaiosModelHelper.stripLeadingAssistantLabel(retryText)
                            )
                            if (cleanPreview.isNotBlank()) {
                                val formatted = bubbleRenderer.formatMarkdownToSpannable(cleanPreview)
                                withContext(Dispatchers.Main) {
                                    aiBubbleView.text = formatted
                                    speechController.feedOverlayStreamingTts(turnId, bubbleViews, cleanPreview)
                                    onScrollToBottom()
                                }
                            }
                        }
                        .catch { e ->
                            if (e is CancellationException) throw e
                            retryError = e
                        }
                        .collect {}
                }

                if (retryError != null &&
                    retryText.isBlank() &&
                    PaiosModelHelper.isPolicyCheckException(retryError!!) &&
                    retryInstructions != null
                ) {
                    Log.w(TAG, "[POLICY FALLBACK RETRY] Tool-free fallback hit policy check; retrying bare prompt")
                    retryError = null
                    lastFinishReason = null
                    val bareRequest = PaiosModelHelper.buildRequest(
                        prompt = retryPrompt,
                        instructions = null,
                        bitmaps = retryBitmaps,
                        maxTokens = null,
                        temperature = temperatureValue,
                        enableThinking = false,
                        useNativeSystemInstruction = false,
                        useThinkingCapability = false,
                        candidateCount = 1
                    )
                    PaiosModelHelper.inferenceMutex.withLock {
                        resolved.model.generateContentStream(bareRequest)
                            .onEach { chunk ->
                                val candidate = chunk.candidates.firstOrNull()
                                val piece = candidate?.text ?: ""
                                val chunkReason = PaiosModelHelper.normalizeFinishReason(candidate?.finishReason)
                                if (chunkReason != null) {
                                    lastFinishReason = chunkReason
                                }
                                retryText += piece
                                val cleanPreview = PaiosModelHelper.stripControlToolTags(
                                    PaiosModelHelper.stripLeadingAssistantLabel(retryText)
                                )
                                if (cleanPreview.isNotBlank()) {
                                    val formatted = bubbleRenderer.formatMarkdownToSpannable(cleanPreview)
                                    withContext(Dispatchers.Main) {
                                        aiBubbleView.text = formatted
                                        speechController.feedOverlayStreamingTts(turnId, bubbleViews, cleanPreview)
                                        onScrollToBottom()
                                    }
                                }
                            }
                            .catch { e ->
                                if (e is CancellationException) throw e
                                retryError = e
                            }
                            .collect {}
                    }
                }

                retryText = PaiosModelHelper.stripControlToolTags(
                    PaiosModelHelper.stripLeadingAssistantLabel(retryText)
                )

                // Auto-continue truncated tool-free fallback responses (e.g. MAX_TOKENS or mid-clause STOP)
                var fallbackContinuationCount = 0
                var fallbackNullReasonRetries = 0
                var fallbackStopCutoffRetries = 0
                var fallbackLastAddedNonWs = retryText.count { !it.isWhitespace() }
                val fallbackLang = if (themeAndPrefs.isShareLocaleEnabled()) translations.tr("current_language") else null
                while (retryError == null &&
                    state.overlayTurnSequence == turnId &&
                    !state.isDismissing &&
                    PaiosModelHelper.shouldContinuePartialResponse(
                        finishReason = lastFinishReason,
                        partialText = retryText,
                        continuationCount = fallbackContinuationCount,
                        lastRoundAddedChars = fallbackLastAddedNonWs,
                        isNanoV4 = resolved.capabilities.isNanoV4,
                        nullReasonRetryCount = fallbackNullReasonRetries,
                        stopCutoffRetryCount = fallbackStopCutoffRetries
                    )
                ) {
                    val normReason = PaiosModelHelper.normalizeFinishReason(lastFinishReason)
                        ?.uppercase(Locale.ROOT)
                    if (normReason == null) {
                        fallbackNullReasonRetries++
                    } else if (normReason == "0" || normReason == "STOP") {
                        fallbackStopCutoffRetries++
                    }
                    fallbackContinuationCount++
                    Log.i(
                        TAG,
                        "[TOOL-FREE FALLBACK AUTO-CONTINUE #$fallbackContinuationCount] reason=$lastFinishReason chars=${retryText.length}"
                    )
                    withContext(Dispatchers.Main) {
                        if (state.overlayTurnSequence == turnId && !state.isDismissing) {
                            getProgressBar()?.visibility = View.VISIBLE
                        }
                    }
                    val contSpec = PaiosModelHelper.buildOverlayContinuationPrompt(
                        originalQuestion = userPrompt,
                        partialText = retryText,
                        personaAnchor = personaSystemPrompt,
                        languageCode = fallbackLang
                    )
                    val contRequest = PaiosModelHelper.buildRequest(
                        prompt = contSpec.userPrompt,
                        instructions = contSpec.instructions,
                        image = null,
                        maxTokens = null,
                        temperature = temperatureValue,
                        enableThinking = false,
                        useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
                        useThinkingCapability = false,
                        candidateCount = 1
                    )
                    var roundText = ""
                    var roundReason: String? = null
                    var roundError: Throwable? = null
                    PaiosModelHelper.inferenceMutex.withLock {
                        resolved.model.generateContentStream(contRequest)
                            .onEach { chunk ->
                                val candidate = chunk.candidates.firstOrNull()
                                val piece = candidate?.text ?: ""
                                val chunkReason = PaiosModelHelper.normalizeFinishReason(candidate?.finishReason)
                                if (chunkReason != null) {
                                    roundReason = chunkReason
                                }
                                roundText += piece
                                val stitchedPreview = PaiosModelHelper.stripControlToolTags(
                                    PaiosModelHelper.stripLeadingAssistantLabel(
                                        PaiosModelHelper.stitchOverlayContinuation(retryText, roundText)
                                    )
                                )
                                if (stitchedPreview.isNotBlank()) {
                                    val formatted = bubbleRenderer.formatMarkdownToSpannable(stitchedPreview)
                                    withContext(Dispatchers.Main) {
                                        if (state.overlayTurnSequence == turnId && !state.isDismissing) {
                                            aiBubbleView.text = formatted
                                            speechController.feedOverlayStreamingTts(turnId, bubbleViews, stitchedPreview)
                                            onScrollToBottom()
                                        }
                                    }
                                }
                            }
                            .catch { e ->
                                if (e is CancellationException) throw e
                                roundError = e
                            }
                            .collect {}
                    }

                    if (roundError != null) {
                        Log.w(TAG, "[TOOL-FREE FALLBACK AUTO-CONTINUE #$fallbackContinuationCount] failed: ${roundError?.message}")
                        if (roundText.isNotBlank()) {
                            retryText = PaiosModelHelper.stripControlToolTags(
                                PaiosModelHelper.stripLeadingAssistantLabel(
                                    PaiosModelHelper.stitchOverlayContinuation(retryText, roundText)
                                )
                            )
                        }
                        break
                    }
                    val prevNonWs = retryText.count { !it.isWhitespace() }
                    val stitched = PaiosModelHelper.stripControlToolTags(
                        PaiosModelHelper.stripLeadingAssistantLabel(
                            PaiosModelHelper.stitchOverlayContinuation(retryText, roundText)
                        )
                    )
                    fallbackLastAddedNonWs = stitched.count { !it.isWhitespace() } - prevNonWs
                    retryText = stitched
                    lastFinishReason = roundReason
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            retryError = e
        }

        val cleanRetryText = PaiosModelHelper.trimTrailingIncompleteSentence(
            PaiosModelHelper.stripControlToolTags(
                PaiosModelHelper.stripLeadingAssistantLabel(retryText)
            )
        )

        val finalError = retryError
        if (finalError != null) {
            Log.e(TAG, "[TOOL-FREE FALLBACK ERROR] ${finalError.message}", finalError)
            withContext(Dispatchers.Main) {
                getProgressBar()?.visibility = View.GONE
                val errMsg = if (forceOverrideOnError) {
                    emptyFallbackMessage
                } else if (PaiosModelHelper.isPolicyCheckException(finalError)) {
                    translations.resolvePolicyCheckFallbackMessage()
                } else {
                    finalError.message?.takeIf { it.isNotBlank() } ?: emptyFallbackMessage
                }
                val errText = if (cleanRetryText.isBlank() || forceOverrideOnError) errMsg else "$cleanRetryText\n\n*$errMsg*"
                aiBubbleView.text = bubbleRenderer.formatMarkdownToSpannable(errText)
            }
            return Pair(false, "")
        }

        if (hasUserPhotos && cleanRetryText.isNotBlank()) {
            state.activeSessionBitmaps.clear()
            state.activeSessionBitmaps.addAll(userBitmapsSnapshot)
        }

        withContext(Dispatchers.Main) {
            getProgressBar()?.visibility = View.GONE
            if (cleanRetryText.isNotBlank()) {
                aiBubbleView.text = bubbleRenderer.formatMarkdownToSpannable(cleanRetryText)
                state.conversationHistoryPrompt += "\nUser: $userPrompt\nAssistant: $cleanRetryText\n"
                state.sessionChatTurns.add("user" to userPrompt)
                state.sessionChatTurns.add("assistant" to cleanRetryText)
                state.lastResponseText = cleanRetryText
                if (hasUserPhotos) {
                    state.visualContextMemory = cleanRetryText.take(1200)
                }
                val aiMsg = JSONObject().apply {
                    put("user", "Gemini")
                    put("author", resolveOverlayAuthorLabel())
                    put("message", cleanRetryText)
                    put("time", System.currentTimeMillis().toString())
                }
                if (state.overlayTurnSequence == turnId && !state.isDismissing) {
                    state.sessionMessages.add(aiMsg)
                }
                speechController.bindCompletedBubbleSpeech(
                    bubbleViews = bubbleViews,
                    responseText = cleanRetryText,
                    autoSpeak = submittedViaVoice && state.overlayTurnSequence == turnId,
                    turnId = turnId
                )
            } else {
                aiBubbleView.text = bubbleRenderer.formatMarkdownToSpannable(emptyFallbackMessage)
            }
            onScrollToBottom()
        }
        val turnBitmap = state.activeSessionBitmaps.firstOrNull()
        val shouldSummarize = hasUserPhotos &&
            cleanRetryText.isNotBlank() &&
            turnBitmap != null &&
            state.overlayTurnSequence == turnId &&
            !state.isDismissing
        return Pair(shouldSummarize, if (shouldSummarize) cleanRetryText else "")
    }
}
