package page.puzzak.geminilocal

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.Person
import androidx.core.content.ContextCompat
import androidx.core.content.LocusIdCompat
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import org.json.JSONArray

/**
 * Manages Android Conversation Bubble shortcuts, notification channels, and bubble notifications
 * targeting [PaiosBubbleActivity] for popping out active chats.
 */
object PaiosBubbleManager {
    private const val CHANNEL_ID = "paios_chat_bubbles"
    private const val CHANNEL_NAME = "Floating Chat Bubbles"

    /** Pushes a long-lived dynamic shortcut and posts a bubble-enabled MessagingStyle notification for [chatId]. */
    @SuppressLint("MissingPermission")
    fun popOutChatBubble(
        context: Context,
        chatId: String,
        chatTitle: String,
        messagesJson: String,
    ): Map<String, Any?> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                return mapOf("ok" to false, "reason" to "permission_denied")
            }
        }

        val notificationManager =
            context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return mapOf("ok" to false, "reason" to "notification_manager_unavailable")

        ensureBubbleChannel(notificationManager)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            notificationManager.bubblePreference == NotificationManager.BUBBLE_PREFERENCE_NONE
        ) {
            openBubbleSettings(context)
            return mapOf("ok" to false, "reason" to "bubbles_disabled")
        }

        val displayTitle = chatTitle.trim().ifBlank { "PAIOS" }
        val shortcutId = "paios_bubble_${chatId.hashCode().toUInt()}"
        val notificationId = 4100 + (chatId.hashCode() and 0x0FFF)
        val icon = IconCompat.createWithResource(context, R.mipmap.ic_launcher)

        val person = Person.Builder()
            .setName(displayTitle)
            .setIcon(icon)
            .setImportant(true)
            .build()

        val locusId = LocusIdCompat(shortcutId)
        val shortcut = ShortcutInfoCompat.Builder(context, shortcutId)
            .setLongLived(true)
            .setShortLabel(displayTitle)
            .setIcon(icon)
            .setPerson(person)
            .setLocusId(locusId)
            .setIntent(Intent(context, MainActivity::class.java).setAction(Intent.ACTION_VIEW))
            .build()
        ShortcutManagerCompat.pushDynamicShortcut(context, shortcut)

        val bubbleIntent = Intent(context, PaiosBubbleActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            putExtra("chat_id", chatId)
            putExtra("chat_title", displayTitle)
            putExtra("messages_json", messagesJson)
        }
        val bubblePendingIntent = PendingIntent.getActivity(
            context,
            notificationId,
            bubbleIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
        )

        val bubbleMetadata = NotificationCompat.BubbleMetadata.Builder(bubblePendingIntent, icon)
            .setDesiredHeight(600)
            .setAutoExpandBubble(true)
            .setSuppressNotification(false)
            .build()

        val previewText = extractLatestMessagePreview(messagesJson)
        val messagingStyle = NotificationCompat.MessagingStyle(person)
            .setConversationTitle(displayTitle)
            .addMessage(previewText, System.currentTimeMillis(), person)

        val openMainIntent = Intent(context, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val contentPendingIntent = PendingIntent.getActivity(
            context,
            notificationId + 10000,
            openMainIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setShortcutId(shortcutId)
            .setLocusId(locusId)
            .setContentIntent(contentPendingIntent)
            .setBubbleMetadata(bubbleMetadata)
            .setStyle(messagingStyle)
            .setAutoCancel(false)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .build()

        NotificationManagerCompat.from(context).notify(notificationId, notification)
        return mapOf("ok" to true, "reason" to null)
    }

    private fun openBubbleSettings(context: Context) {
        try {
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                Intent(Settings.ACTION_APP_NOTIFICATION_BUBBLE_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            } else {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            }
            context.startActivity(intent)
        } catch (_: Exception) {
            try {
                val fallback = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(fallback)
            } catch (_: Exception) {
            }
        }
    }

    private fun ensureBubbleChannel(notificationManager: NotificationManager) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                CHANNEL_NAME,
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    setAllowBubbles(true)
                }
            }
            notificationManager.createNotificationChannel(channel)
        }
    }

    /** Extracts the last non-empty message snippet (capped at 140 chars) for the bubble notification preview. */
    private fun extractLatestMessagePreview(messagesJson: String): String {
        if (messagesJson.isBlank()) return "Tap to chat with Gemini Nano"
        return try {
            val arr = JSONArray(messagesJson)
            for (i in arr.length() - 1 downTo 0) {
                val obj = arr.optJSONObject(i) ?: continue
                val text = obj.optString("message", "")
                    .ifBlank { obj.optString("text", "") }
                    .ifBlank { obj.optString("content", "") }
                    .trim()
                if (text.isNotEmpty()) {
                    return if (text.length > 140) text.take(137) + "..." else text
                }
            }
            "Tap to chat with Gemini Nano"
        } catch (_: Exception) {
            "Tap to chat with Gemini Nano"
        }
    }
}
