package page.puzzak.geminilocal

import android.content.Context
import android.content.SharedPreferences
import android.os.PowerManager
import android.util.Log
import java.io.BufferedInputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import java.util.Locale
import java.util.concurrent.Callable
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import org.json.JSONObject

/**
 * Process-wide singleton coordinator for `libpaios_llama.so`.
 *
 * Shared by both Flutter (`PaiosLlamaPlugin`) and the native Android Assistant
 * Overlay (`MeshOverlayActivity`) so they always serialize JNI calls onto a
 * single native worker thread and reuse one loaded GGUF model safely without
 * double-loading or JNI thread races.
 */
object PaiosLlamaRuntime {
    private const val TAG = "PaiosLlamaRuntime"
    private const val FLUTTER_PREFS = "FlutterSharedPreferences"
    private const val INFERENCE_WAKELOCK_TIMEOUT_MS = 15L * 60L * 1000L

    val GGUF_MAGIC = byteArrayOf(0x47, 0x47, 0x55, 0x46) // "GGUF"

    private val THINKING_MODEL_REGEX = Regex(
        "(rwkv7-g1|qwen3|qwq|deepseek-r1|\\br1\\b|thinking|reasoning|openthinker|smollm3|phi-4-reasoning|exaone-deep|magistral|cogito|sky-t1|gemma-4|gemma4)",
        RegexOption.IGNORE_CASE
    )

    private val SPLIT_SHARD_REGEX = Regex(
        """^(.+)-\d{5}-of-\d{5}\.gguf$""",
        RegexOption.IGNORE_CASE
    )

    val nativeExecutor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "paios-llama-native").apply { isDaemon = true }
    }

    @Volatile
    var backendInitialized: Boolean = false

    @Volatile
    var loadedModelPath: String? = null

    @Volatile
    var loadedModelDesc: String? = null

    @Volatile
    var loadedNCtxTrain: Int = 0

    @Volatile
    var loadedSupportsThinking: Boolean = false

    @Volatile
    var loadedUseNpu: Boolean = false

    @Volatile
    var loadedUseGpu: Boolean = false

    @Volatile
    var loadedNCtx: Int = 4096

    @Volatile
    var loadedKvCacheType: Int = 0

    @Volatile
    var loadedGpuLayerPercent: Int = 100

    @Volatile
    var loadedNThreads: Int = 0

    @Volatile
    var npuActive: Boolean = false

    @Volatile
    var gpuActive: Boolean = false

    @Volatile
    var vulkanAvailable: Boolean = false

    @Volatile
    var backends: String = ""

    private val inferenceKeepAliveLock = Any()
    private var inferenceKeepAliveCount: Int = 0
    private var inferenceWakeLock: PowerManager.WakeLock? = null

    // ── Keep-Alive WakeLock & Foreground Service ──────────────────────────────

    fun acquireInferenceKeepAlive(context: Context, label: String) {
        val appCtx = context.applicationContext
        synchronized(inferenceKeepAliveLock) {
            inferenceKeepAliveCount += 1
            runCatching {
                val wl = inferenceWakeLock ?: run {
                    val pm = appCtx.getSystemService(Context.POWER_SERVICE) as? PowerManager
                    pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "paios:llama_inference")?.apply {
                        setReferenceCounted(false)
                    }?.also { inferenceWakeLock = it }
                }
                wl?.acquire(INFERENCE_WAKELOCK_TIMEOUT_MS)
            }.onFailure { err ->
                Log.w(TAG, "Failed to acquire inference WakeLock: ${err.message}")
            }
            PaiosBackgroundService.setInferenceActive(appCtx, true, label)
        }
    }

    fun releaseInferenceKeepAlive(context: Context, force: Boolean = false) {
        val appCtx = context.applicationContext
        synchronized(inferenceKeepAliveLock) {
            if (force) {
                inferenceKeepAliveCount = 0
            } else if (inferenceKeepAliveCount > 0) {
                inferenceKeepAliveCount -= 1
            }
            if (inferenceKeepAliveCount <= 0) {
                inferenceKeepAliveCount = 0
                runCatching {
                    inferenceWakeLock?.let { wl ->
                        if (wl.isHeld) {
                            wl.release()
                        }
                    }
                }.onFailure { err ->
                    Log.w(TAG, "Failed to release inference WakeLock: ${err.message}")
                }
                PaiosBackgroundService.setInferenceActive(appCtx, false, null)
            }
        }
    }

    // ── Native Lifecycle Helpers (call on nativeExecutor) ─────────────────────

    fun initBackendSync(context: Context, enableG6Npu: Boolean): JSONObject {
        val appCtx = context.applicationContext
        val kernelsDir = File(appCtx.filesDir, "npu_kernels/g6").apply { mkdirs() }
        val packCacheDir = File(appCtx.cacheDir, "g6npu").apply { mkdirs() }
        val raw = PaiosLlamaBridge.nativeInitBackend(
            kernelsDir.absolutePath,
            packCacheDir.absolutePath,
            enableG6Npu
        )
        val json = JSONObject(raw)
        if (json.optBoolean("ok", false)) {
            backendInitialized = true
            npuActive = json.optBoolean("npu_active", false)
            gpuActive = json.optBoolean("gpu_active", gpuActive)
            if (json.has("vulkan_available")) {
                vulkanAvailable = json.optBoolean("vulkan_available", false)
            }
            backends = json.optString("backends", backends)
        }
        return json
    }

    fun loadModelSync(
        context: Context,
        modelPath: String,
        nCtx: Int,
        nThreads: Int,
        nThreadsBatch: Int,
        useNpu: Boolean,
        useGpu: Boolean,
        kvCacheType: Int,
        gpuLayerPercent: Int
    ): JSONObject {
        val appCtx = context.applicationContext
        acquireInferenceKeepAlive(appCtx, "Loading local AI model…")
        try {
            val kernelsDir = File(appCtx.filesDir, "npu_kernels/g6").apply { mkdirs() }
            val packCacheDir = File(appCtx.cacheDir, "g6npu").apply { mkdirs() }
            if (!backendInitialized) {
                val initRaw = PaiosLlamaBridge.nativeInitBackend(
                    kernelsDir.absolutePath,
                    packCacheDir.absolutePath,
                    useNpu
                )
                val initJson = JSONObject(initRaw)
                if (initJson.optBoolean("ok", false)) {
                    backendInitialized = true
                    if (initJson.has("vulkan_available")) {
                        vulkanAvailable = initJson.optBoolean("vulkan_available", false)
                    }
                    backends = initJson.optString("backends", backends)
                }
            }

            // Clear cached model state before C++ calls unload_locked() so callers never see stale state on failure
            clearLoadedState()

            val raw = PaiosLlamaBridge.nativeLoadModel(
                modelPath,
                nCtx,
                nThreads,
                nThreadsBatch,
                useNpu,
                useGpu,
                kvCacheType,
                gpuLayerPercent
            )
            val json = JSONObject(raw)
            if (json.optBoolean("ok", false)) {
                loadedModelPath = modelPath
                loadedModelDesc = json.optString("model_desc", "")
                loadedNCtxTrain = json.optInt("n_ctx_train", 0)
                loadedSupportsThinking = detectGgufSupportsThinking(modelPath, loadedModelDesc)
                loadedUseNpu = useNpu
                loadedUseGpu = useGpu
                loadedNCtx = nCtx
                loadedKvCacheType = kvCacheType
                loadedGpuLayerPercent = gpuLayerPercent
                loadedNThreads = nThreads
                npuActive = json.optBoolean("npu_active", false)
                gpuActive = json.optBoolean("gpu_active", false)
                if (json.has("vulkan_available")) {
                    vulkanAvailable = json.optBoolean("vulkan_available", false)
                }
                backends = json.optString("backends", backends)
            } else {
                clearLoadedState()
            }
            return json
        } catch (t: Throwable) {
            clearLoadedState()
            throw t
        } finally {
            releaseInferenceKeepAlive(appCtx)
        }
    }

    fun unloadModelSync() {
        if (PaiosLlamaBridge.isLibraryLoaded) {
            PaiosLlamaBridge.nativeUnloadModel()
        }
        clearLoadedState()
    }

    fun clearLoadedState() {
        loadedModelPath = null
        loadedModelDesc = null
        loadedNCtxTrain = 0
        loadedSupportsThinking = false
        loadedUseNpu = false
        loadedUseGpu = false
        npuActive = false
        gpuActive = false
    }

    fun cancelGeneration() {
        if (PaiosLlamaBridge.isLibraryLoaded) {
            PaiosLlamaBridge.nativeCancel()
        }
    }

    // ── Shared High-Level Runtime API ─────────────────────────────────────────

    private fun getSafeIntPref(prefs: SharedPreferences, key: String, defaultValue: Int): Int {
        return try {
            prefs.getInt(key, defaultValue)
        } catch (_: ClassCastException) {
            try {
                prefs.getLong(key, defaultValue.toLong()).toInt()
            } catch (_: Exception) {
                defaultValue
            }
        } catch (_: Exception) {
            defaultValue
        }
    }

    private fun parseKvCacheTypePref(prefs: SharedPreferences): Int {
        val raw = prefs.all["flutter.llamaKvCacheType"] ?: prefs.all["llamaKvCacheType"]
        return when (raw) {
            is Number -> raw.toInt().coerceIn(0, 2)
            is String -> when (raw.trim().lowercase(Locale.ROOT)) {
                "q8_0", "1" -> 1
                "q4_0", "2" -> 2
                else -> 0
            }
            else -> 0
        }
    }

    private fun isMatchingModelLoaded(
        modelPath: String,
        useNpu: Boolean,
        useGpu: Boolean,
        nCtx: Int,
        kvCacheType: Int,
        gpuLayerPercent: Int,
        nThreads: Int
    ): Boolean {
        val currentPath = loadedModelPath ?: return false
        val samePath = currentPath == modelPath || runCatching {
            File(currentPath).canonicalPath == File(modelPath).canonicalPath
        }.getOrDefault(false)
        if (!samePath) return false
        return loadedUseNpu == useNpu &&
            loadedUseGpu == useGpu &&
            loadedNCtx == nCtx &&
            loadedKvCacheType == kvCacheType &&
            loadedGpuLayerPercent == gpuLayerPercent &&
            loadedNThreads == nThreads
    }

    /**
     * Reads the active GGUF model & runtime settings from `FlutterSharedPreferences`.
     * Returns `true` immediately if the exact configured model is already loaded;
     * otherwise loads it cleanly on [nativeExecutor].
     */
    fun ensureModelLoadedFromPrefs(context: Context): Boolean {
        if (!PaiosLlamaBridge.isLibraryLoaded) {
            Log.w(TAG, "ensureModelLoadedFromPrefs: native library not loaded (${PaiosLlamaBridge.loadError})")
            return false
        }
        val appCtx = context.applicationContext
        val prefs = try {
            appCtx.getSharedPreferences(FLUTTER_PREFS, Context.MODE_PRIVATE)
        } catch (e: Exception) {
            Log.w(TAG, "ensureModelLoadedFromPrefs: unable to open prefs: ${e.message}")
            return false
        }

        val modelPath = (prefs.getString("flutter.llamaModelPath", null)
            ?: prefs.getString("llamaModelPath", null))?.trim().orEmpty()
        if (modelPath.isEmpty()) return false
        val modelFile = File(modelPath)
        if (!modelFile.exists() || !modelFile.isFile) {
            Log.w(TAG, "ensureModelLoadedFromPrefs: model file missing at $modelPath")
            return false
        }

        val useNpu = if (prefs.contains("flutter.llamaUseNpu")) {
            prefs.getBoolean("flutter.llamaUseNpu", true)
        } else {
            prefs.getBoolean("llamaUseNpu", true)
        }
        var useGpu = if (prefs.contains("flutter.llamaUseGpu")) {
            prefs.getBoolean("flutter.llamaUseGpu", false)
        } else {
            prefs.getBoolean("llamaUseGpu", false)
        }
        if (useNpu && useGpu) {
            useGpu = false
        }

        val rawCtx = if (prefs.contains("flutter.llamaContextSize")) {
            getSafeIntPref(prefs, "flutter.llamaContextSize", 4096)
        } else {
            getSafeIntPref(prefs, "llamaContextSize", 4096)
        }
        val nCtx = if (rawCtx < 512) 4096 else rawCtx

        val kvCacheType = parseKvCacheTypePref(prefs)

        val rawGpuPct = if (prefs.contains("flutter.llamaGpuLayerPercent")) {
            getSafeIntPref(prefs, "flutter.llamaGpuLayerPercent", 100)
        } else {
            getSafeIntPref(prefs, "llamaGpuLayerPercent", 100)
        }
        val gpuLayerPercent = rawGpuPct.coerceIn(0, 100)

        val rawThreads = if (prefs.contains("flutter.llamaThreads")) {
            getSafeIntPref(prefs, "flutter.llamaThreads", 0)
        } else {
            getSafeIntPref(prefs, "llamaThreads", 0)
        }
        val nThreads = rawThreads.coerceAtLeast(0)

        if (isMatchingModelLoaded(modelPath, useNpu, useGpu, nCtx, kvCacheType, gpuLayerPercent, nThreads)) {
            return true
        }

        return try {
            nativeExecutor.submit(Callable<Boolean> {
                if (isMatchingModelLoaded(modelPath, useNpu, useGpu, nCtx, kvCacheType, gpuLayerPercent, nThreads)) {
                    return@Callable true
                }
                val json = loadModelSync(
                    context = appCtx,
                    modelPath = modelPath,
                    nCtx = nCtx,
                    nThreads = nThreads,
                    nThreadsBatch = 0,
                    useNpu = useNpu,
                    useGpu = useGpu,
                    kvCacheType = kvCacheType,
                    gpuLayerPercent = gpuLayerPercent
                )
                json.optBoolean("ok", false)
            }).get()
        } catch (t: Throwable) {
            Log.e(TAG, "ensureModelLoadedFromPrefs failed", t)
            false
        }
    }

    fun formatChat(roles: Array<String>, contents: Array<String>): String {
        if (!PaiosLlamaBridge.isLibraryLoaded) {
            throw IllegalStateException(
                PaiosLlamaBridge.loadError ?: "Native library libpaios_llama.so is not loaded"
            )
        }
        return nativeExecutor.submit(Callable<String> {
            PaiosLlamaBridge.nativeFormatChat(roles, contents)
        }).get()
    }

    fun streamGenerate(
        context: Context,
        prompt: String,
        maxTokens: Int = 1024,
        temperature: Float = 0.7f,
        topK: Int = 40,
        seed: Int = -1,
        nKeep: Int = 0,
        seqId: Int = 0,
        grammar: String = "",
        keepAliveLabel: String = "Generating local AI response…",
        callback: PaiosLlamaBridge.StreamCallback
    ): Future<*> {
        val appCtx = context.applicationContext
        return nativeExecutor.submit {
            if (!PaiosLlamaBridge.isLibraryLoaded) {
                callback.onError(
                    PaiosLlamaBridge.loadError ?: "Native library libpaios_llama.so is not loaded"
                )
                return@submit
            }
            acquireInferenceKeepAlive(appCtx, keepAliveLabel)
            try {
                PaiosLlamaBridge.nativeGenerateStream(
                    prompt = prompt,
                    maxTokens = maxTokens,
                    temperature = temperature,
                    topK = topK,
                    seed = seed,
                    callback = callback,
                    nKeep = nKeep,
                    seqId = seqId,
                    grammar = grammar
                )
            } catch (t: Throwable) {
                Log.e(TAG, "Error during nativeGenerateStream", t)
                callback.onError(t.message ?: t.javaClass.simpleName)
            } finally {
                releaseInferenceKeepAlive(appCtx)
            }
        }
    }

    fun activeModelDisplayName(context: Context? = null): String {
        val rawPath = loadedModelPath?.takeIf { it.isNotBlank() }
            ?: context?.let { ctx ->
                runCatching {
                    val prefs = ctx.applicationContext.getSharedPreferences(FLUTTER_PREFS, Context.MODE_PRIVATE)
                    (prefs.getString("flutter.llamaModelPath", null)
                        ?: prefs.getString("llamaModelPath", null))?.trim()
                }.getOrNull()
            }?.takeIf { it.isNotBlank() }

        if (!rawPath.isNullOrBlank()) {
            val base = File(rawPath).name
            val shardMatch = SPLIT_SHARD_REGEX.find(base)
            if (shardMatch != null) {
                val clean = shardMatch.groupValues[1].trim()
                if (clean.isNotEmpty()) return clean
            }
            if (base.endsWith(".gguf", ignoreCase = true)) {
                val stripped = base.substring(0, base.length - 5).trim()
                if (stripped.isNotEmpty()) return stripped
            }
            if (base.isNotBlank()) return base
        }

        val desc = loadedModelDesc?.trim()
        if (!desc.isNullOrEmpty()) return desc
        return "Local GGUF"
    }

    // ── GGUF Thinking-Model Detection ─────────────────────────────────────────

    fun detectGgufSupportsThinking(modelPath: String, modelDesc: String?): Boolean {
        val fromMetadata = runCatching {
            val file = File(modelPath)
            if (!file.exists() || !file.isFile || file.length() < 24L) {
                return@runCatching false
            }
            BufferedInputStream(FileInputStream(file), 64 * 1024).use { input ->
                val magic = ByteArray(4)
                readFully(input, magic, 4)
                if (!magic.contentEquals(GGUF_MAGIC)) {
                    return@runCatching false
                }
                val version = readLeUInt32(input)
                if (version != 2L && version != 3L) {
                    return@runCatching false
                }
                // tensor_count (uint64)
                readLeUInt64(input)
                val kvCount = readLeUInt64(input)
                if (kvCount <= 0L || kvCount > 65536L) {
                    return@runCatching false
                }

                val maxKv = minOf(kvCount, 4096L)
                for (i in 0L until maxKv) {
                    val key = readGgufString(input, maxBytes = 1024) ?: return@runCatching false
                    val valueType = readLeUInt32(input).toInt()
                    if ((key == "tokenizer.chat_template" || key.startsWith("tokenizer.chat_template.")) &&
                        valueType == 8
                    ) {
                        val template = readGgufString(input, maxBytes = 512 * 1024)
                        if (template != null) {
                            val lower = template.lowercase()
                            if (lower.contains("<think>") ||
                                lower.contains("</think>") ||
                                lower.contains("enable_thinking") ||
                                lower.contains("<|thought|>") ||
                                lower.contains("<thought>") ||
                                lower.contains("<|channel>thought") ||
                                lower.contains("<channel|>")
                            ) {
                                return@runCatching true
                            }
                        }
                    } else if (key == "tokenizer.ggml.tokens" && valueType == 9) {
                        val elemType = readLeUInt32(input).toInt()
                        val arrLen = readLeUInt64(input)
                        if (elemType == 8 && arrLen in 1L..500_000L) {
                            for (tIdx in 0L until arrLen) {
                                val strLen = readLeUInt64(input)
                                if (strLen < 0L || strLen > 1024L * 1024L) {
                                    return@runCatching false
                                }
                                if (strLen == 7L || strLen == 8L || strLen == 10L || strLen == 17L) {
                                    val buf = ByteArray(strLen.toInt())
                                    readFully(input, buf, buf.size)
                                    val tok = String(buf, Charsets.UTF_8)
                                    if (tok == "<think>" ||
                                        tok == "</think>" ||
                                        tok == "<|channel>thought" ||
                                        tok == "<channel|>"
                                    ) {
                                        return@runCatching true
                                    }
                                } else {
                                    skipFully(input, strLen)
                                }
                            }
                        } else {
                            if (!skipGgufArrayBody(input, elemType, arrLen)) {
                                return@runCatching false
                            }
                        }
                    } else {
                        if (!skipGgufValue(input, valueType)) {
                            return@runCatching false
                        }
                    }
                }
                false
            }
        }.getOrDefault(false)

        if (fromMetadata) return true

        val fileName = File(modelPath).name
        if (THINKING_MODEL_REGEX.containsMatchIn(fileName)) return true
        if (!modelDesc.isNullOrBlank() && THINKING_MODEL_REGEX.containsMatchIn(modelDesc)) return true
        return false
    }

    private fun readFully(input: InputStream, buf: ByteArray, len: Int) {
        var offset = 0
        while (offset < len) {
            val n = input.read(buf, offset, len - offset)
            if (n < 0) throw EOFException("Unexpected EOF reading GGUF metadata")
            offset += n
        }
    }

    private fun skipFully(input: InputStream, bytes: Long) {
        var remaining = bytes
        val scratch = ByteArray(4096)
        while (remaining > 0L) {
            val skipped = input.skip(remaining)
            if (skipped > 0L) {
                remaining -= skipped
            } else {
                val toRead = minOf(remaining, scratch.size.toLong()).toInt()
                val n = input.read(scratch, 0, toRead)
                if (n < 0) throw EOFException("Unexpected EOF skipping GGUF metadata")
                remaining -= n.toLong()
            }
        }
    }

    private fun readLeUInt32(input: InputStream): Long {
        val b = ByteArray(4)
        readFully(input, b, 4)
        return (b[0].toLong() and 0xFFL) or
            ((b[1].toLong() and 0xFFL) shl 8) or
            ((b[2].toLong() and 0xFFL) shl 16) or
            ((b[3].toLong() and 0xFFL) shl 24)
    }

    private fun readLeUInt64(input: InputStream): Long {
        val b = ByteArray(8)
        readFully(input, b, 8)
        return (b[0].toLong() and 0xFFL) or
            ((b[1].toLong() and 0xFFL) shl 8) or
            ((b[2].toLong() and 0xFFL) shl 16) or
            ((b[3].toLong() and 0xFFL) shl 24) or
            ((b[4].toLong() and 0xFFL) shl 32) or
            ((b[5].toLong() and 0xFFL) shl 40) or
            ((b[6].toLong() and 0xFFL) shl 48) or
            ((b[7].toLong() and 0xFFL) shl 56)
    }

    private fun readGgufString(input: InputStream, maxBytes: Int): String? {
        val len = readLeUInt64(input)
        if (len < 0L || len > 16L * 1024L * 1024L) return null
        if (len > maxBytes.toLong()) {
            skipFully(input, len)
            return null
        }
        val buf = ByteArray(len.toInt())
        if (buf.isNotEmpty()) {
            readFully(input, buf, buf.size)
        }
        return String(buf, Charsets.UTF_8)
    }

    private fun ggufScalarSize(type: Int): Long = when (type) {
        0, 1, 7 -> 1L // UINT8, INT8, BOOL
        2, 3 -> 2L    // UINT16, INT16
        4, 5, 6 -> 4L // UINT32, INT32, FLOAT32
        10, 11, 12 -> 8L // UINT64, INT64, FLOAT64
        else -> -1L
    }

    private fun skipGgufValue(input: InputStream, type: Int): Boolean {
        val scalar = ggufScalarSize(type)
        if (scalar > 0L) {
            skipFully(input, scalar)
            return true
        }
        return when (type) {
            8 -> { // STRING
                val len = readLeUInt64(input)
                if (len < 0L || len > 64L * 1024L * 1024L) return false
                skipFully(input, len)
                true
            }
            9 -> { // ARRAY
                val elemType = readLeUInt32(input).toInt()
                val arrLen = readLeUInt64(input)
                skipGgufArrayBody(input, elemType, arrLen)
            }
            else -> false
        }
    }

    private fun skipGgufArrayBody(input: InputStream, elemType: Int, arrLen: Long): Boolean {
        if (arrLen < 0L || arrLen > 10_000_000L) return false
        val scalar = ggufScalarSize(elemType)
        if (scalar > 0L) {
            skipFully(input, scalar * arrLen)
            return true
        }
        for (i in 0L until arrLen) {
            if (!skipGgufValue(input, elemType)) return false
        }
        return true
    }
}
