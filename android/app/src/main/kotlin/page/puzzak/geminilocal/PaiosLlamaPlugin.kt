package page.puzzak.geminilocal

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.os.SystemClock
import android.provider.OpenableColumns
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.BufferedInputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

class PaiosLlamaPlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler,
    ActivityAware,
    PluginRegistry.ActivityResultListener {

    companion object {
        private const val TAG = "PaiosLlamaPlugin"
        private const val METHOD_CHANNEL = "page.puzzak.paios/llama"
        private const val EVENT_CHANNEL = "page.puzzak.paios/llama_events"
        private const val DOWNLOAD_EVENT_CHANNEL = "page.puzzak.paios/llama_download_events"
        private const val REQUEST_PICK_GGUF = 4209
        private const val PARALLEL_CONNECTIONS = 3
        private const val PARALLEL_MIN_BYTES = 8L * 1024L * 1024L
        private const val DOWNLOAD_BUFFER_BYTES = 1024 * 1024
        private const val STORAGE_HEADROOM_BYTES = 256L * 1024L * 1024L
        private const val MAX_REDIRECTS = 8
        private const val PROGRESS_EMIT_INTERVAL_MS = 250L
        private const val MAX_SESSION_STATE_FILES = 3
        private const val INFERENCE_WAKELOCK_TIMEOUT_MS = 15L * 60L * 1000L
        private val GGUF_MAGIC = byteArrayOf(0x47, 0x47, 0x55, 0x46) // "GGUF"
        private val THINKING_MODEL_REGEX = Regex(
            "(rwkv7-g1|qwen3|qwq|deepseek-r1|\\br1\\b|thinking|reasoning|openthinker|smollm3|phi-4-reasoning|exaone-deep|magistral|cogito|sky-t1|gemma-4|gemma4)",
            RegexOption.IGNORE_CASE
        )
    }

    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var downloadEventChannel: EventChannel
    private lateinit var appContext: Context

    private lateinit var modelsDir: File
    private lateinit var kernelsDir: File
    private lateinit var packCacheDir: File
    private lateinit var stateCacheDir: File

    private val mainHandler = Handler(Looper.getMainLooper())
    private var nativeExecutor: ExecutorService = newNativeExecutor()
    private var pluginScope = CoroutineScope(Dispatchers.IO + SupervisorJob())

    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingPickResult: MethodChannel.Result? = null

    @Volatile
    private var backendInitialized: Boolean = false

    @Volatile
    private var loadedModelPath: String? = null

    @Volatile
    private var loadedModelDesc: String? = null

    @Volatile
    private var loadedNCtxTrain: Int = 0

    @Volatile
    private var loadedSupportsThinking: Boolean = false

    @Volatile
    private var npuActive: Boolean = false

    @Volatile
    private var gpuActive: Boolean = false

    @Volatile
    private var vulkanAvailable: Boolean = false

    @Volatile
    private var backends: String = ""

    @Volatile
    private var currentStreamCancelled: AtomicBoolean? = null

    @Volatile
    private var downloadEventSink: EventChannel.EventSink? = null

    @Volatile
    private var activeDownloadJob: Job? = null

    @Volatile
    private var activeDownloadId: String? = null

    private val downloadGen = AtomicLong(0L)
    private val activeDownloadCancelDeletePartial = AtomicBoolean(false)
    private val activeDownloadConnections = CopyOnWriteArrayList<HttpURLConnection>()
    private val downloadMetaLock = Any()
    private val inferenceKeepAliveLock = Any()
    private var inferenceKeepAliveCount: Int = 0
    private var inferenceWakeLock: PowerManager.WakeLock? = null

    private fun newNativeExecutor(): ExecutorService =
        Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "paios-llama-native").apply { isDaemon = true }
        }

    // ── FlutterPlugin ─────────────────────────────────────────────────────────

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        modelsDir = File(appContext.filesDir, "gguf_models")
        kernelsDir = File(appContext.filesDir, "npu_kernels/g6")
        packCacheDir = File(appContext.cacheDir, "g6npu")
        stateCacheDir = File(appContext.cacheDir, "llama_state")

        if (nativeExecutor.isShutdown) {
            nativeExecutor = newNativeExecutor()
        }
        pluginScope = CoroutineScope(Dispatchers.IO + SupervisorJob())

        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL)
        eventChannel.setStreamHandler(this)

        downloadEventChannel = EventChannel(binding.binaryMessenger, DOWNLOAD_EVENT_CHANNEL)
        downloadEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                downloadEventSink = events
            }

            override fun onCancel(arguments: Any?) {
                downloadEventSink = null
            }
        })
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        downloadEventChannel.setStreamHandler(null)
        downloadEventSink = null
        currentStreamCancelled?.set(true)
        abortActiveDownloadConnections()
        activeDownloadJob?.cancel()
        activeDownloadJob = null
        activeDownloadId = null
        PaiosBackgroundService.setDownloadActive(appContext, false, null)
        PaiosBackgroundService.setServerActive(appContext, false)
        releaseInferenceKeepAlive(force = true)
        if (PaiosLlamaBridge.isLibraryLoaded) {
            PaiosLlamaBridge.nativeCancel()
        }
        pluginScope.cancel()
        nativeExecutor.shutdown()
    }

    // ── ActivityAware ─────────────────────────────────────────────────────────

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        activityBinding = binding
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivity() {
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        activityBinding = binding
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
        activity = null
    }

    // ── ActivityResultListener ────────────────────────────────────────────────

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_PICK_GGUF) return false
        val result = pendingPickResult ?: return true
        pendingPickResult = null

        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            result.success(null)
            return true
        }

        val uri = data.data!!
        importGgufFromUri(uri, result)
        return true
    }

    // ── MethodChannel.MethodCallHandler ───────────────────────────────────────

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getDeviceInfo" -> result.success(buildDeviceInfo())

            "initBackend" -> {
                val enableG6Npu = call.argument<Boolean>("enableG6Npu") ?: false
                handleInitBackend(enableG6Npu, result)
            }

            "loadModel" -> {
                val modelPath = call.argument<String>("modelPath") ?: call.argument<String>("path")
                if (modelPath.isNullOrBlank()) {
                    result.error("BAD_ARGS", "modelPath is required", null)
                    return
                }
                val nCtx = call.argument<Number>("nCtx")?.toInt() ?: 4096
                val nThreads = call.argument<Number>("nThreads")?.toInt() ?: 0
                val nThreadsBatch = call.argument<Number>("nThreadsBatch")?.toInt() ?: 0
                val useNpu = call.argument<Boolean>("useNpu") ?: false
                val useGpu = call.argument<Boolean>("useGpu") ?: false
                val kvCacheType = call.argument<Number>("kvCacheType")?.toInt() ?: 0
                val gpuLayerPercent = call.argument<Number>("gpuLayerPercent")?.toInt() ?: 100
                handleLoadModel(
                    modelPath,
                    nCtx,
                    nThreads,
                    nThreadsBatch,
                    useNpu,
                    useGpu,
                    kvCacheType,
                    gpuLayerPercent,
                    result
                )
            }

            "unloadModel" -> handleUnloadModel(result)

            "cancel" -> {
                if (PaiosLlamaBridge.isLibraryLoaded) {
                    PaiosLlamaBridge.nativeCancel()
                }
                result.success(true)
            }

            "formatChat" -> {
                val roles = call.argument<List<String>>("roles")
                val contents = call.argument<List<String>>("contents")
                if (roles == null || contents == null || roles.size != contents.size) {
                    result.error("BAD_ARGS", "roles and contents must be equal-length string lists", null)
                    return
                }
                handleFormatChat(roles, contents, result)
            }

            "listLocalModels" -> handleListLocalModels(result)

            "deleteLocalModel" -> {
                val path = call.argument<String>("path")
                if (path.isNullOrBlank()) {
                    result.error("BAD_ARGS", "path is required", null)
                    return
                }
                handleDeleteLocalModel(path, result)
            }

            "deleteNpuKernels" -> handleDeleteNpuKernels(result)

            "pickGgufFile" -> handlePickGgufFile(result)

            "getStorageBreakdown" -> handleGetStorageBreakdown(result)

            "clearNpuPackCache" -> handleClearNpuPackCache(result)

            "clearTempMediaCache" -> handleClearTempMediaCache(result)

            "saveSessionState" -> {
                val sessionId = call.argument<String>("sessionId")
                    ?: call.argument<String>("chatId")
                    ?: call.argument<String>("key")
                if (sessionId.isNullOrBlank()) {
                    result.error("BAD_ARGS", "sessionId is required", null)
                    return
                }
                handleSaveSessionState(sessionId, result)
            }

            "loadSessionState" -> {
                val sessionId = call.argument<String>("sessionId")
                    ?: call.argument<String>("chatId")
                    ?: call.argument<String>("key")
                if (sessionId.isNullOrBlank()) {
                    result.error("BAD_ARGS", "sessionId is required", null)
                    return
                }
                handleLoadSessionState(sessionId, result)
            }

            "clearSessionStateCache" -> handleClearSessionStateCache(result)

            "setServerKeepAlive" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                PaiosBackgroundService.setServerActive(appContext, enabled)
                result.success(true)
            }

            "startParallelDownload" -> {
                val id = call.argument<String>("id")
                val name = call.argument<String>("name") ?: id ?: "model"
                val filename = call.argument<String>("filename")
                val url = call.argument<String>("url")
                val hfToken = call.argument<String>("hfToken")
                if (id.isNullOrBlank() || filename.isNullOrBlank() || url.isNullOrBlank()) {
                    result.error("BAD_ARGS", "id, filename, and url are required", null)
                    return
                }
                handleStartParallelDownload(id, name, filename, url, hfToken, result)
            }

            "cancelParallelDownload" -> {
                val deletePartial = call.argument<Boolean>("deletePartial") ?: false
                handleCancelParallelDownload(deletePartial, result)
            }

            else -> result.notImplemented()
        }
    }

    // ── EventChannel.StreamHandler ────────────────────────────────────────────

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        if (events == null) return

        val args = arguments as? Map<*, *>
        val prompt = args?.get("prompt") as? String ?: ""
        val maxTokens = (args?.get("maxTokens") as? Number)?.toInt() ?: 1024
        val temperature = (args?.get("temperature") as? Number)?.toFloat() ?: 0.7f
        val topK = (args?.get("topK") as? Number)?.toInt() ?: 40
        val seed = (args?.get("seed") as? Number)?.toInt() ?: -1
        val nKeep = (args?.get("nKeep") as? Number)?.toInt() ?: 0
        val seqId = (args?.get("seqId") as? Number)?.toInt() ?: 0
        val grammar = args?.get("grammar") as? String ?: ""

        val cancelled = AtomicBoolean(false)
        currentStreamCancelled?.set(true)
        currentStreamCancelled = cancelled

        mainHandler.post {
            if (!cancelled.get()) {
                events.success(mapOf("status" to "Loading"))
            }
        }

        if (!PaiosLlamaBridge.isLibraryLoaded) {
            val err = PaiosLlamaBridge.loadError ?: "Native library libpaios_llama.so is not loaded"
            mainHandler.post {
                if (!cancelled.get()) {
                    events.success(mapOf("status" to "Error", "error" to err))
                    events.endOfStream()
                }
            }
            return
        }

        nativeExecutor.execute {
            val startTimeMs = SystemClock.elapsedRealtime()
            val sb = StringBuilder()
            var streamedTokenCount = 0

            val callback = object : PaiosLlamaBridge.StreamCallback {
                override fun onPrefillProgress(processed: Int, total: Int) {
                    mainHandler.post {
                        if (!cancelled.get()) {
                            events.success(
                                mapOf(
                                    "status" to "Loading",
                                    "prefillProcessed" to processed,
                                    "prefillTotal" to total
                                )
                            )
                        }
                    }
                }

                override fun onToken(token: String) {
                    streamedTokenCount += 1
                    val currentTokenCount = streamedTokenCount
                    val elapsedMs = maxOf(1L, SystemClock.elapsedRealtime() - startTimeMs)
                    sb.append(token)
                    val fullText = sb.toString()
                    mainHandler.post {
                        if (!cancelled.get()) {
                            events.success(
                                mapOf(
                                    "status" to "Streaming",
                                    "response" to mapOf(
                                        "chunk" to token,
                                        "text" to fullText,
                                        "tokenCount" to currentTokenCount,
                                        "generationTimeMs" to elapsedMs
                                    )
                                )
                            )
                        }
                    }
                }

                override fun onDone(promptTokens: Int, genTokens: Int, ttftMs: Long, tps: Double) {
                    val finalTokenCount = if (genTokens > 0) genTokens else streamedTokenCount
                    val elapsedMs = maxOf(1L, SystemClock.elapsedRealtime() - startTimeMs)
                    val fullText = sb.toString()
                    mainHandler.post {
                        if (!cancelled.get()) {
                            events.success(
                                mapOf(
                                    "status" to "Done",
                                    "response" to mapOf(
                                        "text" to fullText,
                                        "tokenCount" to finalTokenCount,
                                        "generationTimeMs" to elapsedMs,
                                        "promptTokens" to promptTokens,
                                        "ttftMs" to ttftMs,
                                        "tps" to tps,
                                        "reason" to "stop"
                                    )
                                )
                            )
                            events.endOfStream()
                        }
                    }
                }

                override fun onError(error: String) {
                    mainHandler.post {
                        if (!cancelled.get()) {
                            events.success(
                                mapOf(
                                    "status" to "Error",
                                    "error" to error
                                )
                            )
                            events.endOfStream()
                        }
                    }
                }
            }

            val keepAliveLabel = if (seqId == 1) "Preparing chat title…" else "Generating local AI response…"
            acquireInferenceKeepAlive(keepAliveLabel)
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
                mainHandler.post {
                    if (!cancelled.get()) {
                        events.success(
                            mapOf(
                                "status" to "Error",
                                "error" to (t.message ?: t.javaClass.simpleName)
                            )
                        )
                        events.endOfStream()
                    }
                }
            } finally {
                releaseInferenceKeepAlive()
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        currentStreamCancelled?.set(true)
        currentStreamCancelled = null
        if (PaiosLlamaBridge.isLibraryLoaded) {
            PaiosLlamaBridge.nativeCancel()
        }
    }

    // ── Device / SoC Detection ────────────────────────────────────────────────

    private fun readMemoryInfo(): Triple<Long, Long, Boolean> = runCatching {
        val am = appContext.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
            ?: return@runCatching Triple(0L, 0L, false)
        val memInfo = ActivityManager.MemoryInfo()
        am.getMemoryInfo(memInfo)
        Triple(memInfo.totalMem, memInfo.availMem, memInfo.lowMemory)
    }.getOrDefault(Triple(0L, 0L, false))

    private fun readStorageStats(): Pair<Long, Long> = runCatching {
        val stat = StatFs(appContext.filesDir.absolutePath)
        Pair(stat.availableBytes, stat.totalBytes)
    }.getOrDefault(Pair(0L, 0L))

    private fun readThermalStatus(): Int = runCatching {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
            pm?.currentThermalStatus ?: 0
        } else {
            0
        }
    }.getOrDefault(0)

    private fun dirSizeAndCount(dir: File): Pair<Long, Int> = runCatching {
        if (!dir.exists()) return@runCatching Pair(0L, 0)
        var totalBytes = 0L
        var fileCount = 0
        dir.walkTopDown()
            .onFail { _, _ -> }
            .forEach { file ->
                if (file.isFile) {
                    totalBytes += file.length()
                    fileCount += 1
                }
            }
        Pair(totalBytes, fileCount)
    }.getOrDefault(Pair(0L, 0))

    private fun buildDeviceInfo(): Map<String, Any?> {
        val socModel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL else ""
        val board = Build.BOARD ?: ""
        val hardware = Build.HARDWARE ?: ""
        val deviceModel = Build.MODEL ?: ""
        val abi = Build.SUPPORTED_ABIS.firstOrNull() ?: ""

        val hasEdgeTpuLib =
            File("/vendor/lib64/libedgetpu_litert.so").exists() ||
                File("/system_ext/lib64/libedgetpu_litert.so").exists()

        val isTensorG6 =
            socModel.contains("G6", ignoreCase = true) ||
                board.contains("santafe", ignoreCase = true) ||
                board.contains("laguna", ignoreCase = true) ||
                board.contains("malibu", ignoreCase = true) ||
                deviceModel.contains("Pixel 11", ignoreCase = true)

        val kernelsInstalled = kernelsDir.exists() && (
            File(kernelsDir, "manifest.txt").exists() ||
                File(kernelsDir, "kernels.manifest").exists() ||
                kernelsDir.walkTopDown().any { it.isFile && it.name.endsWith(".bin") }
            )

        val (totalRamBytes, availRamBytes, lowMemory) = readMemoryInfo()
        val (freeStorageBytes, totalStorageBytes) = readStorageStats()
        val thermalStatus = readThermalStatus()

        return mapOf(
            "abi" to abi,
            "socModel" to socModel,
            "deviceModel" to deviceModel,
            "board" to board,
            "hardware" to hardware,
            "isTensorG6" to isTensorG6,
            "hasEdgeTpuLib" to hasEdgeTpuLib,
            "kernelsDir" to kernelsDir.absolutePath,
            "modelsDir" to modelsDir.absolutePath,
            "packCacheDir" to packCacheDir.absolutePath,
            "kernelsInstalled" to kernelsInstalled,
            "libraryLoaded" to PaiosLlamaBridge.isLibraryLoaded,
            "loadError" to PaiosLlamaBridge.loadError,
            "loadedModelPath" to loadedModelPath,
            "loadedModelDesc" to loadedModelDesc,
            "nCtxTrain" to loadedNCtxTrain,
            "supportsThinking" to loadedSupportsThinking,
            "cpuCores" to Runtime.getRuntime().availableProcessors(),
            "npuActive" to npuActive,
            "gpuActive" to gpuActive,
            "vulkanAvailable" to vulkanAvailable,
            "thermalStatus" to thermalStatus,
            "backends" to backends,
            "totalRamBytes" to totalRamBytes,
            "availRamBytes" to availRamBytes,
            "lowMemory" to lowMemory,
            "freeStorageBytes" to freeStorageBytes,
            "totalStorageBytes" to totalStorageBytes
        )
    }

    // ── Native Operations ─────────────────────────────────────────────────────

    private fun handleInitBackend(enableG6Npu: Boolean, result: MethodChannel.Result) {
        if (!PaiosLlamaBridge.isLibraryLoaded) {
            result.success(
                mapOf(
                    "ok" to false,
                    "error" to (PaiosLlamaBridge.loadError ?: "Native library libpaios_llama.so is not loaded")
                )
            )
            return
        }

        nativeExecutor.execute {
            try {
                kernelsDir.mkdirs()
                packCacheDir.mkdirs()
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
                val map = LinkedHashMap(jsonObjectToMap(json))
                if (json.has("vulkan_available")) {
                    map["vulkanAvailable"] = json.optBoolean("vulkan_available", false)
                }
                mainHandler.post { result.success(map) }
            } catch (t: Throwable) {
                Log.e(TAG, "initBackend failed", t)
                mainHandler.post {
                    result.error("INIT_BACKEND_ERROR", t.message ?: t.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun handleLoadModel(
        modelPath: String,
        nCtx: Int,
        nThreads: Int,
        nThreadsBatch: Int,
        useNpu: Boolean,
        useGpu: Boolean,
        kvCacheType: Int,
        gpuLayerPercent: Int,
        result: MethodChannel.Result
    ) {
        if (!PaiosLlamaBridge.isLibraryLoaded) {
            result.success(
                mapOf(
                    "ok" to false,
                    "error" to (PaiosLlamaBridge.loadError ?: "Native library libpaios_llama.so is not loaded")
                )
            )
            return
        }

        if (PaiosLlamaBridge.isLibraryLoaded) {
            PaiosLlamaBridge.nativeCancel()
        }

        nativeExecutor.execute {
            acquireInferenceKeepAlive("Loading local AI model…")
            try {
                kernelsDir.mkdirs()
                packCacheDir.mkdirs()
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

                // Clear cached model state before C++ calls unload_locked() so Dart never sees stale state on failure
                loadedModelPath = null
                loadedModelDesc = null
                loadedNCtxTrain = 0
                loadedSupportsThinking = false
                npuActive = false
                gpuActive = false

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
                    npuActive = json.optBoolean("npu_active", false)
                    gpuActive = json.optBoolean("gpu_active", false)
                    if (json.has("vulkan_available")) {
                        vulkanAvailable = json.optBoolean("vulkan_available", false)
                    }
                    backends = json.optString("backends", backends)
                } else {
                    loadedModelPath = null
                    loadedModelDesc = null
                    loadedNCtxTrain = 0
                    loadedSupportsThinking = false
                    npuActive = false
                    gpuActive = false
                }
                val map = LinkedHashMap(jsonObjectToMap(json))
                if (json.has("vulkan_available")) {
                    map["vulkanAvailable"] = json.optBoolean("vulkan_available", false)
                }
                if (json.has("n_ctx_train")) {
                    map["nCtxTrain"] = json.optInt("n_ctx_train", 0)
                }
                map["supportsThinking"] = loadedSupportsThinking
                mainHandler.post { result.success(map) }
            } catch (t: Throwable) {
                loadedModelPath = null
                loadedModelDesc = null
                loadedNCtxTrain = 0
                loadedSupportsThinking = false
                npuActive = false
                gpuActive = false
                Log.e(TAG, "loadModel failed", t)
                mainHandler.post {
                    result.error("LOAD_MODEL_ERROR", t.message ?: t.javaClass.simpleName, null)
                }
            } finally {
                releaseInferenceKeepAlive()
            }
        }
    }

    private fun handleUnloadModel(result: MethodChannel.Result) {
        if (PaiosLlamaBridge.isLibraryLoaded) {
            PaiosLlamaBridge.nativeCancel()
        }
        nativeExecutor.execute {
            try {
                if (PaiosLlamaBridge.isLibraryLoaded) {
                    PaiosLlamaBridge.nativeUnloadModel()
                }
                loadedModelPath = null
                loadedModelDesc = null
                loadedNCtxTrain = 0
                loadedSupportsThinking = false
                npuActive = false
                gpuActive = false
                mainHandler.post { result.success(true) }
            } catch (t: Throwable) {
                Log.e(TAG, "unloadModel failed", t)
                mainHandler.post {
                    result.error("UNLOAD_MODEL_ERROR", t.message ?: t.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun handleFormatChat(
        roles: List<String>,
        contents: List<String>,
        result: MethodChannel.Result
    ) {
        if (!PaiosLlamaBridge.isLibraryLoaded) {
            result.error(
                "LIB_NOT_LOADED",
                PaiosLlamaBridge.loadError ?: "Native library libpaios_llama.so is not loaded",
                null
            )
            return
        }

        nativeExecutor.execute {
            try {
                val formatted = PaiosLlamaBridge.nativeFormatChat(
                    roles.toTypedArray(),
                    contents.toTypedArray()
                )
                mainHandler.post { result.success(formatted) }
            } catch (t: Throwable) {
                Log.e(TAG, "formatChat failed", t)
                mainHandler.post {
                    result.error("FORMAT_CHAT_ERROR", t.message ?: t.javaClass.simpleName, null)
                }
            }
        }
    }

    // ── Local Model & Kernel File Management ──────────────────────────────────

    private fun handleListLocalModels(result: MethodChannel.Result) {
        pluginScope.launch {
            val models = try {
                if (!modelsDir.exists()) {
                    emptyList()
                } else {
                    modelsDir.listFiles()
                        ?.filter { it.isFile && it.name.endsWith(".gguf", ignoreCase = true) }
                        ?.sortedBy { it.name.lowercase() }
                        ?.map { file ->
                            mapOf<String, Any>(
                                "name" to file.name,
                                "path" to file.absolutePath,
                                "sizeBytes" to file.length()
                            )
                        }
                        ?: emptyList()
                }
            } catch (e: Exception) {
                Log.e(TAG, "listLocalModels failed", e)
                emptyList()
            }
            withContext(Dispatchers.Main) {
                result.success(models)
            }
        }
    }

    private fun handleDeleteLocalModel(path: String, result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                val canonicalBase = modelsDir.canonicalFile.path.trimEnd(File.separatorChar) + File.separator
                val targetFile = File(path).canonicalFile
                if (!targetFile.path.startsWith(canonicalBase)) {
                    withContext(Dispatchers.Main) {
                        result.error(
                            "INVALID_PATH",
                            "Refusing to delete file outside models directory",
                            null
                        )
                    }
                    return@launch
                }

                val currentlyLoaded = loadedModelPath?.let {
                    runCatching { File(it).canonicalPath }.getOrNull()
                }
                if (currentlyLoaded != null && currentlyLoaded == targetFile.path) {
                    if (PaiosLlamaBridge.isLibraryLoaded) {
                        PaiosLlamaBridge.nativeCancel()
                    }
                    val unloadFuture = nativeExecutor.submit {
                        if (PaiosLlamaBridge.isLibraryLoaded) {
                            PaiosLlamaBridge.nativeUnloadModel()
                        }
                        loadedModelPath = null
                        loadedModelDesc = null
                        loadedNCtxTrain = 0
                        npuActive = false
                        gpuActive = false
                    }
                    unloadFuture.get()
                }

                val deleted = if (targetFile.exists() && targetFile.isFile) {
                    targetFile.delete()
                } else {
                    false
                }
                withContext(Dispatchers.Main) {
                    result.success(deleted)
                }
            } catch (e: Exception) {
                Log.e(TAG, "deleteLocalModel failed", e)
                withContext(Dispatchers.Main) {
                    result.error("DELETE_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun handleDeleteNpuKernels(result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                if (kernelsDir.exists()) {
                    kernelsDir.deleteRecursively()
                }
                if (packCacheDir.exists()) {
                    packCacheDir.deleteRecursively()
                }
                withContext(Dispatchers.Main) {
                    result.success(true)
                }
            } catch (e: Exception) {
                Log.e(TAG, "deleteNpuKernels failed", e)
                withContext(Dispatchers.Main) {
                    result.error("DELETE_KERNELS_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun handleGetStorageBreakdown(result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                var ggufModelsBytes = 0L
                var ggufModelsCount = 0
                if (modelsDir.exists()) {
                    runCatching {
                        modelsDir.listFiles()?.forEach { file ->
                            if (file.isFile && file.name.endsWith(".gguf", ignoreCase = true)) {
                                ggufModelsBytes += file.length()
                                ggufModelsCount += 1
                            }
                        }
                    }
                }

                val (npuKernelsBytes, _) = dirSizeAndCount(kernelsDir)
                val (npuPackCacheBytes, _) = dirSizeAndCount(packCacheDir)

                val chatImageDirs = listOfNotNull(
                    File(appContext.cacheDir, "paios_api_images"),
                    appContext.filesDir.parentFile?.let { File(it, "app_flutter/chat_images") },
                    File(appContext.filesDir, "chat_images")
                )
                var chatImagesBytes = 0L
                var chatImagesCount = 0
                for (dir in chatImageDirs) {
                    val (bytes, count) = dirSizeAndCount(dir)
                    chatImagesBytes += bytes
                    chatImagesCount += count
                }

                var hiveDbBytes = 0L
                val appFlutterDir = appContext.filesDir.parentFile?.let { File(it, "app_flutter") }
                if (appFlutterDir != null && appFlutterDir.exists()) {
                    runCatching {
                        appFlutterDir.listFiles()?.forEach { file ->
                            if (
                                file.isFile &&
                                (file.name.endsWith(".hive", ignoreCase = true) ||
                                    file.name.endsWith(".lock", ignoreCase = true))
                            ) {
                                hiveDbBytes += file.length()
                            }
                        }
                    }
                }

                val (freeStorageBytes, totalStorageBytes) = readStorageStats()
                val (totalRamBytes, availRamBytes, _) = readMemoryInfo()

                val breakdown = mapOf<String, Any>(
                    "ggufModelsBytes" to ggufModelsBytes,
                    "ggufModelsCount" to ggufModelsCount,
                    "npuKernelsBytes" to npuKernelsBytes,
                    "npuPackCacheBytes" to npuPackCacheBytes,
                    "chatImagesBytes" to chatImagesBytes,
                    "chatImagesCount" to chatImagesCount,
                    "hiveDbBytes" to hiveDbBytes,
                    "freeStorageBytes" to freeStorageBytes,
                    "totalStorageBytes" to totalStorageBytes,
                    "totalRamBytes" to totalRamBytes,
                    "availRamBytes" to availRamBytes
                )
                mainHandler.post { result.success(breakdown) }
            } catch (e: Exception) {
                Log.e(TAG, "getStorageBreakdown failed", e)
                mainHandler.post {
                    result.error("STORAGE_BREAKDOWN_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun handleClearNpuPackCache(result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                var freedBytes = 0L
                if (packCacheDir.exists()) {
                    packCacheDir.listFiles()?.forEach { child ->
                        if (child.isFile) {
                            val size = child.length()
                            if (child.delete()) {
                                freedBytes += size
                            }
                        } else if (child.isDirectory) {
                            val (dirBytes, _) = dirSizeAndCount(child)
                            if (child.deleteRecursively()) {
                                freedBytes += dirBytes
                            }
                        }
                    }
                }
                mainHandler.post { result.success(freedBytes) }
            } catch (e: Exception) {
                Log.e(TAG, "clearNpuPackCache failed", e)
                mainHandler.post {
                    result.error("CLEAR_CACHE_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun handleClearTempMediaCache(result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                var freedBytes = 0L
                val apiImagesDir = File(appContext.cacheDir, "paios_api_images")
                if (apiImagesDir.exists()) {
                    apiImagesDir.listFiles()?.forEach { child ->
                        if (child.isFile) {
                            val size = child.length()
                            if (child.delete()) {
                                freedBytes += size
                            }
                        } else if (child.isDirectory) {
                            val (dirBytes, _) = dirSizeAndCount(child)
                            if (child.deleteRecursively()) {
                                freedBytes += dirBytes
                            }
                        }
                    }
                }
                if (modelsDir.exists()) {
                    modelsDir.listFiles()?.forEach { file ->
                        if (file.isFile && file.name.endsWith(".part", ignoreCase = true)) {
                            val size = file.length()
                            if (file.delete()) {
                                freedBytes += size
                            }
                        }
                    }
                }
                if (stateCacheDir.exists()) {
                    stateCacheDir.listFiles()?.forEach { child ->
                        if (child.isFile) {
                            val size = child.length()
                            if (child.delete()) {
                                freedBytes += size
                            }
                        } else if (child.isDirectory) {
                            val (dirBytes, _) = dirSizeAndCount(child)
                            if (child.deleteRecursively()) {
                                freedBytes += dirBytes
                            }
                        }
                    }
                }
                mainHandler.post { result.success(freedBytes) }
            } catch (e: Exception) {
                Log.e(TAG, "clearTempMediaCache failed", e)
                mainHandler.post {
                    result.error("CLEAR_TEMP_CACHE_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    // ── Serialized KV / Recurrent Session State Cache (#113) ──────────────────

    private fun resolveSessionStateFile(sessionId: String): File {
        val cleaned = sessionId
            .trim()
            .replace(Regex("[^a-zA-Z0-9._-]"), "_")
            .trimStart('.')
        val base = if (cleaned.isBlank()) "default" else cleaned
        val fileName = if (base.endsWith(".state", ignoreCase = true)) base else "$base.state"
        return File(stateCacheDir, fileName)
    }

    private fun pruneSessionStateCacheLru() {
        runCatching {
            if (!stateCacheDir.exists()) return
            val files = stateCacheDir.listFiles()
                ?.filter { it.isFile && it.name.endsWith(".state", ignoreCase = true) }
                ?.sortedByDescending { it.lastModified() }
                ?: return
            if (files.size > MAX_SESSION_STATE_FILES) {
                files.drop(MAX_SESSION_STATE_FILES).forEach { oldFile ->
                    oldFile.delete()
                }
            }
        }
    }

    private fun handleSaveSessionState(sessionId: String, result: MethodChannel.Result) {
        if (!PaiosLlamaBridge.isLibraryLoaded) {
            result.success(
                mapOf(
                    "ok" to false,
                    "error" to (PaiosLlamaBridge.loadError ?: "Native library libpaios_llama.so is not loaded")
                )
            )
            return
        }

        nativeExecutor.execute {
            try {
                stateCacheDir.mkdirs()
                val targetFile = resolveSessionStateFile(sessionId)
                val raw = PaiosLlamaBridge.nativeSaveSessionState(targetFile.absolutePath)
                val json = JSONObject(raw)
                val map = LinkedHashMap(jsonObjectToMap(json))
                if (json.optBoolean("ok", false)) {
                    targetFile.setLastModified(System.currentTimeMillis())
                    pruneSessionStateCacheLru()
                    map["path"] = targetFile.absolutePath
                } else if (targetFile.exists() && targetFile.length() == 0L) {
                    targetFile.delete()
                }
                mainHandler.post { result.success(map) }
            } catch (t: Throwable) {
                Log.e(TAG, "saveSessionState failed", t)
                mainHandler.post {
                    result.error("SAVE_STATE_ERROR", t.message ?: t.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun handleLoadSessionState(sessionId: String, result: MethodChannel.Result) {
        if (!PaiosLlamaBridge.isLibraryLoaded) {
            result.success(
                mapOf(
                    "ok" to false,
                    "error" to (PaiosLlamaBridge.loadError ?: "Native library libpaios_llama.so is not loaded")
                )
            )
            return
        }

        nativeExecutor.execute {
            try {
                val targetFile = resolveSessionStateFile(sessionId)
                if (!targetFile.exists() || !targetFile.isFile) {
                    mainHandler.post {
                        result.success(mapOf("ok" to false, "error" to "Session state file not found"))
                    }
                    return@execute
                }
                val raw = PaiosLlamaBridge.nativeLoadSessionState(targetFile.absolutePath)
                val json = JSONObject(raw)
                val map = LinkedHashMap(jsonObjectToMap(json))
                if (json.optBoolean("ok", false)) {
                    targetFile.setLastModified(System.currentTimeMillis())
                }
                mainHandler.post { result.success(map) }
            } catch (t: Throwable) {
                Log.e(TAG, "loadSessionState failed", t)
                mainHandler.post {
                    result.error("LOAD_STATE_ERROR", t.message ?: t.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun handleClearSessionStateCache(result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                var freedBytes = 0L
                if (stateCacheDir.exists()) {
                    stateCacheDir.listFiles()?.forEach { child ->
                        if (child.isFile) {
                            val size = child.length()
                            if (child.delete()) {
                                freedBytes += size
                            }
                        } else if (child.isDirectory) {
                            val (dirBytes, _) = dirSizeAndCount(child)
                            if (child.deleteRecursively()) {
                                freedBytes += dirBytes
                            }
                        }
                    }
                }
                mainHandler.post { result.success(freedBytes) }
            } catch (e: Exception) {
                Log.e(TAG, "clearSessionStateCache failed", e)
                mainHandler.post {
                    result.error("CLEAR_STATE_CACHE_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun handlePickGgufFile(result: MethodChannel.Result) {
        val act = activity ?: return result.error("NO_ACTIVITY", "No activity attached", null)
        if (pendingPickResult != null) {
            result.error("PICK_IN_PROGRESS", "A file picker request is already in progress", null)
            return
        }
        pendingPickResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        act.startActivityForResult(intent, REQUEST_PICK_GGUF)
    }

    private fun importGgufFromUri(uri: Uri, result: MethodChannel.Result) {
        val ctx = appContext
        pluginScope.launch {
            var tempFile: File? = null
            try {
                modelsDir.mkdirs()
                val rawName = resolveDisplayName(ctx, uri)
                val safeName = sanitizeModelFileName(rawName)
                tempFile = File(modelsDir, ".import_${System.currentTimeMillis()}.tmp")

                val inputStream = ctx.contentResolver.openInputStream(uri)
                if (inputStream == null) {
                    withContext(Dispatchers.Main) {
                        result.error("READ_ERROR", "Cannot open selected file", null)
                    }
                    return@launch
                }

                var isValidGguf = false
                inputStream.use { input ->
                    val header = ByteArray(4)
                    var headerRead = 0
                    while (headerRead < 4) {
                        val n = input.read(header, headerRead, 4 - headerRead)
                        if (n <= 0) break
                        headerRead += n
                    }
                    if (headerRead == 4 && header.contentEquals(GGUF_MAGIC)) {
                        isValidGguf = true
                        FileOutputStream(tempFile).use { output ->
                            output.write(header, 0, 4)
                            val buffer = ByteArray(1024 * 1024)
                            while (true) {
                                val read = input.read(buffer)
                                if (read <= 0) break
                                output.write(buffer, 0, read)
                            }
                            output.flush()
                        }
                    }
                }

                if (!isValidGguf) {
                    tempFile.delete()
                    withContext(Dispatchers.Main) {
                        result.error(
                            "NOT_GGUF",
                            "Selected file does not have a valid GGUF header",
                            null
                        )
                    }
                    return@launch
                }

                val destFile = File(modelsDir, safeName)
                if (destFile.exists()) {
                    destFile.delete()
                }
                if (!tempFile.renameTo(destFile)) {
                    tempFile.copyTo(destFile, overwrite = true)
                    tempFile.delete()
                }

                withContext(Dispatchers.Main) {
                    result.success(destFile.absolutePath)
                }
            } catch (e: Exception) {
                tempFile?.delete()
                Log.e(TAG, "importGgufFromUri failed", e)
                withContext(Dispatchers.Main) {
                    result.error("IMPORT_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun resolveDisplayName(context: Context, uri: Uri): String {
        runCatching {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) {
                        val name = cursor.getString(idx)
                        if (!name.isNullOrBlank()) return name
                    }
                }
            }
        }
        val lastSeg = uri.lastPathSegment?.substringAfterLast('/')?.substringAfterLast(':')
        return if (!lastSeg.isNullOrBlank()) lastSeg else "model_${System.currentTimeMillis()}.gguf"
    }

    private fun sanitizeModelFileName(rawName: String): String {
        val cleaned = rawName
            .substringAfterLast('/')
            .substringAfterLast('\\')
            .replace(Regex("[^a-zA-Z0-9._-]"), "_")
            .trimStart('.')
        val base = if (cleaned.isBlank()) "model_${System.currentTimeMillis()}" else cleaned
        return if (base.endsWith(".gguf", ignoreCase = true)) base else "$base.gguf"
    }

    // ── Parallel HTTP Range Downloader ───────────────────────────────────────

    private data class DownloadProbe(
        val resolvedUrl: String,
        val totalBytes: Long,
        val acceptRanges: Boolean
    )

    private data class ResolvedHttpConnection(
        val finalUrl: String,
        val connection: HttpURLConnection
    )

    private fun emitDownloadEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            downloadEventSink?.success(payload)
        }
    }

    private fun abortActiveDownloadConnections() {
        val snapshot = activeDownloadConnections.toList()
        activeDownloadConnections.clear()
        for (conn in snapshot) {
            runCatching { conn.disconnect() }
        }
    }

    private fun isHuggingFaceHost(host: String?): Boolean {
        if (host.isNullOrBlank()) return false
        val lower = host.lowercase()
        return lower == "huggingface.co" || lower.endsWith(".huggingface.co")
    }

    private fun handleCancelParallelDownload(deletePartial: Boolean, result: MethodChannel.Result) {
        activeDownloadCancelDeletePartial.set(deletePartial)
        abortActiveDownloadConnections()
        activeDownloadJob?.cancel()
        result.success(true)
    }

    private fun handleStartParallelDownload(
        id: String,
        name: String,
        filename: String,
        url: String,
        hfToken: String?,
        result: MethodChannel.Result
    ) {
        val safeFilename = filename
            .substringAfterLast('/')
            .substringAfterLast('\\')
            .trim()
        if (safeFilename.isBlank() || safeFilename == "." || safeFilename == "..") {
            result.error("BAD_ARGS", "Invalid filename", null)
            return
        }

        modelsDir.mkdirs()
        val canonicalBase = modelsDir.canonicalFile.path.trimEnd(File.separatorChar) + File.separator
        val destFile = File(modelsDir, safeFilename).canonicalFile
        if (!destFile.path.startsWith(canonicalBase)) {
            result.error("INVALID_PATH", "Filename escapes models directory", null)
            return
        }

        // Cancel any prior active download without deleting its partial files unless explicitly cancelled.
        activeDownloadCancelDeletePartial.set(false)
        abortActiveDownloadConnections()
        activeDownloadJob?.cancel()

        val myGen = downloadGen.incrementAndGet()
        activeDownloadId = id
        PaiosBackgroundService.setDownloadActive(appContext, true, name)

        val partFile = File(modelsDir, "$safeFilename.part")
        val metaFile = File(modelsDir, "$safeFilename.part.meta")

        activeDownloadJob = pluginScope.launch(Dispatchers.IO) {
            var chunkProgress: Array<AtomicLong>? = null
            var probedTotalBytes = -1L

            try {
                emitDownloadEvent(
                    mapOf(
                        "id" to id,
                        "name" to name,
                        "status" to "downloading",
                        "receivedBytes" to 0L,
                        "totalBytes" to 0L,
                        "bytesPerSec" to 0L
                    )
                )

                val probe = probeDownloadTarget(url, hfToken)
                probedTotalBytes = probe.totalBytes
                ensureActive()

                val useParallel = probe.totalBytes > PARALLEL_MIN_BYTES && probe.acceptRanges

                var chunkRanges: Array<LongRange>? = null
                var resumedBytes = 0L
                var isResuming = false

                if (useParallel) {
                    val ranges = computeChunkRanges(probe.totalBytes, PARALLEL_CONNECTIONS)
                    val lengths = LongArray(ranges.size) { i -> ranges[i].last - ranges[i].first + 1L }
                    val saved = loadResumeProgress(metaFile, partFile, probe.totalBytes, ranges.size, lengths)
                    chunkRanges = ranges
                    if (saved != null) {
                        isResuming = true
                        chunkProgress = Array(ranges.size) { i -> AtomicLong(saved[i]) }
                        resumedBytes = saved.sum()
                    } else {
                        chunkProgress = Array(ranges.size) { AtomicLong(0L) }
                    }
                }

                // Check available storage (totalBytes + 256MB headroom, accounting for already-allocated .part on resume).
                val availableBytes = runCatching { StatFs(modelsDir.absolutePath).availableBytes }
                    .getOrDefault(Long.MAX_VALUE)
                val alreadyAllocated = if (isResuming && partFile.exists()) partFile.length() else 0L
                val bytesNeeded = if (probe.totalBytes > 0L) {
                    (probe.totalBytes - alreadyAllocated).coerceAtLeast(0L) + STORAGE_HEADROOM_BYTES
                } else {
                    STORAGE_HEADROOM_BYTES
                }
                if (availableBytes < bytesNeeded) {
                    emitDownloadEvent(
                        mapOf(
                            "id" to id,
                            "name" to name,
                            "status" to "error",
                            "error" to "insufficient_storage"
                        )
                    )
                    return@launch
                }

                val totalReceived = AtomicLong(resumedBytes)

                if (useParallel && chunkRanges != null && chunkProgress != null) {
                    if (!isResuming) {
                        RandomAccessFile(partFile, "rw").use { raf ->
                            raf.setLength(probe.totalBytes)
                        }
                        saveResumeProgress(metaFile, probe.totalBytes, chunkProgress!!)
                    }

                    val progressArray = chunkProgress!!
                    val ranges = chunkRanges

                    coroutineScope {
                        val reporter = launch(Dispatchers.IO) {
                            var lastTimeMs = SystemClock.elapsedRealtime()
                            var lastBytes = totalReceived.get()
                            var smoothedSpeed = 0.0
                            var tick = 0
                            while (isActive) {
                                delay(PROGRESS_EMIT_INTERVAL_MS)
                                val nowMs = SystemClock.elapsedRealtime()
                                val currentBytes = totalReceived.get()
                                val deltaMs = (nowMs - lastTimeMs).coerceAtLeast(1L)
                                val deltaBytes = (currentBytes - lastBytes).coerceAtLeast(0L)
                                val instantSpeed = (deltaBytes.toDouble() * 1000.0) / deltaMs.toDouble()
                                smoothedSpeed = if (smoothedSpeed <= 0.0) {
                                    instantSpeed
                                } else {
                                    (smoothedSpeed * 0.65) + (instantSpeed * 0.35)
                                }
                                lastTimeMs = nowMs
                                lastBytes = currentBytes

                                emitDownloadEvent(
                                    mapOf(
                                        "id" to id,
                                        "name" to name,
                                        "status" to "downloading",
                                        "receivedBytes" to currentBytes,
                                        "totalBytes" to probe.totalBytes,
                                        "bytesPerSec" to smoothedSpeed.toLong()
                                    )
                                )

                                tick += 1
                                if (tick % 4 == 0) {
                                    saveResumeProgress(metaFile, probe.totalBytes, progressArray)
                                }
                            }
                        }

                        try {
                            val jobs = ranges.indices.map { chunkIdx ->
                                async(Dispatchers.IO) {
                                    downloadChunkWithRetry(
                                        chunkIndex = chunkIdx,
                                        range = ranges[chunkIdx],
                                        resolvedUrl = probe.resolvedUrl,
                                        originalUrl = url,
                                        hfToken = hfToken,
                                        partFile = partFile,
                                        chunkCounter = progressArray[chunkIdx],
                                        totalReceived = totalReceived
                                    )
                                }
                            }
                            jobs.awaitAll()
                        } finally {
                            reporter.cancel()
                            saveResumeProgress(metaFile, probe.totalBytes, progressArray)
                        }
                    }
                } else {
                    // Single buffered 512 KB stream fallback.
                    if (metaFile.exists()) {
                        metaFile.delete()
                    }
                    totalReceived.set(0L)

                    coroutineScope {
                        val reporter = launch(Dispatchers.IO) {
                            var lastTimeMs = SystemClock.elapsedRealtime()
                            var lastBytes = 0L
                            var smoothedSpeed = 0.0
                            while (isActive) {
                                delay(PROGRESS_EMIT_INTERVAL_MS)
                                val nowMs = SystemClock.elapsedRealtime()
                                val currentBytes = totalReceived.get()
                                val deltaMs = (nowMs - lastTimeMs).coerceAtLeast(1L)
                                val deltaBytes = (currentBytes - lastBytes).coerceAtLeast(0L)
                                val instantSpeed = (deltaBytes.toDouble() * 1000.0) / deltaMs.toDouble()
                                smoothedSpeed = if (smoothedSpeed <= 0.0) {
                                    instantSpeed
                                } else {
                                    (smoothedSpeed * 0.65) + (instantSpeed * 0.35)
                                }
                                lastTimeMs = nowMs
                                lastBytes = currentBytes

                                emitDownloadEvent(
                                    mapOf(
                                        "id" to id,
                                        "name" to name,
                                        "status" to "downloading",
                                        "receivedBytes" to currentBytes,
                                        "totalBytes" to probe.totalBytes.coerceAtLeast(0L),
                                        "bytesPerSec" to smoothedSpeed.toLong()
                                    )
                                )
                            }
                        }

                        try {
                            downloadSingleStream(
                                targetUrl = probe.resolvedUrl,
                                hfToken = hfToken,
                                partFile = partFile,
                                totalReceived = totalReceived
                            )
                        } finally {
                            reporter.cancel()
                        }
                    }
                }

                ensureActive()

                if (!verifyGgufHeader(partFile)) {
                    partFile.delete()
                    metaFile.delete()
                    emitDownloadEvent(
                        mapOf(
                            "id" to id,
                            "name" to name,
                            "status" to "error",
                            "error" to "invalid_gguf_header"
                        )
                    )
                    return@launch
                }

                if (destFile.exists()) {
                    destFile.delete()
                }
                if (!partFile.renameTo(destFile)) {
                    partFile.copyTo(destFile, overwrite = true)
                    partFile.delete()
                }
                metaFile.delete()

                val finalSize = destFile.length()
                val reportedTotal = if (probe.totalBytes > 0L) probe.totalBytes else finalSize
                emitDownloadEvent(
                    mapOf(
                        "id" to id,
                        "name" to name,
                        "status" to "done",
                        "path" to destFile.absolutePath,
                        "receivedBytes" to finalSize,
                        "totalBytes" to reportedTotal
                    )
                )
            } catch (_: CancellationException) {
                if (activeDownloadCancelDeletePartial.get()) {
                    runCatching { partFile.delete() }
                    runCatching { metaFile.delete() }
                } else if (chunkProgress != null && probedTotalBytes > 0L) {
                    saveResumeProgress(metaFile, probedTotalBytes, chunkProgress!!)
                }
                emitDownloadEvent(
                    mapOf(
                        "id" to id,
                        "name" to name,
                        "status" to "cancelled"
                    )
                )
            } catch (t: Throwable) {
                if (chunkProgress != null && probedTotalBytes > 0L) {
                    saveResumeProgress(metaFile, probedTotalBytes, chunkProgress!!)
                }
                Log.e(TAG, "Parallel download failed for $id", t)
                emitDownloadEvent(
                    mapOf(
                        "id" to id,
                        "name" to name,
                        "status" to "error",
                        "error" to (t.message ?: t.javaClass.simpleName)
                    )
                )
            } finally {
                if (myGen == downloadGen.get()) {
                    activeDownloadJob = null
                    activeDownloadId = null
                    PaiosBackgroundService.setDownloadActive(appContext, false, null)
                }
            }
        }

        result.success(true)
    }

    private fun openResolvedConnection(
        startUrl: String,
        method: String,
        hfToken: String?,
        extraHeaders: Map<String, String> = emptyMap()
    ): ResolvedHttpConnection {
        var currentUrl = startUrl
        for (hop in 0..MAX_REDIRECTS) {
            val urlObj = URL(currentUrl)
            val conn = (urlObj.openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                requestMethod = method
                connectTimeout = 20_000
                readTimeout = 30_000
                setRequestProperty("User-Agent", "PAIOS-Android/1.0")
                setRequestProperty("Accept-Encoding", "identity")
                if (!hfToken.isNullOrBlank() && isHuggingFaceHost(urlObj.host)) {
                    setRequestProperty("Authorization", "Bearer $hfToken")
                }
                for ((k, v) in extraHeaders) {
                    setRequestProperty(k, v)
                }
            }

            activeDownloadConnections.add(conn)
            val code = try {
                conn.responseCode
            } catch (e: Throwable) {
                activeDownloadConnections.remove(conn)
                runCatching { conn.disconnect() }
                throw e
            }

            if (code == HttpURLConnection.HTTP_MOVED_PERM ||
                code == HttpURLConnection.HTTP_MOVED_TEMP ||
                code == HttpURLConnection.HTTP_SEE_OTHER ||
                code == 307 ||
                code == 308
            ) {
                val location = conn.getHeaderField("Location")
                activeDownloadConnections.remove(conn)
                runCatching { conn.disconnect() }
                if (location.isNullOrBlank()) {
                    throw IOException("Redirect ($code) missing Location header")
                }
                currentUrl = URL(urlObj, location).toString()
                continue
            }

            return ResolvedHttpConnection(currentUrl, conn)
        }
        throw IOException("Too many redirects (>$MAX_REDIRECTS)")
    }

    private fun probeDownloadTarget(url: String, hfToken: String?): DownloadProbe {
        // 1. Try HEAD first (following up to 8 redirects manually).
        val headProbe = runCatching {
            val resolved = openResolvedConnection(url, "HEAD", hfToken)
            val conn = resolved.connection
            try {
                val code = conn.responseCode
                if (code == 401 || code == 403) {
                    throw IOException("HTTP $code")
                }
                if (code in 200..299) {
                    val contentLength = conn.contentLengthLong.takeIf { it > 0L }
                        ?: conn.getHeaderField("Content-Length")?.toLongOrNull()
                        ?: -1L
                    val acceptRanges = conn.getHeaderField("Accept-Ranges")
                        ?.contains("bytes", ignoreCase = true) == true
                    if (contentLength > 0L && acceptRanges) {
                        return@runCatching DownloadProbe(resolved.finalUrl, contentLength, true)
                    }
                }
                null
            } finally {
                activeDownloadConnections.remove(conn)
                runCatching { conn.disconnect() }
            }
        }
        headProbe.exceptionOrNull()?.let { err ->
            if (err.message == "HTTP 401" || err.message == "HTTP 403") {
                throw err
            }
        }
        headProbe.getOrNull()?.let { return it }

        // 2. Fallback to GET with Range: bytes=0-0.
        val resolved = openResolvedConnection(
            startUrl = url,
            method = "GET",
            hfToken = hfToken,
            extraHeaders = mapOf("Range" to "bytes=0-0")
        )
        val conn = resolved.connection
        try {
            val code = conn.responseCode
            when (code) {
                HttpURLConnection.HTTP_PARTIAL -> {
                    val contentRange = conn.getHeaderField("Content-Range") ?: ""
                    val totalBytes = contentRange.substringAfter('/', "").trim().toLongOrNull() ?: -1L
                    return DownloadProbe(resolved.finalUrl, totalBytes, totalBytes > 0L)
                }
                HttpURLConnection.HTTP_OK -> {
                    val contentLength = conn.contentLengthLong.takeIf { it > 0L }
                        ?: conn.getHeaderField("Content-Length")?.toLongOrNull()
                        ?: -1L
                    val acceptRanges = conn.getHeaderField("Accept-Ranges")
                        ?.contains("bytes", ignoreCase = true) == true
                    return DownloadProbe(resolved.finalUrl, contentLength, acceptRanges)
                }
                else -> throw IOException("HTTP $code")
            }
        } finally {
            activeDownloadConnections.remove(conn)
            runCatching { conn.disconnect() }
        }
    }

    private fun computeChunkRanges(totalBytes: Long, chunkCount: Int): Array<LongRange> {
        val baseSize = totalBytes / chunkCount
        return Array(chunkCount) { i ->
            val start = i * baseSize
            val end = if (i == chunkCount - 1) totalBytes - 1L else ((i + 1) * baseSize) - 1L
            start..end
        }
    }

    private suspend fun downloadChunkWithRetry(
        chunkIndex: Int,
        range: LongRange,
        resolvedUrl: String,
        originalUrl: String,
        hfToken: String?,
        partFile: File,
        chunkCounter: AtomicLong,
        totalReceived: AtomicLong
    ) {
        val chunkLength = range.last - range.first + 1L
        var currentUrl = resolvedUrl
        var attempt = 0
        val maxAttempts = 4

        while (true) {
            coroutineContext.ensureActive()
            var written = chunkCounter.get()
            if (written >= chunkLength) return

            val rangeStart = range.first + written
            val rangeEnd = range.last

            try {
                val resolved = openResolvedConnection(
                    startUrl = currentUrl,
                    method = "GET",
                    hfToken = hfToken,
                    extraHeaders = mapOf("Range" to "bytes=$rangeStart-$rangeEnd")
                )
                val conn = resolved.connection
                try {
                    val code = conn.responseCode
                    if ((code == 401 || code == 403 || code == 410) && currentUrl != originalUrl) {
                        currentUrl = originalUrl
                        throw IOException("CDN URL expired ($code), re-resolving")
                    }
                    if (code != HttpURLConnection.HTTP_PARTIAL) {
                        throw IOException("Chunk $chunkIndex expected HTTP 206, got $code")
                    }

                    RandomAccessFile(partFile, "rw").use { raf ->
                        raf.seek(rangeStart)
                        conn.inputStream.use { input ->
                            // Accumulate TCP packets into a 1 MB userspace write buffer so we only
                            // issue 1 random-offset flash write syscall per 1 MB instead of per 4-16 KB packet.
                            val writeBuf = ByteArray(DOWNLOAD_BUFFER_BYTES)
                            var buffered = 0
                            while (written < chunkLength) {
                                coroutineContext.ensureActive()
                                val remaining = chunkLength - written - buffered
                                if (remaining <= 0L) break
                                val space = minOf((writeBuf.size - buffered).toLong(), remaining).toInt()
                                val read = input.read(writeBuf, buffered, space)
                                if (read <= 0) break
                                buffered += read
                                totalReceived.addAndGet(read.toLong())
                                if (buffered >= writeBuf.size || (written + buffered) >= chunkLength) {
                                    raf.write(writeBuf, 0, buffered)
                                    written += buffered
                                    chunkCounter.set(written)
                                    buffered = 0
                                }
                            }
                            if (buffered > 0) {
                                raf.write(writeBuf, 0, buffered)
                                written += buffered
                                chunkCounter.set(written)
                            }
                        }
                    }

                    if (written >= chunkLength) {
                        return
                    }
                    throw IOException("Chunk $chunkIndex ended prematurely ($written/$chunkLength)")
                } finally {
                    activeDownloadConnections.remove(conn)
                    runCatching { conn.disconnect() }
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: IOException) {
                attempt += 1
                if (attempt >= maxAttempts) {
                    throw e
                }
                delay(1000L * attempt)
            }
        }
    }

    private suspend fun downloadSingleStream(
        targetUrl: String,
        hfToken: String?,
        partFile: File,
        totalReceived: AtomicLong
    ) {
        val resolved = openResolvedConnection(targetUrl, "GET", hfToken)
        val conn = resolved.connection
        try {
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IOException("HTTP $code")
            }
            java.io.BufferedOutputStream(FileOutputStream(partFile), DOWNLOAD_BUFFER_BYTES).use { output ->
                conn.inputStream.use { input ->
                    val buffer = ByteArray(DOWNLOAD_BUFFER_BYTES)
                    while (true) {
                        coroutineContext.ensureActive()
                        val read = input.read(buffer)
                        if (read <= 0) break
                        output.write(buffer, 0, read)
                        totalReceived.addAndGet(read.toLong())
                    }
                }
                output.flush()
            }
        } finally {
            activeDownloadConnections.remove(conn)
            runCatching { conn.disconnect() }
        }
    }

    private fun loadResumeProgress(
        metaFile: File,
        partFile: File,
        totalBytes: Long,
        chunkCount: Int,
        chunkLengths: LongArray
    ): LongArray? = runCatching {
        if (!metaFile.exists() || !partFile.exists()) return@runCatching null
        if (partFile.length() != totalBytes) return@runCatching null
        val json = JSONObject(metaFile.readText())
        if (json.optLong("totalBytes", -1L) != totalBytes) return@runCatching null
        if (json.optInt("chunks", -1) != chunkCount) return@runCatching null
        val arr = json.optJSONArray("progress") ?: return@runCatching null
        if (arr.length() != chunkCount) return@runCatching null
        val result = LongArray(chunkCount)
        for (i in 0 until chunkCount) {
            val v = arr.optLong(i, -1L)
            if (v < 0L || v > chunkLengths[i]) return@runCatching null
            result[i] = v
        }
        result
    }.getOrNull()

    private fun saveResumeProgress(
        metaFile: File,
        totalBytes: Long,
        chunkProgress: Array<AtomicLong>
    ) {
        synchronized(downloadMetaLock) {
            runCatching {
                val arr = JSONArray()
                for (counter in chunkProgress) {
                    arr.put(counter.get())
                }
                val json = JSONObject().apply {
                    put("totalBytes", totalBytes)
                    put("chunks", chunkProgress.size)
                    put("progress", arr)
                }
                val tmp = File(metaFile.parentFile, "${metaFile.name}.tmp")
                tmp.writeText(json.toString())
                if (!tmp.renameTo(metaFile)) {
                    metaFile.writeText(json.toString())
                    tmp.delete()
                }
            }
        }
    }

    private fun acquireInferenceKeepAlive(label: String) {
        synchronized(inferenceKeepAliveLock) {
            inferenceKeepAliveCount += 1
            runCatching {
                val wl = inferenceWakeLock ?: run {
                    val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
                    pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "paios:llama_inference")?.apply {
                        setReferenceCounted(false)
                    }?.also { inferenceWakeLock = it }
                }
                wl?.acquire(INFERENCE_WAKELOCK_TIMEOUT_MS)
            }.onFailure { err ->
                Log.w(TAG, "Failed to acquire inference WakeLock: ${err.message}")
            }
            PaiosBackgroundService.setInferenceActive(appContext, true, label)
        }
    }

    private fun releaseInferenceKeepAlive(force: Boolean = false) {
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
                PaiosBackgroundService.setInferenceActive(appContext, false, null)
            }
        }
    }

    private fun detectGgufSupportsThinking(modelPath: String, modelDesc: String?): Boolean {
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

    private fun verifyGgufHeader(file: File): Boolean = runCatching {
        if (!file.exists() || file.length() < 4L) return@runCatching false
        val header = ByteArray(4)
        FileInputStream(file).use { input ->
            var readTotal = 0
            while (readTotal < 4) {
                val n = input.read(header, readTotal, 4 - readTotal)
                if (n <= 0) break
                readTotal += n
            }
            readTotal == 4 && header.contentEquals(GGUF_MAGIC)
        }
    }.getOrDefault(false)

    // ── JSON Helpers ──────────────────────────────────────────────────────────

    private fun jsonObjectToMap(json: JSONObject): Map<String, Any?> {
        val map = LinkedHashMap<String, Any?>()
        val keys = json.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            map[key] = jsonValueToKotlin(json.opt(key))
        }
        return map
    }

    private fun jsonValueToKotlin(value: Any?): Any? = when (value) {
        null, JSONObject.NULL -> null
        is JSONObject -> jsonObjectToMap(value)
        is JSONArray -> List(value.length()) { i -> jsonValueToKotlin(value.opt(i)) }
        else -> value
    }
}
