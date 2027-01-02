package page.puzzak.geminilocal.overlay

import android.app.Activity
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.text.TextUtils
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.google.mlkit.genai.prompt.GenerateContentResponse
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import page.puzzak.geminilocal.*

/**
 * Handles Mode C (silent headless RPC), Mode A (headless one-shot pill UI),
 * and safe-inset overlay width math shared with the interactive sheet.
 */
class OverlayHeadlessModes(
    private val activity: Activity,
    private val activityScope: CoroutineScope,
    private val state: OverlayState,
    private val translations: OverlayTranslations,
    private val themeAndPrefs: OverlayThemeAndPrefs,
    private val assistContextStore: OverlayAssistContextStore,
    private val canonicalAppIdResolver: (String) -> String,
    private val getOverlayResolvedClient: suspend () -> PaiosModelHelper.ResolvedModelClient,
    private val generateOneShotWithPolicyFallback: suspend (
        PaiosModelHelper.ResolvedModelClient,
        String,
        String,
        Bitmap?
    ) -> GenerateContentResponse,
    private val onSendResult: (String) -> Unit
) {
    companion object {
        private const val TAG = "MeshOverlayActivity"
    }

    private fun dp(value: Int): Int = themeAndPrefs.dp(value)

    // =========================================================================
    // OVERLAY GEOMETRY & LANDSCAPE INSET HELPERS
    // =========================================================================
    /** Returns the current overlay window width in pixels using [WindowMetrics] on API 30+ with displayMetrics fallback. */
    fun getOverlayWindowWidthPx(): Int {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val width = activity.windowManager.currentWindowMetrics.bounds.width()
                if (width > 0) return width
            } catch (_: Exception) {
            }
        }
        return activity.resources.displayMetrics.widthPixels
    }

    /** Returns `(left, right)` system-bar and display-cutout insets in pixels for landscape-safe centering. */
    fun getInitialHorizontalSafeInsetsPx(): Pair<Int, Int> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val insets = activity.windowManager.currentWindowMetrics.windowInsets.getInsetsIgnoringVisibility(
                    WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout()
                )
                return Pair(insets.left, insets.right)
            } catch (_: Exception) {
            }
        }
        return Pair(0, 0)
    }

    /** Computes the overlay card width in pixels, respecting safe insets and capping at 640dp on wide/landscape screens. */
    fun computeOverlayCardWidthPx(
        totalWidthPx: Int,
        leftInsetPx: Int,
        rightInsetPx: Int,
        minWidthDp: Int = 280
    ): Int {
        val outerHorizontalMarginPx = dp(MeshOverlayActivity.OUTER_PADDING_HORIZONTAL_DP)
        val availableWidth = (totalWidthPx - leftInsetPx - rightInsetPx - outerHorizontalMarginPx * 2)
            .coerceAtLeast(0)
        val isLandscapeOrWide =
            activity.resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE ||
                totalWidthPx > dp(600)
        val cappedWidth = if (isLandscapeOrWide) {
            minOf(availableWidth, dp(640))
        } else {
            availableWidth
        }
        return if (availableWidth >= dp(minWidthDp)) {
            cappedWidth.coerceAtLeast(dp(minWidthDp))
        } else {
            availableWidth
        }
    }

    // =========================================================================
    // MODE C: SUPER-MINIMAL SILENT HEADLESS MODE FOR BACKGROUND / TIMED TASKS
    // =========================================================================
    /** Runs Mode C silent background RPC (1x1 invisible window) after verifying caller authorization. */
    fun setupSilentHeadlessMode(
        methodName: String,
        promptText: String,
        imageBase64: String?,
        imageUri: String?,
        downsample: Boolean
    ) {
        val verifiedCallerPkg = themeAndPrefs.resolveVerifiedCallingPackage()
        if (!themeAndPrefs.isCallerAuthorizedForSilentMode(verifiedCallerPkg, canonicalAppIdResolver)) {
            Log.w(
                TAG,
                "[SECURITY] Rejected unauthorized silent headless request from verifiedCaller=${verifiedCallerPkg ?: "unknown"}"
            )
            val errorObj = JSONObject().apply {
                put("code", -32001)
                put("message", "Unauthorized caller for silent headless mode")
            }
            val responseJson = JSONObject().apply {
                put("jsonrpc", "2.0")
                put("id", state.callId)
                put("error", errorObj)
            }.toString()
            onSendResult(responseJson)
            activity.finishAndRemoveTask()
            return
        }

        val window = activity.window
        window.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
        window.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        window.addFlags(
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
        )
        activity.setFinishOnTouchOutside(false)

        val invisibleView = View(activity).apply {
            layoutParams = ViewGroup.LayoutParams(1, 1)
            visibility = View.INVISIBLE
        }
        activity.setContentView(invisibleView)
        window?.setLayout(1, 1)
        window?.setGravity(Gravity.TOP or Gravity.START)

        activityScope.launch(Dispatchers.IO) {
            try {
                if (methodName == "query_local_ai" || (methodName.isEmpty() && promptText.isNotEmpty())) {
                    val bitmap = assistContextStore.decodeVisualBitmap(imageBase64, imageUri, downsample)
                    val resolved = getOverlayResolvedClient()
                    val response: GenerateContentResponse = generateOneShotWithPolicyFallback(
                        resolved,
                        promptText,
                        state.contextData,
                        bitmap
                    )
                    val text = response.candidates.firstOrNull()?.text ?: ""

                    val resultObj = JSONObject().apply {
                        put("status", "success")
                        put("prompt", promptText)
                        put("response", text)
                        put("vision", bitmap != null)
                        put("silent", true)
                        put("engine", "Gemini Nano (Mesh Silent Overlay)")
                    }
                    val responseJson = JSONObject().apply {
                        put("jsonrpc", "2.0")
                        put("id", state.callId)
                        put("result", resultObj)
                    }.toString()

                    onSendResult(responseJson)
                } else {
                    val errorObj = JSONObject().apply {
                        put("code", -32601)
                        put("message", "Method '$methodName' not supported in MeshOverlayActivity")
                    }
                    val responseJson = JSONObject().apply {
                        put("jsonrpc", "2.0")
                        put("id", state.callId)
                        put("error", errorObj)
                    }.toString()

                    onSendResult(responseJson)
                }
            } catch (e: Exception) {
                Log.e(TAG, "[SILENT INFERENCE ERROR] ${e.message}", e)
                val errorObj = JSONObject().apply {
                    put("code", -32603)
                    put("message", "Gemini Nano inference failed: ${e.message ?: "Unknown error"}")
                }
                val responseJson = JSONObject().apply {
                    put("jsonrpc", "2.0")
                    put("id", state.callId)
                    put("error", errorObj)
                }.toString()

                onSendResult(responseJson)
            } finally {
                withContext(Dispatchers.Main) {
                    activity.finishAndRemoveTask()
                }
            }
        }
    }

    // =========================================================================
    // MODE A: HEADLESS / ONE-SHOT RPC PILL
    // =========================================================================
    /** Builds and runs the Mode A non-focusable bottom progress pill for one-shot Mesh RPC inference. */
    fun setupHeadlessOneShotPill(
        methodName: String,
        promptText: String,
        imageBase64: String?,
        imageUri: String?,
        downsample: Boolean
    ) {
        val palette = state.palette
        val windowWidth = getOverlayWindowWidthPx()
        val (initialLeftInset, initialRightInset) = getInitialHorizontalSafeInsetsPx()
        val targetCardWidth = computeOverlayCardWidthPx(
            totalWidthPx = windowWidth,
            leftInsetPx = initialLeftInset,
            rightInsetPx = initialRightInset,
            minWidthDp = 280
        )

        val window = activity.window
        window.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
        window.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        window.addFlags(
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
        )
        activity.setFinishOnTouchOutside(false)

        val rootLayout = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            setPadding(
                initialLeftInset + dp(MeshOverlayActivity.OUTER_PADDING_HORIZONTAL_DP),
                0,
                initialRightInset + dp(MeshOverlayActivity.OUTER_PADDING_HORIZONTAL_DP),
                dp(MeshOverlayActivity.OUTER_PADDING_BOTTOM_DP)
            )
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }

        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(
                dp(MeshOverlayActivity.CARD_PADDING_HORIZONTAL_DP),
                dp(MeshOverlayActivity.CARD_PADDING_VERTICAL_DP),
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

        ViewCompat.setOnApplyWindowInsetsListener(rootLayout) { view, insets ->
            val safeInsets = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout()
            )
            rootLayout.setPadding(
                safeInsets.left + dp(MeshOverlayActivity.OUTER_PADDING_HORIZONTAL_DP),
                0,
                safeInsets.right + dp(MeshOverlayActivity.OUTER_PADDING_HORIZONTAL_DP),
                safeInsets.bottom + dp(MeshOverlayActivity.OUTER_PADDING_BOTTOM_DP)
            )
            val containerWidth = if (view.width > 0) view.width else getOverlayWindowWidthPx()
            val updatedCardWidth = computeOverlayCardWidthPx(
                totalWidthPx = containerWidth,
                leftInsetPx = safeInsets.left,
                rightInsetPx = safeInsets.right,
                minWidthDp = 280
            )
            val cardLp = card.layoutParams
            if (cardLp != null && cardLp.width != updatedCardWidth && updatedCardWidth > 0) {
                cardLp.width = updatedCardWidth
                card.layoutParams = cardLp
                card.requestLayout()
            }
            insets
        }

        val headerRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }

        val sparkleIcon = ImageView(activity).apply {
            setImageDrawable(
                M3VectorDrawable(
                    M3IconType.SPARKLE,
                    palette.accent,
                    dp(18)
                )
            )
            layoutParams = LinearLayout.LayoutParams(dp(18), dp(18)).apply {
                rightMargin = dp(8)
            }
        }
        headerRow.addView(sparkleIcon)

        val titleView = TextView(activity).apply {
            text = translations.tr("assistant_headless_title")
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setTextColor(palette.bodyText)
            isSingleLine = true
            ellipsize = TextUtils.TruncateAt.END
        }
        headerRow.addView(titleView)
        card.addView(headerRow)

        val statusView = TextView(activity).apply {
            text = translations.tr("assistant_status_processing")
            setTextSize(TypedValue.COMPLEX_UNIT_SP, MeshOverlayActivity.SUBTITLE_TEXT_SIZE_SP)
            setTextColor(palette.subtitle)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(4)
            }
        }
        card.addView(statusView)

        val progressBar = ProgressBar(activity, null, android.R.attr.progressBarStyleHorizontal).apply {
            isIndeterminate = true
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                dp(MeshOverlayActivity.PROGRESS_BAR_HEIGHT_DP)
            ).apply {
                topMargin = dp(10)
            }
            indeterminateDrawable?.setTint(palette.accent)
        }
        card.addView(progressBar)

        rootLayout.addView(card)
        activity.setContentView(rootLayout)
        ViewCompat.requestApplyInsets(rootLayout)

        window?.setLayout(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.WRAP_CONTENT
        )
        window?.setGravity(Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL)

        activityScope.launch(Dispatchers.IO) {
            try {
                if (methodName == "query_local_ai" || (methodName.isEmpty() && promptText.isNotEmpty())) {
                    val bitmap = assistContextStore.decodeVisualBitmap(imageBase64, imageUri, downsample)
                    Log.d(
                        TAG,
                        "[INFERENCE START] Prompt length: ${promptText.length} | Context length: ${state.contextData.length} | Vision: ${bitmap != null}"
                    )
                    val resolved = getOverlayResolvedClient()
                    val response: GenerateContentResponse = generateOneShotWithPolicyFallback(
                        resolved,
                        promptText,
                        state.contextData,
                        bitmap
                    )
                    val text = response.candidates.firstOrNull()?.text ?: ""
                    Log.d(TAG, "[INFERENCE COMPLETE] Generated ${text.length} chars")

                    val resultObj = JSONObject().apply {
                        put("status", "success")
                        put("prompt", promptText)
                        put("response", text)
                        put("vision", bitmap != null)
                        put("engine", "Gemini Nano (Mesh Overlay)")
                    }
                    val responseJson = JSONObject().apply {
                        put("jsonrpc", "2.0")
                        put("id", state.callId)
                        put("result", resultObj)
                    }.toString()

                    onSendResult(responseJson)
                } else {
                    Log.w(TAG, "[UNSUPPORTED METHOD] $methodName")
                    val errorObj = JSONObject().apply {
                        put("code", -32601)
                        put("message", "Method '$methodName' not supported in MeshOverlayActivity")
                    }
                    val responseJson = JSONObject().apply {
                        put("jsonrpc", "2.0")
                        put("id", state.callId)
                        put("error", errorObj)
                    }.toString()

                    onSendResult(responseJson)
                }
            } catch (e: Exception) {
                Log.e(TAG, "[INFERENCE ERROR] ${e.message}", e)
                val errorObj = JSONObject().apply {
                    put("code", -32603)
                    put("message", "Gemini Nano inference failed: ${e.message ?: "Unknown error"}")
                }
                val responseJson = JSONObject().apply {
                    put("jsonrpc", "2.0")
                    put("id", state.callId)
                    put("error", errorObj)
                }.toString()

                onSendResult(responseJson)
            } finally {
                withContext(Dispatchers.Main) {
                    activity.finishAndRemoveTask()
                }
            }
        }
    }
}
