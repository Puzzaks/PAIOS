package page.puzzak.geminilocal.aicore

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.util.Log

/**
 * Builds and launches Android Settings and Play Store intents for Google AICore and the default
 * digital assistant selector. Stateless and safe to call from any thread with an application or
 * activity [Context] (all intents set `FLAG_ACTIVITY_NEW_TASK`).
 */
internal object AiCoreSettingsIntents {
    private const val TAG = "FlutterLocalAi"
    const val AICORE_PACKAGE = "com.google.android.aicore"
    private const val AICORE_SETTINGS_ACTIVITY =
        "com.google.android.apps.aicore.app.settings.AiCoreSettingsActivity"
    private const val ACTION_IA_SETTINGS = "com.android.settings.action.IA_SETTINGS"
    private const val ACTION_LEGACY_AICORE_SETTINGS = "com.google.android.aicore.action.SETTINGS"
    private const val AICORE_DEV_TILE_KEY =
        "dashboard_tile_pref_com.google.android.apps.aicore.app.settings.AiCoreSettingsActivity"

    fun buildDirectAiCoreSettingsIntent(): Intent =
        Intent(ACTION_IA_SETTINGS).apply {
            component = ComponentName(AICORE_PACKAGE, AICORE_SETTINGS_ACTIVITY)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

    fun hasAiCoreSettingsActivity(context: Context): Boolean {
        return buildDirectAiCoreSettingsIntent().resolveActivity(context.packageManager) != null ||
            Intent(ACTION_LEGACY_AICORE_SETTINGS).resolveActivity(context.packageManager) != null
    }

    /** Launches the Google Play Store listing for `com.google.android.aicore`. */
    fun openPlayStore(context: Context?) {
        val ctx = context ?: throw Exception("Context not initialized")

        val intent = Intent(Intent.ACTION_VIEW).apply {
            data = Uri.parse("https://play.google.com/store/apps/details?id=com.google.android.aicore")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        if (intent.resolveActivity(ctx.packageManager) != null) {
            ctx.startActivity(intent)
        } else {
            throw Exception("No app found to handle Play Store URL")
        }
    }

    /** Opens the Google Play testing opt-in page for AICore beta builds. */
    fun openAICoreBetaProgram(context: Context?) {
        val ctx = context ?: throw Exception("Context not initialized")

        val intent = Intent(
            Intent.ACTION_VIEW,
            Uri.parse("https://play.google.com/apps/testing/com.google.android.aicore")
        ).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        if (intent.resolveActivity(ctx.packageManager) != null) {
            ctx.startActivity(intent)
        } else {
            try {
                ctx.startActivity(intent)
            } catch (e: Exception) {
                throw Exception("Could not open AICore beta program: ${e.message}")
            }
        }
    }

    /** Opens Developer Options focused on the AICore tile, falling back to AICore App Details. */
    fun openAICoreDevSettings(context: Context?) {
        val ctx = context ?: throw Exception("Context not initialized")

        try {
            val devSettingsIntent = Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS).apply {
                putExtra(":settings:fragment_args_key", AICORE_DEV_TILE_KEY)
                putExtra(
                    ":settings:show_fragment_args",
                    Bundle().apply {
                        putString(":settings:fragment_args_key", AICORE_DEV_TILE_KEY)
                    }
                )
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            ctx.startActivity(devSettingsIntent)
            return
        } catch (e: Exception) {
            Log.w(TAG, "Could not start Developer Options: ${e.message}")
        }

        try {
            val appDetailsIntent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.fromParts("package", AICORE_PACKAGE, null)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            ctx.startActivity(appDetailsIntent)
        } catch (e: Exception) {
            throw Exception("Could not open AICore settings or fallback settings: ${e.message}")
        }
    }

    /** Returns true if this app is currently selected as the system `voice_interaction_service`. */
    fun isDefaultAssistant(context: Context): Boolean {
        return try {
            val setting = Settings.Secure.getString(context.contentResolver, "voice_interaction_service")
            setting != null && setting.contains(context.packageName)
        } catch (e: Exception) {
            false
        }
    }

    /** Opens the system Voice Input / Default Assistant settings screen with a Default Apps fallback. */
    fun openAssistantSettings(context: Context) {
        try {
            val intent = Intent(Settings.ACTION_VOICE_INPUT_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
        } catch (e: Exception) {
            val fallback = Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(fallback)
        }
    }
}
