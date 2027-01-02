package page.puzzak.geminilocal

import android.app.Activity
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import page.puzzak.geminilocal.llama.LlamaDeviceTelemetry
import page.puzzak.geminilocal.llama.LlamaParallelDownloader
import page.puzzak.geminilocal.llama.LlamaSafImporter
import page.puzzak.geminilocal.llama.LlamaStorageAndSessions
import page.puzzak.geminilocal.llama.jsonObjectToMap

/**
 * Flutter plugin facade for local GGUF inference (`llama.cpp`), parallel model downloads, SAF
 * imports, NPU/Vulkan telemetry, session state caching, and native stderr log streaming.
 * Delegates storage, downloads, SAF, and telemetry to `llama.*` collaborators and serializes all
 * JNI lifecycle/generation calls through [PaiosLlamaRuntime].
 */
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
        private const val NATIVE_LOG_EVENT_CHANNEL = "page.puzzak.paios/llama_native_logs"
        const val EXTRA_OPEN_TARGET = "paios_open_target"
        const val TARGET_MODEL_LLAMA = "model_llama"
    }

    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var downloadEventChannel: EventChannel
    private lateinit var nativeLogEventChannel: EventChannel
    private lateinit var appContext: Context

    private lateinit var modelsDir: File
    private lateinit var kernelsDir: File
    private lateinit var packCacheDir: File
    private lateinit var stateCacheDir: File

    private lateinit var telemetry: LlamaDeviceTelemetry
    private lateinit var storageAndSessions: LlamaStorageAndSessions
    private lateinit var safImporter: LlamaSafImporter
    private lateinit var parallelDownloader: LlamaParallelDownloader

    private val mainHandler = Handler(Looper.getMainLooper())
    private var pluginScope = CoroutineScope(Dispatchers.IO + SupervisorJob())

    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var memoryTrimCallbacks: ComponentCallbacks2? = null

    private val activeStreamCancels = ConcurrentHashMap<Int, AtomicBoolean>()

    @Volatile
    private var nativeLogEventSink: EventChannel.EventSink? = null

    // ── FlutterPlugin ─────────────────────────────────────────────────────────

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        modelsDir = File(appContext.filesDir, "gguf_models")
        kernelsDir = File(appContext.filesDir, "npu_kernels/g6")
        packCacheDir = File(appContext.cacheDir, "g6npu")
        stateCacheDir = File(appContext.cacheDir, "llama_state")

        pluginScope = CoroutineScope(Dispatchers.IO + SupervisorJob())

        telemetry = LlamaDeviceTelemetry(
            appContext = appContext,
            modelsDir = modelsDir,
            kernelsDir = kernelsDir,
            packCacheDir = packCacheDir
        )
        storageAndSessions = LlamaStorageAndSessions(
            appContext = appContext,
            modelsDir = modelsDir,
            kernelsDir = kernelsDir,
            packCacheDir = packCacheDir,
            stateCacheDir = stateCacheDir,
            mainHandler = mainHandler,
            pluginScope = pluginScope,
            telemetry = telemetry
        )
        safImporter = LlamaSafImporter(
            appContext = appContext,
            modelsDir = modelsDir,
            pluginScope = pluginScope,
            activityProvider = { activity }
        )
        parallelDownloader = LlamaParallelDownloader(
            appContext = appContext,
            modelsDir = modelsDir,
            mainHandler = mainHandler,
            pluginScope = pluginScope
        )

        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL)
        eventChannel.setStreamHandler(this)

        PaiosLlamaRuntime.installNativeStderrPipe()

        downloadEventChannel = EventChannel(binding.binaryMessenger, DOWNLOAD_EVENT_CHANNEL)
        downloadEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                parallelDownloader.downloadEventSink = events
            }

            override fun onCancel(arguments: Any?) {
                parallelDownloader.downloadEventSink = null
            }
        })

        nativeLogEventChannel = EventChannel(binding.binaryMessenger, NATIVE_LOG_EVENT_CHANNEL)
        nativeLogEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                nativeLogEventSink = events
                if (events != null) {
                    PaiosLlamaRuntime.replayNativeLogs { level, msg ->
                        mainHandler.post {
                            if (nativeLogEventSink === events) {
                                events.success(mapOf("level" to level, "message" to msg))
                            }
                        }
                    }
                }
            }

            override fun onCancel(arguments: Any?) {
                nativeLogEventSink = null
            }
        })

        PaiosLlamaRuntime.nativeLogSink = { level, msg ->
            val sink = nativeLogEventSink
            if (sink != null) {
                mainHandler.post {
                    if (nativeLogEventSink === sink) {
                        sink.success(mapOf("level" to level, "message" to msg))
                    }
                }
            }
        }

        val trimCallbacks = telemetry.createMemoryTrimCallbacks()
        memoryTrimCallbacks = trimCallbacks
        appContext.registerComponentCallbacks(trimCallbacks)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        memoryTrimCallbacks?.let { cb ->
            runCatching { appContext.unregisterComponentCallbacks(cb) }
        }
        memoryTrimCallbacks = null
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        downloadEventChannel.setStreamHandler(null)
        nativeLogEventChannel.setStreamHandler(null)
        nativeLogEventSink = null
        PaiosLlamaRuntime.nativeLogSink = null
        cancelAllActiveStreams()
        parallelDownloader.dispose()
        PaiosBackgroundService.setServerActive(appContext, false)
        PaiosLlamaRuntime.releaseInferenceKeepAlive(appContext, force = true)
        PaiosLlamaRuntime.cancelGeneration()
        pluginScope.cancel()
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
        return safImporter.onActivityResult(requestCode, resultCode, data)
    }

    // ── MethodChannel.MethodCallHandler ───────────────────────────────────────

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getDeviceInfo" -> result.success(telemetry.buildDeviceInfo())

            "initBackend" -> {
                val enableG6Npu = call.argument<Boolean>("enableG6Npu")
                    ?: call.argument<Boolean>("useNpu")
                    ?: false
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
                val mmprojPath = call.argument<String>("mmprojPath")?.trim().orEmpty()
                handleLoadModel(
                    modelPath,
                    nCtx,
                    nThreads,
                    nThreadsBatch,
                    useNpu,
                    useGpu,
                    kvCacheType,
                    gpuLayerPercent,
                    mmprojPath,
                    result
                )
            }

            "unloadModel" -> handleUnloadModel(result)

            "cancel" -> {
                val seqId = call.argument<Number>("seqId")?.toInt()
                if (seqId != null) {
                    activeStreamCancels.remove(seqId)?.set(true)
                } else {
                    cancelAllActiveStreams()
                }
                PaiosLlamaRuntime.cancelGeneration()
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

            "listLocalModels" -> storageAndSessions.handleListLocalModels(result)

            "deleteLocalModel" -> {
                val path = call.argument<String>("path")
                if (path.isNullOrBlank()) {
                    result.error("BAD_ARGS", "path is required", null)
                    return
                }
                storageAndSessions.handleDeleteLocalModel(path, result)
            }

            "deleteNpuKernels" -> storageAndSessions.handleDeleteNpuKernels(result)

            "removeG4NpuKernels" -> storageAndSessions.handleRemoveG4NpuKernels(result)

            "pickGgufFile" -> safImporter.handlePickGgufFile(result)

            "getStorageBreakdown" -> storageAndSessions.handleGetStorageBreakdown(result)

            "clearNpuPackCache" -> storageAndSessions.handleClearNpuPackCache(result)

            "clearTempMediaCache" -> storageAndSessions.handleClearTempMediaCache(result)

            "saveSessionState" -> {
                val sessionId = call.argument<String>("sessionId")
                    ?: call.argument<String>("chatId")
                    ?: call.argument<String>("key")
                if (sessionId.isNullOrBlank()) {
                    result.error("BAD_ARGS", "sessionId is required", null)
                    return
                }
                storageAndSessions.handleSaveSessionState(sessionId, result)
            }

            "loadSessionState" -> {
                val sessionId = call.argument<String>("sessionId")
                    ?: call.argument<String>("chatId")
                    ?: call.argument<String>("key")
                if (sessionId.isNullOrBlank()) {
                    result.error("BAD_ARGS", "sessionId is required", null)
                    return
                }
                storageAndSessions.handleLoadSessionState(sessionId, result)
            }

            "clearSessionStateCache" -> storageAndSessions.handleClearSessionStateCache(result)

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
                parallelDownloader.handleStartParallelDownload(id, name, filename, url, hfToken, result)
            }

            "cancelParallelDownload" -> {
                val deletePartial = call.argument<Boolean>("deletePartial") ?: false
                parallelDownloader.handleCancelParallelDownload(deletePartial, result)
            }

            else -> result.notImplemented()
        }
    }

    // ── EventChannel.StreamHandler ────────────────────────────────────────────

    private fun cancelAllActiveStreams() {
        for ((_, flag) in activeStreamCancels) {
            flag.set(true)
        }
        activeStreamCancels.clear()
    }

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
        val imagePath = (args?.get("imagePath") as? String)?.trim() ?: ""

        val cancelled = AtomicBoolean(false)
        activeStreamCancels.put(seqId, cancelled)?.set(true)

        mainHandler.post {
            if (!cancelled.get()) {
                events.success(mapOf("status" to "Loading"))
            }
        }

        if (!PaiosLlamaBridge.isLibraryLoaded) {
            val err = PaiosLlamaBridge.loadError ?: "Native library libpaios_llama.so is not loaded"
            activeStreamCancels.remove(seqId, cancelled)
            mainHandler.post {
                if (!cancelled.get()) {
                    events.success(mapOf("status" to "Error", "error" to err))
                    events.endOfStream()
                }
            }
            return
        }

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
                activeStreamCancels.remove(seqId, cancelled)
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
                activeStreamCancels.remove(seqId, cancelled)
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
        PaiosLlamaRuntime.streamGenerate(
            context = appContext,
            prompt = prompt,
            maxTokens = maxTokens,
            temperature = temperature,
            topK = topK,
            seed = seed,
            nKeep = nKeep,
            seqId = seqId,
            grammar = grammar,
            imagePath = imagePath,
            keepAliveLabel = keepAliveLabel,
            callback = callback
        )
    }

    override fun onCancel(arguments: Any?) {
        val args = arguments as? Map<*, *>
        val seqId = (args?.get("seqId") as? Number)?.toInt()
        if (seqId != null) {
            activeStreamCancels.remove(seqId)?.set(true)
            if (activeStreamCancels.isEmpty()) {
                PaiosLlamaRuntime.cancelGeneration()
            }
        } else {
            cancelAllActiveStreams()
            PaiosLlamaRuntime.cancelGeneration()
        }
    }

    // ── Native Operations ─────────────────────────────────────────────────────

    /** Initializes the native llama.cpp backend (CPU/Vulkan/NPU) on [PaiosLlamaRuntime.nativeExecutor]. */
    private fun handleInitBackend(useNpu: Boolean, result: MethodChannel.Result) {
        if (!PaiosLlamaBridge.isLibraryLoaded) {
            result.success(
                mapOf(
                    "ok" to false,
                    "error" to (PaiosLlamaBridge.loadError ?: "Native library libpaios_llama.so is not loaded")
                )
            )
            return
        }

        PaiosLlamaRuntime.nativeExecutor.execute {
            try {
                val npuMode = telemetry.resolveNpuMode(useNpu)
                val targetKernelsDir = telemetry.resolveKernelsDirForMode(npuMode)
                val json = PaiosLlamaRuntime.initBackendSync(appContext, npuMode, targetKernelsDir)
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

    /** Cancels active generation, runs GC, loads the GGUF model (and optional `mmproj`), and logs RAM deltas. */
    private fun handleLoadModel(
        modelPath: String,
        nCtx: Int,
        nThreads: Int,
        nThreadsBatch: Int,
        useNpu: Boolean,
        useGpu: Boolean,
        kvCacheType: Int,
        gpuLayerPercent: Int,
        mmprojPath: String,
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

        PaiosLlamaRuntime.cancelGeneration()

        PaiosLlamaRuntime.nativeExecutor.execute {
            try {
                val npuMode = telemetry.resolveNpuMode(useNpu)
                val targetKernelsDir = telemetry.resolveKernelsDirForMode(npuMode)
                // Reclaim unreachable ART heap objects before native GGUF allocation on low-RAM devices.
                Runtime.getRuntime().gc()
                val memBefore = telemetry.readMemorySnapshot(appContext)
                val json = PaiosLlamaRuntime.loadModelSync(
                    context = appContext,
                    modelPath = modelPath,
                    nCtx = nCtx,
                    nThreads = nThreads,
                    nThreadsBatch = nThreadsBatch,
                    npuMode = npuMode,
                    useGpu = useGpu,
                    kvCacheType = kvCacheType,
                    gpuLayerPercent = gpuLayerPercent,
                    mmprojPath = mmprojPath,
                    kernelsDir = targetKernelsDir
                )
                val memAfter = telemetry.readMemorySnapshot(appContext)
                telemetry.logLoadModelMemoryDelta(
                    memBefore = memBefore,
                    memAfter = memAfter,
                    loadOk = json.optBoolean("ok", false),
                    npuMode = npuMode,
                    useGpu = useGpu
                )
                val map = LinkedHashMap(jsonObjectToMap(json))
                if (json.has("vulkan_available")) {
                    map["vulkanAvailable"] = json.optBoolean("vulkan_available", false)
                }
                if (json.has("n_ctx_train")) {
                    map["nCtxTrain"] = json.optInt("n_ctx_train", 0)
                }
                map["supportsThinking"] = PaiosLlamaRuntime.loadedSupportsThinking
                map["supportsVision"] = PaiosLlamaRuntime.loadedSupportsVision
                map["loadedMmprojPath"] = PaiosLlamaRuntime.loadedMmprojPath
                mainHandler.post { result.success(map) }
            } catch (t: Throwable) {
                Log.e(TAG, "loadModel failed", t)
                mainHandler.post {
                    result.error("LOAD_MODEL_ERROR", t.message ?: t.javaClass.simpleName, null)
                }
            }
        }
    }

    /** Cancels active generation, unloads the active GGUF model on `nativeExecutor`, and logs memory recovery. */
    private fun handleUnloadModel(result: MethodChannel.Result) {
        PaiosLlamaRuntime.cancelGeneration()
        PaiosLlamaRuntime.nativeExecutor.execute {
            try {
                val wasNpu = PaiosLlamaRuntime.npuActive
                val memBefore = telemetry.readMemorySnapshot(appContext)
                PaiosLlamaRuntime.unloadModelSync()
                val memAfter = telemetry.readMemorySnapshot(appContext)
                telemetry.logUnloadModelMemoryDelta(
                    memBefore = memBefore,
                    memAfter = memAfter,
                    wasNpu = wasNpu
                )
                mainHandler.post { result.success(true) }
            } catch (t: Throwable) {
                Log.e(TAG, "unloadModel failed", t)
                mainHandler.post {
                    result.error("UNLOAD_MODEL_ERROR", t.message ?: t.javaClass.simpleName, null)
                }
            }
        }
    }

    /** Applies the loaded GGUF model's native chat template to parallel `roles` and `contents` arrays. */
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

        PaiosLlamaRuntime.nativeExecutor.execute {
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
}
