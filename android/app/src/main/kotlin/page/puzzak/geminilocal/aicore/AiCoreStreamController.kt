@file:OptIn(com.google.mlkit.genai.common.ExperimentalGenAiApi::class)

package page.puzzak.geminilocal.aicore

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.util.Log
import com.google.mlkit.genai.common.FunctionCall
import com.google.mlkit.genai.common.GenAiException
import com.google.mlkit.genai.common.StreamingCallback
import com.google.mlkit.genai.prompt.GenerateContentRequest
import com.google.mlkit.genai.prompt.GenerateContentResponse
import com.google.mlkit.genai.prompt.PromptPrefix
import io.flutter.plugin.common.EventChannel
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.onCompletion
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.flow.transform
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import page.puzzak.geminilocal.PaiosModelHelper

/**
 * Coordinates single-shot, streaming, and internal-helper Gemini Nano inference requests over
 * AICore and bridges events to Flutter's [EventChannel]. Serializes model calls via
 * [PaiosModelHelper.inferenceMutex], enforces single-active-stream cancellation, and always
 * recycles decoded vision [Bitmap] instances in `finally` blocks.
 */
internal class AiCoreStreamController(
    private val contextProvider: () -> Context,
    private val coroutineScope: CoroutineScope,
    private val resolveRequestedStage: (String?) -> String,
    private val resolveRequestedPreference: (String?) -> String,
    private val resolveRequestedEnableThinking: (Boolean?) -> Boolean,
    private val getInstructions: () -> String?,
    private val ensureClient: suspend (stage: String, preference: String, allowDownloadable: Boolean, forceRefresh: Boolean) -> PaiosModelHelper.ResolvedModelClient
) {
    companion object {
        private const val TAG = "FlutterLocalAi"
        private const val MAX_DOWNSAMPLE_DIMENSION = 768
        private const val MAX_SESSION_ID_LENGTH = 128
        private val SESSION_ID_DISALLOWED_CHARS_REGEX = Regex("[^a-zA-Z0-9_.-]")
    }

    val activeGenerationCount = AtomicInteger(0)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var activeStreamJob: Job? = null
    @Volatile
    private var activeStreamSink: EventChannel.EventSink? = null

    /** Dispatches Flutter EventChannel subscriptions for `generateText` and `generateTextStream`. */
    fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        if (events == null) return

        val args = arguments as? Map<*, *>
        val method = args?.get("method") as? String
        val payload = args?.get("payload") as? Map<*, *>

        if (method == null || payload == null) {
            events.error("INVALID_ARGS", "Missing 'method' or 'payload' in EventChannel arguments", null)
            return
        }

        when (method) {
            "generateText" -> handleGenerateText(payload, events)
            "generateTextStream" -> handleGenerateTextStream(payload, events)
            else -> events.error("UNKNOWN_METHOD", "Unknown method '$method' for EventChannel", null)
        }
    }

    fun onCancel(arguments: Any?) {
        cancelActiveStream(emitTerminalEvent = false)
    }

    private fun emitCancelledAndClose(sink: EventChannel.EventSink) {
        val emit = Runnable {
            runCatching {
                sink.success(
                    mapOf(
                        "status" to "Done",
                        "response" to null,
                        "error" to null,
                        "reason" to "CANCELLED"
                    )
                )
            }
            runCatching { sink.endOfStream() }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            emit.run()
        } else {
            mainHandler.post(emit)
        }
    }

    /** Cancels the active generation job and optionally delivers a terminal `CANCELLED` event on the main thread. */
    fun cancelActiveStream(emitTerminalEvent: Boolean = true) {
        val previousSink = activeStreamSink
        activeStreamSink = null
        val previousJob = activeStreamJob
        activeStreamJob = null
        previousJob?.cancel()
        if (emitTerminalEvent && previousSink != null) {
            emitCancelledAndClose(previousSink)
        }
    }

    /** Decodes an optional path/URI, raw bytes, or base64 image into a downsampled [Bitmap] for vision prompts. */
    private fun prepareBitmap(
        imageBytes: ByteArray?,
        imagePath: String?,
        imageBase64: String?,
        downsample: Boolean
    ): Bitmap? {
        val hasImageInput = !imagePath.isNullOrBlank() ||
            (imageBytes != null && imageBytes.isNotEmpty()) ||
            !imageBase64.isNullOrBlank()
        if (!hasImageInput) return null

        val decodedBitmap = try {
            when {
                !imagePath.isNullOrBlank() -> {
                    if (imagePath.startsWith("content://") || imagePath.startsWith("file://")) {
                        val parsedUri = Uri.parse(imagePath)
                        val ctx = contextProvider()
                        PaiosModelHelper.decodeSampledBitmapFromStream(
                            openStream = { ctx.contentResolver.openInputStream(parsedUri) },
                            maxDim = MAX_DOWNSAMPLE_DIMENSION,
                            downsample = downsample
                        )
                    } else {
                        val file = File(imagePath)
                        if (file.exists()) {
                            PaiosModelHelper.decodeSampledBitmapFromFile(
                                path = file.absolutePath,
                                maxDim = MAX_DOWNSAMPLE_DIMENSION,
                                downsample = downsample
                            )
                        } else {
                            throw IllegalArgumentException("Attached image file not found")
                        }
                    }
                }
                imageBytes != null && imageBytes.isNotEmpty() -> {
                    PaiosModelHelper.decodeSampledBitmapFromBytes(
                        bytes = imageBytes,
                        maxDim = MAX_DOWNSAMPLE_DIMENSION,
                        downsample = downsample
                    )
                }
                !imageBase64.isNullOrBlank() -> {
                    val cleanBase64 = imageBase64.substringAfter("base64,", imageBase64).trim()
                    val decoded = Base64.decode(cleanBase64, Base64.DEFAULT)
                    PaiosModelHelper.decodeSampledBitmapFromBytes(
                        bytes = decoded,
                        maxDim = MAX_DOWNSAMPLE_DIMENSION,
                        downsample = downsample
                    )
                }
                else -> null
            }
        } catch (e: CancellationException) {
            throw e
        } catch (t: Throwable) {
            Log.e(TAG, "Error decoding bitmap for vision inference: ${t.javaClass.simpleName} - ${t.message}", t)
            val reason = if (t is OutOfMemoryError) {
                "out of memory while decoding image"
            } else {
                t.message ?: t.javaClass.simpleName
            }
            throw IllegalArgumentException("Failed to decode attached image: $reason", t)
        }

        return decodedBitmap
            ?: throw IllegalArgumentException("Failed to decode attached image: unsupported or corrupted image data")
    }

    /** Launches a non-streaming AICore generation job and delivers `Loading` then `Done`/`Error` over [events]. */
    private fun handleGenerateText(payload: Map<*, *>, events: EventChannel.EventSink) {
        val prompt = payload["prompt"] as? String
        if (prompt == null) {
            events.error("INVALID_ARG", "Prompt is required", null)
            return
        }
        val configMap = payload["config"] as? Map<*, *>
        val imageBytes = payload["imageBytes"] as? ByteArray
        val imagePath = payload["imagePath"] as? String
        val imageBase64 = payload["imageBase64"] as? String
        val downsample = (payload["downsample"] as? Boolean) ?: true
        val stage = resolveRequestedStage(
            (payload["releaseStage"] as? String) ?: (configMap?.get("releaseStage") as? String)
        )
        val preference = resolveRequestedPreference(
            (payload["preference"] as? String) ?: (configMap?.get("preference") as? String)
        )
        val enableThinking = resolveRequestedEnableThinking(
            (payload["enableThinking"] as? Boolean) ?: (configMap?.get("enableThinking") as? Boolean)
        )
        val callInstructions = (payload["instructions"] as? String) ?: getInstructions()
        val topKValue = (payload["topK"] as? Number)?.toInt() ?: (configMap?.get("topK") as? Number)?.toInt()
        val seedValue = (payload["seed"] as? Number)?.toInt() ?: (configMap?.get("seed") as? Number)?.toInt()
        val sessionIdValue = ((payload["sessionId"] as? String) ?: (configMap?.get("sessionId") as? String))
            ?.trim()
            ?.takeIf { it.isNotEmpty() }

        cancelActiveStream(emitTerminalEvent = true)
        activeStreamSink = events
        activeStreamJob = coroutineScope.launch {
            try {
                withContext(Dispatchers.Main) {
                    if (isActive) {
                        events.success(mapOf("status" to "Loading", "response" to null, "error" to null))
                    }
                }
                val response = generateTextAsync(
                    prompt = prompt,
                    configMap = configMap,
                    imageBytes = imageBytes,
                    imagePath = imagePath,
                    imageBase64 = imageBase64,
                    downsample = downsample,
                    releaseStage = stage,
                    preference = preference,
                    enableThinking = enableThinking,
                    overrideInstructions = callInstructions,
                    topK = topKValue,
                    seed = seedValue,
                    sessionId = sessionIdValue
                )
                withContext(Dispatchers.Main) {
                    if (isActive) {
                        if (activeStreamSink === events) activeStreamSink = null
                        events.success(
                            mapOf(
                                "status" to "Done",
                                "response" to response,
                                "error" to null,
                                "reason" to response["reason"]
                            )
                        )
                        events.endOfStream()
                    }
                }
            } catch (e: CancellationException) {
                if (activeStreamSink === events) {
                    activeStreamSink = null
                    emitCancelledAndClose(events)
                }
                throw e
            } catch (e: Exception) {
                withContext(Dispatchers.Main) {
                    if (activeStreamSink === events) activeStreamSink = null
                    events.success(mapOf("status" to "Error", "response" to null, "error" to e.message))
                    events.endOfStream()
                }
            }
        }
    }

    /** Launches a streaming AICore generation flow, forwarding incremental text/thought chunks over [events]. */
    private fun handleGenerateTextStream(payload: Map<*, *>, events: EventChannel.EventSink) {
        val prompt = payload["prompt"] as? String
        if (prompt == null) {
            events.error("INVALID_ARG", "Prompt is required for streaming", null)
            return
        }
        val configMap = payload["config"] as? Map<*, *>
        val imageBytes = payload["imageBytes"] as? ByteArray
        val imagePath = payload["imagePath"] as? String
        val imageBase64 = payload["imageBase64"] as? String
        val downsample = (payload["downsample"] as? Boolean) ?: true
        val stage = resolveRequestedStage(
            (payload["releaseStage"] as? String) ?: (configMap?.get("releaseStage") as? String)
        )
        val preference = resolveRequestedPreference(
            (payload["preference"] as? String) ?: (configMap?.get("preference") as? String)
        )
        val enableThinking = resolveRequestedEnableThinking(
            (payload["enableThinking"] as? Boolean) ?: (configMap?.get("enableThinking") as? Boolean)
        )
        val callInstructions = (payload["instructions"] as? String) ?: getInstructions()
        val topKValue = (payload["topK"] as? Number)?.toInt() ?: (configMap?.get("topK") as? Number)?.toInt()
        val seedValue = (payload["seed"] as? Number)?.toInt() ?: (configMap?.get("seed") as? Number)?.toInt()
        val sessionIdValue = ((payload["sessionId"] as? String) ?: (configMap?.get("sessionId") as? String))
            ?.trim()
            ?.takeIf { it.isNotEmpty() }

        cancelActiveStream(emitTerminalEvent = true)
        activeStreamSink = events
        var lastFinishReason: String? = null
        var finalDoneResponse: Map<String, Any>? = null
        var streamFailed = false
        activeStreamJob = coroutineScope.launch {
            var bitmap: Bitmap? = null
            try {
                withContext(Dispatchers.Main) {
                    if (isActive) {
                        events.success(mapOf("status" to "Loading", "response" to null, "error" to null))
                    }
                }

                bitmap = withContext(Dispatchers.IO) {
                    prepareBitmap(imageBytes, imagePath, imageBase64, downsample)
                }

                generateTextStreamFlow(
                    prompt = prompt,
                    configMap = configMap,
                    bitmap = bitmap,
                    releaseStage = stage,
                    preference = preference,
                    enableThinking = enableThinking,
                    overrideInstructions = callInstructions,
                    topK = topKValue,
                    seed = seedValue,
                    sessionId = sessionIdValue
                )
                    .onEach { chunkMap ->
                        val reasonFromChunk = chunkMap["reason"] as? String
                        if (!reasonFromChunk.isNullOrBlank() &&
                            reasonFromChunk != "null" &&
                            reasonFromChunk != "UNKNOWN"
                        ) {
                            lastFinishReason = reasonFromChunk
                        }
                        if (chunkMap["status"] == "done") {
                            finalDoneResponse = chunkMap
                        } else {
                            withContext(Dispatchers.Main) {
                                if (isActive) {
                                    events.success(mapOf("status" to "Streaming", "response" to chunkMap, "error" to null))
                                }
                            }
                        }
                    }
                    .catch { e ->
                        if (e is CancellationException) throw e
                        streamFailed = true
                        withContext(Dispatchers.Main) {
                            if (activeStreamSink === events) activeStreamSink = null
                            events.success(mapOf("status" to "Error", "response" to null, "error" to e.message))
                            events.endOfStream()
                        }
                    }
                    .onCompletion { cause ->
                        if (cause == null && !streamFailed && isActive) {
                            withContext(Dispatchers.Main) {
                                if (activeStreamSink === events) activeStreamSink = null
                                events.success(
                                    mapOf(
                                        "status" to "Done",
                                        "response" to finalDoneResponse,
                                        "error" to null,
                                        "reason" to lastFinishReason
                                    )
                                )
                                events.endOfStream()
                            }
                        }
                    }
                    .collect { }
            } catch (e: CancellationException) {
                if (activeStreamSink === events) {
                    activeStreamSink = null
                    emitCancelledAndClose(events)
                }
                throw e
            } catch (e: Exception) {
                if (!streamFailed) {
                    withContext(Dispatchers.Main) {
                        if (activeStreamSink === events) activeStreamSink = null
                        events.success(mapOf("status" to "Error", "response" to null, "error" to e.message))
                        events.endOfStream()
                    }
                }
            } finally {
                if (bitmap != null && !bitmap.isRecycled) {
                    runCatching { bitmap.recycle() }
                }
            }
        }
    }

    /** Queries AICore's exact tokenizer with a heuristic fallback when token counting fails or returns zero. */
    private suspend fun resolveExactTokenCount(
        resolved: PaiosModelHelper.ResolvedModelClient,
        text: String
    ): Int {
        val fallback = PaiosModelHelper.countEstimatedTokens(text)
        if (text.isEmpty()) return fallback
        val exactTokens = runCatching {
            val countRequest = PaiosModelHelper.buildRequest(prompt = text)
            resolved.model.countTokens(countRequest).totalTokens
        }.onFailure { e ->
            if (e is CancellationException) throw e
        }.getOrNull()
        return if (exactTokens != null && exactTokens > 0) exactTokens else fallback
    }

    private fun sanitizeSessionId(raw: String?): String? {
        val trimmed = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val replaced = SESSION_ID_DISALLOWED_CHARS_REGEX.replace(trimmed, "_")
        val normalized = if (replaced == "." || replaced == "..") {
            "session_${replaced.replace('.', '_')}"
        } else {
            replaced
        }
        return normalized.take(MAX_SESSION_ID_LENGTH).takeIf { it.isNotBlank() }
    }

    /** Clones [baseRequest] with a sanitized `sessionId` for AICore session caching, falling back on failure. */
    private fun applySessionIdToRequest(
        baseRequest: GenerateContentRequest,
        rawSessionId: String?
    ): GenerateContentRequest {
        val sanitized = sanitizeSessionId(rawSessionId) ?: return baseRequest
        return try {
            val contents = baseRequest.contents
            if (contents.isEmpty()) return baseRequest
            val builder = GenerateContentRequest.Builder(contents).apply {
                baseRequest.systemInstruction?.let { systemInstruction = it }
                temperature = baseRequest.temperature
                seed = baseRequest.seed
                topK = baseRequest.topK
                topP = baseRequest.topP
                candidateCount = baseRequest.candidateCount
                maxOutputTokens = baseRequest.maxOutputTokens
                baseRequest.promptPrefix?.let { promptPrefix = it }
                baseRequest.cachedContextName?.let { cachedContextName = it }
                enableThinking = baseRequest.enableThinking
                baseRequest.dynamicTools?.takeIf { it.isNotEmpty() }?.let { dynamicTools = it }
                sessionId = sanitized
            }
            val built = builder.build()
            Log.d(TAG, "[AICoreSession] Applied sessionId=$sanitized")
            built
        } catch (t: Throwable) {
            Log.w(
                TAG,
                "[AICoreSession] Failed to apply sessionId=$sanitized; falling back to base request: ${t.javaClass.simpleName} - ${t.message}"
            )
            baseRequest
        }
    }

    private fun isSessionUnsupportedError(e: Throwable): Boolean {
        if (e is UnsupportedOperationException || e is NoSuchMethodError) return true
        val msg = e.message?.lowercase().orEmpty()
        return msg.contains("session") ||
            (msg.contains("unsupported") && msg.contains("cache"))
    }

    /** Executes a one-shot AICore generation on [Dispatchers.IO], retrying without `sessionId` if session caching is unsupported. */
    private suspend fun generateTextAsync(
        prompt: String,
        configMap: Map<*, *>?,
        imageBytes: ByteArray? = null,
        imagePath: String? = null,
        imageBase64: String? = null,
        downsample: Boolean = true,
        releaseStage: String = resolveRequestedStage(null),
        preference: String = resolveRequestedPreference(null),
        enableThinking: Boolean = resolveRequestedEnableThinking(null),
        overrideInstructions: String? = getInstructions(),
        topK: Int? = null,
        seed: Int? = null,
        sessionId: String? = null
    ): Map<String, Any> = withContext(Dispatchers.IO) {
        activeGenerationCount.incrementAndGet()
        var bitmap: Bitmap? = null
        try {
            val resolved = ensureClient(releaseStage, preference, false, false)
            val maxOutputTokensValue = (configMap?.get("maxTokens") as? Number)?.toInt()
            val temperatureValue = (configMap?.get("temperature") as? Number)?.toFloat()
            val candidateCountValue = (configMap?.get("candidates") as? Number)?.toInt()
            val effectiveTopK = topK ?: (configMap?.get("topK") as? Number)?.toInt()
            val effectiveSeed = seed ?: (configMap?.get("seed") as? Number)?.toInt()
            bitmap = prepareBitmap(imageBytes, imagePath, imageBase64, downsample)
            val enablePrefixCaching = (configMap?.get("enablePrefixCaching") as? Boolean) == true
            val promptPrefixConfig = if (enablePrefixCaching && resolved.capabilities.isCachingAvailable && bitmap == null) {
                PromptPrefix(cacheSystemInstruction = true, cacheTools = true)
            } else {
                null
            }

            val baseRequest = PaiosModelHelper.buildRequest(
                prompt = prompt,
                instructions = overrideInstructions,
                image = bitmap,
                maxTokens = maxOutputTokensValue,
                temperature = temperatureValue,
                enableThinking = enableThinking,
                useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
                useThinkingCapability = resolved.capabilities.isThinkingModeAvailable,
                candidateCount = candidateCountValue,
                topK = effectiveTopK,
                seed = effectiveSeed,
                promptPrefix = promptPrefixConfig
            )
            val request = applySessionIdToRequest(baseRequest, sessionId)
            val startTime = System.currentTimeMillis()
            val response: GenerateContentResponse = PaiosModelHelper.inferenceMutex.withLock {
                try {
                    resolved.model.generateContent(request)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    if (request !== baseRequest && isSessionUnsupportedError(e)) {
                        Log.w(
                            TAG,
                            "[AICoreSession] Session caching unsupported on this AICore version; retrying without sessionId: ${e.message}"
                        )
                        resolved.model.generateContent(baseRequest)
                    } else {
                        throw e
                    }
                }
            }
            val generationTime = System.currentTimeMillis() - startTime
            val candidate = response.candidates.firstOrNull()
            val generatedText = candidate?.text?.takeIf { it.isNotEmpty() }
                ?: candidate?.functionCalls?.firstOrNull()?.let {
                    PaiosModelHelper.functionCallToJsonObject(it).toString()
                }
                ?: ""
            val thoughtText = response.thoughtProcess.joinToString("") { it.text }
            val finishReason = candidate?.finishReason?.toString()
            val tokenCount = resolveExactTokenCount(resolved, generatedText)
            val resultMap = mutableMapOf<String, Any>(
                "text" to generatedText,
                "generationTimeMs" to generationTime,
                "tokenCount" to tokenCount
            )
            if (thoughtText.isNotEmpty()) {
                resultMap["thought"] = thoughtText
            }
            if (!finishReason.isNullOrBlank() && finishReason != "null") {
                resultMap["reason"] = finishReason
            }
            resultMap
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.e(TAG, "generateText error: ${e.javaClass.simpleName} - ${e.message}", e)
            throw Exception(formatAiCoreErrorMessage("Error generating text", e), e)
        } finally {
            if (bitmap != null && !bitmap.isRecycled) {
                runCatching { bitmap.recycle() }
            }
            activeGenerationCount.decrementAndGet()
        }
    }

    /** Runs a short, non-thinking internal inference (e.g. title/summary) with busy-error backoff retries. */
    suspend fun generateInternalInferenceAsync(
        prompt: String,
        oneShotInstructions: String?,
        imageBytes: ByteArray?,
        maxTokens: Int,
        temperature: Float,
        topK: Int? = null,
        seed: Int? = null
    ): String = withContext(Dispatchers.IO) {
        activeGenerationCount.incrementAndGet()
        var bitmap: Bitmap? = null
        try {
            if (PaiosModelHelper.overlayActiveFlag) {
                delay(150L)
            }
            val resolved = ensureClient(
                resolveRequestedStage(null),
                resolveRequestedPreference(null),
                false,
                false
            )
            bitmap = if (imageBytes != null && imageBytes.isNotEmpty()) {
                prepareBitmap(imageBytes, null, null, true)
            } else {
                null
            }
            val cleanInstructions = oneShotInstructions?.takeIf { it.isNotBlank() }
            val clampedTokens = maxTokens.coerceIn(1, 256)
            val promptPrefixConfig: PromptPrefix? = null

            val request = PaiosModelHelper.buildRequest(
                prompt = prompt,
                instructions = cleanInstructions,
                image = bitmap,
                maxTokens = clampedTokens,
                temperature = temperature,
                enableThinking = false,
                useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
                useThinkingCapability = false,
                candidateCount = 1,
                topK = topK,
                seed = seed,
                promptPrefix = promptPrefixConfig
            )

            val retryDelaysMs = longArrayOf(200L, 450L, 800L)
            var lastException: Exception? = null
            for (attempt in 0..retryDelaysMs.size) {
                try {
                    val response: GenerateContentResponse = PaiosModelHelper.inferenceMutex.withLock {
                        resolved.model.generateContent(request)
                    }
                    return@withContext response.candidates.firstOrNull()?.text ?: ""
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    lastException = e
                    if (PaiosModelHelper.isBusyException(e) && attempt < retryDelaysMs.size) {
                        val waitMs = PaiosModelHelper.extractRetryDelayMs(e) ?: retryDelaysMs[attempt]
                        Log.w(
                            TAG,
                            "generateInternalInference busy, retry ${attempt + 1}/${retryDelaysMs.size} after ${waitMs}ms: ${e.message}"
                        )
                        delay(waitMs)
                    } else {
                        break
                    }
                }
            }

            val finalError = lastException ?: Exception("Unknown internal inference error")
            Log.e(
                TAG,
                "generateInternalInference failed: ${finalError.javaClass.simpleName} - ${finalError.message}",
                finalError
            )
            throw Exception(formatAiCoreErrorMessage("Internal inference error", finalError), finalError)
        } finally {
            if (bitmap != null && !bitmap.isRecycled) {
                runCatching { bitmap.recycle() }
            }
            activeGenerationCount.decrementAndGet()
        }
    }

    /** Streams incremental text, thought, and function-call deltas on [Dispatchers.IO] under [PaiosModelHelper.inferenceMutex]. */
    private fun generateTextStreamFlow(
        prompt: String,
        configMap: Map<*, *>?,
        bitmap: Bitmap? = null,
        releaseStage: String = resolveRequestedStage(null),
        preference: String = resolveRequestedPreference(null),
        enableThinking: Boolean = resolveRequestedEnableThinking(null),
        overrideInstructions: String? = getInstructions(),
        topK: Int? = null,
        seed: Int? = null,
        sessionId: String? = null
    ): Flow<Map<String, Any>> {
        val candidateCountValue = (configMap?.get("candidates") as? Number)?.toInt()
        val maxOutputTokensValue = (configMap?.get("maxTokens") as? Number)?.toInt()
        val temperatureValue = (configMap?.get("temperature") as? Number)?.toFloat()
        val effectiveTopK = topK ?: (configMap?.get("topK") as? Number)?.toInt()
        val effectiveSeed = seed ?: (configMap?.get("seed") as? Number)?.toInt()
        val startTime = System.currentTimeMillis()

        return flow {
            activeGenerationCount.incrementAndGet()
            try {
                val resolved = ensureClient(releaseStage, preference, false, false)
                val useThinking = enableThinking && resolved.capabilities.isThinkingModeAvailable
                val enablePrefixCaching = (configMap?.get("enablePrefixCaching") as? Boolean) == true
                val promptPrefixConfig = if (enablePrefixCaching && resolved.capabilities.isCachingAvailable && bitmap == null) {
                    PromptPrefix(cacheSystemInstruction = true, cacheTools = true)
                } else {
                    null
                }
                val baseRequest = PaiosModelHelper.buildRequest(
                    prompt = prompt,
                    instructions = overrideInstructions,
                    image = bitmap,
                    maxTokens = maxOutputTokensValue,
                    temperature = temperatureValue,
                    enableThinking = useThinking,
                    useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
                    useThinkingCapability = resolved.capabilities.isThinkingModeAvailable,
                    candidateCount = candidateCountValue,
                    topK = effectiveTopK,
                    seed = effectiveSeed,
                    promptPrefix = promptPrefixConfig
                )
                val request = applySessionIdToRequest(baseRequest, sessionId)

                PaiosModelHelper.inferenceMutex.withLock {
                    if (useThinking) {
                        callbackFlow {
                            val job = launch(Dispatchers.IO) {
                                val lock = Any()
                                val textBuffer = StringBuilder()
                                val thoughtBuffer = StringBuilder()
                                try {
                                    val callback = object : StreamingCallback {
                                        override fun onNewThought(thought: String) {
                                            if (thought.isEmpty()) return
                                            val cumulativeText: String
                                            val cumulativeThought: String
                                            synchronized(lock) {
                                                thoughtBuffer.append(thought)
                                                cumulativeText = textBuffer.toString()
                                                cumulativeThought = thoughtBuffer.toString()
                                            }
                                            val cleanThought = PaiosModelHelper.stripControlToolTags(cumulativeThought)
                                            val cleanChunk = PaiosModelHelper.stripControlToolTags(thought)
                                            val generationTime = System.currentTimeMillis() - startTime
                                            val tokenCount = PaiosModelHelper.countEstimatedTokens(cumulativeText)
                                            trySend(
                                                mapOf(
                                                    "status" to "streaming",
                                                    "text" to cumulativeText,
                                                    "chunk" to "",
                                                    "thought" to cleanThought,
                                                    "thoughtChunk" to cleanChunk,
                                                    "generationTimeMs" to generationTime,
                                                    "tokenCount" to tokenCount
                                                )
                                            )
                                        }

                                        override fun onNewText(text: String) {
                                            if (text.isEmpty()) return
                                            val cumulativeText: String
                                            val cumulativeThought: String
                                            synchronized(lock) {
                                                textBuffer.append(text)
                                                cumulativeText = textBuffer.toString()
                                                cumulativeThought = thoughtBuffer.toString()
                                            }
                                            val cleanThought = PaiosModelHelper.stripControlToolTags(cumulativeThought)
                                            val generationTime = System.currentTimeMillis() - startTime
                                            val tokenCount = PaiosModelHelper.countEstimatedTokens(cumulativeText)
                                            trySend(
                                                mapOf(
                                                    "status" to "streaming",
                                                    "text" to cumulativeText,
                                                    "chunk" to text,
                                                    "thought" to cleanThought,
                                                    "generationTimeMs" to generationTime,
                                                    "tokenCount" to tokenCount
                                                )
                                            )
                                        }

                                        override fun onNewFunctionCall(functionCall: FunctionCall) {
                                            val jsonText = PaiosModelHelper.functionCallToJsonObject(functionCall).toString()
                                            val cumulativeText: String
                                            val cumulativeThought: String
                                            synchronized(lock) {
                                                textBuffer.append(jsonText)
                                                cumulativeText = textBuffer.toString()
                                                cumulativeThought = thoughtBuffer.toString()
                                            }
                                            val cleanThought = PaiosModelHelper.stripControlToolTags(cumulativeThought)
                                            val generationTime = System.currentTimeMillis() - startTime
                                            val tokenCount = PaiosModelHelper.countEstimatedTokens(cumulativeText)
                                            trySend(
                                                mapOf(
                                                    "status" to "streaming",
                                                    "text" to cumulativeText,
                                                    "chunk" to jsonText,
                                                    "thought" to cleanThought,
                                                    "generationTimeMs" to generationTime,
                                                    "tokenCount" to tokenCount
                                                )
                                            )
                                        }
                                    }
                                    val finalResponse = try {
                                        resolved.model.generateContent(request, callback)
                                    } catch (e: CancellationException) {
                                        throw e
                                    } catch (e: Exception) {
                                        val emittedAny = synchronized(lock) {
                                            textBuffer.isNotEmpty() || thoughtBuffer.isNotEmpty()
                                        }
                                        if (!emittedAny && request !== baseRequest && isSessionUnsupportedError(e)) {
                                            Log.w(
                                                TAG,
                                                "[AICoreSession] Session caching unsupported on this AICore version; retrying thinking stream without sessionId: ${e.message}"
                                            )
                                            resolved.model.generateContent(baseRequest, callback)
                                        } else {
                                            throw e
                                        }
                                    }
                                    val candidate = finalResponse.candidates.firstOrNull()
                                    val rawFinalText = synchronized(lock) { textBuffer.toString() }
                                        .ifEmpty {
                                            candidate?.text?.takeIf { it.isNotEmpty() }
                                                ?: candidate?.functionCalls?.firstOrNull()?.let {
                                                    PaiosModelHelper.functionCallToJsonObject(it).toString()
                                                }
                                                ?: ""
                                        }
                                    val rawFinalThought = synchronized(lock) { thoughtBuffer.toString() }
                                        .ifEmpty { finalResponse.thoughtProcess.joinToString("") { it.text } }
                                    val promotedToolCall = if (rawFinalText.isBlank() && rawFinalThought.isNotBlank()) {
                                        PaiosModelHelper.extractToolCallJson(rawFinalThought)
                                    } else {
                                        null
                                    }
                                    val finalText = if (promotedToolCall != null) {
                                        promotedToolCall.toJsonObject().toString()
                                    } else {
                                        rawFinalText
                                    }
                                    val finalThought = PaiosModelHelper.stripControlToolTags(rawFinalThought)
                                    val finishReason = PaiosModelHelper.normalizeFinishReason(
                                        candidate?.finishReason
                                    )
                                    val generationTime = System.currentTimeMillis() - startTime
                                    val tokenCount = resolveExactTokenCount(resolved, finalText)
                                    val doneMap = mutableMapOf<String, Any>(
                                        "status" to "done",
                                        "text" to finalText,
                                        "thought" to finalThought,
                                        "generationTimeMs" to generationTime,
                                        "tokenCount" to tokenCount
                                    )
                                    if (finishReason != null) {
                                        doneMap["reason"] = finishReason
                                    }
                                    trySend(doneMap)
                                    close()
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (e: Exception) {
                                    close(e)
                                }
                            }
                            awaitClose { job.cancel() }
                        }.collect { emit(it) }
                    } else {
                        val fullResponseBuilder = StringBuilder()
                        var lastFinishReason: String? = null
                        val streamFlow = resolved.model.generateContentStream(request).catch { e ->
                            if (e is CancellationException) throw e
                            if (fullResponseBuilder.isEmpty() && request !== baseRequest && isSessionUnsupportedError(e)) {
                                Log.w(
                                    TAG,
                                    "[AICoreSession] Session caching unsupported on this AICore version; retrying stream without sessionId: ${e.message}"
                                )
                                resolved.model.generateContentStream(baseRequest).collect { emit(it) }
                            } else {
                                throw e
                            }
                        }
                        streamFlow
                            .transform { chunk ->
                                val candidate = chunk.candidates.firstOrNull()
                                val newChunkText = candidate?.text?.takeIf { it.isNotEmpty() }
                                    ?: candidate?.functionCalls?.firstOrNull()?.let {
                                        PaiosModelHelper.functionCallToJsonObject(it).toString()
                                    }
                                    ?: ""
                                val chunkReason = PaiosModelHelper.normalizeFinishReason(candidate?.finishReason)
                                if (chunkReason != null) {
                                    lastFinishReason = chunkReason
                                }
                                fullResponseBuilder.append(newChunkText)
                                val fullResponse = fullResponseBuilder.toString()
                                val generationTime = System.currentTimeMillis() - startTime
                                val tokenCount = PaiosModelHelper.countEstimatedTokens(fullResponse)
                                val chunkMap = mutableMapOf<String, Any>(
                                    "status" to "streaming",
                                    "text" to fullResponse,
                                    "chunk" to newChunkText,
                                    "generationTimeMs" to generationTime,
                                    "tokenCount" to tokenCount
                                )
                                val activeReason = lastFinishReason
                                if (activeReason != null) {
                                    chunkMap["reason"] = activeReason
                                }
                                emit(chunkMap)
                            }
                            .collect { emit(it) }

                        val fullResponse = fullResponseBuilder.toString()
                        val generationTime = System.currentTimeMillis() - startTime
                        val tokenCount = resolveExactTokenCount(resolved, fullResponse)
                        val doneMap = mutableMapOf<String, Any>(
                            "status" to "done",
                            "text" to fullResponse,
                            "generationTimeMs" to generationTime,
                            "tokenCount" to tokenCount
                        )
                        val finalReason = lastFinishReason
                        if (finalReason != null) {
                            doneMap["reason"] = finalReason
                        }
                        emit(doneMap)
                    }
                }
            } finally {
                if (bitmap != null && !bitmap.isRecycled) {
                    runCatching { bitmap.recycle() }
                }
                activeGenerationCount.decrementAndGet()
            }
        }.catch { e ->
            if (e is CancellationException) throw e
            Log.e(TAG, "generateTextStream error: ${e.javaClass.simpleName} - ${e.message}", e)
            throw Exception(formatAiCoreErrorMessage("Error generating text stream", e), e)
        }.flowOn(Dispatchers.IO)
    }

    private fun extractErrorCode(errorMessage: String): Int {
        val regex = "Error (-?\\d+)".toRegex()
        val match = regex.find(errorMessage)
        return match?.groups?.get(1)?.value?.toIntOrNull() ?: 0
    }

    /** Formats AICore/GenAI exceptions with structured error codes and Play Store guidance for Error `-101`. */
    fun formatAiCoreErrorMessage(prefix: String, e: Throwable): String {
        val details = PaiosModelHelper.extractGenAiErrorDetails(e)
        val errorCode = details["errorCode"] as? Int
        val aiCoreErrorCode = details["aiCoreErrorCode"] as? Int
        val aiCoreErrorType = details["aiCoreErrorType"] as? Int
        val retryDelayMs = details["retryDelayMs"] as? Long
        val rawMessage = e.message?.trim().orEmpty()
        val parsedMessageCode = extractErrorCode(rawMessage).takeIf { it != 0 }

        if (errorCode == GenAiException.ErrorCode.AICORE_INCOMPATIBLE ||
            aiCoreErrorCode == -101 ||
            parsedMessageCode == -101
        ) {
            return "AICore is not installed or version is too low (Error -101). Please install or update Google AICore from the Play Store: https://play.google.com/store/apps/details?id=com.google.android.aicore"
        }

        val tagParts = buildList {
            if (errorCode != null) add("GenAiException code $errorCode")
            if (aiCoreErrorCode != null && aiCoreErrorCode != 0) {
                add("Error $aiCoreErrorCode")
            } else if (errorCode != null) {
                add("Error $errorCode")
            } else if (parsedMessageCode != null) {
                add("Error $parsedMessageCode")
            }
            if (aiCoreErrorType != null && aiCoreErrorType != 0) {
                add("type=$aiCoreErrorType")
            }
            if (retryDelayMs != null && retryDelayMs > 0L) {
                add("retryDelay=${retryDelayMs}ms")
            }
        }
        val codeTag = if (tagParts.isNotEmpty()) " [${tagParts.joinToString(", ")}]" else ""
        return if (rawMessage.isNotEmpty()) {
            "$prefix$codeTag: $rawMessage"
        } else {
            "$prefix$codeTag"
        }
    }
}
