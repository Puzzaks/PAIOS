package page.puzzak.geminilocal.overlay

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.BackgroundColorSpan
import android.text.style.ForegroundColorSpan
import android.text.style.RelativeSizeSpan
import android.text.style.StyleSpan
import android.text.style.TypefaceSpan
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.ViewGroup
import android.widget.HorizontalScrollView
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import java.util.Locale
import org.json.JSONObject
import page.puzzak.geminilocal.*

/**
 * View holder and mutable expand/collapse state for an AI response bubble (collapsible thought
 * disclosure, Markdown answer body, and per-bubble read-aloud button). Must be mutated on the main thread.
 */
data class AiBubbleViews(
    val bubbleId: Long,
    val cardContainer: LinearLayout,
    val thoughtContainer: LinearLayout,
    val thoughtTogglePill: TextView,
    val thoughtBodyView: TextView,
    val answerView: TextView,
    val readAloudRow: LinearLayout,
    val readAloudButton: ImageButton,
    val thinkingLabel: String,
    val thoughtProcessLabel: String,
    var completedText: String = "",
    var isThoughtExpanded: Boolean = true,
    var userToggledThought: Boolean = false,
    var isStillThinking: Boolean = true
) {
    fun updateThought(thoughtText: String, isStillThinking: Boolean) {
        if (thoughtText.isBlank()) return
        this.isStillThinking = isStillThinking
        thoughtContainer.visibility = View.VISIBLE
        thoughtBodyView.text = thoughtText.trim()
        val label = if (isStillThinking) "✦ $thinkingLabel" else "✦ $thoughtProcessLabel"
        val chevron = if (isThoughtExpanded) "▾" else "▸"
        thoughtTogglePill.text = "$label $chevron"
        thoughtBodyView.visibility = if (isThoughtExpanded) View.VISIBLE else View.GONE
    }

    fun collapseThoughtIfAuto() {
        isStillThinking = false
        if (!userToggledThought && isThoughtExpanded) {
            isThoughtExpanded = false
            thoughtBodyView.visibility = View.GONE
        }
        if (thoughtContainer.visibility == View.VISIBLE) {
            val chevron = if (isThoughtExpanded) "▾" else "▸"
            thoughtTogglePill.text = "✦ $thoughtProcessLabel $chevron"
        }
    }

    fun hideThought() {
        isStillThinking = false
        thoughtContainer.visibility = View.GONE
    }
}

/**
 * Renders Material 3 user/AI/thinking chat bubbles, native Markdown spans, and tool-chip styling/labels.
 */
class OverlayBubbleRenderer(
    private val activity: Activity,
    private val state: OverlayState,
    private val translations: OverlayTranslations,
    private val themeAndPrefs: OverlayThemeAndPrefs,
    private val getMessagesContainer: () -> LinearLayout?,
    private val onScrollToBottom: () -> Unit,
    private val onStyleReadAloudButton: (ImageButton, Boolean) -> Unit,
    private val onReadAloudButtonClicked: (AiBubbleViews, ImageButton) -> Unit
) {
    private var nextBubbleId = 1L

    private fun dp(value: Int): Int = themeAndPrefs.dp(value)

    /**
     * Appends a right-aligned Material 3 user bubble to the messages container (no "You:" label).
     * If [images] / [image] are present, places rounded thumbnail previews directly inside the bubble!
     */
    fun addUserMessageBubble(
        text: String,
        images: List<Bitmap> = emptyList(),
        image: Bitmap? = null
    ) {
        val container = getMessagesContainer() ?: return
        val palette = state.palette

        val screenWidth = activity.resources.displayMetrics.widthPixels
        val maxBubbleWidth = (screenWidth * 0.78f).toInt()

        val row = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(8)
            }
        }

        val bubbleCol = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.START
            setPadding(dp(12), dp(8), dp(12), dp(8))
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                val r = dp(18).toFloat()
                val tail = dp(4).toFloat()
                cornerRadii = floatArrayOf(r, r, r, r, tail, tail, r, r)
                setColor(palette.userBubbleBg)
            }
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }

        val allImages = if (images.isNotEmpty()) images else listOfNotNull(image)
        if (allImages.isNotEmpty()) {
            if (allImages.size == 1) {
                val imgView = ImageView(activity).apply {
                    scaleType = ImageView.ScaleType.CENTER_CROP
                    clipToOutline = true
                    background = GradientDrawable().apply {
                        shape = GradientDrawable.RECTANGLE
                        cornerRadius = dp(10).toFloat()
                    }
                    setImageBitmap(allImages.first())
                    layoutParams = LinearLayout.LayoutParams(
                        if (text.isNotBlank()) ViewGroup.LayoutParams.MATCH_PARENT else dp(180),
                        dp(130)
                    ).apply {
                        if (text.isNotBlank()) {
                            bottomMargin = dp(8)
                        }
                    }
                }
                bubbleCol.addView(imgView)
            } else {
                val imgRow = HorizontalScrollView(activity).apply {
                    overScrollMode = View.OVER_SCROLL_NEVER
                    isHorizontalScrollBarEnabled = false
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT
                    ).apply {
                        if (text.isNotBlank()) {
                            bottomMargin = dp(8)
                        }
                    }
                }
                val imgList = LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                }
                for (bmp in allImages) {
                    val iv = ImageView(activity).apply {
                        scaleType = ImageView.ScaleType.CENTER_CROP
                        clipToOutline = true
                        background = GradientDrawable().apply {
                            shape = GradientDrawable.RECTANGLE
                            cornerRadius = dp(8).toFloat()
                        }
                        setImageBitmap(bmp)
                        layoutParams = LinearLayout.LayoutParams(dp(72), dp(72)).apply {
                            rightMargin = dp(6)
                        }
                    }
                    imgList.addView(iv)
                }
                imgRow.addView(imgList)
                bubbleCol.addView(imgRow)
            }
        }

        if (text.isNotBlank()) {
            val bubbleText = TextView(activity).apply {
                this.text = text
                maxWidth = maxBubbleWidth
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                setTextColor(palette.userBubbleText)
                setLineSpacing(0f, 1.2f)
                setTextIsSelectable(true)
            }
            bubbleCol.addView(bubbleText)
        }

        row.addView(bubbleCol)
        container.addView(row)
        onScrollToBottom()
    }

    /** Appends an AI response bubble with collapsible thinking disclosure and read-aloud controls. */
    fun addAiThinkingBubble(initialStatus: String): AiBubbleViews {
        val bubbleId = nextBubbleId++
        val thinkingLabel = translations.trWithFallback("thinking_in_progress", "Thinking…")
        val thoughtProcessLabel = translations.trWithFallback("thought_process", "Thought process")
        val container = getMessagesContainer()
        if (container == null) {
            return AiBubbleViews(
                bubbleId = bubbleId,
                cardContainer = LinearLayout(activity),
                thoughtContainer = LinearLayout(activity),
                thoughtTogglePill = TextView(activity),
                thoughtBodyView = TextView(activity),
                answerView = TextView(activity),
                readAloudRow = LinearLayout(activity),
                readAloudButton = ImageButton(activity),
                thinkingLabel = thinkingLabel,
                thoughtProcessLabel = thoughtProcessLabel
            )
        }

        val palette = state.palette
        val screenWidth = activity.resources.displayMetrics.widthPixels
        val maxBubbleWidth = (screenWidth * 0.88f).toInt()
        val innerMaxWidth = (maxBubbleWidth - dp(28)).coerceAtLeast(dp(120))

        val row = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.START
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(8)
            }
        }

        val cardContainer = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), dp(9), dp(14), dp(9))
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                val r = dp(18).toFloat()
                val tail = dp(4).toFloat()
                cornerRadii = floatArrayOf(r, r, r, r, r, r, tail, tail)
                setColor(palette.aiBubbleBg)
                setStroke(dp(1), palette.aiBubbleBorder)
            }
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }

        val thoughtContainer = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                bottomMargin = dp(6)
            }
        }

        val thoughtTogglePill = TextView(activity).apply {
            text = "✦ $thinkingLabel ▾"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(palette.subtitle)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setPadding(dp(9), dp(3), dp(9), dp(3))
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(10).toFloat()
                setColor(palette.chipBg)
                setStroke(dp(1), palette.cardBorder)
            }
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }

        val thoughtBodyView = TextView(activity).apply {
            maxWidth = innerMaxWidth
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(palette.subtitle)
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.ITALIC)
            setLineSpacing(0f, 1.2f)
            setPadding(dp(4), dp(4), dp(4), dp(2))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }

        thoughtContainer.addView(thoughtTogglePill)
        thoughtContainer.addView(thoughtBodyView)

        val answerView = TextView(activity).apply {
            text = formatMarkdownToSpannable(initialStatus)
            maxWidth = innerMaxWidth
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTextColor(palette.bodyText)
            setLineSpacing(0f, 1.25f)
            setTextIsSelectable(true)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }

        val readAloudRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END or Gravity.CENTER_VERTICAL
            visibility = View.GONE
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(6)
                gravity = Gravity.END
            }
        }

        val readAloudBtn = ImageButton(activity).apply {
            scaleType = ImageView.ScaleType.CENTER
            layoutParams = LinearLayout.LayoutParams(dp(30), dp(30))
        }
        onStyleReadAloudButton(readAloudBtn, false)
        readAloudRow.addView(readAloudBtn)

        val bubbleViews = AiBubbleViews(
            bubbleId = bubbleId,
            cardContainer = cardContainer,
            thoughtContainer = thoughtContainer,
            thoughtTogglePill = thoughtTogglePill,
            thoughtBodyView = thoughtBodyView,
            answerView = answerView,
            readAloudRow = readAloudRow,
            readAloudButton = readAloudBtn,
            thinkingLabel = thinkingLabel,
            thoughtProcessLabel = thoughtProcessLabel
        )

        readAloudBtn.setOnClickListener {
            it.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
            onReadAloudButtonClicked(bubbleViews, readAloudBtn)
        }

        thoughtTogglePill.setOnClickListener {
            bubbleViews.userToggledThought = true
            bubbleViews.isThoughtExpanded = !bubbleViews.isThoughtExpanded
            thoughtBodyView.visibility = if (bubbleViews.isThoughtExpanded) View.VISIBLE else View.GONE
            val baseLabel = if (bubbleViews.isStillThinking) {
                "✦ ${bubbleViews.thinkingLabel}"
            } else {
                "✦ ${bubbleViews.thoughtProcessLabel}"
            }
            thoughtTogglePill.text = "$baseLabel ${if (bubbleViews.isThoughtExpanded) "▾" else "▸"}"
        }

        cardContainer.addView(thoughtContainer)
        cardContainer.addView(answerView)
        cardContainer.addView(readAloudRow)
        row.addView(cardContainer)
        container.addView(row)
        onScrollToBottom()
        return bubbleViews
    }

    /**
     * Appends a left-aligned Material 3 AI response bubble to the messages container (no "PAIOS:" label)
     * and returns its [TextView] so streaming tokens can update it with live markdown spans.
     */
    fun addAiMessageBubble(initialStatus: String): TextView {
        val container = getMessagesContainer() ?: return TextView(activity)
        val palette = state.palette

        val screenWidth = activity.resources.displayMetrics.widthPixels
        val maxBubbleWidth = (screenWidth * 0.88f).toInt()

        val row = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.START
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(8)
            }
        }

        val bubble = TextView(activity).apply {
            text = formatMarkdownToSpannable(initialStatus)
            maxWidth = maxBubbleWidth
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTextColor(palette.bodyText)
            setLineSpacing(0f, 1.25f)
            setTextIsSelectable(true)
            setPadding(dp(14), dp(9), dp(14), dp(9))
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                val r = dp(18).toFloat()
                val tail = dp(4).toFloat()
                cornerRadii = floatArrayOf(r, r, r, r, r, r, tail, tail)
                setColor(palette.aiBubbleBg)
                setStroke(dp(1), palette.aiBubbleBorder)
            }
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }

        row.addView(bubble)
        container.addView(row)
        onScrollToBottom()
        return bubble
    }

    /** Resets a bubble previously styled as a tool-call chip back to standard AI response styling. */
    fun restoreAiBubbleStyle(bubbleViews: AiBubbleViews) {
        val palette = state.palette
        bubbleViews.hideThought()
        bubbleViews.cardContainer.setPadding(dp(14), dp(9), dp(14), dp(9))
        bubbleViews.cardContainer.background = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            val r = dp(18).toFloat()
            val tail = dp(4).toFloat()
            cornerRadii = floatArrayOf(r, r, r, r, r, r, tail, tail)
            setColor(palette.aiBubbleBg)
            setStroke(dp(1), palette.aiBubbleBorder)
        }
        bubbleViews.answerView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
        bubbleViews.answerView.setTextColor(palette.bodyText)
        bubbleViews.answerView.background = null
        bubbleViews.answerView.setPadding(0, 0, 0, 0)
        bubbleViews.answerView.text = formatMarkdownToSpannable(translations.tr("assistant_thinking"))
    }

    /**
     * Converts Markdown (`**bold**`, `*italic*`, `` `code` ``, `# headings`, and `* ` / `- ` bullets)
     * into native Android [SpannableStringBuilder] styling with zero raw `**` asterisks.
     */
    fun formatMarkdownToSpannable(raw: String): CharSequence {
        val trimmed = raw.trimEnd()
        if (trimmed.isEmpty()) return ""
        val palette = state.palette

        // 1. Normalize line-level bullets and headings
        val normalizedLines = trimmed.lines().map { line ->
            val trimmedStart = line.trimStart()
            when {
                trimmedStart.startsWith("### ") -> "**" + trimmedStart.removePrefix("### ").trim() + "**"
                trimmedStart.startsWith("## ") -> "**" + trimmedStart.removePrefix("## ").trim() + "**"
                trimmedStart.startsWith("# ") -> "**" + trimmedStart.removePrefix("# ").trim() + "**"
                trimmedStart.startsWith("* ") -> "  • " + trimmedStart.removePrefix("* ")
                trimmedStart.startsWith("- ") -> "  • " + trimmedStart.removePrefix("- ")
                else -> line
            }
        }.joinToString("\n")

        val builder = SpannableStringBuilder()
        var i = 0
        val n = normalizedLines.length

        while (i < n) {
            // Bold: **text**
            if (i + 1 < n && normalizedLines[i] == '*' && normalizedLines[i + 1] == '*') {
                val closeIdx = normalizedLines.indexOf("**", i + 2)
                if (closeIdx != -1) {
                    val content = normalizedLines.substring(i + 2, closeIdx)
                    val start = builder.length
                    builder.append(content)
                    builder.setSpan(
                        StyleSpan(Typeface.BOLD),
                        start,
                        builder.length,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                    )
                    builder.setSpan(
                        ForegroundColorSpan(Color.WHITE),
                        start,
                        builder.length,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                    )
                    i = closeIdx + 2
                    continue
                }
            }

            // Inline code: `code`
            if (normalizedLines[i] == '`') {
                val closeIdx = normalizedLines.indexOf('`', i + 1)
                if (closeIdx != -1 && closeIdx > i + 1) {
                    val content = normalizedLines.substring(i + 1, closeIdx)
                    val start = builder.length
                    builder.append("\u00A0$content\u00A0")
                    builder.setSpan(
                        TypefaceSpan("monospace"),
                        start,
                        builder.length,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                    )
                    builder.setSpan(
                        BackgroundColorSpan(palette.chipBg),
                        start,
                        builder.length,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                    )
                    builder.setSpan(
                        ForegroundColorSpan(palette.accent),
                        start,
                        builder.length,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                    )
                    builder.setSpan(
                        RelativeSizeSpan(0.92f),
                        start,
                        builder.length,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                    )
                    i = closeIdx + 1
                    continue
                }
            }

            // Italic: *text* (single asterisk not followed by space)
            if (normalizedLines[i] == '*' && i + 1 < n && normalizedLines[i + 1] != ' ' && normalizedLines[i + 1] != '*') {
                val closeIdx = normalizedLines.indexOf('*', i + 1)
                if (closeIdx != -1 && closeIdx > i + 1 && !normalizedLines.substring(i + 1, closeIdx).contains('\n')) {
                    val content = normalizedLines.substring(i + 1, closeIdx)
                    val start = builder.length
                    builder.append(content)
                    builder.setSpan(
                        StyleSpan(Typeface.ITALIC),
                        start,
                        builder.length,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                    )
                    i = closeIdx + 1
                    continue
                }
            }

            builder.append(normalizedLines[i])
            i++
        }

        return builder
    }

    /** Restyles an AI bubble's answer view into a compact tool-execution status chip, hiding sibling views. */
    fun applyToolChipStyle(view: TextView, description: String) {
        val palette = state.palette
        val parentCard = view.parent as? LinearLayout
        if (parentCard != null && parentCard.childCount > 1) {
            for (i in 0 until parentCard.childCount) {
                val child = parentCard.getChildAt(i)
                if (child !== view) {
                    child.visibility = View.GONE
                }
            }
            parentCard.background = null
            parentCard.setPadding(0, 0, 0, 0)
        }
        view.text = formatMarkdownToSpannable("🔧  *$description*")
        view.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        view.setTextColor(palette.subtitle)
        view.background = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(12).toFloat()
            setColor(palette.chipBg)
            setStroke(dp(1), palette.cardBorder)
        }
        view.setPadding(dp(12), dp(6), dp(12), dp(6))
    }

    private fun extractPartialToolField(streamedText: String, fieldName: String): String {
        val regex = Regex("""["']$fieldName["']\s*:\s*["']((?:\\.|[^"'\\\r\n])*)["']""")
        val match = regex.find(streamedText) ?: return ""
        return match.groupValues[1]
            .replace("\\_", "_")
            .replace("\\\"", "\"")
            .trim()
    }

    private fun isVerboseToolDescription(description: String): Boolean {
        val trimmed = description.trim()
        if (trimmed.isEmpty() || trimmed.length > 44) return true
        val lower = trimmed.lowercase(Locale.ROOT)
        return lower.startsWith("returns ") ||
            lower.startsWith("checks whether ") ||
            lower.startsWith("provides ") ||
            lower.startsWith("retrieves ") ||
            lower.startsWith("lists ") ||
            lower.startsWith("searches official ")
    }

    /** Maps raw snake_case/camelCase tool identifiers into concise localized present-participle chip labels. */
    fun humanizeToolName(toolName: String, appName: String = ""): String {
        val trimmed = toolName.trim()
        if (trimmed.isEmpty()) return translations.tr("tool_selecting")
        val lower = trimmed.lowercase(Locale.ROOT)
        when (lower) {
            InternalToolsHelper.TOOL_INSPECT_SCREEN ->
                return translations.trWithFallback("tool_inspecting_screen", "Inspecting screen")
            "query_aicore_documentation", "about_paios", "paios_info", "get_paios_info" ->
                return translations.trWithFallback("tool_searching_docs", "Searching documentation")
            "get_battery_status" ->
                return translations.trWithFallback("tool_checking_battery", "Checking battery status")
            "wikipedia_summary" ->
                return translations.trWithFallback("tool_searching_wikipedia", "Searching Wikipedia")
            "wikipedia_details" ->
                return translations.trWithFallback("tool_reading_wikipedia", "Reading Wikipedia")
            "duckduckgo_search" ->
                return translations.trWithFallback("tool_searching_duckduckgo", "Searching DuckDuckGo")
            "weather_forecast" ->
                return translations.trWithFallback("tool_checking_weather", "Checking weather")
        }

        val normalized = trimmed
            .replace(Regex("([a-z0-9])([A-Z])"), "$1_$2")
            .lowercase(Locale.ROOT)
        val rawTokens = normalized.split(Regex("[_\\-.:/\\s]+")).filter { it.isNotEmpty() }.toMutableList()
        val appSlug = appName.trim().lowercase(Locale.ROOT).substringAfterLast('.')
        val prefixes = mutableSetOf("alerts", "demo", "ptk", "paios", "geminilocal", "ggscanus", "binotool", "the2k48", "m3x", "mesh", "app")
        if (appSlug.isNotEmpty()) prefixes.add(appSlug)
        while (rawTokens.size > 1 && prefixes.contains(rawTokens.first())) {
            rawTokens.removeAt(0)
        }
        if (rawTokens.isEmpty()) return translations.tr("tool_selecting")

        val verbMap = mapOf(
            "get" to "Checking",
            "check" to "Checking",
            "fetch" to "Fetching",
            "read" to "Reading",
            "list" to "Listing",
            "search" to "Searching",
            "query" to "Searching",
            "find" to "Finding",
            "run" to "Running",
            "exec" to "Running",
            "execute" to "Running",
            "create" to "Creating",
            "add" to "Adding",
            "update" to "Updating",
            "set" to "Setting",
            "delete" to "Deleting",
            "remove" to "Removing",
            "sync" to "Syncing",
            "refresh" to "Refreshing",
            "open" to "Opening",
            "launch" to "Opening",
            "toggle" to "Toggling",
            "analyze" to "Analyzing",
            "inspect" to "Inspecting",
            "ping" to "Pinging",
            "send" to "Sending"
        )
        val first = rawTokens.first()
        val mappedVerb = verbMap[first]
        return if (mappedVerb != null) {
            val rest = rawTokens.drop(1).take(3)
            when {
                rest.isEmpty() -> when (first) {
                    "ping" -> "Pinging service"
                    else -> "$mappedVerb status"
                }
                first == "list" && rest.size == 1 && rest[0] in setOf("active", "all", "open", "recent", "pending", "enabled", "installed", "available") ->
                    "$mappedVerb ${rest[0]} items"
                else -> "$mappedVerb ${rest.joinToString(" ")}"
            }
        } else {
            val words = rawTokens.take(4)
            words.first().replaceFirstChar { it.titlecase(Locale.ROOT) } +
                if (words.size > 1) " " + words.drop(1).joinToString(" ") else ""
        }
    }

    /** Derives a short status-chip label from a parsed tool call or partially streamed tool JSON text. */
    fun formatToolChipLabel(toolCall: JSONObject?, streamedText: String): String {
        val rawDesc = toolCall?.optString("description")?.trim().orEmpty()
            .ifEmpty { extractPartialToolField(streamedText, "description") }
        if (!isVerboseToolDescription(rawDesc)) return rawDesc

        val toolName = toolCall?.optString("tool")?.trim().orEmpty()
            .ifEmpty { toolCall?.optString("name")?.trim().orEmpty() }
            .ifEmpty { toolCall?.optString("method")?.trim().orEmpty() }
            .ifEmpty { extractPartialToolField(streamedText, "tool") }
            .ifEmpty { extractPartialToolField(streamedText, "name") }
            .ifEmpty { extractPartialToolField(streamedText, "method") }
        val appName = toolCall?.optString("app")?.trim().orEmpty()
            .ifEmpty { extractPartialToolField(streamedText, "app") }

        return if (toolName.isNotEmpty()) {
            humanizeToolName(toolName, appName)
        } else {
            translations.tr("tool_selecting")
        }
    }
}
