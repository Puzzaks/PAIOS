package page.puzzak.geminilocal

import android.content.Context
import android.graphics.Bitmap
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.common.FunctionCall
import com.google.mlkit.genai.prompt.GenerateContentRequest
import com.google.mlkit.genai.prompt.GenerativeModel
import com.google.mlkit.genai.prompt.PromptPrefix
import java.io.InputStream
import kotlinx.coroutines.sync.Mutex
import org.json.JSONObject
import page.puzzak.geminilocal.model.PaiosBitmapDecoder
import page.puzzak.geminilocal.model.PaiosContinuationStitcher
import page.puzzak.geminilocal.model.PaiosErrorClassifier
import page.puzzak.geminilocal.model.PaiosLenientJsonParser
import page.puzzak.geminilocal.model.PaiosModelConfig
import page.puzzak.geminilocal.model.PaiosRequestBuilder
import page.puzzak.geminilocal.model.PaiosToolCallExtractor

/**
 * Shared AICore / MLKit GenAI Prompt facade for PAIOS.
 *
 * Delegates to cohesive modules under `page.puzzak.geminilocal.model` while
 * preserving 100% backwards-compatible constants, data classes, and methods
 * for callers in `page.puzzak.geminilocal`.
 */
object PaiosModelHelper {
    const val STAGE_STABLE = PaiosModelConfig.STAGE_STABLE
    const val STAGE_PREVIEW = PaiosModelConfig.STAGE_PREVIEW
    const val PREF_FAST = PaiosModelConfig.PREF_FAST
    const val PREF_FULL = PaiosModelConfig.PREF_FULL
    const val MAX_SYSTEM_INSTRUCTION_WORDS = PaiosRequestBuilder.MAX_SYSTEM_INSTRUCTION_WORDS
    const val DEFAULT_MAX_OUTPUT_TOKENS = PaiosRequestBuilder.DEFAULT_MAX_OUTPUT_TOKENS
    const val MAX_OVERLAY_CONTINUATIONS = PaiosContinuationStitcher.MAX_OVERLAY_CONTINUATIONS
    const val MAX_TOOL_JSON_CONTINUATIONS = PaiosContinuationStitcher.MAX_TOOL_JSON_CONTINUATIONS
    const val MAX_OVERLAY_ACCUMULATED_CHARS = PaiosContinuationStitcher.MAX_OVERLAY_ACCUMULATED_CHARS
    const val MAX_CONTINUATION_TAIL_CHARS = PaiosContinuationStitcher.MAX_CONTINUATION_TAIL_CHARS
    const val MAX_CONTINUATION_OVERLAP_CHARS = PaiosContinuationStitcher.MAX_CONTINUATION_OVERLAP_CHARS
    const val MID_WORD_BACKOFF_MAX_CHARS = PaiosContinuationStitcher.MID_WORD_BACKOFF_MAX_CHARS
    const val SCREEN_CONTEXT_TTL_TURNS = PaiosRequestBuilder.SCREEN_CONTEXT_TTL_TURNS
    const val MAX_STOP_CUTOFF_RETRIES = PaiosContinuationStitcher.MAX_STOP_CUTOFF_RETRIES
    const val MAX_STOP_CUTOFF_RESCUE_CHARS = PaiosContinuationStitcher.MAX_STOP_CUTOFF_RESCUE_CHARS
    const val MAX_SAFE_IMAGE_DIMENSION = PaiosBitmapDecoder.MAX_SAFE_IMAGE_DIMENSION

    val inferenceMutex = Mutex()

    @Volatile
    var overlayActiveFlag: Boolean = false

    /** Pixel-space crop rectangle computed from display insets. */
    data class CropRect(
        val left: Int,
        val top: Int,
        val width: Int,
        val height: Int
    )

    /** Probed feature flags and token limits for an `AVAILABLE` AICore [GenerativeModel]. */
    data class ModelCapabilities(
        val baseModelName: String,
        val availableFeatures: List<Int>,
        val isSystemPromptAvailable: Boolean,
        val isThinkingModeAvailable: Boolean,
        val isCachingAvailable: Boolean,
        val tokenLimit: Int,
        val isNanoV4: Boolean,
        val isStructuredOutputAvailable: Boolean = false,
        val isFunctionCallingAvailable: Boolean = false
    )

    /** Resolved AICore [GenerativeModel] paired with requested vs active variant metadata and capabilities. */
    data class ResolvedModelClient(
        val model: GenerativeModel,
        val requestedStage: String,
        val requestedPreference: String,
        val activeStage: String,
        val activePreference: String,
        val fellBackToStable: Boolean,
        val statusCode: Int,
        val capabilities: ModelCapabilities
    )

    /** Serializable status record for a single `(releaseStage, preference)` Gemini Nano variant. */
    data class ModelVariantInfo(
        val releaseStage: String,
        val preference: String,
        val statusCode: Int,
        val status: String,
        val available: Boolean,
        val baseModelName: String?,
        val isActive: Boolean
    ) {
        val isUnavailable: Boolean get() = statusCode == FeatureStatus.UNAVAILABLE

        fun toMap(): Map<String, Any?> = mapOf(
            "releaseStage" to releaseStage,
            "preference" to preference,
            "statusCode" to statusCode,
            "status" to status,
            "available" to available,
            "baseModelName" to baseModelName,
            "isActive" to isActive
        )
    }

    /** Availability matrix across all four `(stable|preview) x (full|fast)` AICore combinations. */
    data class ComboStatuses(
        val stableFullStatus: Int,
        val stableFastStatus: Int,
        val previewFullStatus: Int,
        val previewFastStatus: Int,
        val stableFullBaseModelName: String? = null,
        val stableFastBaseModelName: String? = null,
        val previewFullBaseModelName: String? = null,
        val previewFastBaseModelName: String? = null
    ) {
        val stableFullAvailable: Boolean get() = stableFullStatus != FeatureStatus.UNAVAILABLE
        val stableFastAvailable: Boolean get() = stableFastStatus != FeatureStatus.UNAVAILABLE
        val previewFullAvailable: Boolean get() = previewFullStatus != FeatureStatus.UNAVAILABLE
        val previewFastAvailable: Boolean get() = previewFastStatus != FeatureStatus.UNAVAILABLE
        val previewAvailable: Boolean get() = previewFullAvailable || previewFastAvailable
        val hasAnySupportedModel: Boolean
            get() = stableFullAvailable || stableFastAvailable || previewFullAvailable || previewFastAvailable
        val hasAnyAvailableModel: Boolean
            get() = stableFullStatus == FeatureStatus.AVAILABLE ||
                stableFastStatus == FeatureStatus.AVAILABLE ||
                previewFullStatus == FeatureStatus.AVAILABLE ||
                previewFastStatus == FeatureStatus.AVAILABLE

        fun isFastAvailableFor(stage: String): Boolean =
            if (normalizeReleaseStage(stage) == STAGE_PREVIEW) previewFastAvailable else stableFastAvailable

        fun statusCodeFor(stage: String, preference: String): Int {
            val normStage = normalizeReleaseStage(stage)
            val normPref = normalizePreference(preference)
            return when {
                normStage == STAGE_STABLE && normPref == PREF_FULL -> stableFullStatus
                normStage == STAGE_STABLE && normPref == PREF_FAST -> stableFastStatus
                normStage == STAGE_PREVIEW && normPref == PREF_FULL -> previewFullStatus
                else -> previewFastStatus
            }
        }

        fun baseModelNameFor(stage: String, preference: String): String? {
            val normStage = normalizeReleaseStage(stage)
            val normPref = normalizePreference(preference)
            val raw = when {
                normStage == STAGE_STABLE && normPref == PREF_FULL -> stableFullBaseModelName
                normStage == STAGE_STABLE && normPref == PREF_FAST -> stableFastBaseModelName
                normStage == STAGE_PREVIEW && normPref == PREF_FULL -> previewFullBaseModelName
                else -> previewFastBaseModelName
            }
            return sanitizeBaseModelName(raw)
        }

        fun toVariantList(
            activeStage: String? = null,
            activePreference: String? = null,
            activeBaseModelName: String? = null
        ): List<ModelVariantInfo> {
            val normActiveStage = activeStage?.let { normalizeReleaseStage(it) }
            val normActivePref = activePreference?.let { normalizePreference(it) }
            val cleanActiveName = sanitizeBaseModelName(activeBaseModelName)
            val combos = listOf(
                STAGE_STABLE to PREF_FULL,
                STAGE_STABLE to PREF_FAST,
                STAGE_PREVIEW to PREF_FULL,
                STAGE_PREVIEW to PREF_FAST
            )
            return combos.map { (stage, pref) ->
                val isActive = normActiveStage == stage && normActivePref == pref
                val code = statusCodeFor(stage, pref)
                val name = if (isActive && cleanActiveName != null) {
                    cleanActiveName
                } else {
                    baseModelNameFor(stage, pref)
                }
                ModelVariantInfo(
                    releaseStage = stage,
                    preference = pref,
                    statusCode = code,
                    status = statusCodeToString(code),
                    available = code == FeatureStatus.AVAILABLE,
                    baseModelName = name,
                    isActive = isActive
                )
            }
        }
    }

    /** Result of advancing the overlay screen-context TTL counter by one turn. */
    data class ScreenContextTurnState(
        val available: Boolean,
        val nextTurnsRemaining: Int,
        val shouldExpire: Boolean
    )

    /** System/user prompt pair produced for an overlay auto-continuation round. */
    data class ContinuationPrompt(
        val instructions: String?,
        val userPrompt: String
    )

    /** Normalized tool invocation extracted from model output (JSON, control tags, or native FunctionCall). */
    data class ParsedToolCall(
        val tool: String,
        val app: String,
        val description: String,
        val args: Map<String, Any?>,
        val raw: Map<String, Any?>
    ) {
        fun toJsonObject(): JSONObject = mapToJsonObject(raw)
    }

    // --- Model Config & Capabilities ---

    fun normalizeReleaseStage(raw: String?): String =
        PaiosModelConfig.normalizeReleaseStage(raw)

    fun normalizePreference(raw: String?): String =
        PaiosModelConfig.normalizePreference(raw)

    fun hasModelReleaseStagePref(context: Context): Boolean =
        PaiosModelConfig.hasModelReleaseStagePref(context)

    fun getModelReleaseStage(context: Context): String =
        PaiosModelConfig.getModelReleaseStage(context)

    fun hasModelPreferencePref(context: Context): Boolean =
        PaiosModelConfig.hasModelPreferencePref(context)

    fun getModelPreference(context: Context): String =
        PaiosModelConfig.getModelPreference(context)

    fun hasEnableThinkingPref(context: Context): Boolean =
        PaiosModelConfig.hasEnableThinkingPref(context)

    fun getEnableThinking(context: Context, defaultValue: Boolean = false): Boolean =
        PaiosModelConfig.getEnableThinking(context, defaultValue)

    fun statusCodeToString(statusCode: Int): String =
        PaiosModelConfig.statusCodeToString(statusCode)

    fun sanitizeBaseModelName(raw: String?): String? =
        PaiosModelConfig.sanitizeBaseModelName(raw)

    fun formatNanoAuthor(
        baseModelName: String?,
        isNanoV4: Boolean = false
    ): String = PaiosModelConfig.formatNanoAuthor(baseModelName, isNanoV4)

    fun buildClient(releaseStage: String, preference: String): GenerativeModel =
        PaiosModelConfig.buildClient(releaseStage, preference)

    suspend fun probeCapabilities(model: GenerativeModel, statusCode: Int): ModelCapabilities =
        PaiosModelConfig.probeCapabilities(model, statusCode)

    suspend fun probeComboStatus(releaseStage: String, preference: String): Int =
        PaiosModelConfig.probeComboStatus(releaseStage, preference)

    suspend fun probeAllComboStatuses(
        activeResolved: ResolvedModelClient? = null
    ): ComboStatuses = PaiosModelConfig.probeAllComboStatuses(activeResolved)

    suspend fun resolveClient(
        requestedStage: String,
        requestedPreference: String,
        allowDownloadable: Boolean = true
    ): ResolvedModelClient = PaiosModelConfig.resolveClient(
        requestedStage = requestedStage,
        requestedPreference = requestedPreference,
        allowDownloadable = allowDownloadable
    )

    // --- Request & Prompt Assembly ---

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
    ): GenerateContentRequest = PaiosRequestBuilder.buildRequest(
        prompt = prompt,
        instructions = instructions,
        image = image,
        maxTokens = maxTokens,
        temperature = temperature,
        enableThinking = enableThinking,
        useNativeSystemInstruction = useNativeSystemInstruction,
        useThinkingCapability = useThinkingCapability,
        candidateCount = candidateCount,
        bitmaps = bitmaps,
        topK = topK,
        seed = seed,
        promptPrefix = promptPrefix,
        sessionId = sessionId
    )

    fun countEstimatedTokens(text: String): Int =
        PaiosRequestBuilder.countEstimatedTokens(text)

    fun trimSystemInstructionToWordLimit(
        instructions: String?,
        maxWords: Int = MAX_SYSTEM_INSTRUCTION_WORDS
    ): String? = PaiosRequestBuilder.trimSystemInstructionToWordLimit(instructions, maxWords)

    fun splitSystemInstructionForNativePrompt(
        rawInstructions: String,
        maxWords: Int = MAX_SYSTEM_INSTRUCTION_WORDS
    ): Pair<String, String> = PaiosRequestBuilder.splitSystemInstructionForNativePrompt(rawInstructions, maxWords)

    fun isPureGreetingOrSmallTalk(prompt: String): Boolean =
        PaiosRequestBuilder.isPureGreetingOrSmallTalk(prompt)

    fun consumeScreenContextTurn(
        turnsRemaining: Int,
        hasContent: Boolean
    ): ScreenContextTurnState = PaiosRequestBuilder.consumeScreenContextTurn(turnsRemaining, hasContent)

    // --- Bitmap Decoding & Cropping ---

    fun computeSampleSize(outWidth: Int, outHeight: Int, maxDim: Int): Int =
        PaiosBitmapDecoder.computeSampleSize(outWidth, outHeight, maxDim)

    fun decodeSampledBitmapFromStream(
        openStream: () -> InputStream?,
        maxDim: Int = 768,
        downsample: Boolean = true
    ): Bitmap? = PaiosBitmapDecoder.decodeSampledBitmapFromStream(openStream, maxDim, downsample)

    fun decodeSampledBitmapFromBytes(
        bytes: ByteArray,
        maxDim: Int = 768,
        downsample: Boolean = true
    ): Bitmap? = PaiosBitmapDecoder.decodeSampledBitmapFromBytes(bytes, maxDim, downsample)

    fun decodeSampledBitmapFromFile(
        path: String,
        maxDim: Int = 768,
        downsample: Boolean = true
    ): Bitmap? = PaiosBitmapDecoder.decodeSampledBitmapFromFile(path, maxDim, downsample)

    fun computeInsetCropRect(
        bitmapWidth: Int,
        bitmapHeight: Int,
        insetLeft: Int,
        insetTop: Int,
        insetRight: Int,
        insetBottom: Int,
        boundsWidth: Int = bitmapWidth,
        boundsHeight: Int = bitmapHeight,
        minRemainingPx: Int = 64
    ): CropRect? = PaiosBitmapDecoder.computeInsetCropRect(
        bitmapWidth = bitmapWidth,
        bitmapHeight = bitmapHeight,
        insetLeft = insetLeft,
        insetTop = insetTop,
        insetRight = insetRight,
        insetBottom = insetBottom,
        boundsWidth = boundsWidth,
        boundsHeight = boundsHeight,
        minRemainingPx = minRemainingPx
    )

    // --- Error Classification ---

    fun isBusyException(e: Throwable): Boolean =
        PaiosErrorClassifier.isBusyException(e)

    fun extractRetryDelayMs(e: Throwable): Long? =
        PaiosErrorClassifier.extractRetryDelayMs(e)

    fun extractGenAiErrorDetails(e: Throwable): Map<String, Any?> =
        PaiosErrorClassifier.extractGenAiErrorDetails(e)

    fun isPolicyCheckException(e: Throwable): Boolean =
        PaiosErrorClassifier.isPolicyCheckException(e)

    // --- Continuation Stitching & Heuristics ---

    fun normalizeFinishReason(raw: Any?): String? =
        PaiosContinuationStitcher.normalizeFinishReason(raw)

    fun isTruncationHeuristic(text: String, finishReasonRaw: Any? = null): Boolean =
        PaiosContinuationStitcher.isTruncationHeuristic(text, finishReasonRaw)

    fun trimTrailingIncompleteSentence(text: String): String =
        PaiosContinuationStitcher.trimTrailingIncompleteSentence(text)

    fun hasContinuationStutter(text: String): Boolean =
        PaiosContinuationStitcher.hasContinuationStutter(text)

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
    ): Boolean = PaiosContinuationStitcher.shouldContinuePartialResponse(
        finishReason = finishReason,
        partialText = partialText,
        continuationCount = continuationCount,
        lastRoundAddedChars = lastRoundAddedChars,
        isNanoV4 = isNanoV4,
        maxContinuations = maxContinuations,
        maxAccumulatedChars = maxAccumulatedChars,
        nullReasonRetryCount = nullReasonRetryCount,
        stopCutoffRetryCount = stopCutoffRetryCount,
        isToolDraft = isToolDraft
    )

    fun boundTailAtBoundary(text: String, maxChars: Int = MAX_CONTINUATION_TAIL_CHARS): String =
        PaiosContinuationStitcher.boundTailAtBoundary(text, maxChars)

    fun stripLeadingContinuationEllipsis(text: String): String =
        PaiosContinuationStitcher.stripLeadingContinuationEllipsis(text)

    fun stripLeadingAssistantLabel(text: String): String =
        PaiosContinuationStitcher.stripLeadingAssistantLabel(text)

    internal fun isDefaultPaiosSelfIntroPersona(persona: String): Boolean =
        PaiosContinuationStitcher.isDefaultPaiosSelfIntroPersona(persona)

    fun extractCompactToolsSummary(meshToolsPrompt: String, maxChars: Int = 550): String? =
        PaiosContinuationStitcher.extractCompactToolsSummary(meshToolsPrompt, maxChars)

    fun buildOverlayContinuationPrompt(
        originalQuestion: String,
        partialText: String,
        personaAnchor: String? = null,
        languageCode: String? = null,
        maxTailChars: Int = MAX_CONTINUATION_TAIL_CHARS,
        isJsonDraft: Boolean = false,
        maxQuestionChars: Int = 220,
        toolsSummary: String? = null
    ): ContinuationPrompt = PaiosContinuationStitcher.buildOverlayContinuationPrompt(
        originalQuestion = originalQuestion,
        partialText = partialText,
        personaAnchor = personaAnchor,
        languageCode = languageCode,
        maxTailChars = maxTailChars,
        isJsonDraft = isJsonDraft,
        maxQuestionChars = maxQuestionChars,
        toolsSummary = toolsSummary
    )

    fun stitchOverlayContinuation(existing: String, incoming: String): String =
        PaiosContinuationStitcher.stitchOverlayContinuation(existing, incoming)

    // --- Tool-Call Extraction & Native FunctionCall ---

    fun functionCallToJsonObject(functionCall: FunctionCall): JSONObject =
        PaiosToolCallExtractor.functionCallToJsonObject(functionCall)

    fun stripControlToolTags(text: String): String =
        PaiosToolCallExtractor.stripControlToolTags(text)

    fun looksLikeIncompleteToolCall(text: String): Boolean =
        PaiosToolCallExtractor.looksLikeIncompleteToolCall(text)

    fun extractToolCallJson(text: String, allowTruncatedRepair: Boolean = true): ParsedToolCall? =
        PaiosToolCallExtractor.extractToolCallJson(text, allowTruncatedRepair)

    fun repairTruncatedToolJson(text: String): ParsedToolCall? =
        PaiosToolCallExtractor.repairTruncatedToolJson(text)

    fun scanBalancedToolObjects(source: String): ParsedToolCall? =
        PaiosToolCallExtractor.scanBalancedToolObjects(source)

    fun tryParseToolObject(candidate: String): ParsedToolCall? =
        PaiosToolCallExtractor.tryParseToolObject(candidate)

    fun isToolCallObject(obj: Map<String, Any?>): Boolean =
        PaiosToolCallExtractor.isToolCallObject(obj)

    // --- Lenient JSON Parser & Serialization ---

    fun findMatchingBrace(source: String, start: Int): Int =
        PaiosLenientJsonParser.findMatchingBrace(source, start)

    fun sanitizeJsonLikeString(raw: String, convertSingleQuotes: Boolean = false): String =
        PaiosLenientJsonParser.sanitizeJsonLikeString(raw, convertSingleQuotes)

    fun mapToJsonObject(map: Map<String, Any?>): JSONObject =
        PaiosLenientJsonParser.mapToJsonObject(map)
}
