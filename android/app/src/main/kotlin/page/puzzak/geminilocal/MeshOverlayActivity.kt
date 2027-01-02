package page.puzzak.geminilocal

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.widget.Toast
import androidx.annotation.Keep
import java.lang.ref.WeakReference
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import page.puzzak.geminilocal.overlay.OverlayAssistContextStore
import page.puzzak.geminilocal.overlay.OverlayBubbleRenderer
import page.puzzak.geminilocal.overlay.OverlayGgufStreamBridge
import page.puzzak.geminilocal.overlay.OverlayHeadlessModes
import page.puzzak.geminilocal.overlay.OverlayInferenceOrchestrator
import page.puzzak.geminilocal.overlay.OverlaySheetUi
import page.puzzak.geminilocal.overlay.OverlaySpeechController
import page.puzzak.geminilocal.overlay.OverlayState
import page.puzzak.geminilocal.overlay.OverlayThemeAndPrefs
import page.puzzak.geminilocal.overlay.OverlayToolExecutor
import page.puzzak.geminilocal.overlay.OverlayTranslations
import page.puzzak.geminilocal.overlay.OverlayVisualSummaryArchiver

/**
 * Unified Translucent Bottom Status Pill & Material 3 Expressive Half-Screen Assistant Sheet.
 *
 * Thin [Activity] shell preserving manifest/external contracts, lifecycle hooks, intent dispatch,
 * and collaborator wiring across `page.puzzak.geminilocal.overlay.*`.
 */
@Keep
class MeshOverlayActivity : Activity() {

    companion object {
        private const val TAG = "MeshOverlayActivity"
        internal const val REQUEST_CODE_BUBBLE_IMAGE = 0x4249
        internal const val REQUEST_CODE_BUBBLE_CAMERA = 0x424A
        internal const val REQUEST_CODE_RECORD_AUDIO = 0x424B

        // =========================================================================
        // GEOMETRY & LAYOUT CONSTANTS (COLORS DERIVED DYNAMICALLY VIA THEMEPALETTE)
        // =========================================================================
        /** Sheet corner radius in dp */
        const val CARD_CORNER_RADIUS_DP = 28

        /** Sheet border stroke width in dp */
        const val CARD_BORDER_WIDTH_DP = 1

        /** Sheet elevation in dp */
        const val CARD_ELEVATION_DP = 14

        /** Title text size in sp */
        const val TITLE_TEXT_SIZE_SP = 18f

        /** Subtitle text size in sp */
        const val SUBTITLE_TEXT_SIZE_SP = 12f

        /** Horizontal progress bar height in dp */
        const val PROGRESS_BAR_HEIGHT_DP = 3

        /** Outer horizontal margin from screen edges in dp */
        const val OUTER_PADDING_HORIZONTAL_DP = 8

        /** Outer bottom margin from navigation bar in dp */
        const val OUTER_PADDING_BOTTOM_DP = 12

        /** Inner card horizontal padding in dp */
        const val CARD_PADDING_HORIZONTAL_DP = 16

        /** Inner card vertical padding in dp */
        const val CARD_PADDING_VERTICAL_DP = 14
        // =========================================================================

        @Keep
        @JvmField
        @Volatile
        var pendingCallback: ((String) -> Unit)? = null

        @Keep
        @JvmStatic
        fun setCallback(cb: ((String) -> Unit)?) {
            pendingCallback = cb
        }

        @Volatile
        private var activeInstanceRef: WeakReference<MeshOverlayActivity>? = null

        @Volatile
        var latestAssistBitmap: Bitmap? = null

        @Volatile
        var latestAssistScreenText: String? = null

        @Volatile
        var latestAssistCallerPkg: String? = null

        @Volatile
        var latestAssistTimestampMs: Long = 0L

        @Keep
        @JvmStatic
        fun preloadTranslationsAsync(context: android.content.Context) {
            OverlayTranslations.preloadTranslationsAsync(context)
        }

        /** Caches the latest System Assist screenshot and forwards it to any active overlay instance on the UI thread. */
        @Keep
        @JvmStatic
        fun updateSystemAssistScreenshot(bitmap: Bitmap) {
            latestAssistBitmap = bitmap
            latestAssistTimestampMs = System.currentTimeMillis()
            val active = activeInstanceRef?.get()
            active?.runOnUiThread {
                active.onSystemAssistScreenshotAvailable(bitmap)
            }
        }

        /** Caches the latest System Assist screen text and forwards it to any active overlay instance on the UI thread. */
        @Keep
        @JvmStatic
        fun updateSystemAssistContext(callerPkg: String, screenText: String) {
            latestAssistCallerPkg = callerPkg
            latestAssistScreenText = screenText
            latestAssistTimestampMs = System.currentTimeMillis()
            val active = activeInstanceRef?.get()
            active?.runOnUiThread {
                active.onSystemAssistContextAvailable(callerPkg, screenText)
            }
        }

        /** Clears all static cached System Assist screenshot and text fields. */
        @Keep
        @JvmStatic
        fun clearAssistCache() {
            latestAssistBitmap = null
            latestAssistScreenText = null
            latestAssistCallerPkg = null
            latestAssistTimestampMs = 0L
        }
    }

    private val activityScope = CoroutineScope(Dispatchers.Main + SupervisorJob())
    private val state = OverlayState()

    private lateinit var translations: OverlayTranslations
    private lateinit var themeAndPrefs: OverlayThemeAndPrefs
    private lateinit var assistContextStore: OverlayAssistContextStore
    private lateinit var speechController: OverlaySpeechController
    private lateinit var bubbleRenderer: OverlayBubbleRenderer
    private lateinit var headlessModes: OverlayHeadlessModes
    private lateinit var sheetUi: OverlaySheetUi
    private lateinit var ggufStreamBridge: OverlayGgufStreamBridge
    private lateinit var toolExecutor: OverlayToolExecutor
    private lateinit var inferenceOrchestrator: OverlayInferenceOrchestrator
    private lateinit var visualSummaryArchiver: OverlayVisualSummaryArchiver

    /** Instantiates and wires the 11 `overlay.*` collaborators sharing [state] and [activityScope]. */
    private fun initCollaborators() {
        translations = OverlayTranslations(this)
        themeAndPrefs = OverlayThemeAndPrefs(this, state)
        assistContextStore = OverlayAssistContextStore(
            activity = this,
            activityScope = activityScope,
            state = state,
            translations = translations,
            themeAndPrefs = themeAndPrefs,
            onUpdateContextBadge = { sheetUi.updateContextBadgeUI() },
            onDiscoverLiveMeshContext = { pkg -> toolExecutor.discoverLiveMeshContext(pkg) }
        )
        speechController = OverlaySpeechController(
            activity = this,
            state = state,
            translations = translations,
            themeAndPrefs = themeAndPrefs,
            getMicButton = { sheetUi.micButtonView },
            getPromptInput = { sheetUi.promptInput },
            onSetPromptInputProgrammatically = { text -> sheetUi.setPromptInputProgrammatically(text) },
            onHideSoftKeyboard = { sheetUi.hideSoftKeyboard() },
            onStartInteractiveStreaming = { prompt, viaVoice ->
                inferenceOrchestrator.startInteractiveStreaming(prompt, viaVoice)
            }
        )
        bubbleRenderer = OverlayBubbleRenderer(
            activity = this,
            state = state,
            translations = translations,
            themeAndPrefs = themeAndPrefs,
            getMessagesContainer = { sheetUi.messagesContainer },
            onScrollToBottom = { sheetUi.scrollToBottom() },
            onStyleReadAloudButton = { btn, speaking -> speechController.styleReadAloudButton(btn, speaking) },
            onReadAloudButtonClicked = { views, btn -> speechController.onReadAloudButtonClicked(views, btn) }
        )
        headlessModes = OverlayHeadlessModes(
            activity = this,
            activityScope = activityScope,
            state = state,
            translations = translations,
            themeAndPrefs = themeAndPrefs,
            assistContextStore = assistContextStore,
            canonicalAppIdResolver = { app -> toolExecutor.canonicalAppId(app) },
            getOverlayResolvedClient = { inferenceOrchestrator.getOverlayResolvedClient() },
            generateOneShotWithPolicyFallback = { resolved, prompt, extraCtx, bmp ->
                inferenceOrchestrator.generateOneShotWithPolicyFallback(resolved, prompt, extraCtx, bmp)
            },
            onSendResult = { json -> visualSummaryArchiver.sendResult(json) }
        )
        sheetUi = OverlaySheetUi(
            activity = this,
            activityScope = activityScope,
            state = state,
            translations = translations,
            themeAndPrefs = themeAndPrefs,
            assistContextStore = assistContextStore,
            headlessModes = headlessModes,
            speechController = speechController,
            onDiscoverLiveMeshContext = { toolExecutor.discoverLiveMeshContext() },
            onStartInteractiveStreaming = { prompt, viaVoice ->
                inferenceOrchestrator.startInteractiveStreaming(prompt, viaVoice)
            },
            onStopActiveGeneration = { inferenceOrchestrator.stopActiveGeneration() },
            onCloseInteractiveSession = { visualSummaryArchiver.closeInteractiveSession() },
            getOverlayResolvedClient = { inferenceOrchestrator.getOverlayResolvedClient() }
        )
        ggufStreamBridge = OverlayGgufStreamBridge(
            activity = this,
            activityScope = activityScope,
            state = state,
            bubbleRenderer = bubbleRenderer,
            speechController = speechController,
            onScrollToBottom = { sheetUi.scrollToBottom() }
        )
        toolExecutor = OverlayToolExecutor(
            activity = this,
            activityScope = activityScope,
            state = state,
            translations = translations,
            themeAndPrefs = themeAndPrefs,
            assistContextStore = assistContextStore,
            bubbleRenderer = bubbleRenderer,
            speechController = speechController,
            ggufStreamBridge = ggufStreamBridge,
            getProgressBar = { sheetUi.sheetProgressBar },
            onUpdateSendButtonUi = { generating -> sheetUi.updateSendButtonUi(generating) },
            onUpdateContextBadge = { sheetUi.updateContextBadgeUI() },
            onScrollToBottom = { sheetUi.scrollToBottom() },
            getOverlayResolvedClient = { inferenceOrchestrator.getOverlayResolvedClient() },
            resolveOverlayAuthorLabel = { resolved -> inferenceOrchestrator.resolveOverlayAuthorLabel(resolved) },
            runOneShotModelCall = { prefix, user, bmp, maxTok, temp, yieldFn ->
                inferenceOrchestrator.runOneShotModelCall(prefix, user, bmp, maxTok, temp, yieldFn)
            }
        )
        visualSummaryArchiver = OverlayVisualSummaryArchiver(
            activity = this,
            activityScope = activityScope,
            state = state,
            assistContextStore = assistContextStore,
            speechController = speechController,
            onCancelSheetAnimator = { sheetUi.cancelSheetAnimator() },
            onUpdateSendButtonUi = { generating -> sheetUi.updateSendButtonUi(generating) },
            onCloseCachedClient = { inferenceOrchestrator.closeCachedClient() },
            runOneShotModelCall = { prefix, user, bmp, maxTok, temp, yieldFn ->
                inferenceOrchestrator.runOneShotModelCall(prefix, user, bmp, maxTok, temp, yieldFn)
            },
            onClearActiveInstanceRef = {
                if (activeInstanceRef?.get() === this) {
                    activeInstanceRef = null
                }
            }
        )
        inferenceOrchestrator = OverlayInferenceOrchestrator(
            activity = this,
            activityScope = activityScope,
            state = state,
            translations = translations,
            themeAndPrefs = themeAndPrefs,
            assistContextStore = assistContextStore,
            bubbleRenderer = bubbleRenderer,
            speechController = speechController,
            ggufStreamBridge = ggufStreamBridge,
            getProgressBar = { sheetUi.sheetProgressBar },
            onUpdateSendButtonUi = { generating -> sheetUi.updateSendButtonUi(generating) },
            onUpdateVisionControlsVisibility = { sheetUi.updateVisionControlsVisibility() },
            onUpdateContextBadge = { sheetUi.updateContextBadgeUI() },
            onRenderAttachedImagesPreview = { sheetUi.renderAttachedImagesPreview() },
            onScrollToBottom = { sheetUi.scrollToBottom() },
            onGetMeshToolSchemaPrompt = { includeScreen ->
                toolExecutor.getMeshToolSchemaPrompt(includeInspectScreen = includeScreen)
            },
            onLaunchToolSynthesis = { userPrompt, bubble, tool, app, desc, args, persona, turnId, viaVoice ->
                toolExecutor.launchToolSynthesis(
                    userPrompt = userPrompt,
                    toolBubble = bubble,
                    toolName = tool,
                    appName = app,
                    description = desc,
                    arguments = args,
                    personaSystemPrompt = persona,
                    turnId = turnId,
                    submittedViaVoice = viaVoice
                )
            },
            onSchedulePostTurnVisualSummary = { bmp, prompt, reply, turnId ->
                visualSummaryArchiver.schedulePostTurnVisualSummary(bmp, prompt, reply, turnId)
            }
        )
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        }
        initCollaborators()
        activeInstanceRef = WeakReference(this)
        state.palette = themeAndPrefs.resolveThemePalette()
        translations.loadTranslations()
        handleIncomingIntent(intent)
    }

    override fun onNewIntent(intent: Intent?) {
        super.onNewIntent(intent)
        activeInstanceRef = WeakReference(this)
        state.palette = themeAndPrefs.resolveThemePalette()
        translations.loadTranslations()
        if (intent != null) {
            setIntent(intent)
            handleIncomingIntent(intent)
        }
    }

    override fun onResume() {
        super.onResume()
        state.isLaunchingImagePicker = false
        state.isRequestingMicPermission = false
    }

    override fun onStop() {
        super.onStop()
        if (speechController.isListeningForVoice || speechController.isOverlaySpeaking) {
            speechController.teardownOverlaySpeech()
        }
        val elapsedSinceLaunch = System.currentTimeMillis() - state.lastLaunchTimestampMs
        if (state.isInteractiveMode &&
            !state.isLaunchingImagePicker &&
            !state.isRequestingMicPermission &&
            !isChangingConfigurations &&
            !isFinishing &&
            elapsedSinceLaunch > 600L
        ) {
            Log.d(TAG, "[LIFECYCLE] onStop -> closing interactive overlay")
            visualSummaryArchiver.closeInteractiveSession()
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_CODE_RECORD_AUDIO) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            speechController.onRecordAudioPermissionResult(granted)
        }
    }

    override fun onTouchEvent(event: MotionEvent?): Boolean {
        if (state.isInteractiveMode && event?.action == MotionEvent.ACTION_OUTSIDE) {
            sheetUi.dismissSheetAnimated()
            return true
        }
        return super.onTouchEvent(event)
    }

    fun onSystemAssistScreenshotAvailable(bitmap: Bitmap) {
        assistContextStore.onSystemAssistScreenshotAvailable(bitmap)
    }

    fun onSystemAssistContextAvailable(callerPkg: String, screenText: String) {
        assistContextStore.onSystemAssistContextAvailable(callerPkg, screenText)
    }

    /** Resets session state, parses intent/JSON-RPC extras, and dispatches to Mode A (pill), B (sheet), or C (silent). */
    private fun handleIncomingIntent(launchIntent: Intent) {
        speechController.teardownOverlaySpeech()
        state.activeStreamJob?.cancel()
        state.toolSynthesisJob?.cancel()
        state.visualSummaryJob?.cancel()
        PaiosLlamaRuntime.cancelGeneration()
        state.overlayTurnSequence++
        state.aicoreUnavailableFallback = false
        sheetUi.updateSendButtonUi(false)

        // Archive any non-empty interactive session before clearing so repeated launches
        // do not silently wipe conversation history.
        if (state.isInteractiveMode && state.sessionMessages.isNotEmpty() && !state.skipPendingArchiveOnDismiss) {
            visualSummaryArchiver.archivePendingSessionMessagesIfNeeded()
        }

        state.isDismissing = false
        state.skipPendingArchiveOnDismiss = false
        speechController.userSwitchedToTextMode = false
        speechController.currentTurnIsVoice = false
        state.lastLaunchTimestampMs = System.currentTimeMillis()

        // Reset isolated session context on every hotkey / assist invocation
        state.conversationHistoryPrompt = ""
        state.visualContextMemory = ""
        state.activeVisualNote = ""
        state.contextData = ""
        PaiosModelHelper.overlayActiveFlag = true
        state.currentBitmap = null
        state.attachedBitmaps.clear()
        state.userBitmaps.clear()
        state.activeSessionBitmaps.clear()
        state.activeTurnIdPendingTtlConsume = -1L
        assistContextStore.clearPendingScreenContext(recycleBitmap = true)
        assistContextStore.cleanupPendingCameraFile()
        state.lastResponseText = ""
        state.sessionMessages.clear()
        state.sessionChatTurns.clear()

        val action = launchIntent.action
        val isAssistAction = action == Intent.ACTION_ASSIST || action == Intent.ACTION_VOICE_COMMAND
        var interactiveExtra = launchIntent.getBooleanExtra("interactive_bubble", false)

        val assistPkg = launchIntent.getStringExtra("android.intent.extra.ASSIST_PACKAGE")
        val rawCaller = launchIntent.getStringExtra("caller")
            ?: (if (isAssistAction && !assistPkg.isNullOrBlank()) assistPkg else "")
        state.rawCallerPackage = rawCaller
        state.callerName = translations.formatShortCaller(rawCaller)

        val payload = launchIntent.getStringExtra("payload") ?: "{}"
        var methodName = ""
        var promptText = launchIntent.getStringExtra("prompt")
            ?: launchIntent.getStringExtra(Intent.EXTRA_TEXT)
            ?: ""
        state.contextData = launchIntent.getStringExtra("context_data") ?: ""
        var imageBase64 = launchIntent.getStringExtra("image_base64")
        var imageUri = launchIntent.getStringExtra("image_uri")
        state.downsampleSetting = if (launchIntent.hasExtra("downsample")) {
            launchIntent.getBooleanExtra("downsample", true)
        } else {
            themeAndPrefs.resolveDownsampleSetting()
        }
        var targetJsonObj: JSONObject? = null

        // Parse JSON-RPC payload if provided
        try {
            val json = JSONObject(payload)
            if (json.has("id")) {
                state.callId = json.get("id")
            }
            methodName = json.optString("method", json.optString("name", json.optString("tool", "")))

            val paramsObj = json.opt("params") ?: json.opt("arguments") ?: json.opt("args")
            targetJsonObj = when (paramsObj) {
                is JSONObject -> paramsObj
                is String -> try {
                    JSONObject(paramsObj)
                } catch (_: Exception) {
                    if (promptText.isEmpty()) promptText = paramsObj
                    null
                }
                else -> json
            }

            val targetJson = targetJsonObj
            if (targetJson != null) {
                if (promptText.isEmpty()) {
                    promptText = targetJson.optString("prompt", "")
                }
                if (state.contextData.isEmpty()) {
                    state.contextData = targetJson.optString("context_data", "")
                }
                if (imageBase64.isNullOrBlank() && targetJson.has("image_base64")) {
                    imageBase64 = targetJson.optString("image_base64", "")
                }
                if (imageUri.isNullOrBlank() && targetJson.has("image_uri")) {
                    imageUri = targetJson.optString("image_uri", "")
                }
                if (targetJson.has("downsample")) {
                    state.downsampleSetting = targetJson.optBoolean("downsample", state.downsampleSetting)
                }
                if (targetJson.has("interactive_bubble")) {
                    interactiveExtra = interactiveExtra || targetJson.optBoolean("interactive_bubble", false)
                }
            }

            if (promptText.isEmpty() && json.has("prompt")) {
                promptText = json.optString("prompt", "")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error parsing payload JSON: ${e.message}")
        }

        val isSilentMode = launchIntent.getBooleanExtra("silent", false) ||
            launchIntent.getBooleanExtra("headless_silent", false) ||
            (targetJsonObj != null && (targetJsonObj.optBoolean("silent", false) || targetJsonObj.optBoolean("headless_silent", false)))

        state.isInteractiveMode = !isSilentMode && (isAssistAction || interactiveExtra || methodName == "open_assistant_bubble")
        Log.d(
            TAG,
            "[OVERLAY LAUNCHED] Caller: ${state.callerName} | Interactive: ${state.isInteractiveMode} | Silent: $isSilentMode | Method: $methodName"
        )

        if (isSilentMode) {
            headlessModes.setupSilentHeadlessMode(
                methodName = methodName,
                promptText = promptText,
                imageBase64 = imageBase64,
                imageUri = imageUri,
                downsample = state.downsampleSetting
            )
        } else if (state.isInteractiveMode) {
            sheetUi.setupInteractiveBubbleSheet(
                initialPrompt = promptText,
                initialImageBase64 = imageBase64,
                initialImageUri = imageUri
            )
        } else {
            headlessModes.setupHeadlessOneShotPill(
                methodName = methodName,
                promptText = promptText,
                imageBase64 = imageBase64,
                imageUri = imageUri,
                downsample = state.downsampleSetting
            )
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        state.isLaunchingImagePicker = false
        if (requestCode == REQUEST_CODE_BUBBLE_IMAGE && resultCode == RESULT_OK) {
            val clipData = data?.clipData
            val singleUri = data?.data
            val urisToProcess = mutableListOf<Uri>()
            if (clipData != null) {
                for (i in 0 until clipData.itemCount) {
                    urisToProcess.add(clipData.getItemAt(i).uri)
                }
            } else if (singleUri != null) {
                urisToProcess.add(singleUri)
            }

            if (urisToProcess.isNotEmpty()) {
                activityScope.launch {
                    for (uri in urisToProcess) {
                        if (state.attachedBitmaps.size >= state.maxImagesAllowed) {
                            withContext(Dispatchers.Main) {
                                (sheetUi.sheetCardView ?: window?.decorView)?.performHapticFeedback(HapticFeedbackConstants.REJECT)
                                Toast.makeText(this@MeshOverlayActivity, translations.tr("max_images_reached"), Toast.LENGTH_SHORT).show()
                            }
                            break
                        }
                        val bmp = withContext(Dispatchers.IO) {
                            assistContextStore.decodeVisualBitmap(null, uri.toString(), state.downsampleSetting)
                        }
                        if (bmp != null) {
                            withContext(Dispatchers.Main) {
                                sheetUi.attachUserBitmap(bmp)
                            }
                        }
                    }
                }
            }
        } else if (requestCode == REQUEST_CODE_BUBBLE_CAMERA) {
            val photoFile = state.pendingCameraPhotoFile
            state.pendingCameraPhotoFile = null
            if (resultCode == RESULT_OK) {
                activityScope.launch {
                    val bmp = withContext(Dispatchers.IO) {
                        try {
                            if (photoFile != null && photoFile.exists() && photoFile.length() > 0L) {
                                assistContextStore.decodeVisualBitmap(
                                    imageBase64 = null,
                                    imageUriStr = photoFile.absolutePath,
                                    downsample = state.downsampleSetting,
                                    allowInternalFile = true
                                )
                            } else {
                                @Suppress("DEPRECATION")
                                val thumb = data?.extras?.get("data") as? Bitmap
                                if (thumb != null && state.downsampleSetting &&
                                    (thumb.width > OverlayAssistContextStore.MAX_DOWNSAMPLE_DIMENSION ||
                                        thumb.height > OverlayAssistContextStore.MAX_DOWNSAMPLE_DIMENSION)
                                ) {
                                    val scale = OverlayAssistContextStore.MAX_DOWNSAMPLE_DIMENSION.toFloat() /
                                        maxOf(thumb.width, thumb.height).toFloat()
                                    val scaled = Bitmap.createScaledBitmap(
                                        thumb,
                                        (thumb.width * scale).toInt().coerceAtLeast(1),
                                        (thumb.height * scale).toInt().coerceAtLeast(1),
                                        true
                                    )
                                    if (scaled !== thumb && !thumb.isRecycled) {
                                        runCatching { thumb.recycle() }
                                    }
                                    scaled
                                } else {
                                    thumb
                                }
                            }
                        } finally {
                            photoFile?.let { file ->
                                try {
                                    if (file.exists()) file.delete()
                                } catch (_: Exception) {}
                            }
                        }
                    }
                    if (bmp != null) {
                        withContext(Dispatchers.Main) {
                            sheetUi.attachUserBitmap(bmp)
                        }
                    }
                }
            } else {
                photoFile?.let { file ->
                    try {
                        if (file.exists()) file.delete()
                    } catch (_: Exception) {}
                }
            }
        }
    }

    override fun finish() {
        visualSummaryArchiver.sendClosedInteractiveResultIfPending()
        super.finishAndRemoveTask()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            overrideActivityTransition(Activity.OVERRIDE_TRANSITION_CLOSE, 0, 0)
        } else {
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }
    }

    override fun finishAndRemoveTask() {
        finish()
    }

    override fun onDestroy() {
        visualSummaryArchiver.onDestroyCleanup()
        super.onDestroy()
        visualSummaryArchiver.sendDestroyedFallbackResultIfPending()
    }
}
