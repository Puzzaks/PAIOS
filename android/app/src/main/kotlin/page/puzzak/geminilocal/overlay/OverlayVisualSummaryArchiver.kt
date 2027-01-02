package page.puzzak.geminilocal.overlay

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import page.puzzak.geminilocal.*

/**
 * Handles post-turn visual memory summarization, pending session archival into Flutter/SharedPrefs,
 * JSON-RPC result delivery, and clean interactive session teardown.
 */
class OverlayVisualSummaryArchiver(
    private val activity: Activity,
    private val activityScope: CoroutineScope,
    private val state: OverlayState,
    private val assistContextStore: OverlayAssistContextStore,
    private val speechController: OverlaySpeechController,
    private val onCancelSheetAnimator: () -> Unit,
    private val onUpdateSendButtonUi: (Boolean) -> Unit,
    private val onCloseCachedClient: () -> Unit,
    private val runOneShotModelCall: suspend (
        promptPrefixText: String,
        userText: String,
        bitmap: Bitmap?,
        maxTokens: Int,
        temperatureValue: Float,
        shouldYield: (() -> Boolean)?
    ) -> String,
    private val onClearActiveInstanceRef: () -> Unit
) {
    companion object {
        private const val TAG = "MeshOverlayActivity"
    }

    /** Generates a concise factual memory note for an attached image on [Dispatchers.IO] after the turn completes. */
    fun schedulePostTurnVisualSummary(
        bitmap: Bitmap,
        userPrompt: String,
        assistantReply: String,
        turnId: Long
    ) {
        state.visualSummaryJob?.cancel()
        state.visualSummaryJob = activityScope.launch(Dispatchers.IO) {
            if (state.overlayTurnSequence != turnId || state.isDismissing) return@launch
            val summary = runOneShotModelCall(
                "Summarize the attached image factually in 1-2 concise sentences for future conversation memory. Focus on visible subjects, text, and key details.",
                "User asked: $userPrompt\nAssistant answered: ${assistantReply.take(400)}",
                bitmap,
                160,
                0.2f
            ) { state.overlayTurnSequence != turnId || state.isDismissing }
            if (summary.isNotBlank() && state.overlayTurnSequence == turnId && !state.isDismissing) {
                withContext(Dispatchers.Main) {
                    if (state.overlayTurnSequence == turnId && !state.isDismissing) {
                        state.activeVisualNote = summary.take(480)
                    }
                }
            }
        }
    }

    /** Delivers exchanged overlay messages to the active Flutter plugin or queues them in SharedPreferences for later import. */
    fun archivePendingSessionMessagesIfNeeded() {
        if (state.sessionMessages.isEmpty() || state.skipPendingArchiveOnDismiss) return
        try {
            val serializedMessages = JSONArray(state.sessionMessages).toString()
            if (FlutterLocalAiPlugin.hasActivePlugin()) {
                FlutterLocalAiPlugin.deliverAssistantChat(serializedMessages, unarchived = false)
            } else {
                val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                val autoArchive = prefs.getBoolean("flutter.autoArchiveAssistantChats", true)
                val existingPendingStr = prefs.getString("flutter.pending_assistant_chats", null)
                val pendingArr = if (!existingPendingStr.isNullOrBlank()) {
                    JSONArray(existingPendingStr)
                } else {
                    JSONArray()
                }
                val sessionItem = JSONObject().apply {
                    put("messages", JSONArray(state.sessionMessages))
                    put("unarchived", !autoArchive)
                    put("timestamp", System.currentTimeMillis())
                }
                pendingArr.put(sessionItem)
                prefs.edit().putString("flutter.pending_assistant_chats", pendingArr.toString()).apply()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error saving pending assistant session: ${e.message}")
        }
    }

    /** Delivers the JSON-RPC result exactly once via `Activity.setResult` and any registered `pendingCallback`. */
    fun sendResult(json: String) {
        synchronized(this) {
            if (!state.callbackFired) {
                state.callbackFired = true
                try {
                    val resultIntent = Intent().apply {
                        putExtra("response", json)
                    }
                    activity.setResult(Activity.RESULT_OK, resultIntent)
                    Log.d(TAG, "[ACTIVITY RESULT SET] response length: ${json.length}")
                } catch (e: Exception) {
                    Log.e(TAG, "Error setting activity result: ${e.message}", e)
                }
                val cb = MeshOverlayActivity.pendingCallback
                MeshOverlayActivity.pendingCallback = null
                cb?.invoke(json)
            }
        }
    }

    /** Archives messages, tears down speech/inference/assist state, sends the final JSON-RPC result, and finishes the task. */
    fun closeInteractiveSession() {
        speechController.teardownOverlaySpeech()
        PaiosVoiceInteractionSession.dismissActiveSession()

        // Auto-archive assistant session if messages were exchanged
        archivePendingSessionMessagesIfNeeded()

        // Explicitly clear all assist state and cached model client on session close
        PaiosModelHelper.overlayActiveFlag = false
        state.activeStreamJob?.cancel()
        state.toolSynthesisJob?.cancel()
        state.visualSummaryJob?.cancel()
        PaiosLlamaRuntime.cancelGeneration()
        state.overlayTurnSequence++
        onUpdateSendButtonUi(false)
        onCloseCachedClient()
        MeshOverlayActivity.latestAssistBitmap = null
        MeshOverlayActivity.latestAssistScreenText = null
        MeshOverlayActivity.latestAssistCallerPkg = null
        state.currentBitmap = null
        state.attachedBitmaps.clear()
        state.userBitmaps.clear()
        state.activeSessionBitmaps.clear()
        state.activeTurnIdPendingTtlConsume = -1L
        assistContextStore.clearPendingScreenContext(recycleBitmap = true)
        assistContextStore.cleanupPendingCameraFile()
        state.conversationHistoryPrompt = ""
        state.visualContextMemory = ""
        state.activeVisualNote = ""
        state.contextData = ""
        state.sessionMessages.clear()
        state.sessionChatTurns.clear()

        val resultObj = JSONObject().apply {
            put("status", "success")
            put("interactive", true)
            put("response", state.lastResponseText)
            put("engine", "Gemini Nano (PAIOS Assistant Bubble)")
        }
        val responseJson = JSONObject().apply {
            put("jsonrpc", "2.0")
            put("id", state.callId)
            put("result", resultObj)
        }.toString()
        sendResult(responseJson)
        activity.finishAndRemoveTask()
    }

    /** Sends a `"closed"` interactive result if the activity is leaving without having fired its callback yet. */
    fun sendClosedInteractiveResultIfPending() {
        if (!state.callbackFired && state.isInteractiveMode) {
            val resultObj = JSONObject().apply {
                put("status", "closed")
                put("interactive", true)
                put("response", state.lastResponseText)
            }
            val responseJson = JSONObject().apply {
                put("jsonrpc", "2.0")
                put("id", state.callId)
                put("result", resultObj)
            }.toString()
            sendResult(responseJson)
        }
    }

    /** Releases speech, animators, coroutines, native generation, cached model clients, and assist bitmaps in `onDestroy`. */
    fun onDestroyCleanup() {
        speechController.teardownOverlaySpeech()
        onCancelSheetAnimator()
        state.activeStreamJob?.cancel()
        state.toolSynthesisJob?.cancel()
        state.visualSummaryJob?.cancel()
        PaiosLlamaRuntime.cancelGeneration()
        state.overlayTurnSequence++
        state.sessionChatTurns.clear()
        PaiosModelHelper.overlayActiveFlag = false
        activityScope.cancel()
        onCloseCachedClient()
        onClearActiveInstanceRef()
        MeshOverlayActivity.latestAssistBitmap = null
        MeshOverlayActivity.latestAssistScreenText = null
        MeshOverlayActivity.latestAssistCallerPkg = null
        state.currentBitmap = null
        state.attachedBitmaps.clear()
        state.userBitmaps.clear()
        state.activeSessionBitmaps.clear()
        state.activeTurnIdPendingTtlConsume = -1L
        assistContextStore.clearPendingScreenContext(recycleBitmap = true)
        assistContextStore.cleanupPendingCameraFile()
    }

    /** Delivers a fallback closed/error JSON-RPC response if the activity is destroyed before completing its request. */
    fun sendDestroyedFallbackResultIfPending() {
        if (!state.callbackFired) {
            if (state.isInteractiveMode) {
                val resultObj = JSONObject().apply {
                    put("status", "closed")
                    put("interactive", true)
                    put("response", state.lastResponseText)
                }
                val responseJson = JSONObject().apply {
                    put("jsonrpc", "2.0")
                    put("id", state.callId)
                    put("result", resultObj)
                }.toString()
                sendResult(responseJson)
            } else {
                val errorObj = JSONObject().apply {
                    put("code", -32603)
                    put("message", "Mesh overlay activity destroyed before completing inference.")
                }
                val responseJson = JSONObject().apply {
                    put("jsonrpc", "2.0")
                    put("id", state.callId)
                    put("error", errorObj)
                }.toString()
                sendResult(responseJson)
            }
        }
    }
}
