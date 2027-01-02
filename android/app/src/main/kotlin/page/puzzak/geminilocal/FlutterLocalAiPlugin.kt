@file:OptIn(com.google.mlkit.genai.common.ExperimentalGenAiApi::class)

package page.puzzak.geminilocal

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.util.Log
import com.google.mlkit.genai.common.FeatureStatus
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import page.puzzak.geminilocal.aicore.AiCoreSettingsIntents
import page.puzzak.geminilocal.aicore.AiCoreStatusReporter
import page.puzzak.geminilocal.aicore.AiCoreStreamController
import page.puzzak.geminilocal.aicore.AiCoreVariantDownloader

/**
 * Flutter plugin facade for Google AICore / ML Kit GenAI (Gemini Nano) inference, status
 * reporting, variant downloads, token counting, and overlay-to-app chat/bubble handoff.
 * Delegates streaming, downloads, status reporting, and Settings intents to `aicore.*` collaborators
 * while guarding the active [GenerativeModel] client under [clientLock].
 */
class FlutterLocalAiPlugin(
    private var activity: Activity? = null
) : FlutterPlugin, MethodCallHandler, EventChannel.StreamHandler, ActivityAware, PluginRegistry.ActivityResultListener {
    companion object {
        private const val TAG = "FlutterLocalAi"
        private const val REQUEST_CODE_PICK_IMAGE = 0x494D

        @Volatile
        var pendingAssistantChatPayload: String? = null

        @Volatile
        var pendingAssistantChatUnarchived: Boolean = true

        @Volatile
        private var pendingBubbleMode: Pair<Boolean, String?>? = null

        @Volatile
        private var pluginInstanceRef: java.lang.ref.WeakReference<FlutterLocalAiPlugin>? = null

        @androidx.annotation.Keep
        @JvmStatic
        fun hasActivePlugin(): Boolean = pluginInstanceRef?.get() != null

        /** Triggers an opportunistic `warmup()` on the active AICore client if no generation or overlay is busy. */
        @androidx.annotation.Keep
        @JvmStatic
        fun warmupActiveClientIfIdle() {
            val plugin = pluginInstanceRef?.get() ?: return
            val resolved = synchronized(plugin.clientLock) { plugin.activeResolvedClient } ?: return
            plugin.triggerWarmupIfIdle(resolved)
        }

        /** Delivers assistant overlay messages to Dart, retaining them in [pendingAssistantChatPayload] until acknowledged. */
        @androidx.annotation.Keep
        @JvmStatic
        fun deliverAssistantChat(messagesJson: String, unarchived: Boolean = true) {
            // Always persist pending payload until Dart explicitly receives it (either via
            // onAssistantChatReceived acknowledgement or getInitialAssistantChat) so cold-start
            // intents arriving before Dart registers its MethodCallHandler are never lost.
            pendingAssistantChatPayload = messagesJson
            pendingAssistantChatUnarchived = unarchived
            val plugin = pluginInstanceRef?.get()
            if (plugin != null && plugin.isMethodChannelReady()) {
                plugin.coroutineScope.launch(Dispatchers.Main) {
                    if (pendingAssistantChatPayload != messagesJson) return@launch
                    plugin.methodChannel.invokeMethod(
                        "onAssistantChatReceived",
                        mapOf("messages" to messagesJson, "unarchived" to unarchived),
                        object : Result {
                            override fun success(result: Any?) {
                                if (pendingAssistantChatPayload == messagesJson) {
                                    pendingAssistantChatPayload = null
                                }
                            }

                            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                                // Keep pendingAssistantChatPayload for getInitialAssistantChat().
                            }

                            override fun notImplemented() {
                                // Dart MethodCallHandler not registered yet (cold start); keep pending.
                            }
                        }
                    )
                }
            }
        }

        /** Notifies Dart when the host switches into or out of floating bubble mode (queuing if detached). */
        @androidx.annotation.Keep
        @JvmStatic
        fun deliverBubbleMode(isBubble: Boolean, chatId: String?) {
            val plugin = pluginInstanceRef?.get()
            if (plugin != null && plugin.isMethodChannelReady()) {
                plugin.coroutineScope.launch(Dispatchers.Main) {
                    plugin.methodChannel.invokeMethod(
                        "onBubbleModeChanged",
                        mapOf("isBubble" to isBubble, "chatId" to chatId)
                    )
                }
            } else {
                pendingBubbleMode = Pair(isBubble, chatId)
            }
        }
    }

    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var downloadChannel: EventChannel
    @Volatile
    private var requestedReleaseStage: String? = null
    @Volatile
    private var requestedPreference: String? = null
    @Volatile
    private var requestedEnableThinking: Boolean? = null
    @Volatile
    private var lastObservedPrefStage: String? = null
    @Volatile
    private var lastObservedPrefPreference: String? = null
    @Volatile
    private var lastObservedPrefThinking: Boolean? = null
    private var activeResolvedClient: PaiosModelHelper.ResolvedModelClient? = null
    private val clientLock = Any()
    @Volatile
    private var instructions: String? = null
    private val coroutineScope = CoroutineScope(Dispatchers.Main + SupervisorJob())
    private lateinit var context: Context
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingPickImageResult: Result? = null

    private val statusReporter = AiCoreStatusReporter(
        contextProvider = { if (::context.isInitialized) context else null }
    )

    private val variantDownloader = AiCoreVariantDownloader(
        coroutineScope = coroutineScope,
        statusReporter = statusReporter,
        resolveRequestedStage = { resolveRequestedStage() },
        resolveRequestedPreference = { resolveRequestedPreference() },
        getActiveClient = { synchronized(clientLock) { activeResolvedClient } },
        ensureClient = { stage, preference, allowDownloadable, forceRefresh ->
            ensureClient(stage, preference, allowDownloadable, forceRefresh)
        },
        triggerWarmupIfIdle = { resolved -> triggerWarmupIfIdle(resolved) }
    )

    private val streamController = AiCoreStreamController(
        contextProvider = { context },
        coroutineScope = coroutineScope,
        resolveRequestedStage = { explicitStage -> resolveRequestedStage(explicitStage) },
        resolveRequestedPreference = { explicitPref -> resolveRequestedPreference(explicitPref) },
        resolveRequestedEnableThinking = { explicitThinking -> resolveRequestedEnableThinking(explicitThinking) },
        getInstructions = { instructions },
        ensureClient = { stage, preference, allowDownloadable, forceRefresh ->
            ensureClient(stage, preference, allowDownloadable, forceRefresh)
        }
    )

    private fun isMethodChannelReady(): Boolean = ::methodChannel.isInitialized

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        context = flutterPluginBinding.applicationContext
        pluginInstanceRef = java.lang.ref.WeakReference(this)

        methodChannel = MethodChannel(flutterPluginBinding.binaryMessenger, "flutter_local_ai")
        methodChannel.setMethodCallHandler(this)

        pendingBubbleMode?.let { (isBubble, chatId) ->
            pendingBubbleMode = null
            coroutineScope.launch(Dispatchers.Main) {
                methodChannel.invokeMethod(
                    "onBubbleModeChanged",
                    mapOf("isBubble" to isBubble, "chatId" to chatId)
                )
            }
        }

        downloadChannel = EventChannel(flutterPluginBinding.binaryMessenger, "download_channel")

        eventChannel = EventChannel(flutterPluginBinding.binaryMessenger, "flutter_local_ai_events")
        eventChannel.setStreamHandler(this)

        downloadChannel.setStreamHandler(variantDownloader.createDownloadStreamHandler())
    }

    private fun resolveRequestedStage(explicitStage: String? = null): String {
        val prefStage = if (::context.isInitialized) {
            PaiosModelHelper.getModelReleaseStage(context)
        } else {
            PaiosModelHelper.STAGE_STABLE
        }
        if (explicitStage != null) {
            val normalized = PaiosModelHelper.normalizeReleaseStage(explicitStage)
            requestedReleaseStage = normalized
            lastObservedPrefStage = prefStage
            return normalized
        }
        if (requestedReleaseStage == null || lastObservedPrefStage != prefStage) {
            lastObservedPrefStage = prefStage
            requestedReleaseStage = prefStage
        }
        return requestedReleaseStage ?: prefStage
    }

    private fun resolveRequestedPreference(explicitPreference: String? = null): String {
        val prefPreference = if (::context.isInitialized) {
            PaiosModelHelper.getModelPreference(context)
        } else {
            PaiosModelHelper.PREF_FULL
        }
        if (explicitPreference != null) {
            val normalized = PaiosModelHelper.normalizePreference(explicitPreference)
            requestedPreference = normalized
            lastObservedPrefPreference = prefPreference
            return normalized
        }
        if (requestedPreference == null || lastObservedPrefPreference != prefPreference) {
            lastObservedPrefPreference = prefPreference
            requestedPreference = prefPreference
        }
        return requestedPreference ?: prefPreference
    }

    private fun resolveRequestedEnableThinking(explicitThinking: Boolean? = null): Boolean {
        val prefThinking = if (::context.isInitialized) {
            PaiosModelHelper.getEnableThinking(context, defaultValue = false)
        } else {
            false
        }
        if (explicitThinking != null) {
            requestedEnableThinking = explicitThinking
            lastObservedPrefThinking = prefThinking
            return explicitThinking
        }
        if (requestedEnableThinking == null || lastObservedPrefThinking != prefThinking) {
            lastObservedPrefThinking = prefThinking
            requestedEnableThinking = prefThinking
        }
        return requestedEnableThinking ?: prefThinking
    }

    /** Swaps [activeResolvedClient] and closes the replaced client only when no generation or download is in flight. */
    private fun replaceActiveClient(newClient: PaiosModelHelper.ResolvedModelClient) {
        val oldModel = synchronized(clientLock) {
            val previous = activeResolvedClient?.model
            activeResolvedClient = newClient
            if (previous !== newClient.model &&
                streamController.activeGenerationCount.get() <= 0 &&
                variantDownloader.activeDownloadCount.get() <= 0
            ) previous else null
        }
        if (oldModel != null) {
            runCatching { oldModel.close() }
        }
    }

    /** Returns the cached `AVAILABLE` AICore client or resolves and caches a fresh one for `(stage, preference)`. */
    private suspend fun ensureClient(
        stage: String,
        preference: String,
        allowDownloadable: Boolean,
        forceRefresh: Boolean = false
    ): PaiosModelHelper.ResolvedModelClient {
        val existing = synchronized(clientLock) { activeResolvedClient }
        if (!forceRefresh &&
            existing != null &&
            existing.requestedStage == stage &&
            existing.requestedPreference == preference &&
            existing.statusCode == FeatureStatus.AVAILABLE
        ) {
            return existing
        }
        val resolved = PaiosModelHelper.resolveClient(
            requestedStage = stage,
            requestedPreference = preference,
            allowDownloadable = allowDownloadable
        )
        replaceActiveClient(resolved)
        return resolved
    }

    /** Runs `model.warmup()` on [Dispatchers.IO] using a non-blocking `tryLock()` when idle and no overlay is active. */
    private fun triggerWarmupIfIdle(resolved: PaiosModelHelper.ResolvedModelClient) {
        if (resolved.statusCode == FeatureStatus.AVAILABLE &&
            streamController.activeGenerationCount.get() == 0 &&
            !PaiosModelHelper.overlayActiveFlag
        ) {
            coroutineScope.launch(Dispatchers.IO) {
                if (streamController.activeGenerationCount.get() != 0 || PaiosModelHelper.overlayActiveFlag) {
                    return@launch
                }
                if (!PaiosModelHelper.inferenceMutex.tryLock()) {
                    Log.d(TAG, "warmup() skipped: inference mutex busy")
                    return@launch
                }
                try {
                    if (streamController.activeGenerationCount.get() == 0 && !PaiosModelHelper.overlayActiveFlag) {
                        runCatching { resolved.model.warmup() }
                            .onFailure { e -> Log.d(TAG, "warmup() skipped: ${e.message}") }
                    }
                } finally {
                    PaiosModelHelper.inferenceMutex.unlock()
                }
            }
        }
    }

    private fun peekRequestedStage(explicitStage: String? = null): String {
        if (explicitStage != null) {
            return PaiosModelHelper.normalizeReleaseStage(explicitStage)
        }
        val prefStage = if (::context.isInitialized) {
            PaiosModelHelper.getModelReleaseStage(context)
        } else {
            PaiosModelHelper.STAGE_STABLE
        }
        return requestedReleaseStage ?: prefStage
    }

    private fun peekRequestedPreference(explicitPreference: String? = null): String {
        if (explicitPreference != null) {
            return PaiosModelHelper.normalizePreference(explicitPreference)
        }
        val prefPreference = if (::context.isInitialized) {
            PaiosModelHelper.getModelPreference(context)
        } else {
            PaiosModelHelper.PREF_FULL
        }
        return requestedPreference ?: prefPreference
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "getNetworkStatus" -> {
                result.success(statusReporter.getNetworkStatusMap())
            }
            "getModelInfo" -> {
                val argStage = call.argument<String>("releaseStage")
                val argPref = call.argument<String>("preference")
                val argThinking = call.argument<Boolean>("enableThinking")
                coroutineScope.launch {
                    try {
                        val stage = resolveRequestedStage(argStage)
                        val pref = resolveRequestedPreference(argPref)
                        resolveRequestedEnableThinking(argThinking)
                        val info = statusReporter.getModelInfo(stage, pref) { s, p, allowDownloadable, forceRefresh ->
                            ensureClient(s, p, allowDownloadable, forceRefresh)
                        }
                        result.success(info)
                    } catch (e: Exception) {
                        result.error("GET_MODEL_INFO_ERROR", e.message, null)
                    }
                }
            }
            "initAiCore" -> {
                if (call.hasArgument("instructions")) {
                    instructions = call.argument("instructions")
                }
                val argStage = call.argument<String>("releaseStage")
                val argPref = call.argument<String>("preference")
                val argThinking = call.argument<Boolean>("enableThinking")
                coroutineScope.launch {
                    try {
                        val stage = resolveRequestedStage(argStage)
                        val pref = resolveRequestedPreference(argPref)
                        resolveRequestedEnableThinking(argThinking)
                        val resolved = withContext(Dispatchers.IO) {
                            ensureClient(stage, pref, allowDownloadable = true, forceRefresh = true)
                        }
                        triggerWarmupIfIdle(resolved)
                        result.success(statusReporter.buildFullModelStatusMap(resolved, logContext = "initAiCore"))
                    } catch (e: Exception) {
                        result.error("INIT_ERROR", e.message, null)
                    }
                }
            }
            "init" -> {
                instructions = call.argument("instructions")
                val argStage = call.argument<String>("releaseStage")
                val argPref = call.argument<String>("preference")
                val argThinking = call.argument<Boolean>("enableThinking")
                val forceRefresh = call.argument<Boolean>("forceRefresh") == true
                val stage = resolveRequestedStage(argStage)
                val pref = resolveRequestedPreference(argPref)
                resolveRequestedEnableThinking(argThinking)
                val existing = synchronized(clientLock) { activeResolvedClient }
                if (!forceRefresh &&
                    existing != null &&
                    existing.requestedStage == stage &&
                    existing.requestedPreference == pref &&
                    existing.statusCode == FeatureStatus.AVAILABLE
                ) {
                    result.success("Available=Available=0")
                    return
                }
                coroutineScope.launch {
                    try {
                        val available = variantDownloader.initAiCore(stage, pref, forceRefresh = forceRefresh)
                        result.success(available)
                    } catch (e: Exception) {
                        result.error("INIT_ERROR", e.message, null)
                    }
                }
            }
            "switchModelConfig" -> {
                if (streamController.activeGenerationCount.get() > 0) {
                    result.error("BUSY", "Cannot switch model while generation is active", null)
                    return
                }
                val argStage = call.argument<String>("releaseStage")
                val argPref = call.argument<String>("preference")
                val argThinking = call.argument<Boolean>("enableThinking")
                coroutineScope.launch {
                    if (streamController.activeGenerationCount.get() > 0) {
                        result.error("BUSY", "Cannot switch model while generation is active", null)
                        return@launch
                    }
                    try {
                        val stage = resolveRequestedStage(argStage)
                        val pref = resolveRequestedPreference(argPref)
                        resolveRequestedEnableThinking(argThinking)
                        val resolved = withContext(Dispatchers.IO) {
                            ensureClient(stage, pref, allowDownloadable = true, forceRefresh = true)
                        }
                        triggerWarmupIfIdle(resolved)
                        result.success(statusReporter.buildFullModelStatusMap(resolved, logContext = "switchModelConfig"))
                    } catch (e: Exception) {
                        result.error("SWITCH_MODEL_CONFIG_ERROR", e.message, null)
                    }
                }
            }
            "downloadModel" -> {
                val argStage = call.argument<String>("releaseStage")
                val argPref = call.argument<String>("preference")
                coroutineScope.launch {
                    try {
                        val stage = peekRequestedStage(argStage)
                        val pref = peekRequestedPreference(argPref)
                        val info = variantDownloader.downloadModel(stage, pref)
                        result.success(info)
                    } catch (e: Exception) {
                        result.error("DOWNLOAD_MODEL_ERROR", e.message, null)
                    }
                }
            }
            "downloadVariant" -> {
                val stage = peekRequestedStage(call.argument<String>("releaseStage"))
                val pref = peekRequestedPreference(call.argument<String>("preference"))
                val key = variantDownloader.variantKey(stage, pref)
                val (_, startedNow) = variantDownloader.startOrGetVariantDownloadJob(stage, pref)
                result.success(
                    mapOf(
                        "started" to startedNow,
                        "alreadyDownloading" to !startedNow,
                        "variantKey" to key,
                        "releaseStage" to stage,
                        "preference" to pref
                    )
                )
            }
            "cancelVariantDownload" -> {
                val explicitKey = call.argument<String>("variantKey")?.trim()?.takeIf { it.isNotEmpty() }
                val stage = peekRequestedStage(call.argument<String>("releaseStage"))
                val pref = peekRequestedPreference(call.argument<String>("preference"))
                result.success(variantDownloader.cancelVariantDownload(explicitKey, stage, pref))
            }
            "openAICorePlayStore" -> {
                try {
                    AiCoreSettingsIntents.openPlayStore(if (::context.isInitialized) context else null)
                    result.success(null)
                } catch (e: Exception) {
                    result.error("PLAY_STORE_ERROR", "Could not open Play Store: ${e.message}", null)
                }
            }
            "openAICoreBetaProgram" -> {
                try {
                    AiCoreSettingsIntents.openAICoreBetaProgram(if (::context.isInitialized) context else null)
                    result.success(null)
                } catch (e: Exception) {
                    result.error("BETA_PROGRAM_ERROR", "Could not open AICore beta program: ${e.message}", null)
                }
            }
            "openAICoreDevSettings" -> {
                try {
                    AiCoreSettingsIntents.openAICoreDevSettings(if (::context.isInitialized) context else null)
                    result.success(null)
                } catch (e: Exception) {
                    result.error("DEV_SETTINGS_ERROR", "Could not open AICore dev settings: ${e.message}", null)
                }
            }
            "pickImage" -> {
                val act = activity
                if (act == null) {
                    result.error("NO_ACTIVITY", "Activity is not attached for picking image", null)
                    return
                }
                pendingPickImageResult?.success(null)
                pendingPickImageResult = result
                try {
                    val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
                        type = "image/*"
                        addCategory(Intent.CATEGORY_OPENABLE)
                    }
                    act.startActivityForResult(intent, REQUEST_CODE_PICK_IMAGE)
                } catch (e: Exception) {
                    pendingPickImageResult = null
                    result.error("PICK_IMAGE_ERROR", "Could not launch image picker: ${e.message}", null)
                }
            }
            "getInitialAssistantChat" -> {
                val payload = pendingAssistantChatPayload
                val unarchived = pendingAssistantChatUnarchived
                pendingAssistantChatPayload = null
                if (payload != null) {
                    result.success(mapOf("messages" to payload, "unarchived" to unarchived))
                } else {
                    result.success(null)
                }
            }
            "syncActivePrompt" -> {
                val id = call.argument<String>("id")
                val content = call.argument<String>("content")
                val title = call.argument<String>("title")
                try {
                    val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                    prefs.edit().apply {
                        if (id != null) putString("flutter.defaultPromptId", id)
                        if (content != null) putString("flutter.defaultPromptContent", content)
                        if (title != null) putString("flutter.defaultPromptTitle", title)
                        apply()
                    }
                    result.success(true)
                } catch (e: Exception) {
                    result.error("SYNC_ERROR", e.message, null)
                }
            }
            "dispose" -> {
                dispose()
                result.success(null)
            }
            "cancelGeneration" -> {
                streamController.cancelActiveStream(emitTerminalEvent = true)
                result.success(true)
            }
            "isDefaultAssistant" -> {
                result.success(AiCoreSettingsIntents.isDefaultAssistant(context))
            }
            "openAssistantSettings" -> {
                try {
                    AiCoreSettingsIntents.openAssistantSettings(context)
                    result.success(true)
                } catch (e: Exception) {
                    result.error("SETTINGS_ERROR", e.message, null)
                }
            }
            "countTokens" -> {
                val prompt = call.argument<String>("prompt")
                if (prompt == null) {
                    result.error("INVALID_ARG", "Prompt is required", null)
                    return
                }
                val sysInstr = call.argument<String>("systemInstruction")
                    ?: call.argument<String>("instructions")
                coroutineScope.launch {
                    try {
                        val totalTokens = withContext(Dispatchers.IO) {
                            val resolved = ensureClient(
                                stage = resolveRequestedStage(),
                                preference = resolveRequestedPreference(),
                                allowDownloadable = false
                            )
                            val request = PaiosModelHelper.buildRequest(
                                prompt = prompt,
                                instructions = sysInstr,
                                useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable
                            )
                            resolved.model.countTokens(request).totalTokens
                        }
                        result.success(totalTokens)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        result.error(
                            "COUNT_TOKENS_ERROR",
                            streamController.formatAiCoreErrorMessage("Error counting tokens", e),
                            null
                        )
                    }
                }
            }
            "getTokenLimit" -> {
                coroutineScope.launch {
                    try {
                        val limit = withContext(Dispatchers.IO) {
                            val resolved = ensureClient(
                                stage = resolveRequestedStage(),
                                preference = resolveRequestedPreference(),
                                allowDownloadable = false
                            )
                            resolved.model.getTokenLimit()
                        }
                        result.success(limit)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        result.error(
                            "GET_TOKEN_LIMIT_ERROR",
                            streamController.formatAiCoreErrorMessage("Error getting token limit", e),
                            null
                        )
                    }
                }
            }
            "clearImplicitCaches" -> {
                coroutineScope.launch {
                    try {
                        withContext(Dispatchers.IO) {
                            val existing = synchronized(clientLock) { activeResolvedClient }
                            val resolved = existing ?: ensureClient(
                                stage = resolveRequestedStage(),
                                preference = resolveRequestedPreference(),
                                allowDownloadable = false
                            )
                            if (resolved.statusCode == FeatureStatus.AVAILABLE) {
                                resolved.model.clearImplicitCaches()
                            }
                        }
                        result.success(true)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        result.error(
                            "CLEAR_CACHES_ERROR",
                            streamController.formatAiCoreErrorMessage("Error clearing implicit caches", e),
                            null
                        )
                    }
                }
            }
            "generateInternalInference" -> {
                val prompt = call.argument<String>("prompt")
                if (prompt.isNullOrBlank()) {
                    result.error("INVALID_ARG", "Prompt is required", null)
                    return
                }
                val oneShotInstructions = call.argument<String>("instructions")
                val imageBytes = call.argument<ByteArray>("imageBytes")
                val rawMaxTokens = call.argument<Number>("maxTokens")?.toInt() ?: 192
                val clampedMaxTokens = rawMaxTokens.coerceIn(1, 256)
                val temperatureValue = call.argument<Number>("temperature")?.toFloat() ?: 0.2f
                val topKValue = call.argument<Number>("topK")?.toInt()
                val seedValue = call.argument<Number>("seed")?.toInt()

                coroutineScope.launch {
                    try {
                        val output = streamController.generateInternalInferenceAsync(
                            prompt = prompt,
                            oneShotInstructions = oneShotInstructions,
                            imageBytes = imageBytes,
                            maxTokens = clampedMaxTokens,
                            temperature = temperatureValue,
                            topK = topKValue,
                            seed = seedValue
                        )
                        result.success(output)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        result.error(
                            "INTERNAL_INFERENCE_ERROR",
                            e.message ?: "Internal inference failed",
                            null
                        )
                    }
                }
            }
            else -> {
                result.notImplemented()
            }
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        activityBinding = binding
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding?.removeActivityResultListener(this)
        activity = null
        activityBinding = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        activityBinding = binding
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivity() {
        activityBinding?.removeActivityResultListener(this)
        activity = null
        activityBinding = null
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == REQUEST_CODE_PICK_IMAGE) {
            val pending = pendingPickImageResult
            pendingPickImageResult = null
            if (pending == null) return true

            val uri: Uri? = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri == null) {
                pending.success(null)
                return true
            }

            coroutineScope.launch(Dispatchers.IO) {
                try {
                    val bytes = context.contentResolver.openInputStream(uri)?.use { input ->
                        val buffer = ByteArrayOutputStream()
                        val chunk = ByteArray(8192)
                        var read: Int
                        while (input.read(chunk).also { read = it } != -1) {
                            buffer.write(chunk, 0, read)
                        }
                        buffer.toByteArray()
                    }

                    var fileName = "image_${System.currentTimeMillis()}.jpg"
                    try {
                        context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                            val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                            if (nameIdx >= 0 && cursor.moveToFirst()) {
                                val resolvedName = cursor.getString(nameIdx)
                                if (!resolvedName.isNullOrBlank()) {
                                    fileName = resolvedName
                                }
                            }
                        }
                    } catch (e: Exception) {
                        Log.w(TAG, "Could not query display name: ${e.message}")
                    }

                    withContext(Dispatchers.Main) {
                        if (bytes != null && bytes.isNotEmpty()) {
                            pending.success(
                                mapOf(
                                    "bytes" to bytes,
                                    "name" to fileName,
                                    "uri" to uri.toString()
                                )
                            )
                        } else {
                            pending.success(null)
                        }
                    }
                } catch (e: Exception) {
                    Log.e(TAG, "Error reading picked image: ${e.message}", e)
                    withContext(Dispatchers.Main) {
                        pending.success(null)
                    }
                }
            }
            return true
        }
        return false
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        streamController.onListen(arguments, events)
    }

    override fun onCancel(arguments: Any?) {
        streamController.onCancel(arguments)
    }

    /** Cancels active streams/downloads, closes the cached AICore client, and clears stored instructions. */
    private fun dispose() {
        streamController.cancelActiveStream(emitTerminalEvent = true)
        variantDownloader.dispose()
        coroutineScope.coroutineContext.cancelChildren()
        val oldModel = synchronized(clientLock) {
            val prev = activeResolvedClient?.model
            activeResolvedClient = null
            prev
        }
        if (oldModel != null) {
            runCatching { oldModel.close() }
        }
        instructions = null
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        downloadChannel.setStreamHandler(null)
        dispose()
        coroutineScope.cancel()
        if (pluginInstanceRef?.get() === this) {
            pluginInstanceRef = null
        }
    }
}
