package page.puzzak.geminilocal.overlay

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.graphics.drawable.GradientDrawable
import android.speech.SpeechRecognizer
import android.util.Log
import android.view.View
import android.widget.EditText
import android.widget.ImageButton
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import java.util.Locale
import page.puzzak.geminilocal.*

/**
 * Manages Speech-to-Text (STT) recognition, streaming Text-to-Speech (TTS), and read-aloud
 * button state (strictly gated on `page.puzzak.speech` via [PaiosSpeechBridge]).
 */
class OverlaySpeechController(
    private val activity: Activity,
    private val state: OverlayState,
    private val translations: OverlayTranslations,
    private val themeAndPrefs: OverlayThemeAndPrefs,
    private val getMicButton: () -> ImageButton?,
    private val getPromptInput: () -> EditText?,
    private val onSetPromptInputProgrammatically: (String) -> Unit,
    private val onHideSoftKeyboard: () -> Unit,
    private val onStartInteractiveStreaming: (String, Boolean) -> Unit
) {
    companion object {
        private const val TAG = "MeshOverlayActivity"
    }

    var isSpeechAvailable = false
    var isListeningForVoice = false
    var currentTurnIsVoice = false
    var userSwitchedToTextMode = false
    var isProgrammaticInputUpdate = false
    var isOverlaySpeaking = false
    var activeSpeakingBubbleId = -1L
    var activeSpeakingButton: ImageButton? = null

    private var streamingTtsTurnId = -1L
    private var streamingTtsBubbleId = -1L
    private var streamingTtsSpokenOffset = 0
    private var streamingTtsHasSpokenFirstChunk = false
    private var streamingTtsMutedForTurn = false

    private fun dp(value: Int): Int = themeAndPrefs.dp(value)

    private val overlaySpeechListener = object : PaiosSpeechBridge.SpeechListener {
        override fun onReady() {
            activity.runOnUiThread {
                if (state.isDismissing || activity.isFinishing || userSwitchedToTextMode) return@runOnUiThread
                isListeningForVoice = true
                updateVoiceListeningUi()
            }
        }

        override fun onPartialResult(text: String) {
            activity.runOnUiThread {
                if (!isListeningForVoice || state.isDismissing || activity.isFinishing || userSwitchedToTextMode) return@runOnUiThread
                val trimmed = text.trim()
                if (trimmed.isNotEmpty()) {
                    onSetPromptInputProgrammatically(trimmed)
                }
            }
        }

        override fun onFinalResult(text: String, results: List<String>) {
            activity.runOnUiThread {
                val wasListening = isListeningForVoice
                isListeningForVoice = false
                updateVoiceListeningUi()
                if (!wasListening || state.isDismissing || activity.isFinishing || userSwitchedToTextMode) return@runOnUiThread

                val finalPrompt = text.trim()
                if (finalPrompt.isNotEmpty()) {
                    onSetPromptInputProgrammatically("")
                    currentTurnIsVoice = true
                    onStartInteractiveStreaming(finalPrompt, true)
                }
            }
        }

        override fun onEndOfSpeech() {
            // Wait for onFinalResult or onError before updating UI
        }

        override fun onError(code: Int, message: String) {
            activity.runOnUiThread {
                isListeningForVoice = false
                updateVoiceListeningUi()
                if (code != SpeechRecognizer.ERROR_NO_MATCH &&
                    code != SpeechRecognizer.ERROR_SPEECH_TIMEOUT &&
                    code != SpeechRecognizer.ERROR_CLIENT &&
                    !state.isDismissing &&
                    !activity.isFinishing
                ) {
                    Log.w(TAG, "[VOICE STT] Error $code: $message")
                }
            }
        }
    }

    fun onRecordAudioPermissionResult(granted: Boolean) {
        state.isRequestingMicPermission = false
        if (granted && isSpeechAvailable && !state.isDismissing && !activity.isFinishing) {
            userSwitchedToTextMode = false
            currentTurnIsVoice = true
            startOverlayVoiceListening(autoStarted = false)
        }
    }

    fun updateVoiceListeningUi() {
        val palette = state.palette
        val micBtn = getMicButton()
        val edit = getPromptInput()
        if (micBtn != null) {
            if (!isSpeechAvailable) {
                micBtn.visibility = View.GONE
            } else {
                micBtn.visibility = View.VISIBLE
                if (isListeningForVoice) {
                    micBtn.contentDescription = translations.trWithFallback("voice_listening", "Listening...")
                    micBtn.setImageDrawable(
                        M3VectorDrawable(
                            M3IconType.STOP,
                            palette.onAccent,
                            dp(18)
                        )
                    )
                    micBtn.background = GradientDrawable().apply {
                        shape = GradientDrawable.OVAL
                        setColor(palette.accent)
                    }
                } else {
                    micBtn.contentDescription = translations.trWithFallback("voice_input", "Voice input")
                    micBtn.setImageDrawable(
                        M3VectorDrawable(
                            M3IconType.MIC,
                            palette.accent,
                            dp(20)
                        )
                    )
                    micBtn.background = GradientDrawable().apply {
                        shape = GradientDrawable.OVAL
                        setColor(palette.chipBg)
                        setStroke(dp(1), palette.cardBorder)
                    }
                }
            }
        }
        if (edit != null) {
            edit.hint = if (isListeningForVoice && isSpeechAvailable) {
                translations.trWithFallback("voice_listening", "Listening...")
            } else {
                translations.tr("assistant_hint")
            }
            edit.background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(22).toFloat()
                setColor(palette.surfaceContainer)
                setStroke(
                    dp(if (isListeningForVoice && isSpeechAvailable) 2 else 1),
                    if (isListeningForVoice && isSpeechAvailable) palette.accent else palette.cardBorder
                )
            }
        }
    }

    fun onUserEnteredTextMode() {
        userSwitchedToTextMode = true
        currentTurnIsVoice = false
        if (isListeningForVoice) {
            cancelOverlayVoiceListening()
        }
    }

    fun startOverlayVoiceListening(autoStarted: Boolean) {
        if (!isSpeechAvailable || state.isDismissing || activity.isFinishing) return
        val hasMicPerm = ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasMicPerm) {
            if (!autoStarted) {
                state.isRequestingMicPermission = true
                ActivityCompat.requestPermissions(
                    activity,
                    arrayOf(Manifest.permission.RECORD_AUDIO),
                    MeshOverlayActivity.REQUEST_CODE_RECORD_AUDIO
                )
            }
            return
        }
        if (isOverlaySpeaking) {
            stopOverlayTts()
        }
        onHideSoftKeyboard()
        userSwitchedToTextMode = false
        currentTurnIsVoice = true
        isListeningForVoice = true
        updateVoiceListeningUi()
        PaiosSpeechBridge.startListening(
            context = activity,
            listener = overlaySpeechListener
        )
    }

    fun cancelOverlayVoiceListening() {
        isListeningForVoice = false
        PaiosSpeechBridge.cancelListening()
        updateVoiceListeningUi()
    }

    fun styleReadAloudButton(button: ImageButton, isSpeaking: Boolean) {
        val palette = state.palette
        if (isSpeaking) {
            button.contentDescription = translations.trWithFallback("voice_stop_speaking", "Stop speaking")
            button.setImageDrawable(
                M3VectorDrawable(
                    M3IconType.STOP,
                    palette.onAccent,
                    dp(13)
                )
            )
            button.background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(palette.accent)
            }
        } else {
            button.contentDescription = translations.trWithFallback("voice_read_aloud", "Read aloud")
            button.setImageDrawable(
                M3VectorDrawable(
                    M3IconType.SPEAKER,
                    palette.subtitle,
                    dp(14)
                )
            )
            button.background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(palette.chipBg)
                setStroke(dp(1), palette.cardBorder)
            }
        }
    }

    fun onReadAloudButtonClicked(bubbleViews: AiBubbleViews, button: ImageButton) {
        if (!isSpeechAvailable) return
        if (isOverlaySpeaking && activeSpeakingBubbleId == bubbleViews.bubbleId) {
            stopOverlayTts()
        } else if (bubbleViews.completedText.isNotBlank()) {
            speakOverlayResponse(bubbleViews.bubbleId, button, bubbleViews.completedText)
        }
    }

    fun resetStreamingTtsForTurn(
        turnId: Long,
        bubbleViews: AiBubbleViews,
        enabled: Boolean
    ) {
        streamingTtsTurnId = if (enabled) turnId else -1L
        streamingTtsBubbleId = if (enabled) bubbleViews.bubbleId else -1L
        streamingTtsSpokenOffset = 0
        streamingTtsHasSpokenFirstChunk = false
        streamingTtsMutedForTurn = false
    }

    private fun looksLikeToolCallOrThoughtForTts(text: String): Boolean {
        val trimmed = text.trimStart()
        if (trimmed.isEmpty()) return true
        val lowerTrimmed = trimmed.lowercase(Locale.ROOT)
        if (trimmed.startsWith("{") ||
            lowerTrimmed.startsWith("```json") ||
            lowerTrimmed.startsWith("<ctrl") ||
            lowerTrimmed.startsWith("<thought") ||
            lowerTrimmed.startsWith("<think") ||
            lowerTrimmed.startsWith("<|channel>thought") ||
            (trimmed.startsWith("`") && trimmed.length < 4) ||
            (trimmed.startsWith("<") && !trimmed.contains(">"))
        ) {
            return true
        }
        val lowerText = text.lowercase(Locale.ROOT)
        if ((lowerText.contains("<thought") && !lowerText.contains("</thought>")) ||
            (lowerText.contains("<think") && !lowerText.contains("</think>")) ||
            (lowerText.contains("<|channel>thought") && !lowerText.contains("<channel|>"))
        ) {
            return true
        }
        return PaiosModelHelper.looksLikeIncompleteToolCall(text) ||
            PaiosModelHelper.extractToolCallJson(text, allowTruncatedRepair = false) != null
    }

    private fun markBubbleSpeakingUi(bubbleViews: AiBubbleViews) {
        activeSpeakingButton?.let { prevBtn ->
            if (prevBtn !== bubbleViews.readAloudButton) {
                styleReadAloudButton(prevBtn, isSpeaking = false)
            }
        }
        isOverlaySpeaking = true
        activeSpeakingBubbleId = bubbleViews.bubbleId
        activeSpeakingButton = bubbleViews.readAloudButton
        bubbleViews.readAloudRow.visibility = View.VISIBLE
        styleReadAloudButton(bubbleViews.readAloudButton, isSpeaking = true)
    }

    fun feedOverlayStreamingTts(
        turnId: Long,
        bubbleViews: AiBubbleViews,
        cleanDisplayText: String
    ) {
        if (!isSpeechAvailable || state.isDismissing || activity.isFinishing) return
        if (state.overlayTurnSequence != turnId ||
            streamingTtsTurnId != turnId ||
            streamingTtsBubbleId != bubbleViews.bubbleId ||
            streamingTtsMutedForTurn
        ) {
            return
        }
        if (looksLikeToolCallOrThoughtForTts(cleanDisplayText)) return
        if (streamingTtsSpokenOffset > cleanDisplayText.length) {
            streamingTtsSpokenOffset = cleanDisplayText.length
        }

        while (streamingTtsSpokenOffset < cleanDisplayText.length) {
            val next = PaiosSpeechBridge.extractStreamingTtsChunk(
                fullText = cleanDisplayText,
                spokenOffset = streamingTtsSpokenOffset,
                minCleanChars = 24
            ) ?: break
            val (chunk, nextOffset) = next
            streamingTtsSpokenOffset = nextOffset
            val queueMode = if (streamingTtsHasSpokenFirstChunk) "add" else "flush"
            streamingTtsHasSpokenFirstChunk = true
            markBubbleSpeakingUi(bubbleViews)
            PaiosSpeechBridge.speakText(activity, chunk, queueMode = queueMode)
        }
    }

    fun flushOverlayStreamingTtsFinal(
        turnId: Long,
        bubbleViews: AiBubbleViews,
        finalText: String
    ) {
        if (!isSpeechAvailable || state.isDismissing || activity.isFinishing) return
        if (state.overlayTurnSequence != turnId ||
            streamingTtsTurnId != turnId ||
            streamingTtsBubbleId != bubbleViews.bubbleId ||
            streamingTtsMutedForTurn
        ) {
            return
        }
        if (finalText.isBlank() || looksLikeToolCallOrThoughtForTts(finalText)) return
        if (streamingTtsSpokenOffset > finalText.length) {
            streamingTtsSpokenOffset = if (streamingTtsHasSpokenFirstChunk) finalText.length else 0
        }
        val remaining = finalText.substring(streamingTtsSpokenOffset)
        streamingTtsSpokenOffset = finalText.length
        val cleanTail = PaiosSpeechBridge.sanitizeTextForSpeech(remaining)
        if (cleanTail.isEmpty()) return

        val queueMode = if (streamingTtsHasSpokenFirstChunk) "add" else "flush"
        streamingTtsHasSpokenFirstChunk = true
        markBubbleSpeakingUi(bubbleViews)
        PaiosSpeechBridge.speakText(activity, cleanTail, queueMode = queueMode)
    }

    fun speakOverlayResponse(bubbleId: Long, button: ImageButton, rawMarkdown: String) {
        if (!isSpeechAvailable || state.isDismissing || activity.isFinishing) return
        val sanitized = PaiosSpeechBridge.sanitizeTextForSpeech(rawMarkdown)
        if (sanitized.isBlank()) return

        if (isListeningForVoice) {
            cancelOverlayVoiceListening()
        }
        activeSpeakingButton?.let { prevBtn ->
            if (prevBtn !== button) {
                styleReadAloudButton(prevBtn, isSpeaking = false)
            }
        }
        isOverlaySpeaking = true
        activeSpeakingBubbleId = bubbleId
        activeSpeakingButton = button
        styleReadAloudButton(button, isSpeaking = true)
        PaiosSpeechBridge.speakText(activity, sanitized, queueMode = "flush")
    }

    fun stopOverlayTts() {
        streamingTtsMutedForTurn = true
        val wasSpeaking = isOverlaySpeaking
        isOverlaySpeaking = false
        activeSpeakingBubbleId = -1L
        activeSpeakingButton?.let { btn ->
            styleReadAloudButton(btn, isSpeaking = false)
        }
        activeSpeakingButton = null
        if (wasSpeaking && isSpeechAvailable) {
            PaiosSpeechBridge.stopSpeakingAsync(activity)
        }
    }

    fun teardownOverlaySpeech() {
        val wasListening = isListeningForVoice
        isListeningForVoice = false
        if (wasListening) {
            PaiosSpeechBridge.cancelListening()
        }
        PaiosSpeechBridge.destroy(overlaySpeechListener)
        stopOverlayTts()
        updateVoiceListeningUi()
    }

    fun bindCompletedBubbleSpeech(
        bubbleViews: AiBubbleViews,
        responseText: String,
        autoSpeak: Boolean,
        turnId: Long = state.overlayTurnSequence
    ) {
        bubbleViews.completedText = responseText
        if (!isSpeechAvailable || responseText.isBlank()) {
            bubbleViews.readAloudRow.visibility = View.GONE
            return
        }
        val sanitized = PaiosSpeechBridge.sanitizeTextForSpeech(responseText)
        if (sanitized.isBlank()) {
            bubbleViews.readAloudRow.visibility = View.GONE
            return
        }
        bubbleViews.readAloudRow.visibility = View.VISIBLE
        styleReadAloudButton(
            bubbleViews.readAloudButton,
            isSpeaking = isOverlaySpeaking && activeSpeakingBubbleId == bubbleViews.bubbleId
        )
        if (autoSpeak && !state.isDismissing && !activity.isFinishing) {
            if (streamingTtsTurnId == turnId && streamingTtsBubbleId == bubbleViews.bubbleId) {
                flushOverlayStreamingTtsFinal(turnId, bubbleViews, responseText)
            } else if (!streamingTtsMutedForTurn) {
                speakOverlayResponse(bubbleViews.bubbleId, bubbleViews.readAloudButton, responseText)
            }
        }
    }
}
