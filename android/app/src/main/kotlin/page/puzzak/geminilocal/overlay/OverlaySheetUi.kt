package page.puzzak.geminilocal.overlay

import android.Manifest
import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.app.Activity
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.provider.MediaStore
import android.text.Editable
import android.text.TextWatcher
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.animation.DecelerateInterpolator
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.google.mlkit.genai.common.FeatureStatus
import java.io.File
import kotlin.math.abs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import page.puzzak.geminilocal.*

/**
 * Mode B: Material 3 Expressive Interactive Assistant Bottom Sheet layout,
 * expand/collapse animation, attachment preview bar, `openInFullApp`, and `dismissSheetAnimated`.
 */
class OverlaySheetUi(
    private val activity: Activity,
    private val activityScope: CoroutineScope,
    private val state: OverlayState,
    private val translations: OverlayTranslations,
    private val themeAndPrefs: OverlayThemeAndPrefs,
    private val assistContextStore: OverlayAssistContextStore,
    private val headlessModes: OverlayHeadlessModes,
    private val speechController: OverlaySpeechController,
    private val onDiscoverLiveMeshContext: () -> Unit,
    private val onStartInteractiveStreaming: (String, Boolean) -> Unit,
    private val onStopActiveGeneration: () -> Unit,
    private val onCloseInteractiveSession: () -> Unit,
    private val getOverlayResolvedClient: suspend () -> PaiosModelHelper.ResolvedModelClient
) {
    companion object {
        private const val TAG = "MeshOverlayActivity"
    }

    var sheetCardView: LinearLayout? = null
    var callerBadgeView: TextView? = null
    var imagePreviewContainer: HorizontalScrollView? = null
    var imagePreviewItemsRow: LinearLayout? = null
    var outputScrollView: ScrollView? = null
    var messagesContainer: LinearLayout? = null
    var sheetProgressBar: ProgressBar? = null
    var promptInput: EditText? = null
    var galleryButtonView: ImageView? = null
    var cameraButtonView: ImageView? = null
    var sendButtonView: ImageView? = null
    var micButtonView: ImageButton? = null

    private var isSheetExpanded = false
    private var activeSheetAnimator: ValueAnimator? = null
    private var currentScrollMaxHeightPx: Int = 0

    private fun dp(value: Int): Int = themeAndPrefs.dp(value)

    fun cancelSheetAnimator() {
        activeSheetAnimator?.cancel()
        activeSheetAnimator = null
    }

    fun scrollToBottom() {
        outputScrollView?.post { outputScrollView?.fullScroll(View.FOCUS_DOWN) }
    }

    /** Updates the prompt [EditText] without triggering user text-mode cancellation of voice input. */
    fun setPromptInputProgrammatically(text: String) {
        val edit = promptInput ?: return
        speechController.isProgrammaticInputUpdate = true
        try {
            edit.setText(text)
            edit.setSelection(text.length)
        } finally {
            speechController.isProgrammaticInputUpdate = false
        }
    }

    /** Hides the IME soft keyboard and moves focus off [promptInput] onto the sheet card. */
    fun hideSoftKeyboard() {
        val imm = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
        val token = promptInput?.windowToken ?: sheetCardView?.windowToken ?: activity.window?.decorView?.windowToken
        if (token != null) {
            imm?.hideSoftInputFromWindow(token, 0)
        }
        promptInput?.clearFocus()
        sheetCardView?.requestFocus()
    }

    fun updateVisionControlsVisibility() {
        val showVision = !themeAndPrefs.isLocalGgufBackendActive()
        galleryButtonView?.visibility = if (showVision) View.VISIBLE else View.GONE
        cameraButtonView?.visibility = if (showVision) View.VISIBLE else View.GONE
    }

    /** Toggles the send button icon and accessibility label between Send and Stop states. */
    fun updateSendButtonUi(isGenerating: Boolean) {
        val btn = sendButtonView ?: return
        val palette = state.palette
        if (isGenerating) {
            btn.contentDescription = translations.trWithFallback("stop_generation", "Stop")
            btn.setImageDrawable(
                M3VectorDrawable(
                    M3IconType.STOP,
                    palette.onAccent,
                    dp(18)
                )
            )
        } else {
            btn.contentDescription = translations.trWithFallback("send", "Send")
            btn.setImageDrawable(
                M3VectorDrawable(
                    M3IconType.SEND,
                    palette.onAccent,
                    dp(19)
                )
            )
        }
    }

    /** Refreshes the caller/context badge with active Vision and/or Context indicators. */
    fun updateContextBadgeUI() {
        val isSelfCaller = state.rawCallerPackage.equals(activity.packageName, ignoreCase = true)
        val isLocalGguf = themeAndPrefs.isLocalGgufBackendActive()
        val hasPending = !isSelfCaller && assistContextStore.hasActivePendingScreenContext()
        val hasImage = !isLocalGguf && (
            state.userBitmaps.isNotEmpty() ||
                state.currentBitmap != null ||
                (hasPending && assistContextStore.isSystemAssistScreenshotEnabled() && assistContextStore.pendingScreenBitmap != null)
            )
        val hasContext = hasPending &&
            ((assistContextStore.isSystemAssistStructureEnabled() && !assistContextStore.pendingScreenAssistText.isNullOrBlank()) ||
                !assistContextStore.pendingScreenMeshText.isNullOrBlank())
        val visionStr = translations.tr("assistant_context_vision")
        val contextStr = translations.tr("assistant_context_data")
        val label = when {
            hasImage && hasContext -> "${state.callerName} • $visionStr + $contextStr"
            hasImage -> "${state.callerName} • $visionStr"
            hasContext -> "${state.callerName} • $contextStr"
            else -> state.callerName
        }
        callerBadgeView?.text = label
    }

    /** Builds the Mode B interactive bottom-sheet view hierarchy, drag/expand gestures, input bar, and startup warmup. */
    @Suppress("DEPRECATION", "ClickableViewAccessibility")
    fun setupInteractiveBubbleSheet(
        initialPrompt: String,
        initialImageBase64: String?,
        initialImageUri: String?
    ) {
        val palette = state.palette
        val windowWidth = headlessModes.getOverlayWindowWidthPx()
        val screenHeight = activity.resources.displayMetrics.heightPixels
        val (initialLeftInset, initialRightInset) = headlessModes.getInitialHorizontalSafeInsetsPx()
        val targetCardWidth = headlessModes.computeOverlayCardWidthPx(
            totalWidthPx = windowWidth,
            leftInsetPx = initialLeftInset,
            rightInsetPx = initialRightInset,
            minWidthDp = 280
        )
        val compactScrollHeightPx = dp(260)
        val expandedScrollHeightPx = (screenHeight * 0.60f).toInt().coerceAtLeast(dp(380))
        currentScrollMaxHeightPx = compactScrollHeightPx
        isSheetExpanded = false
        speechController.isSpeechAvailable = PaiosSpeechBridge.isSpeechServicesAvailable(activity)
        speechController.isListeningForVoice = false
        speechController.currentTurnIsVoice = false
        speechController.userSwitchedToTextMode = false
        state.downsampleSetting = if (activity.intent.hasExtra("downsample")) {
            activity.intent.getBooleanExtra("downsample", true)
        } else {
            themeAndPrefs.resolveDownsampleSetting()
        }

        val window = activity.window
        window.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
        window.clearFlags(
            WindowManager.LayoutParams.FLAG_DIM_BEHIND or
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
        )
        window.addFlags(WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH)
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false)
        }
        activity.setFinishOnTouchOutside(true)

        // Full-screen transparent container so tapping anywhere above the sheet closes it
        val rootContainer = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            background = ColorDrawable(Color.TRANSPARENT)
            setPadding(
                initialLeftInset + dp(MeshOverlayActivity.OUTER_PADDING_HORIZONTAL_DP),
                dp(48),
                initialRightInset + dp(MeshOverlayActivity.OUTER_PADDING_HORIZONTAL_DP),
                dp(MeshOverlayActivity.OUTER_PADDING_BOTTOM_DP)
            )
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
            isClickable = true
            setOnClickListener {
                dismissSheetAnimated()
            }
        }

        ViewCompat.setOnApplyWindowInsetsListener(rootContainer) { view, insets ->
            val imeBottom = insets.getInsets(WindowInsetsCompat.Type.ime()).bottom
            val safeInsets = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout()
            )
            val bottomInset = maxOf(imeBottom, safeInsets.bottom)
            val topInset = safeInsets.top

            rootContainer.setPadding(
                safeInsets.left + dp(MeshOverlayActivity.OUTER_PADDING_HORIZONTAL_DP),
                topInset + dp(8),
                safeInsets.right + dp(MeshOverlayActivity.OUTER_PADDING_HORIZONTAL_DP),
                bottomInset + dp(MeshOverlayActivity.OUTER_PADDING_BOTTOM_DP)
            )

            sheetCardView?.let { card ->
                val containerWidth = if (view.width > 0) view.width else headlessModes.getOverlayWindowWidthPx()
                val updatedCardWidth = headlessModes.computeOverlayCardWidthPx(
                    totalWidthPx = containerWidth,
                    leftInsetPx = safeInsets.left,
                    rightInsetPx = safeInsets.right,
                    minWidthDp = 280
                )
                val lp = card.layoutParams
                if (lp != null && lp.width != updatedCardWidth && updatedCardWidth > 0) {
                    lp.width = updatedCardWidth
                    card.layoutParams = lp
                    card.requestLayout()
                }
            }
            insets
        }

        val sheetCard = object : LinearLayout(activity) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val availableH = MeasureSpec.getSize(heightMeasureSpec)
                val maxAllowedCardH = (availableH * 0.98f).toInt()
                val maxCompactH = (availableH * 0.60f).toInt().coerceIn(dp(240), dp(400))

                val scroll = outputScrollView
                val scrollLp = scroll?.layoutParams as? LayoutParams

                // Maintain consistent weight layout params so measurement does not shift child container by 70px
                if (scrollLp != null && (scrollLp.weight != 1f || scrollLp.height != 0)) {
                    scrollLp.weight = 1f
                    scrollLp.height = 0
                }

                if (layoutParams.height == ViewGroup.LayoutParams.WRAP_CONTENT) {
                    // 1. Measure non-scroll children to find their total vertical space
                    val childWidth = (MeasureSpec.getSize(widthMeasureSpec) - paddingLeft - paddingRight).coerceAtLeast(dp(200))
                    val childWidthSpec = MeasureSpec.makeMeasureSpec(childWidth, MeasureSpec.EXACTLY)
                    var fixedViewsH = paddingTop + paddingBottom
                    for (i in 0 until childCount) {
                        val child = getChildAt(i)
                        if (child === scroll || child.visibility == View.GONE) continue
                        val lp = child.layoutParams as? LayoutParams
                        val topM = lp?.topMargin ?: 0
                        val bottomM = lp?.bottomMargin ?: 0
                        child.measure(
                            childWidthSpec,
                            MeasureSpec.makeMeasureSpec(availableH, MeasureSpec.AT_MOST)
                        )
                        fixedViewsH += child.measuredHeight + topM + bottomM
                    }

                    // 2. Measure scroll's inner content (msgList) to know its natural wrap height
                    val msgList = messagesContainer
                    val msgListH = if (msgList != null) {
                        msgList.measure(
                            childWidthSpec,
                            MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
                        )
                        msgList.measuredHeight
                    } else {
                        dp(60)
                    }

                    val scrollMargins = (scrollLp as? ViewGroup.MarginLayoutParams)?.let {
                        it.topMargin + it.bottomMargin
                    } ?: dp(12)

                    val naturalScrollH = msgListH + scrollMargins
                    val maxScrollH = (maxCompactH - fixedViewsH).coerceAtLeast(dp(60))
                    val finalScrollH = naturalScrollH.coerceAtMost(maxScrollH)

                    val targetCardH = (fixedViewsH + finalScrollH).coerceAtMost(maxAllowedCardH)
                    val exactSpec = MeasureSpec.makeMeasureSpec(targetCardH, MeasureSpec.EXACTLY)
                    super.onMeasure(widthMeasureSpec, exactSpec)
                } else {
                    val targetH = layoutParams.height.coerceAtMost(maxAllowedCardH)
                    val exactSpec = MeasureSpec.makeMeasureSpec(targetH, MeasureSpec.EXACTLY)
                    super.onMeasure(widthMeasureSpec, exactSpec)
                }
            }
        }.apply {
            orientation = LinearLayout.VERTICAL
            isClickable = true // Consume touches inside sheet so they don't trigger rootContainer dismiss
            isFocusable = true
            isFocusableInTouchMode = true
            setPadding(
                dp(MeshOverlayActivity.CARD_PADDING_HORIZONTAL_DP),
                dp(6),
                dp(MeshOverlayActivity.CARD_PADDING_HORIZONTAL_DP),
                dp(MeshOverlayActivity.CARD_PADDING_VERTICAL_DP)
            )
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(MeshOverlayActivity.CARD_CORNER_RADIUS_DP).toFloat()
                setColor(palette.cardBg)
                setStroke(dp(MeshOverlayActivity.CARD_BORDER_WIDTH_DP), palette.sheetBorder)
            }
            elevation = dp(MeshOverlayActivity.CARD_ELEVATION_DP).toFloat()
            layoutParams = LinearLayout.LayoutParams(
                targetCardWidth,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                gravity = Gravity.CENTER_HORIZONTAL
            }
        }
        sheetCardView = sheetCard

        // 1. Symmetrical Top Bar: Clean Centered Drag Handle + Subtle Circular Close Button (✕)
        val topBar = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            isClickable = true
            setPadding(dp(4), dp(2), dp(4), dp(4))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }

        val openInFullBtn = ImageView(activity).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = translations.tr("open_in_app")
            setImageDrawable(
                M3VectorDrawable(
                    M3IconType.OPEN_IN_FULL,
                    palette.subtitle,
                    dp(14)
                )
            )
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(palette.chipBg)
                setStroke(dp(1), palette.cardBorder)
            }
            layoutParams = LinearLayout.LayoutParams(dp(32), dp(32))
            setOnClickListener {
                it.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                openInFullApp()
            }
        }
        topBar.addView(openInFullBtn)

        val dragCenterContainer = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            isClickable = false
            layoutParams = LinearLayout.LayoutParams(0, dp(32), 1f)
        }

        val dragHandlePill = View(activity).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(2).toFloat()
                setColor(palette.dragHandle)
            }
            layoutParams = LinearLayout.LayoutParams(dp(36), dp(4))
        }
        dragCenterContainer.addView(dragHandlePill)
        topBar.addView(dragCenterContainer)

        val closeBtn = ImageView(activity).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = translations.tr("close")
            setImageDrawable(
                M3VectorDrawable(
                    M3IconType.CLOSE,
                    palette.subtitle,
                    dp(13)
                )
            )
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(palette.chipBg)
                setStroke(dp(1), palette.cardBorder)
            }
            layoutParams = LinearLayout.LayoutParams(dp(32), dp(32))
            setOnClickListener {
                dismissSheetAnimated()
            }
        }
        topBar.addView(closeBtn)
        sheetCard.addView(topBar)

        // Anchored bottom stretching drag handle: keeps bottom edge anchored to screen / IME keyboard
        var touchDownRawY = 0f
        var initialSheetHeight = 0
        var startExpandedState = false
        var draggingSheet = false

        val dragTouchListener = View.OnTouchListener { _, ev ->
            if (state.isDismissing) return@OnTouchListener true
            val availableH = (rootContainer.height - rootContainer.paddingBottom - rootContainer.paddingTop).coerceAtLeast(dp(300))
            val maxAllowedH = (availableH * 0.98f).toInt()

            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    activeSheetAnimator?.cancel()
                    touchDownRawY = ev.rawY
                    initialSheetHeight = if (sheetCard.height > 0) sheetCard.height else calculateCompactTargetHeight()
                    startExpandedState = isSheetExpanded
                    draggingSheet = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val rawTouchH = (rootContainer.height - ev.rawY - rootContainer.paddingBottom).toInt()
                    val deltaY = ev.rawY - touchDownRawY
                    if (abs(deltaY) > dp(8)) {
                        draggingSheet = true
                    }
                    val rawTouchHDown = (rootContainer.height - touchDownRawY - rootContainer.paddingBottom).toInt()
                    val touchOffsetFromTop = initialSheetHeight - rawTouchHDown
                    val targetH = rawTouchH + touchOffsetFromTop

                    // Quick dismiss on deliberate pull down during move
                    if (!startExpandedState && deltaY > dp(90)) {
                        dismissSheetAnimated()
                        return@OnTouchListener true
                    }
                    if (startExpandedState && targetH < dp(140)) {
                        dismissSheetAnimated()
                        return@OnTouchListener true
                    }

                    // Rubber-band resistance when pulling down past minimum
                    val minDragH = if (startExpandedState) {
                        dp(180)
                    } else {
                        (initialSheetHeight - dp(80)).coerceAtLeast(dp(120))
                    }
                    sheetCard.layoutParams.height = targetH.coerceIn(minDragH, maxAllowedH)
                    sheetCard.requestLayout()
                    true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    val totalDeltaY = ev.rawY - touchDownRawY
                    val currentH = sheetCard.height.coerceAtLeast(dp(100))
                    val targetCompactH = calculateCompactTargetHeight()

                    // 1. A tap on the handlebar or top bar NEVER dismisses; toggles expansion smoothly
                    if (!draggingSheet || abs(totalDeltaY) <= dp(8)) {
                        sheetCard.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                        val targetExpanded = !isSheetExpanded
                        if (targetExpanded) {
                            animateSheetHeight(sheetCard, currentH, maxAllowedH) {
                                toggleSheetExpanded(true, compactScrollHeightPx, expandedScrollHeightPx)
                            }
                        } else {
                            animateSheetHeight(sheetCard, currentH, targetCompactH) {
                                sheetCard.layoutParams.height = ViewGroup.LayoutParams.WRAP_CONTENT
                                sheetCard.requestLayout()
                                toggleSheetExpanded(false, compactScrollHeightPx, expandedScrollHeightPx)
                            }
                        }
                        return@OnTouchListener true
                    }

                    // 2. Deliberate downward drag to dismiss
                    if (!startExpandedState) {
                        if (totalDeltaY > dp(70)) {
                            dismissSheetAnimated()
                            return@OnTouchListener true
                        } else if (totalDeltaY > 0) {
                            // User pulled down slightly but not enough to dismiss: bounce back to compact
                            animateSheetHeight(sheetCard, currentH, targetCompactH) {
                                sheetCard.layoutParams.height = ViewGroup.LayoutParams.WRAP_CONTENT
                                sheetCard.requestLayout()
                                toggleSheetExpanded(false, compactScrollHeightPx, expandedScrollHeightPx)
                            }
                            return@OnTouchListener true
                        }
                    } else {
                        if (currentH < targetCompactH - dp(40) || totalDeltaY > (initialSheetHeight - dp(120))) {
                            dismissSheetAnimated()
                            return@OnTouchListener true
                        }
                    }

                    // 3. Settle to expanded or compact based on midpoint threshold
                    val midpoint = (targetCompactH + maxAllowedH) / 2
                    if (currentH > midpoint) {
                        animateSheetHeight(sheetCard, currentH, maxAllowedH) {
                            toggleSheetExpanded(true, compactScrollHeightPx, expandedScrollHeightPx)
                        }
                    } else {
                        animateSheetHeight(sheetCard, currentH, targetCompactH) {
                            sheetCard.layoutParams.height = ViewGroup.LayoutParams.WRAP_CONTENT
                            sheetCard.requestLayout()
                            toggleSheetExpanded(false, compactScrollHeightPx, expandedScrollHeightPx)
                        }
                    }
                    true
                }
                else -> false
            }
        }
        topBar.setOnTouchListener(dragTouchListener)

        // 2. Streaming Progress Indicator
        val progress = ProgressBar(activity, null, android.R.attr.progressBarStyleHorizontal).apply {
            isIndeterminate = true
            visibility = View.GONE
            indeterminateDrawable?.setTint(palette.accent)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                dp(3)
            ).apply {
                topMargin = dp(4)
            }
        }
        sheetProgressBar = progress
        sheetCard.addView(progress)

        // 3. Scrollable Chat Bubble List (Clean ScrollView with isFillViewport = true)
        val scroll = ScrollView(activity).apply {
            isFillViewport = true
            isVerticalScrollBarEnabled = true
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f
            ).apply {
                topMargin = dp(6)
                bottomMargin = dp(6)
            }
        }

        val msgList = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }

        scroll.addView(msgList)

        outputScrollView = scroll
        messagesContainer = msgList
        sheetCard.addView(scroll)

        // 4. Pending Image Attachment Preview Row (Horizontal scroll of attachments above input bar)
        val previewScroll = HorizontalScrollView(activity).apply {
            visibility = View.GONE
            overScrollMode = View.OVER_SCROLL_NEVER
            isHorizontalScrollBarEnabled = false
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(4)
                bottomMargin = dp(4)
            }
        }

        val previewItemsLayout = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }
        previewScroll.addView(previewItemsLayout)

        imagePreviewContainer = previewScroll
        imagePreviewItemsRow = previewItemsLayout
        sheetCard.addView(previewScroll)

        // 5. Material 3 Bottom Input Bar: Fixed at the bottom of the sheet
        val inputRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(4)
            }
        }

        val galleryBtn = ImageView(activity).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = translations.tr("attach_image")
            setImageDrawable(
                M3VectorDrawable(
                    M3IconType.ADD_PHOTO,
                    palette.accent,
                    dp(20)
                )
            )
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(palette.chipBg)
                setStroke(dp(1), palette.cardBorder)
            }
            layoutParams = LinearLayout.LayoutParams(dp(44), dp(44))
            setOnClickListener {
                it.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                if (state.attachedBitmaps.size >= state.maxImagesAllowed) {
                    it.performHapticFeedback(HapticFeedbackConstants.REJECT)
                    Toast.makeText(activity, translations.tr("max_images_reached"), Toast.LENGTH_SHORT).show()
                    return@setOnClickListener
                }
                try {
                    state.isLaunchingImagePicker = true
                    val pickIntent = Intent(Intent.ACTION_GET_CONTENT).apply {
                        type = "image/*"
                        addCategory(Intent.CATEGORY_OPENABLE)
                        putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                    }
                    activity.startActivityForResult(pickIntent, MeshOverlayActivity.REQUEST_CODE_BUBBLE_IMAGE)
                } catch (e: Exception) {
                    state.isLaunchingImagePicker = false
                    Log.e(TAG, "Failed to launch gallery picker from bubble: ${e.message}", e)
                }
            }
        }
        galleryButtonView = galleryBtn
        inputRow.addView(galleryBtn)

        val cameraBtn = ImageView(activity).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = translations.tr("take_photo")
            setImageDrawable(
                M3VectorDrawable(
                    M3IconType.CAMERA,
                    palette.accent,
                    dp(20)
                )
            )
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(palette.chipBg)
                setStroke(dp(1), palette.cardBorder)
            }
            layoutParams = LinearLayout.LayoutParams(dp(44), dp(44)).apply {
                leftMargin = dp(6)
            }
            setOnClickListener {
                it.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                if (state.attachedBitmaps.size >= state.maxImagesAllowed) {
                    it.performHapticFeedback(HapticFeedbackConstants.REJECT)
                    Toast.makeText(activity, translations.tr("max_images_reached"), Toast.LENGTH_SHORT).show()
                    return@setOnClickListener
                }
                var createdFile: File? = null
                try {
                    val cameraDir = File(activity.cacheDir, "assistant_camera").apply { mkdirs() }
                    val photoFile = File.createTempFile("paios_cam_${System.currentTimeMillis()}_", ".jpg", cameraDir)
                    createdFile = photoFile
                    state.pendingCameraPhotoFile?.let { old ->
                        if (old.exists()) {
                            try { old.delete() } catch (_: Exception) {}
                        }
                    }
                    state.pendingCameraPhotoFile = photoFile
                    val photoUri = FileProvider.getUriForFile(
                        activity,
                        "${activity.packageName}.fileprovider",
                        photoFile
                    )
                    val captureIntent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                        putExtra(MediaStore.EXTRA_OUTPUT, photoUri)
                        clipData = ClipData.newRawUri("", photoUri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                    }
                    val resolveInfos = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        activity.packageManager.queryIntentActivities(
                            captureIntent,
                            PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong())
                        )
                    } else {
                        @Suppress("DEPRECATION")
                        activity.packageManager.queryIntentActivities(captureIntent, PackageManager.MATCH_DEFAULT_ONLY)
                    }
                    for (ri in resolveInfos) {
                        activity.grantUriPermission(
                            ri.activityInfo.packageName,
                            photoUri,
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        )
                    }
                    state.isLaunchingImagePicker = true
                    activity.startActivityForResult(captureIntent, MeshOverlayActivity.REQUEST_CODE_BUBBLE_CAMERA)
                } catch (e: Exception) {
                    state.isLaunchingImagePicker = false
                    createdFile?.let { f ->
                        try { if (f.exists()) f.delete() } catch (_: Exception) {}
                    }
                    state.pendingCameraPhotoFile = null
                    Log.e(TAG, "Failed to launch camera capture from bubble: ${e.message}", e)
                }
            }
        }
        cameraButtonView = cameraBtn
        inputRow.addView(cameraBtn)
        updateVisionControlsVisibility()

        val edit = EditText(activity).apply {
            hint = translations.tr("assistant_hint")
            setHintTextColor(palette.subtitle)
            setTextColor(palette.bodyText)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f)
            maxLines = 3
            minimumHeight = dp(44)
            imeOptions = EditorInfo.IME_ACTION_SEND
            setPadding(dp(18), dp(10), dp(18), dp(10))
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(22).toFloat()
                setColor(palette.surfaceContainer)
                setStroke(dp(1), palette.cardBorder)
            }
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                leftMargin = dp(8)
                rightMargin = dp(6)
            }
            setOnTouchListener { _, event ->
                if (event.action == MotionEvent.ACTION_DOWN) {
                    speechController.onUserEnteredTextMode()
                }
                false
            }
            setOnClickListener {
                speechController.onUserEnteredTextMode()
            }
            setOnFocusChangeListener { _, hasFocus ->
                if (hasFocus && !speechController.isProgrammaticInputUpdate) {
                    speechController.onUserEnteredTextMode()
                }
            }
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                    if (!speechController.isProgrammaticInputUpdate) {
                        speechController.onUserEnteredTextMode()
                    }
                }
                override fun afterTextChanged(s: Editable?) {}
            })
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEND) {
                    val userText = text?.toString()?.trim() ?: ""
                    if (userText.isNotEmpty()) {
                        if (speechController.isListeningForVoice) {
                            speechController.cancelOverlayVoiceListening()
                        }
                        setPromptInputProgrammatically("")
                        speechController.currentTurnIsVoice = false
                        onStartInteractiveStreaming(userText, false)
                    }
                    true
                } else {
                    false
                }
            }
        }
        promptInput = edit
        inputRow.addView(edit)

        val micBtn = ImageButton(activity).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = translations.trWithFallback("voice_input", "Voice input")
            visibility = if (speechController.isSpeechAvailable) View.VISIBLE else View.GONE
            setImageDrawable(
                M3VectorDrawable(
                    M3IconType.MIC,
                    palette.accent,
                    dp(20)
                )
            )
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(palette.chipBg)
                setStroke(dp(1), palette.cardBorder)
            }
            layoutParams = LinearLayout.LayoutParams(dp(44), dp(44)).apply {
                rightMargin = dp(6)
            }
            setOnClickListener {
                it.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                if (!speechController.isSpeechAvailable) return@setOnClickListener
                if (speechController.isListeningForVoice) {
                    speechController.cancelOverlayVoiceListening()
                } else {
                    if (speechController.isOverlaySpeaking) {
                        speechController.stopOverlayTts()
                    }
                    val hasMicPerm = ContextCompat.checkSelfPermission(
                        activity,
                        Manifest.permission.RECORD_AUDIO
                    ) == PackageManager.PERMISSION_GRANTED
                    if (!hasMicPerm) {
                        state.isRequestingMicPermission = true
                        ActivityCompat.requestPermissions(
                            activity,
                            arrayOf(Manifest.permission.RECORD_AUDIO),
                            MeshOverlayActivity.REQUEST_CODE_RECORD_AUDIO
                        )
                    } else {
                        speechController.startOverlayVoiceListening(autoStarted = false)
                    }
                }
            }
        }
        micButtonView = micBtn
        inputRow.addView(micBtn)

        val sendBtn = ImageView(activity).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = translations.trWithFallback("send", "Send")
            setImageDrawable(
                M3VectorDrawable(
                    M3IconType.SEND,
                    palette.onAccent,
                    dp(19)
                )
            )
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(palette.accent)
            }
            layoutParams = LinearLayout.LayoutParams(dp(44), dp(44))
            setOnClickListener {
                it.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                if (state.isGenerationActive()) {
                    onStopActiveGeneration()
                    return@setOnClickListener
                }
                val userText = edit.text?.toString()?.trim() ?: ""
                if (userText.isNotEmpty()) {
                    if (speechController.isListeningForVoice) {
                        speechController.cancelOverlayVoiceListening()
                    }
                    setPromptInputProgrammatically("")
                    speechController.currentTurnIsVoice = false
                    onStartInteractiveStreaming(userText, false)
                }
            }
        }
        sendButtonView = sendBtn
        inputRow.addView(sendBtn)

        sheetCard.addView(inputRow)
        rootContainer.addView(sheetCard)
        activity.setContentView(rootContainer)
        ViewCompat.requestApplyInsets(rootContainer)

        // Ensure full window layout
        window?.setLayout(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT
        )
        window?.setGravity(Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL)

        // Subtle entrance slide-up animation
        sheetCard.translationY = dp(40).toFloat()
        sheetCard.alpha = 0f
        sheetCard.animate()
            .translationY(0f)
            .alpha(1f)
            .setDuration(200)
            .start()

        // Check for cached System Assist data (1500ms TTL, consumed once)
        assistContextStore.consumeInitialCachedAssistContext()

        // Probe live Mesh sibling nodes
        onDiscoverLiveMeshContext()

        activityScope.launch {
            if (!initialImageBase64.isNullOrBlank() || !initialImageUri.isNullOrBlank()) {
                val bmp = withContext(Dispatchers.IO) {
                    assistContextStore.decodeVisualBitmap(
                        initialImageBase64,
                        initialImageUri,
                        state.downsampleSetting
                    )
                }
                if (bmp != null) {
                    withContext(Dispatchers.Main) {
                        attachUserBitmap(bmp)
                    }
                }
            }

            if (initialPrompt.isNotBlank()) {
                onStartInteractiveStreaming(initialPrompt, false)
            } else {
                if (speechController.isSpeechAvailable &&
                    ContextCompat.checkSelfPermission(
                        activity,
                        Manifest.permission.RECORD_AUDIO
                    ) == PackageManager.PERMISSION_GRANTED
                ) {
                    sheetCard.requestFocus()
                    sheetCard.post {
                        if (!state.isDismissing &&
                            !activity.isFinishing &&
                            !speechController.userSwitchedToTextMode &&
                            !speechController.isListeningForVoice
                        ) {
                            speechController.startOverlayVoiceListening(autoStarted = true)
                        }
                    }
                }
                withContext(Dispatchers.IO) {
                    if (themeAndPrefs.isLocalGgufBackendActive()) {
                        if (!state.isDismissing) {
                            val loaded = PaiosLlamaRuntime.ensureModelLoadedFromPrefs(activity.applicationContext)
                            Log.d(TAG, "Interactive overlay local GGUF warmup loaded=$loaded")
                        }
                    } else {
                        val resolved = getOverlayResolvedClient()
                        if (resolved.statusCode == FeatureStatus.AVAILABLE && !state.isDismissing) {
                            runCatching { resolved.model.warmup() }
                                .onFailure { e -> Log.d(TAG, "Interactive overlay warmup skipped: ${e.message}") }
                        } else if (resolved.statusCode != FeatureStatus.AVAILABLE &&
                            themeAndPrefs.hasValidConfiguredGgufModel() &&
                            !state.isDismissing
                        ) {
                            state.aicoreUnavailableFallback = true
                            withContext(Dispatchers.Main) {
                                updateVisionControlsVisibility()
                                updateContextBadgeUI()
                            }
                            val loaded = PaiosLlamaRuntime.ensureModelLoadedFromPrefs(activity.applicationContext)
                            Log.d(TAG, "Interactive overlay GGUF fallback warmup loaded=$loaded")
                        }
                    }
                }
            }
        }
    }

    private fun toggleSheetExpanded(
        expand: Boolean,
        compactHeightPx: Int = 0,
        expandedHeightPx: Int = 0
    ) {
        if (isSheetExpanded != expand) {
            sheetCardView?.performHapticFeedback(HapticFeedbackConstants.GESTURE_END)
        }
        isSheetExpanded = expand
        currentScrollMaxHeightPx = if (expand) expandedHeightPx else compactHeightPx
        if (!expand && sheetCardView?.layoutParams?.height != ViewGroup.LayoutParams.WRAP_CONTENT) {
            sheetCardView?.layoutParams?.height = ViewGroup.LayoutParams.WRAP_CONTENT
            sheetCardView?.requestLayout()
        }
        scrollToBottom()
    }

    /** Measures non-scroll chrome and current message content to compute the natural compact sheet height. */
    private fun calculateCompactTargetHeight(): Int {
        val card = sheetCardView ?: return dp(220)
        val parent = card.parent as? ViewGroup
        val availableH = if (parent != null) {
            (parent.height - parent.paddingBottom - parent.paddingTop).coerceAtLeast(dp(300))
        } else {
            activity.resources.displayMetrics.heightPixels
        }
        val maxCompactH = (availableH * 0.60f).toInt().coerceIn(dp(240), dp(400))

        val (leftInset, rightInset) = headlessModes.getInitialHorizontalSafeInsetsPx()
        val cardW = if (card.width > 0) {
            card.width
        } else {
            headlessModes.computeOverlayCardWidthPx(
                headlessModes.getOverlayWindowWidthPx(),
                leftInset,
                rightInset,
                minWidthDp = 280
            )
        }
        val childWidth = (cardW - card.paddingLeft - card.paddingRight).coerceAtLeast(dp(200))
        val childWidthSpec = View.MeasureSpec.makeMeasureSpec(childWidth, View.MeasureSpec.EXACTLY)

        var fixedViewsH = card.paddingTop + card.paddingBottom
        for (i in 0 until card.childCount) {
            val child = card.getChildAt(i)
            if (child === outputScrollView || child.visibility == View.GONE) continue
            val lp = child.layoutParams as? ViewGroup.MarginLayoutParams
            val topM = lp?.topMargin ?: 0
            val bottomM = lp?.bottomMargin ?: 0
            child.measure(childWidthSpec, View.MeasureSpec.makeMeasureSpec(availableH, View.MeasureSpec.AT_MOST))
            fixedViewsH += child.measuredHeight + topM + bottomM
        }

        val msgList = messagesContainer
        val msgListH = if (msgList != null) {
            msgList.measure(childWidthSpec, View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
            msgList.measuredHeight
        } else {
            dp(60)
        }

        val scrollMargins = (outputScrollView?.layoutParams as? ViewGroup.MarginLayoutParams)?.let {
            it.topMargin + it.bottomMargin
        } ?: dp(12)

        val naturalScrollH = msgListH + scrollMargins
        val maxScrollH = (maxCompactH - fixedViewsH).coerceAtLeast(dp(60))
        val finalScrollH = naturalScrollH.coerceAtMost(maxScrollH)

        return (fixedViewsH + finalScrollH).coerceIn(dp(180), maxCompactH)
    }

    /** Smoothly animates the sheet card height between compact and expanded states. */
    private fun animateSheetHeight(view: View, fromH: Int, toH: Int, onEnd: (() -> Unit)? = null) {
        activeSheetAnimator?.cancel()
        val anim = ValueAnimator.ofInt(fromH, toH).apply {
            duration = 180L
            interpolator = DecelerateInterpolator()
            addUpdateListener { va ->
                view.layoutParams.height = va.animatedValue as Int
                view.requestLayout()
            }
            addListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) {
                    activeSheetAnimator = null
                    onEnd?.invoke()
                }
                override fun onAnimationCancel(animation: Animator) {
                    activeSheetAnimator = null
                }
            })
        }
        activeSheetAnimator = anim
        anim.start()
    }

    /** Hands the current overlay conversation messages off to [MainActivity] and dismisses the sheet without archiving. */
    fun openInFullApp() {
        state.skipPendingArchiveOnDismiss = true
        val launchIntent = Intent(activity, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            action = Intent.ACTION_VIEW
            putExtra("from_assistant_overlay", true)
            putExtra("open_chat_unarchived", true)
            if (state.sessionMessages.isNotEmpty()) {
                val jsonArr = JSONArray()
                for (msg in state.sessionMessages) {
                    jsonArr.put(msg)
                }
                putExtra("open_chat_messages", jsonArr.toString())
            }
        }
        activity.startActivity(launchIntent)
        dismissSheetAnimated()
    }

    /** Tears down overlay speech, plays the slide-down exit animation, and invokes [onCloseInteractiveSession]. */
    fun dismissSheetAnimated() {
        if (state.isDismissing) return
        state.isDismissing = true
        speechController.teardownOverlaySpeech()
        (sheetCardView ?: activity.window?.decorView)?.performHapticFeedback(HapticFeedbackConstants.REJECT)
        val card = sheetCardView
        if (card != null) {
            card.animate()
                .translationY(card.height.toFloat().coerceAtLeast(dp(220).toFloat()))
                .alpha(0f)
                .setDuration(160)
                .withEndAction {
                    onCloseInteractiveSession()
                }
                .start()
        } else {
            onCloseInteractiveSession()
        }
    }

    /** Attaches a user-selected image to the pending turn, folding any prior visual summary into chat history. */
    fun attachUserBitmap(bitmap: Bitmap) {
        if (state.attachedBitmaps.size >= state.maxImagesAllowed) {
            (sheetCardView ?: activity.window?.decorView)?.performHapticFeedback(HapticFeedbackConstants.REJECT)
            Toast.makeText(activity, translations.tr("max_images_reached"), Toast.LENGTH_SHORT).show()
            return
        }
        val outgoingNote = state.activeVisualNote.trim().ifEmpty {
            state.visualContextMemory.trim().take(240)
        }
        if (state.activeSessionBitmaps.isNotEmpty() && outgoingNote.isNotEmpty()) {
            val marker = "\nUser attached a previous image: $outgoingNote\n"
            if (!state.conversationHistoryPrompt.contains(marker)) {
                state.conversationHistoryPrompt += marker
            }
        }
        state.visualSummaryJob?.cancel()
        state.activeVisualNote = ""
        state.visualContextMemory = ""
        state.activeSessionBitmaps.clear()
        state.currentBitmap = bitmap
        state.userBitmaps.add(bitmap)
        state.attachedBitmaps.add(bitmap)
        renderAttachedImagesPreview()
    }

    /** Rebuilds the horizontal strip of pending image thumbnails with per-item remove badges. */
    fun renderAttachedImagesPreview() {
        val container = imagePreviewContainer ?: return
        val itemsRow = imagePreviewItemsRow ?: return
        val palette = state.palette

        itemsRow.removeAllViews()

        val visibleUserPhotos = state.attachedBitmaps.toList()
        if (visibleUserPhotos.isEmpty()) {
            container.visibility = View.GONE
            updateContextBadgeUI()
            return
        }

        container.visibility = View.VISIBLE

        for (bitmap in visibleUserPhotos) {
            // User-attached image item: FrameLayout with 40x40dp thumbnail + subtle close badge
            val frame = FrameLayout(activity).apply {
                layoutParams = LinearLayout.LayoutParams(dp(44), dp(44)).apply {
                    rightMargin = dp(8)
                }
            }

            val thumb = ImageView(activity).apply {
                scaleType = ImageView.ScaleType.CENTER_CROP
                clipToOutline = true
                background = GradientDrawable().apply {
                    shape = GradientDrawable.RECTANGLE
                    cornerRadius = dp(10).toFloat()
                    setColor(palette.chipBg)
                }
                setImageBitmap(bitmap)
                layoutParams = FrameLayout.LayoutParams(dp(40), dp(40)).apply {
                    gravity = Gravity.BOTTOM or Gravity.START
                }
            }
            frame.addView(thumb)

            val removeBadge = ImageView(activity).apply {
                scaleType = ImageView.ScaleType.CENTER
                contentDescription = translations.tr("remove_image")
                setImageDrawable(
                    M3VectorDrawable(
                        M3IconType.CLOSE,
                        palette.bodyText,
                        dp(9)
                    )
                )
                background = GradientDrawable().apply {
                    shape = GradientDrawable.OVAL
                    setColor(palette.surfaceContainer)
                    setStroke(dp(1), palette.cardBorder)
                }
                layoutParams = FrameLayout.LayoutParams(dp(18), dp(18)).apply {
                    gravity = Gravity.TOP or Gravity.END
                }
                setOnClickListener {
                    it.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                    state.attachedBitmaps.remove(bitmap)
                    state.userBitmaps.remove(bitmap)
                    if (state.currentBitmap === bitmap) {
                        state.currentBitmap = state.attachedBitmaps.firstOrNull()
                    }
                    if (state.attachedBitmaps.isEmpty()) {
                        state.activeSessionBitmaps.clear()
                    }
                    renderAttachedImagesPreview()
                }
            }
            frame.addView(removeBadge)

            itemsRow.addView(frame)
        }

        updateContextBadgeUI()
    }
}
