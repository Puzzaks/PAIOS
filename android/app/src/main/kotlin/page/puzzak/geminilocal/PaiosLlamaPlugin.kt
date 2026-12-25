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
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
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
        private const val REQUEST_PICK_GGUF = 4209
        private val GGUF_MAGIC = byteArrayOf(0x47, 0x47, 0x55, 0x46) // "GGUF"
    }

    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var appContext: Context

    private lateinit var modelsDir: File
    private lateinit var kernelsDir: File
    private lateinit var packCacheDir: File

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
    private var npuActive: Boolean = false

    @Volatile
    private var gpuActive: Boolean = false

    @Volatile
    private var backends: String = ""

    @Volatile
    private var currentStreamCancelled: AtomicBoolean? = null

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

        if (nativeExecutor.isShutdown) {
            nativeExecutor = newNativeExecutor()
        }
        pluginScope = CoroutineScope(Dispatchers.IO + SupervisorJob())

        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL)
        eventChannel.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        currentStreamCancelled?.set(true)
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
                val nThreadsBatch = call.argument<Number>("nThreadsBatch")?.toInt() ?: 4
                val useNpu = call.argument<Boolean>("useNpu") ?: false
                handleLoadModel(modelPath, nCtx, nThreads, nThreadsBatch, useNpu, result)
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

            try {
                PaiosLlamaBridge.nativeGenerateStream(
                    prompt = prompt,
                    maxTokens = maxTokens,
                    temperature = temperature,
                    topK = topK,
                    seed = seed,
                    callback = callback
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
            "npuActive" to npuActive,
            "gpuActive" to gpuActive,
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
                    backends = json.optString("backends", backends)
                }
                val map = jsonObjectToMap(json)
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

        nativeExecutor.execute {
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
                        backends = initJson.optString("backends", backends)
                    }
                }

                val raw = PaiosLlamaBridge.nativeLoadModel(
                    modelPath,
                    nCtx,
                    nThreads,
                    nThreadsBatch,
                    useNpu
                )
                val json = JSONObject(raw)
                if (json.optBoolean("ok", false)) {
                    loadedModelPath = modelPath
                    loadedModelDesc = json.optString("model_desc", "")
                    npuActive = json.optBoolean("npu_active", false)
                    gpuActive = json.optBoolean("gpu_active", false)
                    backends = json.optString("backends", backends)
                }
                val map = jsonObjectToMap(json)
                mainHandler.post { result.success(map) }
            } catch (t: Throwable) {
                Log.e(TAG, "loadModel failed", t)
                mainHandler.post {
                    result.error("LOAD_MODEL_ERROR", t.message ?: t.javaClass.simpleName, null)
                }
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
                mainHandler.post { result.success(freedBytes) }
            } catch (e: Exception) {
                Log.e(TAG, "clearTempMediaCache failed", e)
                mainHandler.post {
                    result.error("CLEAR_TEMP_CACHE_ERROR", e.message ?: e.javaClass.simpleName, null)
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
