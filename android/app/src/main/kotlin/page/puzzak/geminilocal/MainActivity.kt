package page.puzzak.geminilocal

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import androidx.annotation.NonNull
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Primary [FlutterActivity] host sharing the process-wide [PaiosFlutterEngineHolder] engine.
 * Registers the `mesh`, `server`, and `speech` method channels, handles OAuth/overlay/notification
 * launch intents, and installs the headless Mesh overlay callback.
 */
class MainActivity : FlutterActivity() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var detachedFromEngine = false
    private var pendingMicPermissionResult: MethodChannel.Result? = null
    private var serverMethodChannel: MethodChannel? = null

    private val mainSpeechListener = object : PaiosSpeechBridge.SpeechListener {
        override fun onReady() {
            FlutterLocalAiPlugin.warmupActiveClientIfIdle()
            emitSpeechEvent(mapOf("type" to "ready"))
        }

        override fun onSpeechStart() {
            emitSpeechEvent(mapOf("type" to "speech_start"))
        }

        override fun onRmsChanged(rmsDb: Float) {
            emitSpeechEvent(mapOf("type" to "rms", "rms" to rmsDb.toDouble()))
        }

        override fun onPartialResult(text: String) {
            emitSpeechEvent(mapOf("type" to "partial", "text" to text))
        }

        override fun onFinalResult(text: String, results: List<String>) {
            emitSpeechEvent(
                mapOf(
                    "type" to "final",
                    "text" to text,
                    "results" to results,
                )
            )
        }

        override fun onEndOfSpeech() {
            emitSpeechEvent(mapOf("type" to "end"))
        }

        override fun onError(code: Int, message: String) {
            emitSpeechEvent(
                mapOf(
                    "type" to "error",
                    "code" to code,
                    "message" to message,
                )
            )
        }
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine =
        PaiosFlutterEngineHolder.getOrCreateEngine(context)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleOAuthReturnIntent(intent)
        handleAssistantOpenIntent(intent)
        handleOpenTargetIntent(intent)
        registerHeadlessMeshHandler(applicationContext)
    }

    override fun onResume() {
        super.onResume()
        if (detachedFromEngine && !isFinishing) {
            detachedFromEngine = false
            recreate()
            return
        }
        PaiosFlutterEngineHolder.setActiveHostActivity(this)
        FlutterLocalAiPlugin.deliverBubbleMode(isBubble = false, chatId = null)
    }

    override fun detachFromFlutterEngine() {
        detachedFromEngine = true
        super.detachFromFlutterEngine()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleOAuthReturnIntent(intent)
        handleAssistantOpenIntent(intent)
        handleOpenTargetIntent(intent)
    }

    private fun handleOAuthReturnIntent(intent: Intent?) {
        if (intent?.action != Intent.ACTION_VIEW) return
        val data = intent.data ?: return
        if (data.scheme.equals("paios", ignoreCase = true) &&
            data.host.equals("oauth", ignoreCase = true)
        ) {
            android.util.Log.i("MainActivity", "Returned to PAIOS from OAuth callback: ${data.path}")
            intent.data = null
        }
    }

    private fun handleAssistantOpenIntent(intent: Intent?) {
        val messagesJson = intent?.getStringExtra("open_chat_messages")
        val unarchived = intent?.getBooleanExtra("open_chat_unarchived", true) ?: true
        if (!messagesJson.isNullOrBlank()) {
            intent.removeExtra("open_chat_messages")
            FlutterLocalAiPlugin.deliverAssistantChat(messagesJson, unarchived)
        }
    }

    private fun handleOpenTargetIntent(intent: Intent?) {
        val target = intent?.getStringExtra(PaiosLlamaPlugin.EXTRA_OPEN_TARGET)?.trim()
        if (target.isNullOrEmpty()) return
        intent.removeExtra(PaiosLlamaPlugin.EXTRA_OPEN_TARGET)
        pendingLaunchTarget = target
        deliverPendingLaunchTargetIfReady()
    }

    /** Delivers a pending notification deep-link target (e.g. `model_llama`) to Dart once `serverMethodChannel` is ready. */
    private fun deliverPendingLaunchTargetIfReady() {
        val target = pendingLaunchTarget ?: return
        val channel = serverMethodChannel ?: return
        mainHandler.post {
            if (pendingLaunchTarget != target) return@post
            channel.invokeMethod(
                "onLaunchTarget",
                mapOf("target" to target),
                object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        if (pendingLaunchTarget == target) {
                            pendingLaunchTarget = null
                        }
                    }

                    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) = Unit

                    override fun notImplemented() = Unit
                }
            )
        }
    }

    private fun emitSpeechEvent(payload: Map<String, Any?>) {
        PaiosFlutterEngineHolder.emitSpeechEvent(payload)
    }

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        registerHeadlessMeshHandler(applicationContext)

        if (!flutterEngine.plugins.has(PaiosShizukuPlugin::class.java)) {
            try {
                flutterEngine.plugins.add(PaiosShizukuPlugin())
            } catch (e: Exception) {
                android.util.Log.e("MainActivity", "Error registering PaiosShizukuPlugin", e)
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "page.puzzak.paios/mesh"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getBatteryStatus" -> {
                    try {
                        result.success(readBatteryStatus())
                    } catch (e: Exception) {
                        result.error("BATTERY_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        val srvChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "page.puzzak.paios/server"
        )
        serverMethodChannel = srvChannel
        srvChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getPendingLaunchTarget" -> {
                    val target = pendingLaunchTarget
                    pendingLaunchTarget = null
                    result.success(target)
                }
                "setAmbientServerMode" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    val dimScreen = call.argument<Boolean>("dimScreen") ?: false
                    mainHandler.post {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                            setShowWhenLocked(enabled)
                            setTurnScreenOn(enabled)
                        }
                        window.attributes = window.attributes.apply {
                            screenBrightness = if (enabled && dimScreen) {
                                0.05f
                            } else {
                                WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                            }
                        }
                        result.success(true)
                    }
                }
                "showBackgroundWakeNotification" -> {
                    val client = call.argument<String>("client")?.takeIf { it.isNotBlank() }
                        ?: "An external client"
                    result.success(showBackgroundWakeNotification(client))
                }
                "requestNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        val granted = ContextCompat.checkSelfPermission(
                            this,
                            android.Manifest.permission.POST_NOTIFICATIONS
                        ) == PackageManager.PERMISSION_GRANTED
                        if (granted) {
                            result.success(true)
                        } else {
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                                1042
                            )
                            result.success(false)
                        }
                    } else {
                        result.success(true)
                    }
                }
                "handoffToGemini" -> {
                    val text = call.argument<String>("text")?.trim().orEmpty()
                    try {
                        val sendIntent = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, text)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        sendIntent.setPackage("com.google.android.apps.bard")
                        if (packageManager.resolveActivity(sendIntent, 0) != null) {
                            startActivity(sendIntent)
                            result.success("gemini")
                        } else {
                            sendIntent.setPackage(null)
                            val chooser = Intent.createChooser(sendIntent, "Ask Google Gemini").apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(chooser)
                            result.success("chooser")
                        }
                    } catch (e: Exception) {
                        android.util.Log.w("MainActivity", "handoffToGemini failed: ${e.message}")
                        result.success("failed")
                    }
                }
                "popOutChatBubble" -> {
                    val chatId = call.argument<String>("chatId").orEmpty()
                    val chatTitle = call.argument<String>("chatTitle").orEmpty()
                    val messagesJson = call.argument<String>("messagesJson").orEmpty()
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        val granted = ContextCompat.checkSelfPermission(
                            this,
                            android.Manifest.permission.POST_NOTIFICATIONS
                        ) == PackageManager.PERMISSION_GRANTED
                        if (!granted) {
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                                1043
                            )
                            result.success(mapOf("ok" to false, "reason" to "permission_denied"))
                            return@setMethodCallHandler
                        }
                    }
                    result.success(
                        PaiosBubbleManager.popOutChatBubble(
                            context = this,
                            chatId = chatId,
                            chatTitle = chatTitle,
                            messagesJson = messagesJson
                        )
                    )
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "page.puzzak.paios/speech"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isSpeechAvailable" -> {
                    result.success(PaiosSpeechBridge.isSpeechServicesAvailable(applicationContext))
                }
                "hasMicPermission" -> {
                    result.success(PaiosSpeechBridge.hasMicPermission(applicationContext))
                }
                "requestMicPermission" -> {
                    if (PaiosSpeechBridge.hasMicPermission(applicationContext)) {
                        result.success(true)
                    } else {
                        pendingMicPermissionResult?.success(false)
                        pendingMicPermissionResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(android.Manifest.permission.RECORD_AUDIO),
                            REQUEST_CODE_RECORD_AUDIO
                        )
                    }
                }
                "startListening" -> {
                    val locale = call.argument<String>("locale")
                    if (!PaiosSpeechBridge.isSpeechServicesAvailable(applicationContext)) {
                        emitSpeechEvent(
                            mapOf(
                                "type" to "error",
                                "code" to android.speech.SpeechRecognizer.ERROR_CLIENT,
                                "message" to "Speech Services is not installed",
                            )
                        )
                        result.success(false)
                    } else if (!PaiosSpeechBridge.hasMicPermission(applicationContext)) {
                        emitSpeechEvent(
                            mapOf(
                                "type" to "error",
                                "code" to android.speech.SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS,
                                "message" to "Microphone permission is required",
                            )
                        )
                        result.success(false)
                    } else {
                        PaiosSpeechBridge.startListening(
                            context = this,
                            listener = mainSpeechListener,
                            locale = locale
                        )
                        result.success(true)
                    }
                }
                "stopListening" -> {
                    PaiosSpeechBridge.stopListening()
                    result.success(true)
                }
                "cancelListening" -> {
                    PaiosSpeechBridge.cancelListening()
                    result.success(true)
                }
                "speakText" -> {
                    val text = call.argument<String>("text").orEmpty()
                    val queueModeArg = call.argument<String>("queueMode")?.trim()?.lowercase()
                    val queueFlushArg = call.argument<Boolean>("queueFlush")
                    val resolvedQueueMode = when (queueModeArg) {
                        "add" -> "add"
                        "flush" -> "flush"
                        else -> if (queueFlushArg == false) "add" else "flush"
                    }
                    val resolvedQueueFlush = resolvedQueueMode == "flush"
                    if (!PaiosSpeechBridge.isSpeechServicesAvailable(applicationContext) || text.isBlank()) {
                        result.success(false)
                    } else {
                        PaiosSpeechBridge.speakTextAsync(
                            context = applicationContext,
                            text = text,
                            queueFlush = resolvedQueueFlush,
                            queueMode = resolvedQueueMode,
                        )
                        result.success(true)
                    }
                }
                "stopSpeaking" -> {
                    PaiosSpeechBridge.stopSpeakingAsync(applicationContext)
                    result.success(true)
                }
                "openSpeechSettings" -> {
                    val launchIntent = packageManager
                        .getLaunchIntentForPackage(PaiosSpeechBridge.SPEECH_PACKAGE)
                        ?.apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                    if (launchIntent != null) {
                        startActivity(launchIntent)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        if (requestCode == REQUEST_CODE_RECORD_AUDIO) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            val pending = pendingMicPermissionResult
            pendingMicPermissionResult = null
            pending?.success(granted)
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onDestroy() {
        pendingMicPermissionResult?.success(false)
        pendingMicPermissionResult = null
        PaiosFlutterEngineHolder.clearActiveHostActivity(this)
        PaiosSpeechBridge.destroy(mainSpeechListener)
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        val isCriticalTrim =
            level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL ||
                level >= ComponentCallbacks2.TRIM_MEMORY_COMPLETE
        if (isCriticalTrim && !PaiosLlamaRuntime.loadedModelPath.isNullOrBlank()) {
            val modelPath = PaiosLlamaRuntime.loadedModelPath
            val msg =
                "[PaiosMem] MainActivity.onTrimMemory(level=$level): critical memory pressure with GGUF loaded ($modelPath) — cancelling generation and unloading model to reclaim RAM/NPU DMA-BUF"
            android.util.Log.w("MainActivity", msg)
            PaiosLlamaRuntime.emitNativeLog("warn", msg)
            PaiosLlamaRuntime.cancelGeneration()
            PaiosLlamaRuntime.nativeExecutor.execute {
                try {
                    if (!PaiosLlamaRuntime.loadedModelPath.isNullOrBlank()) {
                        PaiosLlamaRuntime.unloadModelSync()
                        val doneMsg =
                            "[PaiosMem] MainActivity.onTrimMemory(level=$level): GGUF model unloaded"
                        android.util.Log.w("MainActivity", doneMsg)
                        PaiosLlamaRuntime.emitNativeLog("warn", doneMsg)
                    }
                } catch (t: Throwable) {
                    android.util.Log.e(
                        "MainActivity",
                        "Failed to unload GGUF model on trimMemory($level)",
                        t
                    )
                }
            }
        }
    }

    /** Posts a high-priority notification prompting the user to foreground PAIOS for a waiting LAN API client. */
    private fun showBackgroundWakeNotification(client: String): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val granted = ContextCompat.checkSelfPermission(
                    this,
                    android.Manifest.permission.POST_NOTIFICATIONS
                ) == PackageManager.PERMISSION_GRANTED
                if (!granted) {
                    return false
                }
            }

            val notificationManager =
                getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                    ?: return false

            val channelId = "paios_local_server"
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    channelId,
                    "Local AI Server",
                    NotificationManager.IMPORTANCE_HIGH
                )
                notificationManager.createNotificationChannel(channel)
            }

            val launchIntent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingIntent = PendingIntent.getActivity(
                this,
                11435,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

            val notif = NotificationCompat.Builder(this, channelId)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle("PAIOS Request Waiting")
                .setContentText("$client requested Gemini Nano — tap to open PAIOS")
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setAutoCancel(true)
                .setContentIntent(pendingIntent)
                .build()

            notificationManager.notify(11435, notif)
            true
        } catch (e: Exception) {
            android.util.Log.w("MainActivity", "Failed to show background wake notification: ${e.message}")
            false
        }
    }

    private fun readBatteryStatus(): Map<String, Any> {
        val snapshot = InternalToolsHelper.readBatteryStatusSnapshot(applicationContext)
        return mapOf(
            "level" to snapshot.level,
            "charging" to snapshot.charging,
            "status" to snapshot.status,
        )
    }

    companion object {
        private const val REQUEST_CODE_RECORD_AUDIO = 0x5041
        private val overlayMethods = setOf("query_local_ai", "open_assistant_bubble")

        @Volatile
        private var pendingLaunchTarget: String? = null

        /** Installs the headless Mesh `ContentProvider` callback that launches [MeshOverlayActivity] for AI/bubble RPCs. */
        @JvmStatic
        fun registerHeadlessMeshHandler(context: Context) {
            val appContext = context.applicationContext
            com.puzzak.m3x_mesh.M3xMeshContentProvider.headlessHandler = { caller, payload, callback ->
                val json = try {
                    org.json.JSONObject(payload)
                } catch (_: Exception) {
                    null
                }
                val method = json
                    ?.optString("method", json.optString("name", json.optString("tool", "")))
                    ?.trim()
                    .orEmpty()
                if (method in overlayMethods) {
                    val paramsObj = json?.optJSONObject("params") ?: json?.optJSONObject("arguments")
                    val isInteractive = method == "open_assistant_bubble" ||
                        json?.optBoolean("interactive_bubble", false) == true ||
                        paramsObj?.optBoolean("interactive_bubble", false) == true
                    MeshOverlayActivity.pendingCallback = callback
                    val intent = Intent(appContext, MeshOverlayActivity::class.java).apply {
                        flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION
                        putExtra("caller", caller)
                        putExtra("payload", payload)
                        if (isInteractive) {
                            putExtra("interactive_bubble", true)
                        }
                    }
                    appContext.startActivity(intent)
                    true
                } else {
                    false
                }
            }
        }
    }
}
