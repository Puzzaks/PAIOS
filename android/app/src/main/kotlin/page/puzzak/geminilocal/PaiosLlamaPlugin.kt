package page.puzzak.geminilocal

import android.app.Activity
import android.app.ActivityManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Debug
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.os.SystemClock
import android.provider.OpenableColumns
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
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
        private const val NATIVE_LOG_EVENT_CHANNEL = "page.puzzak.paios/llama_native_logs"
        private const val REQUEST_PICK_GGUF = 4209
        private const val PARALLEL_CONNECTIONS = 3
        private const val PARALLEL_MIN_BYTES = 8L * 1024L * 1024L
        private const val DOWNLOAD_BUFFER_BYTES = 1024 * 1024
        private const val STORAGE_HEADROOM_BYTES = 256L * 1024L * 1024L
        private const val MAX_REDIRECTS = 8
        private const val PROGRESS_EMIT_INTERVAL_MS = 250L
        private const val MAX_SESSION_STATE_FILES = 3
        const val EXTRA_OPEN_TARGET = "paios_open_target"
        const val TARGET_MODEL_LLAMA = "model_llama"
        private const val CRITICAL_MEMORY_CHANNEL_ID = "paios_critical_memory"
        private const val CRITICAL_MEMORY_NOTIF_ID = 11439
        private const val CRITICAL_MEMORY_NOTIF_COOLDOWN_MS = 60_000L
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

    private val mainHandler = Handler(Looper.getMainLooper())
    private var pluginScope = CoroutineScope(Dispatchers.IO + SupervisorJob())

    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private var memoryTrimCallbacks: ComponentCallbacks2? = null

    private val activeStreamCancels = ConcurrentHashMap<Int, AtomicBoolean>()

    @Volatile
    private var downloadEventSink: EventChannel.EventSink? = null

    @Volatile
    private var nativeLogEventSink: EventChannel.EventSink? = null

    @Volatile
    private var activeDownloadJob: Job? = null

    @Volatile
    private var activeDownloadId: String? = null

    private val downloadGen = AtomicLong(0L)
    private val lastCriticalNotifMs = AtomicLong(0L)
    private val activeDownloadCancelDeletePartial = AtomicBoolean(false)
    private val activeDownloadConnections = CopyOnWriteArrayList<HttpURLConnection>()
    private val downloadMetaLock = Any()

    // ── FlutterPlugin ─────────────────────────────────────────────────────────

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        modelsDir = File(appContext.filesDir, "gguf_models")
        kernelsDir = File(appContext.filesDir, "npu_kernels/g6")
        packCacheDir = File(appContext.cacheDir, "g6npu")
        stateCacheDir = File(appContext.cacheDir, "llama_state")

        pluginScope = CoroutineScope(Dispatchers.IO + SupervisorJob())

        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL)
        eventChannel.setStreamHandler(this)

        PaiosLlamaRuntime.installNativeStderrPipe()

        downloadEventChannel = EventChannel(binding.binaryMessenger, DOWNLOAD_EVENT_CHANNEL)
        downloadEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                downloadEventSink = events
            }

            override fun onCancel(arguments: Any?) {
                downloadEventSink = null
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

        val trimCallbacks = object : ComponentCallbacks2 {
            override fun onConfigurationChanged(newConfig: Configuration) = Unit

            @Deprecated("Deprecated in Java")
            override fun onLowMemory() {
                val snap = readMemorySnapshot(appContext)
                val availMB = bytesToMb((snap["availRamBytes"] as? Long) ?: 0L)
                val appPssMB = bytesToMb((snap["appPssBytes"] as? Long) ?: 0L)
                val nativePssMB = bytesToMb((snap["appNativePssBytes"] as? Long) ?: 0L)
                val swapFreeMB = bytesToMb((snap["swapFreeBytes"] as? Long) ?: 0L)
                val lowMem = (snap["lowMemory"] as? Boolean) ?: false
                val msg =
                    "[PaiosMem] onLowMemory() availMB=$availMB appPssMB=$appPssMB " +
                        "nativePssMB=$nativePssMB swapFreeMB=$swapFreeMB lowMem=$lowMem"
                Log.w(TAG, msg)
                PaiosLlamaRuntime.emitNativeLog("warn", msg)
                maybeNotifyCriticalMemory(availMB, "onLowMemory")
            }

            override fun onTrimMemory(level: Int) {
                val snap = readMemorySnapshot(appContext)
                val availMB = bytesToMb((snap["availRamBytes"] as? Long) ?: 0L)
                val appPssMB = bytesToMb((snap["appPssBytes"] as? Long) ?: 0L)
                val nativePssMB = bytesToMb((snap["appNativePssBytes"] as? Long) ?: 0L)
                val swapFreeMB = bytesToMb((snap["swapFreeBytes"] as? Long) ?: 0L)
                val lowMem = (snap["lowMemory"] as? Boolean) ?: false
                val levelName = trimLevelName(level)
                val msg =
                    "[PaiosMem] onTrimMemory(level=$levelName[$level]) " +
                        "availMB=$availMB appPssMB=$appPssMB nativePssMB=$nativePssMB " +
                        "swapFreeMB=$swapFreeMB lowMem=$lowMem"
                @Suppress("DEPRECATION")
                if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW || lowMem) {
                    Log.w(TAG, msg)
                    PaiosLlamaRuntime.emitNativeLog("warn", msg)
                } else {
                    Log.i(TAG, msg)
                    PaiosLlamaRuntime.emitNativeLog("info", msg)
                }
                @Suppress("DEPRECATION")
                val isCriticalTrim =
                    (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL &&
                        level != ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN) || lowMem
                if (isCriticalTrim) {
                    maybeNotifyCriticalMemory(availMB, "onTrimMemory:$levelName")
                }
            }
        }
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
        downloadEventSink = null
        nativeLogEventChannel.setStreamHandler(null)
        nativeLogEventSink = null
        PaiosLlamaRuntime.nativeLogSink = null
        cancelAllActiveStreams()
        abortActiveDownloadConnections()
        activeDownloadJob?.cancel()
        activeDownloadJob = null
        activeDownloadId = null
        PaiosBackgroundService.setDownloadActive(appContext, false, null)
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

            "removeG4NpuKernels" -> handleRemoveG4NpuKernels(result)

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

    // ── Device / SoC Detection ────────────────────────────────────────────────

    private fun bytesToMb(bytes: Long): Long = bytes / (1024L * 1024L)

    private fun maybeNotifyCriticalMemory(availMb: Long, trigger: String) {
        if (PaiosLlamaRuntime.loadedModelPath.isNullOrBlank()) return

        val now = SystemClock.elapsedRealtime()
        val prev = lastCriticalNotifMs.get()
        if (prev != 0L && now - prev < CRITICAL_MEMORY_NOTIF_COOLDOWN_MS) {
            return
        }
        if (!lastCriticalNotifMs.compareAndSet(prev, now)) {
            return
        }

        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val granted = ContextCompat.checkSelfPermission(
                    appContext,
                    android.Manifest.permission.POST_NOTIFICATIONS
                ) == PackageManager.PERMISSION_GRANTED
                if (!granted) {
                    Log.w(
                        TAG,
                        "[PaiosMem] Skipping critical memory notification ($trigger): POST_NOTIFICATIONS not granted"
                    )
                    return
                }
            }

            val notificationManager =
                appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                    ?: return

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    CRITICAL_MEMORY_CHANNEL_ID,
                    "Critical Memory Alerts",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description =
                        "Urgent alerts when device free RAM becomes critically low during on-device AI inference"
                }
                notificationManager.createNotificationChannel(channel)
            }

            val launchIntent = Intent(appContext, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(EXTRA_OPEN_TARGET, TARGET_MODEL_LLAMA)
            }
            val pendingIntent = PendingIntent.getActivity(
                appContext,
                CRITICAL_MEMORY_NOTIF_ID,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

            val body =
                "Free RAM is critically low ($availMb MB left). Lower model size, context, or RAM reserve to keep the system stable."

            val notification = NotificationCompat.Builder(appContext, CRITICAL_MEMORY_CHANNEL_ID)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle("Critical memory usage")
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_ALARM)
                .setAutoCancel(true)
                .setContentIntent(pendingIntent)
                .build()

            notificationManager.notify(CRITICAL_MEMORY_NOTIF_ID, notification)
            Log.w(TAG, "[PaiosMem] Posted critical memory notification ($trigger, availMB=$availMb)")
        }.onFailure { err ->
            Log.w(TAG, "[PaiosMem] Failed to post critical memory notification: ${err.message}")
        }
    }

    @Suppress("DEPRECATION")
    private fun trimLevelName(level: Int): String = when (level) {
        ComponentCallbacks2.TRIM_MEMORY_RUNNING_MODERATE -> "RUNNING_MODERATE"
        ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW -> "RUNNING_LOW"
        ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL -> "RUNNING_CRITICAL"
        ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN -> "UI_HIDDEN"
        ComponentCallbacks2.TRIM_MEMORY_BACKGROUND -> "BACKGROUND"
        ComponentCallbacks2.TRIM_MEMORY_MODERATE -> "MODERATE"
        ComponentCallbacks2.TRIM_MEMORY_COMPLETE -> "COMPLETE"
        else -> "LEVEL_$level"
    }

    private fun readMemorySnapshot(context: Context): Map<String, Any> {
        var totalRamBytes = 0L
        var availRamBytes = 0L
        var ramThresholdBytes = 0L
        var lowMemory = false

        runCatching {
            val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
            if (am != null) {
                val memInfo = ActivityManager.MemoryInfo()
                am.getMemoryInfo(memInfo)
                totalRamBytes = memInfo.totalMem
                availRamBytes = memInfo.availMem
                ramThresholdBytes = memInfo.threshold
                lowMemory = memInfo.lowMemory
            }
        }

        var appPssBytes = 0L
        var appNativePssBytes = 0L
        var appGraphicsPssBytes = 0L
        runCatching {
            val debugMemInfo = Debug.MemoryInfo()
            Debug.getMemoryInfo(debugMemInfo)
            appPssBytes = debugMemInfo.totalPss.toLong() * 1024L
            appNativePssBytes = debugMemInfo.nativePss.toLong() * 1024L
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                appGraphicsPssBytes =
                    debugMemInfo.getMemoryStat("summary.graphics")?.toLongOrNull()?.times(1024L) ?: 0L
            }
        }

        var swapFreeBytes = 0L
        var ionTotalBytes = 0L
        var dmaBufRawBytes = 0L
        var shmemBytes = 0L
        runCatching {
            val meminfoFile = File("/proc/meminfo")
            if (meminfoFile.canRead()) {
                meminfoFile.useLines { lines ->
                    for (line in lines) {
                        val colonIdx = line.indexOf(':')
                        if (colonIdx <= 0) continue
                        val key = line.substring(0, colonIdx).trim()
                        if (key != "SwapFree" && key != "IonTotal" && key != "DmaBuf" && key != "Shmem") {
                            continue
                        }
                        val valueKb = line.substring(colonIdx + 1)
                            .trim()
                            .split(Regex("\\s+"))
                            .firstOrNull()
                            ?.toLongOrNull()
                            ?: continue
                        val bytes = valueKb * 1024L
                        when (key) {
                            "SwapFree" -> swapFreeBytes = bytes
                            "IonTotal" -> ionTotalBytes = bytes
                            "DmaBuf" -> dmaBufRawBytes = bytes
                            "Shmem" -> shmemBytes = bytes
                        }
                    }
                }
            }
        }
        val dmaBufBytes = when {
            dmaBufRawBytes > 0L -> dmaBufRawBytes
            ionTotalBytes > 0L -> ionTotalBytes
            shmemBytes > 0L -> shmemBytes
            else -> 0L
        }

        return mapOf(
            "availRamBytes" to availRamBytes,
            "totalRamBytes" to totalRamBytes,
            "ramThresholdBytes" to ramThresholdBytes,
            "lowMemory" to lowMemory,
            "appPssBytes" to appPssBytes,
            "appNativePssBytes" to appNativePssBytes,
            "appGraphicsPssBytes" to appGraphicsPssBytes,
            "swapFreeBytes" to swapFreeBytes,
            "dmaBufBytes" to dmaBufBytes
        )
    }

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

    private fun getG4KernelsDir(): File = File(appContext.filesDir, "g4npu_kernels")

    private fun areKernelsInstalled(): Boolean =
        kernelsDir.exists() && (
            File(kernelsDir, "manifest.txt").exists() ||
                File(kernelsDir, "kernels.manifest").exists() ||
                kernelsDir.walkTopDown().any { it.isFile && it.name.endsWith(".bin") }
            )

    private fun areG4KernelsInstalled(): Boolean {
        val dir = getG4KernelsDir()
        return File(dir, "manifest.txt").exists() &&
            File(dir, "lfm2moe_d1.bin").length() == 2048L &&
            File(dir, "fx_expert_m16.dgc0").length() > 0L
    }

    private fun resolveNpuMode(useNpu: Boolean): Int = when {
        !useNpu -> 0
        PaiosLlamaRuntime.isTensorG6Device() && areKernelsInstalled() -> 1
        PaiosLlamaRuntime.isTensorG4Device() && areG4KernelsInstalled() -> 2
        else -> 0
    }

    private fun resolveKernelsDirForMode(npuMode: Int): File =
        if (npuMode == 2) getG4KernelsDir() else kernelsDir

    private fun buildDeviceInfo(): Map<String, Any?> {
        val socModel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL else ""
        val board = Build.BOARD ?: ""
        val hardware = Build.HARDWARE ?: ""
        val deviceModel = Build.MODEL ?: ""
        val abi = Build.SUPPORTED_ABIS.firstOrNull() ?: ""

        val hasEdgeTpuLib =
            File("/vendor/lib64/libedgetpu_litert.so").exists() ||
                File("/system_ext/lib64/libedgetpu_litert.so").exists()

        val isTensorG6 = PaiosLlamaRuntime.isTensorG6Device()
        val isTensorG4 = PaiosLlamaRuntime.isTensorG4Device()
        val kernelsInstalled = areKernelsInstalled()
        val g4KernelsDir = getG4KernelsDir()
        val g4KernelsInstalled = areG4KernelsInstalled()

        val memSnapshot = readMemorySnapshot(appContext)
        val totalRamBytes = (memSnapshot["totalRamBytes"] as? Long) ?: 0L
        val availRamBytes = (memSnapshot["availRamBytes"] as? Long) ?: 0L
        val ramThresholdBytes = (memSnapshot["ramThresholdBytes"] as? Long) ?: 0L
        val lowMemory = (memSnapshot["lowMemory"] as? Boolean) ?: false
        val appPssBytes = (memSnapshot["appPssBytes"] as? Long) ?: 0L
        val appNativePssBytes = (memSnapshot["appNativePssBytes"] as? Long) ?: 0L
        val appGraphicsPssBytes = (memSnapshot["appGraphicsPssBytes"] as? Long) ?: 0L
        val swapFreeBytes = (memSnapshot["swapFreeBytes"] as? Long) ?: 0L
        val dmaBufBytes = (memSnapshot["dmaBufBytes"] as? Long) ?: 0L
        val (freeStorageBytes, totalStorageBytes) = readStorageStats()
        val thermalStatus = readThermalStatus()

        return mapOf(
            "abi" to abi,
            "socModel" to socModel,
            "deviceModel" to deviceModel,
            "board" to board,
            "hardware" to hardware,
            "isTensorG6" to isTensorG6,
            "isTensorG4" to isTensorG4,
            "hasEdgeTpuLib" to hasEdgeTpuLib,
            "kernelsDir" to kernelsDir.absolutePath,
            "g4KernelsDir" to g4KernelsDir.absolutePath,
            "modelsDir" to modelsDir.absolutePath,
            "packCacheDir" to packCacheDir.absolutePath,
            "kernelsInstalled" to kernelsInstalled,
            "g4KernelsInstalled" to g4KernelsInstalled,
            "libraryLoaded" to PaiosLlamaBridge.isLibraryLoaded,
            "loadError" to PaiosLlamaBridge.loadError,
            "loadedModelPath" to PaiosLlamaRuntime.loadedModelPath,
            "loadedModelDesc" to PaiosLlamaRuntime.loadedModelDesc,
            "loadedMmprojPath" to PaiosLlamaRuntime.loadedMmprojPath,
            "nCtxTrain" to PaiosLlamaRuntime.loadedNCtxTrain,
            "supportsThinking" to PaiosLlamaRuntime.loadedSupportsThinking,
            "supportsVision" to PaiosLlamaRuntime.loadedSupportsVision,
            "cpuCores" to Runtime.getRuntime().availableProcessors(),
            "npuActive" to PaiosLlamaRuntime.npuActive,
            "gpuActive" to PaiosLlamaRuntime.gpuActive,
            "vulkanAvailable" to PaiosLlamaRuntime.vulkanAvailable,
            "thermalStatus" to thermalStatus,
            "backends" to PaiosLlamaRuntime.backends,
            "totalRamBytes" to totalRamBytes,
            "availRamBytes" to availRamBytes,
            "vramFreeBytes" to PaiosLlamaRuntime.vramFreeBytes,
            "vramTotalBytes" to PaiosLlamaRuntime.vramTotalBytes,
            "ramThresholdBytes" to ramThresholdBytes,
            "lowMemory" to lowMemory,
            "appPssBytes" to appPssBytes,
            "appNativePssBytes" to appNativePssBytes,
            "appGraphicsPssBytes" to appGraphicsPssBytes,
            "swapFreeBytes" to swapFreeBytes,
            "dmaBufBytes" to dmaBufBytes,
            "freeStorageBytes" to freeStorageBytes,
            "totalStorageBytes" to totalStorageBytes
        )
    }

    // ── Native Operations ─────────────────────────────────────────────────────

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
                val npuMode = resolveNpuMode(useNpu)
                val targetKernelsDir = resolveKernelsDirForMode(npuMode)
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
                val npuMode = resolveNpuMode(useNpu)
                val targetKernelsDir = resolveKernelsDirForMode(npuMode)
                // Reclaim unreachable ART heap objects before native GGUF allocation on low-RAM devices.
                Runtime.getRuntime().gc()
                val memBefore = readMemorySnapshot(appContext)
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
                val memAfter = readMemorySnapshot(appContext)
                val availBeforeMB = bytesToMb((memBefore["availRamBytes"] as? Long) ?: 0L)
                val availAfterMB = bytesToMb((memAfter["availRamBytes"] as? Long) ?: 0L)
                val deltaAvailMB = availAfterMB - availBeforeMB
                val appPssBeforeMB = bytesToMb((memBefore["appPssBytes"] as? Long) ?: 0L)
                val appPssAfterMB = bytesToMb((memAfter["appPssBytes"] as? Long) ?: 0L)
                val deltaPssMB = appPssAfterMB - appPssBeforeMB
                val lowMem = (memAfter["lowMemory"] as? Boolean) ?: false
                val loadOk = json.optBoolean("ok", false)
                val memLog =
                    "[PaiosMem] loadModel(ok=$loadOk, npuMode=$npuMode, gpu=$useGpu): " +
                        "avail=${availBeforeMB}MB -> ${availAfterMB}MB (deltaAvail=${deltaAvailMB}MB), " +
                        "appPss=${appPssBeforeMB}MB -> ${appPssAfterMB}MB (deltaPss=${deltaPssMB}MB), " +
                        "lowMem=$lowMem"
                if (lowMem || !loadOk) {
                    Log.w(TAG, memLog)
                    PaiosLlamaRuntime.emitNativeLog("warn", memLog)
                } else {
                    Log.i(TAG, memLog)
                    PaiosLlamaRuntime.emitNativeLog("info", memLog)
                }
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

    private fun handleUnloadModel(result: MethodChannel.Result) {
        PaiosLlamaRuntime.cancelGeneration()
        PaiosLlamaRuntime.nativeExecutor.execute {
            try {
                val wasNpu = PaiosLlamaRuntime.npuActive
                val memBefore = readMemorySnapshot(appContext)
                PaiosLlamaRuntime.unloadModelSync()
                val memAfter = readMemorySnapshot(appContext)
                val availBeforeMB = bytesToMb((memBefore["availRamBytes"] as? Long) ?: 0L)
                val availAfterMB = bytesToMb((memAfter["availRamBytes"] as? Long) ?: 0L)
                val recoveredAvailMB = availAfterMB - availBeforeMB
                val appPssBeforeMB = bytesToMb((memBefore["appPssBytes"] as? Long) ?: 0L)
                val appPssAfterMB = bytesToMb((memAfter["appPssBytes"] as? Long) ?: 0L)
                val lowMem = (memAfter["lowMemory"] as? Boolean) ?: false
                val dmaAfterMB = bytesToMb((memAfter["dmaBufBytes"] as? Long) ?: 0L)
                val memLog =
                    "[PaiosMem] unloadModel(wasNpu=$wasNpu): " +
                        "avail=${availBeforeMB}MB -> ${availAfterMB}MB (recoveredAvail=${recoveredAvailMB}MB), " +
                        "appPss=${appPssBeforeMB}MB -> ${appPssAfterMB}MB, " +
                        "dmaBuf=${dmaAfterMB}MB, lowMem=$lowMem"
                if (recoveredAvailMB < -64L || (wasNpu && recoveredAvailMB <= 0L && availAfterMB < 1024L)) {
                    val warnMsg = "$memLog — potential vendor NPU/DMA-BUF retention"
                    Log.w(TAG, warnMsg)
                    PaiosLlamaRuntime.emitNativeLog("warn", warnMsg)
                } else {
                    Log.i(TAG, memLog)
                    PaiosLlamaRuntime.emitNativeLog("info", memLog)
                }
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

                val currentlyLoaded = PaiosLlamaRuntime.loadedModelPath?.let {
                    runCatching { File(it).canonicalPath }.getOrNull()
                }
                if (currentlyLoaded != null && currentlyLoaded == targetFile.path) {
                    PaiosLlamaRuntime.cancelGeneration()
                    val unloadFuture = PaiosLlamaRuntime.nativeExecutor.submit {
                        PaiosLlamaRuntime.unloadModelSync()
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

    private fun handleRemoveG4NpuKernels(result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                val g4Dir = getG4KernelsDir()
                if (g4Dir.exists()) {
                    g4Dir.deleteRecursively()
                }
                val g4CacheDir = File(appContext.cacheDir, "g4npu")
                if (g4CacheDir.exists()) {
                    g4CacheDir.deleteRecursively()
                }
                withContext(Dispatchers.Main) {
                    result.success(true)
                }
            } catch (e: Exception) {
                Log.e(TAG, "removeG4NpuKernels failed", e)
                withContext(Dispatchers.Main) {
                    result.error("DELETE_G4_KERNELS_ERROR", e.message ?: e.javaClass.simpleName, null)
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

                val (g6KernelsBytes, _) = dirSizeAndCount(kernelsDir)
                val (g4KernelsBytes, _) = dirSizeAndCount(getG4KernelsDir())
                val npuKernelsBytes = g6KernelsBytes + g4KernelsBytes
                val (g6PackCacheBytes, _) = dirSizeAndCount(packCacheDir)
                val (g4PackCacheBytes, _) = dirSizeAndCount(File(appContext.cacheDir, "g4npu"))
                val npuPackCacheBytes = g6PackCacheBytes + g4PackCacheBytes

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
                val memSnap = readMemorySnapshot(appContext)
                val totalRamBytes = (memSnap["totalRamBytes"] as? Long) ?: 0L
                val availRamBytes = (memSnap["availRamBytes"] as? Long) ?: 0L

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
                val cacheDirs = listOf(packCacheDir, File(appContext.cacheDir, "g4npu"))
                for (cacheDir in cacheDirs) {
                    if (cacheDir.exists()) {
                        cacheDir.listFiles()?.forEach { child ->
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

        PaiosLlamaRuntime.nativeExecutor.execute {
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

        PaiosLlamaRuntime.nativeExecutor.execute {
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
                    if (headerRead == 4 && header.contentEquals(PaiosLlamaRuntime.GGUF_MAGIC)) {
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
            readTotal == 4 && header.contentEquals(PaiosLlamaRuntime.GGUF_MAGIC)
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
