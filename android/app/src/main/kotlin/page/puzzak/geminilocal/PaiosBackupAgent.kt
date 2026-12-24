package page.puzzak.geminilocal

import android.app.backup.BackupAgentHelper
import android.app.backup.FullBackupDataOutput
import android.content.Context
import android.util.Log
import androidx.annotation.Keep

/**
 * Privacy-first Android Cloud Backup agent for PAIOS.
 *
 * Cloud backup is disabled by default (`flutter.allow_cloud_backup = false`).
 * When disabled, [onFullBackup] returns immediately without invoking `super`,
 * ensuring zero app data is uploaded. When enabled by the user, `backup_rules.xml`
 * and `data_extraction_rules.xml` still unconditionally exclude Keystore/secure-storage
 * preferences, MCP secrets, caches, and `no_backup` files.
 */
@Keep
class PaiosBackupAgent : BackupAgentHelper() {

    companion object {
        private const val TAG = "PaiosBackupAgent"
        private const val PREFS_NAME = "FlutterSharedPreferences"
        private const val KEY_ALLOW_CLOUD_BACKUP = "flutter.allow_cloud_backup"
    }

    override fun onFullBackup(data: FullBackupDataOutput) {
        val allowCloudBackup = try {
            val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            prefs.getBoolean(KEY_ALLOW_CLOUD_BACKUP, false)
        } catch (e: Exception) {
            Log.w(TAG, "Failed to read backup preference; defaulting to disabled: ${e.message}")
            false
        }

        if (!allowCloudBackup) {
            Log.d(TAG, "Cloud backup disabled by user preference; skipping full backup.")
            return
        }

        super.onFullBackup(data)
    }
}
