package page.puzzak.geminilocal

import android.app.ActivityManager
import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import android.system.Os
import android.system.OsConstants
import android.util.Log
import java.io.BufferedInputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import java.util.ArrayDeque
import java.util.Locale
import java.util.concurrent.Callable
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.atomic.AtomicBoolean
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
    private const val NATIVE_STDERR_TAG = "PaiosNativeStderr"
    private const val NATIVE_LOG_BUFFER_MAX = 64
    private const val NATIVE_LOG_MAX_LINE_CHARS = 600
    private const val NATIVE_LOG_INFO_WINDOW_MS = 1000L
    private const val NATIVE_LOG_INFO_MAX_PER_WINDOW = 40
    private const val FLUTTER_PREFS = "FlutterSharedPreferences"
    private const val INFERENCE_WAKELOCK_TIMEOUT_MS = 15L * 60L * 1000L

    val GGUF_MAGIC = byteArrayOf(0x47, 0x47, 0x55, 0x46) // "GGUF"

    private val THINKING_MODEL_REGEX = Regex(
        "(rwkv7-g1|qwen3|qwq|deepseek-r1|\\br1\\b|thinking|reasoning|openthinker|smollm3|phi-4-reasoning|exaone-deep|magistral|cogito|sky-t1|gemma-4|gemma4)",
        RegexOption.IGNORE_CASE
    )

    private val NON_THINKING_MODEL_REGEX = Regex(
        "qwen3.*instruct[-_ ]?25",
        RegexOption.IGNORE_CASE
    )

    private val EXPLICIT_THINKING_REGEX = Regex(
        "(thinking|reasoning)",
        RegexOption.IGNORE_CASE
    )

    private fun isNonThinkingVariant(text: String): Boolean {
        return NON_THINKING_MODEL_REGEX.containsMatchIn(text) &&
            !EXPLICIT_THINKING_REGEX.containsMatchIn(text)
    }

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
    var initializedNpuMode: Int = -1

    @Volatile
    var loadedModelPath: String? = null

    @Volatile
    var loadedModelDesc: String? = null

    @Volatile
    var loadedMmprojPath: String? = null

    @Volatile
    var loadedSupportsVision: Boolean = false

    @Volatile
    var loadedNCtxTrain: Int = 0

    @Volatile
    var loadedSupportsThinking: Boolean = false

    @Volatile
    var loadedUseNpu: Boolean = false

    @Volatile
    var loadedNpuMode: Int = 0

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
    var vramFreeBytes: Long = 0L

    @Volatile
    var vramTotalBytes: Long = 0L

    @Volatile
    var backends: String = ""

    private val inferenceKeepAliveLock = Any()
    private var inferenceKeepAliveCount: Int = 0
    private var inferenceWakeLock: PowerManager.WakeLock? = null

    // ── Native Stderr Capture & Diagnostics Log Ring Buffer (#162) ───────────

    private val nativeStderrPipeInstalled = AtomicBoolean(false)
    private val nativeLogLock = Any()
    private val recentNativeLogs = ArrayDeque<Pair<String, String>>(NATIVE_LOG_BUFFER_MAX)

    @Volatile
    var nativeLogSink: ((level: String, message: String) -> Unit)? = null

    /** Appends a clipped log line to the 64-entry diagnostics ring buffer and forwards it to [nativeLogSink]. */
    fun emitNativeLog(level: String, message: String) {
        val clean = message.trim()
        if (clean.isEmpty()) return
        val normalizedLevel = when (level.lowercase(Locale.ROOT)) {
            "error", "e" -> "error"
            "warn", "warning", "w" -> "warn"
            else -> "info"
        }
        val clipped = if (clean.length > NATIVE_LOG_MAX_LINE_CHARS) {
            clean.substring(0, NATIVE_LOG_MAX_LINE_CHARS) + "…"
        } else {
            clean
        }
        synchronized(nativeLogLock) {
            while (recentNativeLogs.size >= NATIVE_LOG_BUFFER_MAX) {
                recentNativeLogs.removeFirst()
            }
            recentNativeLogs.addLast(normalizedLevel to clipped)
        }
        runCatching {
            nativeLogSink?.invoke(normalizedLevel, clipped)
        }
    }

    /** Replays buffered native diagnostic log entries to a newly attached Flutter log listener. */
    fun replayNativeLogs(sink: (level: String, message: String) -> Unit) {
        val snapshot = synchronized(nativeLogLock) {
            recentNativeLogs.toList()
        }
        for ((level, msg) in snapshot) {
            runCatching { sink(level, msg) }
        }
    }

    private fun classifyNativeLogLevel(line: String): String {
        val lower = line.lowercase(Locale.ROOT)
        return when {
            lower.contains("error") ||
                lower.contains("fail") ||
                lower.contains("abort") ||
                lower.contains("oom") ||
                lower.contains("fatal") -> "error"
            lower.contains("warn") ||
                lower.contains("low") ||
                lower.contains("fallback") -> "warn"
            else -> "info"
        }
    }

    /** Redirects POSIX `stderr` (fd 2) through a pipe once per process so native C++ logs reach Logcat and Flutter. */
    fun installNativeStderrPipe() {
        if (!nativeStderrPipeInstalled.compareAndSet(false, true)) return
        runCatching {
            val pipeFds = Os.pipe()
            val readFd = pipeFds[0]
            val writeFd = pipeFds[1]
            Os.dup2(writeFd, OsConstants.STDERR_FILENO)
            runCatching { Os.close(writeFd) }

            val readerThread = Thread({
                var windowStartMs = SystemClock.elapsedRealtime()
                var infoInWindow = 0
                var lastInfoLine: String? = null
                try {
                    FileInputStream(readFd).bufferedReader().use { reader ->
                        while (true) {
                            val rawLine = reader.readLine() ?: break
                            val segment = if (rawLine.contains('\r')) {
                                rawLine.substringAfterLast('\r')
                            } else {
                                rawLine
                            }
                            val line = segment.trim()
                            if (line.isEmpty()) continue
                            // Skip llama.cpp loading dot spam (e.g. "....")
                            if (line.all { it == '.' || it == ' ' || it == '\t' }) continue

                            val level = classifyNativeLogLevel(line)
                            when (level) {
                                "error" -> Log.e(NATIVE_STDERR_TAG, line)
                                "warn" -> Log.w(NATIVE_STDERR_TAG, line)
                                else -> Log.i(NATIVE_STDERR_TAG, line)
                            }

                            if (level == "info") {
                                if (line == lastInfoLine) continue
                                val now = SystemClock.elapsedRealtime()
                                if (now - windowStartMs >= NATIVE_LOG_INFO_WINDOW_MS) {
                                    windowStartMs = now
                                    infoInWindow = 0
                                }
                                if (infoInWindow >= NATIVE_LOG_INFO_MAX_PER_WINDOW) {
                                    continue
                                }
                                infoInWindow += 1
                                lastInfoLine = line
                            } else {
                                lastInfoLine = null
                            }

                            emitNativeLog(level, line)
                        }
                    }
                } catch (t: Throwable) {
                    Log.w(TAG, "Native stderr reader terminated: ${t.message}")
                } finally {
                    runCatching { Os.close(readFd) }
                }
            }, "paios-native-stderr")
            readerThread.isDaemon = true
            readerThread.start()
        }.onFailure { err ->
            nativeStderrPipeInstalled.set(false)
            Log.w(TAG, "Failed to install native stderr pipe: ${err.message}")
        }
    }

    // ── Keep-Alive WakeLock & Foreground Service ──────────────────────────────

    /** Ref-counted partial WakeLock + foreground service guard keeping GGUF loads and inference alive off-screen. */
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

    /** Decrements the inference keep-alive ref count (or forces release) and stops WakeLock/service when zero. */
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

    // ── Tensor SoC & NPU Kernel Helpers ───────────────────────────────────────

    fun isTensorG6Device(): Boolean {
        val socModel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL else ""
        val board = Build.BOARD ?: ""
        val deviceModel = Build.MODEL ?: ""
        return socModel.contains("G6", ignoreCase = true) ||
            board.contains("santafe", ignoreCase = true) ||
            board.contains("laguna", ignoreCase = true) ||
            board.contains("malibu", ignoreCase = true) ||
            deviceModel.contains("Pixel 11", ignoreCase = true)
    }

    fun isTensorG4Device(): Boolean {
        val socModel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL else ""
        val hardware = Build.HARDWARE ?: ""
        val board = Build.BOARD ?: ""
        val device = Build.DEVICE ?: ""
        val deviceModel = Build.MODEL ?: ""
        val fields = listOf(socModel, hardware, board, device, deviceModel)
        val markers = listOf(
            "gs401",
            "zuma pro",
            "zumapro",
            "tokay",
            "caiman",
            "komodo",
            "comet",
            "tegu",
            "pixel 9"
        )
        return fields.any { field ->
            markers.any { marker -> field.contains(marker, ignoreCase = true) }
        }
    }

    fun getG6KernelsDir(context: Context): File =
        File(context.applicationContext.filesDir, "npu_kernels/g6")

    fun getG4KernelsDir(context: Context): File =
        File(context.applicationContext.filesDir, "g4npu_kernels")

    fun areG6KernelsInstalled(context: Context): Boolean {
        val dir = getG6KernelsDir(context)
        return dir.exists() && (
            File(dir, "manifest.txt").exists() ||
                File(dir, "kernels.manifest").exists() ||
                dir.walkTopDown().any { it.isFile && it.name.endsWith(".bin") }
            )
    }

    fun areG4KernelsInstalled(context: Context): Boolean {
        val dir = getG4KernelsDir(context)
        return File(dir, "manifest.txt").exists() &&
            File(dir, "lfm2moe_d1.bin").length() == 2048L &&
            File(dir, "fx_expert_m16.dgc0").length() > 0L
    }

    fun resolveNpuMode(context: Context, useNpu: Boolean): Int = when {
        !useNpu -> 0
        isTensorG6Device() && areG6KernelsInstalled(context) -> 1
        isTensorG4Device() && areG4KernelsInstalled(context) -> 2
        else -> 0
    }

    private fun resolveKernelsDirForMode(appCtx: Context, npuMode: Int, overrideDir: File?): File =
        (overrideDir ?: if (npuMode == 2) getG4KernelsDir(appCtx) else getG6KernelsDir(appCtx)).apply {
            mkdirs()
        }

    private fun resolvePackCacheDirForMode(appCtx: Context, npuMode: Int): File =
        File(appCtx.cacheDir, if (npuMode == 2) "g4npu" else "g6npu").apply { mkdirs() }

    private fun configureG4HelperEnv(appCtx: Context, npuMode: Int) {
        if (npuMode == 2) {
            runCatching {
                val helperPath = File(appCtx.applicationInfo.nativeLibraryDir, "libg4_helper.so").absolutePath
                Os.setenv("G4_HELPER_EXE", helperPath, true)
            }.onFailure { err ->
                Log.w(TAG, "Failed to set G4_HELPER_EXE: ${err.message}")
            }
        }
    }

    private fun computeGgufTotalSizeMb(modelPath: String?): Long {
        if (modelPath.isNullOrBlank()) return 0L
        return runCatching {
            val file = File(modelPath)
            if (!file.exists() || !file.isFile) return@runCatching 0L
            val shardMatch = SPLIT_SHARD_REGEX.matchEntire(file.name)
            val totalBytes = if (shardMatch != null) {
                val prefix = shardMatch.groupValues[1]
                val parent = file.parentFile
                val shards = parent?.listFiles()?.filter { candidate ->
                    candidate.isFile &&
                        SPLIT_SHARD_REGEX.matchEntire(candidate.name)?.groupValues?.get(1) == prefix
                }
                if (!shards.isNullOrEmpty()) {
                    shards.sumOf { it.length() }
                } else {
                    file.length()
                }
            } else {
                file.length()
            }
            totalBytes / (1024L * 1024L)
        }.getOrDefault(0L)
    }

    /** Sets `G4NPU_MIN_FREE_MB` and `G4NPU_EXPERTS` env vars before Tensor G4 loads to prevent OOM kills. */
    fun configureG4MemoryGuardEnv(appCtx: Context, npuMode: Int, modelPath: String? = null) {
        if (npuMode != 2) return
        runCatching {
            val am = appCtx.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
            val memInfo = ActivityManager.MemoryInfo()
            am?.getMemoryInfo(memInfo)

            val availMb = memInfo.availMem / (1024L * 1024L)
            val totalRamMb = memInfo.totalMem / (1024L * 1024L)
            val modelSizeMb = computeGgufTotalSizeMb(modelPath)

            val baseFloorMb = if (totalRamMb in 1L until 8192L) 4096L else 5120L
            val rawMinFreeMb = maxOf(baseFloorMb, modelSizeMb + 1800L)
            val safeMinFreeMb = if (totalRamMb > 0L) {
                minOf(rawMinFreeMb, (totalRamMb * 75L) / 100L)
            } else {
                rawMinFreeMb
            }

            Os.setenv("G4NPU_MIN_FREE_MB", safeMinFreeMb.toString(), true)

            val disableExperts = !modelPath.isNullOrBlank() && (memInfo.lowMemory || availMb < safeMinFreeMb)
            val expertsMode = if (disableExperts) "0" else "rot"
            Os.setenv("G4NPU_EXPERTS", expertsMode, true)

            val level = if (disableExperts || memInfo.lowMemory) "warn" else "info"
            val msg =
                "[G4NPU] guard: avail=${availMb}MB, total=${totalRamMb}MB, " +
                    "model=${modelSizeMb}MB, minFree=${safeMinFreeMb}MB, experts=$expertsMode"
            if (level == "warn") {
                Log.w(TAG, msg)
            } else {
                Log.i(TAG, msg)
            }
            emitNativeLog(level, msg)
        }.onFailure { err ->
            Log.w(TAG, "Failed to configure G4 memory guard env: ${err.message}")
        }
    }

    private fun updateVramFromJson(json: JSONObject) {
        val total = json.optLong("vramTotalBytes", 0L)
        val free = json.optLong("vramFreeBytes", 0L)
        if (total > 0L) {
            vramTotalBytes = total
            vramFreeBytes = free.coerceAtLeast(0L)
        }
    }

    // ── Native Lifecycle Helpers (call on nativeExecutor) ─────────────────────

    /** Initializes the native backend synchronously (must run on [nativeExecutor]) and caches backend/VRAM flags. */
    fun initBackendSync(context: Context, enableG6Npu: Boolean): JSONObject =
        initBackendSync(context, resolveNpuMode(context, enableG6Npu))

    /** Initializes the native backend synchronously (must run on [nativeExecutor]) and caches backend/VRAM flags. */
    fun initBackendSync(
        context: Context,
        npuMode: Int = 0,
        kernelsDir: File? = null
    ): JSONObject {
        val appCtx = context.applicationContext
        val effectiveKernelsDir = resolveKernelsDirForMode(appCtx, npuMode, kernelsDir)
        val packCacheDir = resolvePackCacheDirForMode(appCtx, npuMode)
        configureG4HelperEnv(appCtx, npuMode)
        val raw = PaiosLlamaBridge.nativeInitBackend(
            effectiveKernelsDir.absolutePath,
            packCacheDir.absolutePath,
            npuMode
        )
        configureG4MemoryGuardEnv(appCtx, npuMode)
        val json = JSONObject(raw)
        if (json.optBoolean("ok", false)) {
            backendInitialized = true
            initializedNpuMode = npuMode
            npuActive = json.optBoolean("npu_active", false)
            gpuActive = json.optBoolean("gpu_active", gpuActive)
            if (json.has("vulkan_available")) {
                vulkanAvailable = json.optBoolean("vulkan_available", false)
            }
            backends = json.optString("backends", backends)
            updateVramFromJson(json)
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
        gpuLayerPercent: Int,
        mmprojPath: String = ""
    ): JSONObject = loadModelSync(
        context = context,
        modelPath = modelPath,
        nCtx = nCtx,
        nThreads = nThreads,
        nThreadsBatch = nThreadsBatch,
        npuMode = resolveNpuMode(context, useNpu),
        useGpu = useGpu,
        kvCacheType = kvCacheType,
        gpuLayerPercent = gpuLayerPercent,
        mmprojPath = mmprojPath
    )

    /** Loads a GGUF model (and optional vision projector) synchronously on [nativeExecutor] under keep-alive protection. */
    fun loadModelSync(
        context: Context,
        modelPath: String,
        nCtx: Int,
        nThreads: Int,
        nThreadsBatch: Int,
        npuMode: Int = 0,
        useGpu: Boolean = false,
        kvCacheType: Int = 0,
        gpuLayerPercent: Int = 100,
        mmprojPath: String = "",
        kernelsDir: File? = null
    ): JSONObject {
        val appCtx = context.applicationContext
        acquireInferenceKeepAlive(appCtx, "Loading local AI model…")
        try {
            val effectiveKernelsDir = resolveKernelsDirForMode(appCtx, npuMode, kernelsDir)
            val packCacheDir = resolvePackCacheDirForMode(appCtx, npuMode)
            if (!backendInitialized || initializedNpuMode != npuMode) {
                configureG4HelperEnv(appCtx, npuMode)
                val initRaw = PaiosLlamaBridge.nativeInitBackend(
                    effectiveKernelsDir.absolutePath,
                    packCacheDir.absolutePath,
                    npuMode
                )
                val initJson = JSONObject(initRaw)
                if (initJson.optBoolean("ok", false)) {
                    backendInitialized = true
                    initializedNpuMode = npuMode
                    if (initJson.has("vulkan_available")) {
                        vulkanAvailable = initJson.optBoolean("vulkan_available", false)
                    }
                    backends = initJson.optString("backends", backends)
                    updateVramFromJson(initJson)
                }
            }

            // Clear cached model state before C++ calls unload_locked() so callers never see stale state on failure
            clearLoadedState()
            configureG4MemoryGuardEnv(appCtx, npuMode, modelPath)

            val raw = PaiosLlamaBridge.nativeLoadModel(
                modelPath,
                nCtx,
                nThreads,
                nThreadsBatch,
                npuMode,
                useGpu,
                kvCacheType,
                gpuLayerPercent,
                mmprojPath
            )
            val json = JSONObject(raw)
            if (json.optBoolean("ok", false)) {
                loadedModelPath = modelPath
                loadedModelDesc = json.optString("model_desc", "")
                loadedNCtxTrain = json.optInt("n_ctx_train", 0)
                loadedSupportsThinking = detectGgufSupportsThinking(modelPath, loadedModelDesc)
                loadedSupportsVision = json.optBoolean("supports_vision", false)
                val parsedMmproj = json.optString("mmproj_path", "").trim()
                loadedMmprojPath = when {
                    parsedMmproj.isNotEmpty() -> parsedMmproj
                    loadedSupportsVision && mmprojPath.isNotBlank() -> mmprojPath
                    else -> null
                }
                loadedNpuMode = npuMode
                loadedUseNpu = npuMode != 0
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
                updateVramFromJson(json)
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

    /** Unloads the active native model synchronously (must run on [nativeExecutor]) and clears cached state. */
    fun unloadModelSync() {
        if (PaiosLlamaBridge.isLibraryLoaded) {
            PaiosLlamaBridge.nativeUnloadModel()
        }
        clearLoadedState()
    }

    fun clearLoadedState() {
        loadedModelPath = null
        loadedModelDesc = null
        loadedMmprojPath = null
        loadedSupportsVision = false
        loadedNCtxTrain = 0
        loadedSupportsThinking = false
        loadedUseNpu = false
        loadedNpuMode = 0
        loadedUseGpu = false
        npuActive = false
        gpuActive = false
    }

    /** Signals the native generation loop to abort via an atomic flag; safe to call from any thread. */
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
        npuMode: Int,
        useGpu: Boolean,
        nCtx: Int,
        kvCacheType: Int,
        gpuLayerPercent: Int,
        nThreads: Int,
        mmprojPath: String = ""
    ): Boolean {
        val currentPath = loadedModelPath ?: return false
        val samePath = currentPath == modelPath || runCatching {
            File(currentPath).canonicalPath == File(modelPath).canonicalPath
        }.getOrDefault(false)
        if (!samePath) return false
        val currentMmproj = loadedMmprojPath.orEmpty()
        val sameMmproj = currentMmproj == mmprojPath || (currentMmproj.isNotEmpty() && mmprojPath.isNotEmpty() && runCatching {
            File(currentMmproj).canonicalPath == File(mmprojPath).canonicalPath
        }.getOrDefault(false))
        return sameMmproj &&
            loadedNpuMode == npuMode &&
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

        val mmprojPath = (prefs.getString("flutter.llamaMmprojPath", null)
            ?: prefs.getString("llamaMmprojPath", null))?.trim().orEmpty()
        val npuMode = resolveNpuMode(appCtx, useNpu)

        if (isMatchingModelLoaded(modelPath, npuMode, useGpu, nCtx, kvCacheType, gpuLayerPercent, nThreads, mmprojPath)) {
            return true
        }

        return try {
            nativeExecutor.submit(Callable<Boolean> {
                if (isMatchingModelLoaded(modelPath, npuMode, useGpu, nCtx, kvCacheType, gpuLayerPercent, nThreads, mmprojPath)) {
                    return@Callable true
                }
                val json = loadModelSync(
                    context = appCtx,
                    modelPath = modelPath,
                    nCtx = nCtx,
                    nThreads = nThreads,
                    nThreadsBatch = 0,
                    npuMode = npuMode,
                    useGpu = useGpu,
                    kvCacheType = kvCacheType,
                    gpuLayerPercent = gpuLayerPercent,
                    mmprojPath = mmprojPath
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
        imagePath: String = "",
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
                    grammar = grammar,
                    imagePath = imagePath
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
        val fileName = File(modelPath).name
        if (isNonThinkingVariant(fileName) ||
            (!modelDesc.isNullOrBlank() && isNonThinkingVariant(modelDesc))
        ) {
            return false
        }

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
