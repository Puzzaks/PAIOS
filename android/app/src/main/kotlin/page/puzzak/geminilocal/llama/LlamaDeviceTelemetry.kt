package page.puzzak.geminilocal.llama

import android.app.ActivityManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Debug
import android.os.PowerManager
import android.os.StatFs
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import java.io.File
import java.util.concurrent.atomic.AtomicLong
import page.puzzak.geminilocal.MainActivity
import page.puzzak.geminilocal.PaiosLlamaBridge
import page.puzzak.geminilocal.PaiosLlamaPlugin
import page.puzzak.geminilocal.PaiosLlamaRuntime
import page.puzzak.geminilocal.R

/**
 * Collects device hardware, RAM/PSS/DMA-BUF memory, storage, thermal, and Tensor NPU kernel
 * telemetry for the local llama.cpp runtime. Also provides [ComponentCallbacks2] memory-trim
 * monitoring with rate-limited critical-RAM notifications.
 */
class LlamaDeviceTelemetry(
    private val appContext: Context,
    private val modelsDir: File,
    private val kernelsDir: File,
    private val packCacheDir: File
) {
    companion object {
        private const val TAG = "PaiosLlamaPlugin"
        private const val CRITICAL_MEMORY_CHANNEL_ID = "paios_critical_memory"
        private const val CRITICAL_MEMORY_NOTIF_ID = 11439
        private const val CRITICAL_MEMORY_NOTIF_COOLDOWN_MS = 60_000L
    }

    private val lastCriticalNotifMs = AtomicLong(0L)

    /** Creates a [ComponentCallbacks2] listener that logs memory pressure and triggers critical-RAM alerts. */
    fun createMemoryTrimCallbacks(): ComponentCallbacks2 = object : ComponentCallbacks2 {
        override fun onConfigurationChanged(newConfig: Configuration) = Unit

        @Deprecated("Deprecated in Java")
        override fun onLowMemory() {
            val snap = readMemorySnapshot(appContext)
            val availMB = bytesToMb((snap["availRamBytes"] as? Long) ?: 0L)
            val appPssMB = bytesToMb((snap["appPssBytes"] as? Long) ?: 0L)
            val nativePssMB = bytesToMb((snap["appNativePssBytes"] as? Long) ?: 0L)
            val swapFreeMB = bytesToMb((snap["swapFreeBytes"] as? Long) ?: 0L)
            val lowMem = (snap["lowMemory"] as? Boolean) ?: false
            val msg =
                "[PaiosMem] onLowMemory() availMB=$availMB appPssMB=$appPssMB " +
                    "nativePssMB=$nativePssMB swapFreeMB=$swapFreeMB lowMem=$lowMem"
            Log.w(TAG, msg)
            PaiosLlamaRuntime.emitNativeLog("warn", msg)
            maybeNotifyCriticalMemory(availMB, "onLowMemory")
        }

        override fun onTrimMemory(level: Int) {
            val snap = readMemorySnapshot(appContext)
            val availMB = bytesToMb((snap["availRamBytes"] as? Long) ?: 0L)
            val appPssMB = bytesToMb((snap["appPssBytes"] as? Long) ?: 0L)
            val nativePssMB = bytesToMb((snap["appNativePssBytes"] as? Long) ?: 0L)
            val swapFreeMB = bytesToMb((snap["swapFreeBytes"] as? Long) ?: 0L)
            val lowMem = (snap["lowMemory"] as? Boolean) ?: false
            val levelName = trimLevelName(level)
            val msg =
                "[PaiosMem] onTrimMemory(level=$levelName[$level]) " +
                    "availMB=$availMB appPssMB=$appPssMB nativePssMB=$nativePssMB " +
                    "swapFreeMB=$swapFreeMB lowMem=$lowMem"
            @Suppress("DEPRECATION")
            if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW || lowMem) {
                Log.w(TAG, msg)
                PaiosLlamaRuntime.emitNativeLog("warn", msg)
            } else {
                Log.i(TAG, msg)
                PaiosLlamaRuntime.emitNativeLog("info", msg)
            }
            @Suppress("DEPRECATION")
            val isCriticalTrim =
                (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL &&
                    level != ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN) || lowMem
            if (isCriticalTrim) {
                maybeNotifyCriticalMemory(availMB, "onTrimMemory:$levelName")
            }
        }
    }

    fun bytesToMb(bytes: Long): Long = bytes / (1024L * 1024L)

    /** Posts a cooldown-throttled high-priority notification when RAM drops critically low with a GGUF model loaded. */
    fun maybeNotifyCriticalMemory(availMb: Long, trigger: String) {
        if (PaiosLlamaRuntime.loadedModelPath.isNullOrBlank()) return

        val now = SystemClock.elapsedRealtime()
        val prev = lastCriticalNotifMs.get()
        if (prev != 0L && now - prev < CRITICAL_MEMORY_NOTIF_COOLDOWN_MS) {
            return
        }
        if (!lastCriticalNotifMs.compareAndSet(prev, now)) {
            return
        }

        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val granted = ContextCompat.checkSelfPermission(
                    appContext,
                    android.Manifest.permission.POST_NOTIFICATIONS
                ) == PackageManager.PERMISSION_GRANTED
                if (!granted) {
                    Log.w(
                        TAG,
                        "[PaiosMem] Skipping critical memory notification ($trigger): POST_NOTIFICATIONS not granted"
                    )
                    return
                }
            }

            val notificationManager =
                appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                    ?: return

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    CRITICAL_MEMORY_CHANNEL_ID,
                    "Critical Memory Alerts",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description =
                        "Urgent alerts when device free RAM becomes critically low during on-device AI inference"
                }
                notificationManager.createNotificationChannel(channel)
            }

            val launchIntent = Intent(appContext, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(PaiosLlamaPlugin.EXTRA_OPEN_TARGET, PaiosLlamaPlugin.TARGET_MODEL_LLAMA)
            }
            val pendingIntent = PendingIntent.getActivity(
                appContext,
                CRITICAL_MEMORY_NOTIF_ID,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

            val body =
                "Free RAM is critically low ($availMb MB left). Lower model size, context, or RAM reserve to keep the system stable."

            val notification = NotificationCompat.Builder(appContext, CRITICAL_MEMORY_CHANNEL_ID)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle("Critical memory usage")
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_ALARM)
                .setAutoCancel(true)
                .setContentIntent(pendingIntent)
                .build()

            notificationManager.notify(CRITICAL_MEMORY_NOTIF_ID, notification)
            Log.w(TAG, "[PaiosMem] Posted critical memory notification ($trigger, availMB=$availMb)")
        }.onFailure { err ->
            Log.w(TAG, "[PaiosMem] Failed to post critical memory notification: ${err.message}")
        }
    }

    @Suppress("DEPRECATION")
    fun trimLevelName(level: Int): String = when (level) {
        ComponentCallbacks2.TRIM_MEMORY_RUNNING_MODERATE -> "RUNNING_MODERATE"
        ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW -> "RUNNING_LOW"
        ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL -> "RUNNING_CRITICAL"
        ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN -> "UI_HIDDEN"
        ComponentCallbacks2.TRIM_MEMORY_BACKGROUND -> "BACKGROUND"
        ComponentCallbacks2.TRIM_MEMORY_MODERATE -> "MODERATE"
        ComponentCallbacks2.TRIM_MEMORY_COMPLETE -> "COMPLETE"
        else -> "LEVEL_$level"
    }

    /** Snapshots system RAM, app/native/graphics PSS, SwapFree, and DMA-BUF/ION/Shmem usage. */
    fun readMemorySnapshot(context: Context = appContext): Map<String, Any> {
        var totalRamBytes = 0L
        var availRamBytes = 0L
        var ramThresholdBytes = 0L
        var lowMemory = false

        runCatching {
            val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
            if (am != null) {
                val memInfo = ActivityManager.MemoryInfo()
                am.getMemoryInfo(memInfo)
                totalRamBytes = memInfo.totalMem
                availRamBytes = memInfo.availMem
                ramThresholdBytes = memInfo.threshold
                lowMemory = memInfo.lowMemory
            }
        }

        var appPssBytes = 0L
        var appNativePssBytes = 0L
        var appGraphicsPssBytes = 0L
        runCatching {
            val debugMemInfo = Debug.MemoryInfo()
            Debug.getMemoryInfo(debugMemInfo)
            appPssBytes = debugMemInfo.totalPss.toLong() * 1024L
            appNativePssBytes = debugMemInfo.nativePss.toLong() * 1024L
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                appGraphicsPssBytes =
                    debugMemInfo.getMemoryStat("summary.graphics")?.toLongOrNull()?.times(1024L) ?: 0L
            }
        }

        var swapFreeBytes = 0L
        var ionTotalBytes = 0L
        var dmaBufRawBytes = 0L
        var shmemBytes = 0L
        runCatching {
            val meminfoFile = File("/proc/meminfo")
            if (meminfoFile.canRead()) {
                meminfoFile.useLines { lines ->
                    for (line in lines) {
                        val colonIdx = line.indexOf(':')
                        if (colonIdx <= 0) continue
                        val key = line.substring(0, colonIdx).trim()
                        if (key != "SwapFree" && key != "IonTotal" && key != "DmaBuf" && key != "Shmem") {
                            continue
                        }
                        val valueKb = line.substring(colonIdx + 1)
                            .trim()
                            .split(Regex("\\s+"))
                            .firstOrNull()
                            ?.toLongOrNull()
                            ?: continue
                        val bytes = valueKb * 1024L
                        when (key) {
                            "SwapFree" -> swapFreeBytes = bytes
                            "IonTotal" -> ionTotalBytes = bytes
                            "DmaBuf" -> dmaBufRawBytes = bytes
                            "Shmem" -> shmemBytes = bytes
                        }
                    }
                }
            }
        }
        val dmaBufBytes = when {
            dmaBufRawBytes > 0L -> dmaBufRawBytes
            ionTotalBytes > 0L -> ionTotalBytes
            shmemBytes > 0L -> shmemBytes
            else -> 0L
        }

        return mapOf(
            "availRamBytes" to availRamBytes,
            "totalRamBytes" to totalRamBytes,
            "ramThresholdBytes" to ramThresholdBytes,
            "lowMemory" to lowMemory,
            "appPssBytes" to appPssBytes,
            "appNativePssBytes" to appNativePssBytes,
            "appGraphicsPssBytes" to appGraphicsPssBytes,
            "swapFreeBytes" to swapFreeBytes,
            "dmaBufBytes" to dmaBufBytes
        )
    }

    fun readStorageStats(): Pair<Long, Long> = runCatching {
        val stat = StatFs(appContext.filesDir.absolutePath)
        Pair(stat.availableBytes, stat.totalBytes)
    }.getOrDefault(Pair(0L, 0L))

    fun readThermalStatus(): Int = runCatching {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
            pm?.currentThermalStatus ?: 0
        } else {
            0
        }
    }.getOrDefault(0)

    fun getG4KernelsDir(): File = File(appContext.filesDir, "g4npu_kernels")

    /** Returns true when Tensor G6 NPU kernel assets are present in [kernelsDir]. */
    fun areKernelsInstalled(): Boolean =
        kernelsDir.exists() && (
            File(kernelsDir, "manifest.txt").exists() ||
                File(kernelsDir, "kernels.manifest").exists() ||
                kernelsDir.walkTopDown().any { it.isFile && it.name.endsWith(".bin") }
            )

    /** Returns true when required Tensor G4 NPU kernel binaries and manifest are present. */
    fun areG4KernelsInstalled(): Boolean {
        val dir = getG4KernelsDir()
        return File(dir, "manifest.txt").exists() &&
            File(dir, "lfm2moe_d1.bin").length() == 2048L &&
            File(dir, "fx_expert_m16.dgc0").length() > 0L
    }

    /** Resolves the native NPU mode (`0` = off, `1` = Tensor G6, `2` = Tensor G4) based on hardware and installed kernels. */
    fun resolveNpuMode(useNpu: Boolean): Int = when {
        !useNpu -> 0
        PaiosLlamaRuntime.isTensorG6Device() && areKernelsInstalled() -> 1
        PaiosLlamaRuntime.isTensorG4Device() && areG4KernelsInstalled() -> 2
        else -> 0
    }

    fun resolveKernelsDirForMode(npuMode: Int): File =
        if (npuMode == 2) getG4KernelsDir() else kernelsDir

    /** Builds the full device, runtime, backend, memory, storage, and thermal info map for Flutter. */
    fun buildDeviceInfo(): Map<String, Any?> {
        val socModel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL else ""
        val board = Build.BOARD ?: ""
        val hardware = Build.HARDWARE ?: ""
        val deviceModel = Build.MODEL ?: ""
        val abi = Build.SUPPORTED_ABIS.firstOrNull() ?: ""

        val hasEdgeTpuLib =
            File("/vendor/lib64/libedgetpu_litert.so").exists() ||
                File("/system_ext/lib64/libedgetpu_litert.so").exists()

        val isTensorG6 = PaiosLlamaRuntime.isTensorG6Device()
        val isTensorG4 = PaiosLlamaRuntime.isTensorG4Device()
        val kernelsInstalled = areKernelsInstalled()
        val g4KernelsDir = getG4KernelsDir()
        val g4KernelsInstalled = areG4KernelsInstalled()

        val memSnapshot = readMemorySnapshot(appContext)
        val totalRamBytes = (memSnapshot["totalRamBytes"] as? Long) ?: 0L
        val availRamBytes = (memSnapshot["availRamBytes"] as? Long) ?: 0L
        val ramThresholdBytes = (memSnapshot["ramThresholdBytes"] as? Long) ?: 0L
        val lowMemory = (memSnapshot["lowMemory"] as? Boolean) ?: false
        val appPssBytes = (memSnapshot["appPssBytes"] as? Long) ?: 0L
        val appNativePssBytes = (memSnapshot["appNativePssBytes"] as? Long) ?: 0L
        val appGraphicsPssBytes = (memSnapshot["appGraphicsPssBytes"] as? Long) ?: 0L
        val swapFreeBytes = (memSnapshot["swapFreeBytes"] as? Long) ?: 0L
        val dmaBufBytes = (memSnapshot["dmaBufBytes"] as? Long) ?: 0L
        val (freeStorageBytes, totalStorageBytes) = readStorageStats()
        val thermalStatus = readThermalStatus()

        return mapOf(
            "abi" to abi,
            "socModel" to socModel,
            "deviceModel" to deviceModel,
            "board" to board,
            "hardware" to hardware,
            "isTensorG6" to isTensorG6,
            "isTensorG4" to isTensorG4,
            "hasEdgeTpuLib" to hasEdgeTpuLib,
            "kernelsDir" to kernelsDir.absolutePath,
            "g4KernelsDir" to g4KernelsDir.absolutePath,
            "modelsDir" to modelsDir.absolutePath,
            "packCacheDir" to packCacheDir.absolutePath,
            "kernelsInstalled" to kernelsInstalled,
            "g4KernelsInstalled" to g4KernelsInstalled,
            "libraryLoaded" to PaiosLlamaBridge.isLibraryLoaded,
            "loadError" to PaiosLlamaBridge.loadError,
            "loadedModelPath" to PaiosLlamaRuntime.loadedModelPath,
            "loadedModelDesc" to PaiosLlamaRuntime.loadedModelDesc,
            "loadedMmprojPath" to PaiosLlamaRuntime.loadedMmprojPath,
            "nCtxTrain" to PaiosLlamaRuntime.loadedNCtxTrain,
            "supportsThinking" to PaiosLlamaRuntime.loadedSupportsThinking,
            "supportsVision" to PaiosLlamaRuntime.loadedSupportsVision,
            "cpuCores" to Runtime.getRuntime().availableProcessors(),
            "npuActive" to PaiosLlamaRuntime.npuActive,
            "gpuActive" to PaiosLlamaRuntime.gpuActive,
            "vulkanAvailable" to PaiosLlamaRuntime.vulkanAvailable,
            "thermalStatus" to thermalStatus,
            "backends" to PaiosLlamaRuntime.backends,
            "totalRamBytes" to totalRamBytes,
            "availRamBytes" to availRamBytes,
            "vramFreeBytes" to PaiosLlamaRuntime.vramFreeBytes,
            "vramTotalBytes" to PaiosLlamaRuntime.vramTotalBytes,
            "ramThresholdBytes" to ramThresholdBytes,
            "lowMemory" to lowMemory,
            "appPssBytes" to appPssBytes,
            "appNativePssBytes" to appNativePssBytes,
            "appGraphicsPssBytes" to appGraphicsPssBytes,
            "swapFreeBytes" to swapFreeBytes,
            "dmaBufBytes" to dmaBufBytes,
            "freeStorageBytes" to freeStorageBytes,
            "totalStorageBytes" to totalStorageBytes
        )
    }

    /** Logs before/after available RAM and app PSS deltas around a model load. */
    fun logLoadModelMemoryDelta(
        memBefore: Map<String, Any>,
        memAfter: Map<String, Any>,
        loadOk: Boolean,
        npuMode: Int,
        useGpu: Boolean
    ) {
        val availBeforeMB = bytesToMb((memBefore["availRamBytes"] as? Long) ?: 0L)
        val availAfterMB = bytesToMb((memAfter["availRamBytes"] as? Long) ?: 0L)
        val deltaAvailMB = availAfterMB - availBeforeMB
        val appPssBeforeMB = bytesToMb((memBefore["appPssBytes"] as? Long) ?: 0L)
        val appPssAfterMB = bytesToMb((memAfter["appPssBytes"] as? Long) ?: 0L)
        val deltaPssMB = appPssAfterMB - appPssBeforeMB
        val lowMem = (memAfter["lowMemory"] as? Boolean) ?: false
        val memLog =
            "[PaiosMem] loadModel(ok=$loadOk, npuMode=$npuMode, gpu=$useGpu): " +
                "avail=${availBeforeMB}MB -> ${availAfterMB}MB (deltaAvail=${deltaAvailMB}MB), " +
                "appPss=${appPssBeforeMB}MB -> ${appPssAfterMB}MB (deltaPss=${deltaPssMB}MB), " +
                "lowMem=$lowMem"
        if (lowMem || !loadOk) {
            Log.w(TAG, memLog)
            PaiosLlamaRuntime.emitNativeLog("warn", memLog)
        } else {
            Log.i(TAG, memLog)
            PaiosLlamaRuntime.emitNativeLog("info", memLog)
        }
    }

    /** Logs RAM and DMA-BUF recovery after model unload, warning on potential vendor NPU memory retention. */
    fun logUnloadModelMemoryDelta(
        memBefore: Map<String, Any>,
        memAfter: Map<String, Any>,
        wasNpu: Boolean
    ) {
        val availBeforeMB = bytesToMb((memBefore["availRamBytes"] as? Long) ?: 0L)
        val availAfterMB = bytesToMb((memAfter["availRamBytes"] as? Long) ?: 0L)
        val recoveredAvailMB = availAfterMB - availBeforeMB
        val appPssBeforeMB = bytesToMb((memBefore["appPssBytes"] as? Long) ?: 0L)
        val appPssAfterMB = bytesToMb((memAfter["appPssBytes"] as? Long) ?: 0L)
        val lowMem = (memAfter["lowMemory"] as? Boolean) ?: false
        val dmaAfterMB = bytesToMb((memAfter["dmaBufBytes"] as? Long) ?: 0L)
        val memLog =
            "[PaiosMem] unloadModel(wasNpu=$wasNpu): " +
                "avail=${availBeforeMB}MB -> ${availAfterMB}MB (recoveredAvail=${recoveredAvailMB}MB), " +
                "appPss=${appPssBeforeMB}MB -> ${appPssAfterMB}MB, " +
                "dmaBuf=${dmaAfterMB}MB, lowMem=$lowMem"
        if (recoveredAvailMB < -64L || (wasNpu && recoveredAvailMB <= 0L && availAfterMB < 1024L)) {
            val warnMsg = "$memLog — potential vendor NPU/DMA-BUF retention"
            Log.w(TAG, warnMsg)
            PaiosLlamaRuntime.emitNativeLog("warn", warnMsg)
        } else {
            Log.i(TAG, memLog)
            PaiosLlamaRuntime.emitNativeLog("info", memLog)
        }
    }
}
