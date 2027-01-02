package page.puzzak.geminilocal

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Foreground `dataSync` [Service] that keeps the process alive while the local API server,
 * GGUF model downloads, or on-device GGUF inference are active. Automatically starts when any
 * activity flag becomes true and stops itself once all three flags clear.
 */
class PaiosBackgroundService : Service() {

    companion object {
        private const val TAG = "PaiosBackgroundService"
        private const val CHANNEL_ID = "paios_background_service"
        private const val CHANNEL_NAME = "PAIOS Background Activity"
        private const val NOTIF_ID = 42081

        val serverActive = AtomicBoolean(false)
        val downloadActive = AtomicBoolean(false)
        val inferenceActive = AtomicBoolean(false)
        private val downloadLabel = AtomicReference<String?>(null)
        private val inferenceLabel = AtomicReference<String?>(null)

        @Volatile
        private var activeInstance: PaiosBackgroundService? = null

        /** Marks the local OpenAI-compatible API server as active/inactive and syncs foreground service state. */
        fun setServerActive(context: Context, active: Boolean) {
            serverActive.set(active)
            syncServiceState(context.applicationContext)
        }

        /** Marks a GGUF model download as active/inactive with an optional display label and syncs service state. */
        fun setDownloadActive(context: Context, active: Boolean, label: String? = null) {
            downloadActive.set(active)
            downloadLabel.set(if (active) label?.takeIf { it.isNotBlank() } else null)
            syncServiceState(context.applicationContext)
        }

        /** Marks local GGUF inference as active/inactive with an optional status label and syncs service state. */
        fun setInferenceActive(context: Context, active: Boolean, label: String? = null) {
            inferenceActive.set(active)
            inferenceLabel.set(if (active) label?.takeIf { it.isNotBlank() } else null)
            syncServiceState(context.applicationContext)
        }

        /** Starts, updates, or stops the foreground service based on the union of server, download, and inference flags. */
        private fun syncServiceState(appContext: Context) {
            val shouldRun = serverActive.get() || downloadActive.get() || inferenceActive.get()
            if (shouldRun) {
                val running = activeInstance
                if (running != null) {
                    running.updateNotification()
                } else {
                    val intent = Intent(appContext, PaiosBackgroundService::class.java)
                    runCatching {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            appContext.startForegroundService(intent)
                        } else {
                            appContext.startService(intent)
                        }
                    }.onFailure { err ->
                        Log.w(TAG, "Unable to start foreground service: ${err.message}")
                    }
                }
            } else {
                activeInstance?.stopForegroundAndSelf()
                runCatching {
                    appContext.stopService(Intent(appContext, PaiosBackgroundService::class.java))
                }.onFailure { err ->
                    Log.w(TAG, "Unable to stop foreground service: ${err.message}")
                }
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        ensureNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        activeInstance = this
        ensureNotificationChannel()

        val shouldRun = serverActive.get() || downloadActive.get() || inferenceActive.get()
        promoteToForeground()

        if (!shouldRun) {
            stopForegroundAndSelf()
        }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    @Suppress("DEPRECATION")
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        val isCriticalTrim =
            level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL ||
                level >= ComponentCallbacks2.TRIM_MEMORY_COMPLETE
        if (isCriticalTrim && !PaiosLlamaRuntime.loadedModelPath.isNullOrBlank()) {
            val modelPath = PaiosLlamaRuntime.loadedModelPath
            val msg =
                "[PaiosMem] PaiosBackgroundService.onTrimMemory(level=$level): critical memory pressure with GGUF loaded ($modelPath) — cancelling generation and unloading model to reclaim RAM/NPU DMA-BUF"
            Log.w(TAG, msg)
            PaiosLlamaRuntime.emitNativeLog("warn", msg)
            PaiosLlamaRuntime.cancelGeneration()
            PaiosLlamaRuntime.nativeExecutor.execute {
                try {
                    if (!PaiosLlamaRuntime.loadedModelPath.isNullOrBlank()) {
                        PaiosLlamaRuntime.unloadModelSync()
                        val doneMsg =
                            "[PaiosMem] PaiosBackgroundService.onTrimMemory(level=$level): GGUF model unloaded"
                        Log.w(TAG, doneMsg)
                        PaiosLlamaRuntime.emitNativeLog("warn", doneMsg)
                    }
                } catch (t: Throwable) {
                    Log.e(TAG, "Failed to unload GGUF model on trimMemory($level)", t)
                }
            }
        }
    }

    override fun onDestroy() {
        if (activeInstance === this) {
            activeInstance = null
        }
        runCatching {
            stopForeground(STOP_FOREGROUND_REMOVE)
        }
        super.onDestroy()
    }

    private fun promoteToForeground() {
        val notification = buildNotification()
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIF_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                )
            } else {
                startForeground(NOTIF_ID, notification)
            }
        }.onFailure { err ->
            Log.w(TAG, "startForeground failed: ${err.message}")
        }
    }

    private fun updateNotification() {
        runCatching {
            ensureNotificationChannel()
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            manager?.notify(NOTIF_ID, buildNotification())
        }.onFailure { err ->
            Log.w(TAG, "updateNotification failed: ${err.message}")
        }
    }

    private fun stopForegroundAndSelf() {
        runCatching {
            stopForeground(STOP_FOREGROUND_REMOVE)
        }.onFailure { err ->
            Log.w(TAG, "stopForeground failed: ${err.message}")
        }
        stopSelf()
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return
            if (manager.getNotificationChannel(CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    CHANNEL_NAME,
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Keeps local AI model downloads and the local API server active in the background."
                    setShowBadge(false)
                }
                manager.createNotificationChannel(channel)
            }
        }
    }

    /** Builds the ongoing low-priority foreground notification summarizing all active background tasks. */
    private fun buildNotification(): Notification {
        val isServer = serverActive.get()
        val isDownload = downloadActive.get()
        val isInference = inferenceActive.get()
        val dlLabel = downloadLabel.get()
        val infLabel = inferenceLabel.get()

        val parts = mutableListOf<String>()
        if (isInference) {
            parts.add(infLabel ?: "Generating local AI response…")
        }
        if (isDownload) {
            parts.add("Downloading ${dlLabel ?: "model"}…")
        }
        if (isServer) {
            parts.add(if (parts.isEmpty()) "Local API server running in background" else "Local API server active")
        }
        val contentText = if (parts.isEmpty()) "Background task active" else parts.joinToString(" · ")

        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val contentPendingIntent = launchIntent?.let {
            PendingIntent.getActivity(
                this,
                0,
                it,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        val iconRes = if (applicationInfo.icon != 0) {
            applicationInfo.icon
        } else {
            android.R.drawable.stat_sys_download
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        builder
            .setContentTitle("PAIOS")
            .setContentText(contentText)
            .setSmallIcon(iconRes)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)

        if (contentPendingIntent != null) {
            builder.setContentIntent(contentPendingIntent)
        }

        return builder.build()
    }
}
