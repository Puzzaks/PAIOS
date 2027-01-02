package page.puzzak.geminilocal

import android.app.ActivityManager
import android.content.ComponentName
import android.content.Context
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import rikka.shizuku.Shizuku
import rikka.shizuku.ShizukuProvider

/**
 * Flutter plugin for optional Shizuku privileged diagnostics and maintenance actions (`reclaim_ram`,
 * `doze_whitelist`, `meminfo`, `logcat`). Binds [PaiosShizukuUserService] lazily on a dedicated
 * single-thread worker and posts all MethodChannel results back to [mainHandler].
 */
class PaiosShizukuPlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler {

    private lateinit var methodChannel: MethodChannel
    private lateinit var appContext: Context

    private val mainHandler = Handler(Looper.getMainLooper())
    private val permissionRequestSeq = AtomicInteger(REQUEST_CODE_BASE)
    private val activePermissionListeners =
        CopyOnWriteArrayList<Shizuku.OnRequestPermissionResultListener>()

    private var executor: ExecutorService = createExecutor()

    private val bindLock = Any()

    @Volatile
    private var userService: IPaiosShizukuService? = null

    @Volatile
    private var userServiceBound = false

    @Volatile
    private var pendingBindLatch: CountDownLatch? = null

    private var userServiceArgs: Shizuku.UserServiceArgs? = null

    private val userServiceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            if (service != null && service.pingBinder()) {
                userService = IPaiosShizukuService.Stub.asInterface(service)
                userServiceBound = true
                Log.i(TAG, "Shizuku user service connected: $name")
            } else {
                userService = null
                userServiceBound = false
            }
            pendingBindLatch?.countDown()
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            Log.i(TAG, "Shizuku user service disconnected: $name")
            userService = null
            userServiceBound = false
        }
    }

    private val binderReceivedListener = Shizuku.OnBinderReceivedListener {
        Log.i(TAG, "Shizuku binder received (uid=${runCatching { Shizuku.getUid() }.getOrDefault(-1)}, ver=${runCatching { Shizuku.getVersion() }.getOrDefault(-1)})")
    }

    private val binderDeadListener = Shizuku.OnBinderDeadListener {
        Log.w(TAG, "Shizuku binder dead")
        userService = null
        userServiceBound = false
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        if (executor.isShutdown) {
            executor = createExecutor()
        }
        runCatching { Shizuku.addBinderReceivedListenerSticky(binderReceivedListener) }
        runCatching { Shizuku.addBinderDeadListener(binderDeadListener) }
        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        runCatching { Shizuku.removeBinderReceivedListener(binderReceivedListener) }
        runCatching { Shizuku.removeBinderDeadListener(binderDeadListener) }
        for (listener in activePermissionListeners) {
            runCatching { Shizuku.removeRequestPermissionResultListener(listener) }
        }
        activePermissionListeners.clear()
        unbindUserServiceQuietly()
        runCatching { executor.shutdownNow() }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getStatus" -> result.success(buildStatus())
            "requestPermission" -> handleRequestPermission(result)
            "runAction" -> {
                val action = call.argument<String>("action")?.trim().orEmpty()
                handleRunAction(action, result)
            }
            else -> result.notImplemented()
        }
    }

    /** Probes Shizuku installation, binder liveness, permission grant, UID, and API version. */
    private fun buildStatus(): Map<String, Any> {
        val installed = isShizukuInstalled()
        var binderAlive = runCatching { Shizuku.pingBinder() }.getOrDefault(false)
        if (!binderAlive && installed) {
            runCatching { ShizukuProvider.requestBinderForNonProviderProcess(appContext) }
            binderAlive = runCatching { Shizuku.pingBinder() }.getOrDefault(false)
        }
        val permissionGranted = binderAlive && runCatching {
            !Shizuku.isPreV11() &&
                Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
        }.getOrDefault(false)
        val uid = if (binderAlive) {
            runCatching { Shizuku.getUid() }.getOrDefault(-1)
        } else {
            -1
        }
        val version = if (binderAlive) {
            runCatching { Shizuku.getVersion() }.getOrDefault(-1)
        } else {
            -1
        }
        Log.i(TAG, "getStatus: installed=$installed binderAlive=$binderAlive granted=$permissionGranted uid=$uid ver=$version")
        return mapOf(
            "installed" to installed,
            "binderAlive" to binderAlive,
            "permissionGranted" to permissionGranted,
            "uid" to uid,
            "version" to version,
        )
    }

    private fun isShizukuInstalled(): Boolean = runCatching {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            appContext.packageManager.getPackageInfo(
                SHIZUKU_PACKAGE,
                PackageManager.PackageInfoFlags.of(0),
            )
        } else {
            @Suppress("DEPRECATION")
            appContext.packageManager.getPackageInfo(SHIZUKU_PACKAGE, 0)
        }
        true
    }.getOrDefault(false)

    /** Dispatches an asynchronous Shizuku permission prompt and completes [result] on the main looper. */
    private fun handleRequestPermission(result: MethodChannel.Result) {
        val binderAlive = runCatching { Shizuku.pingBinder() }.getOrDefault(false)
        if (!binderAlive) {
            result.success(false)
            return
        }
        val isPreV11 = runCatching { Shizuku.isPreV11() }.getOrDefault(true)
        if (isPreV11) {
            result.success(false)
            return
        }
        val alreadyGranted = runCatching {
            Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
        }.getOrDefault(false)
        if (alreadyGranted) {
            result.success(true)
            return
        }

        val requestCode = permissionRequestSeq.incrementAndGet()
        val responded = AtomicBoolean(false)
        lateinit var listener: Shizuku.OnRequestPermissionResultListener
        listener = Shizuku.OnRequestPermissionResultListener { code, grantResult ->
            if (code != requestCode) return@OnRequestPermissionResultListener
            if (responded.compareAndSet(false, true)) {
                runCatching { Shizuku.removeRequestPermissionResultListener(listener) }
                activePermissionListeners.remove(listener)
                val granted = grantResult == PackageManager.PERMISSION_GRANTED
                mainHandler.post { result.success(granted) }
            }
        }
        activePermissionListeners.add(listener)

        val dispatched = runCatching {
            Shizuku.addRequestPermissionResultListener(listener)
            Shizuku.requestPermission(requestCode)
            true
        }.onFailure { err ->
            Log.w(TAG, "requestPermission failed: ${err.message}")
            runCatching { Shizuku.removeRequestPermissionResultListener(listener) }
            activePermissionListeners.remove(listener)
        }.getOrDefault(false)

        if (!dispatched && responded.compareAndSet(false, true)) {
            result.success(false)
        }
    }

    private fun handleRunAction(action: String, result: MethodChannel.Result) {
        if (action.isBlank()) {
            result.success(
                mapOf(
                    "ok" to false,
                    "output" to "",
                    "error" to "Missing action",
                )
            )
            return
        }

        executor.execute {
            val payload = executeActionOnWorker(action)
            mainHandler.post { result.success(payload) }
        }
    }

    /** Verifies binder/permission state, binds [PaiosShizukuUserService], and executes an allowlisted action. */
    private fun executeActionOnWorker(action: String): Map<String, Any?> {
        val binderAlive = runCatching { Shizuku.pingBinder() }.getOrDefault(false)
        if (!binderAlive) {
            return mapOf(
                "ok" to false,
                "output" to "",
                "error" to "Shizuku binder is not running",
            )
        }
        val permissionGranted = runCatching {
            !Shizuku.isPreV11() &&
                Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
        }.getOrDefault(false)
        if (!permissionGranted) {
            return mapOf(
                "ok" to false,
                "output" to "",
                "error" to "Shizuku permission is not granted",
            )
        }

        val availBeforeBytes = if (action == "reclaim_ram") readAvailMemoryBytes() else null

        val service = ensureUserServiceBound()
            ?: return mapOf(
                "ok" to false,
                "output" to "",
                "error" to "Failed to bind Shizuku user service",
            )

        val rawOutput = try {
            service.runAllowedAction(action) ?: ""
        } catch (t: Throwable) {
            Log.w(TAG, "runAllowedAction($action) failed: ${t.message}")
            unbindUserServiceQuietly()
            return mapOf(
                "ok" to false,
                "output" to "",
                "error" to (t.message ?: t.javaClass.simpleName),
            )
        }

        val availAfterBytes = if (action == "reclaim_ram") {
            runCatching { Thread.sleep(RECLAIM_RAM_SETTLE_MS) }
            readAvailMemoryBytes()
        } else {
            null
        }

        val isError = rawOutput.startsWith("ERROR:")
        val response = mutableMapOf<String, Any?>(
            "ok" to !isError,
            "output" to if (isError) "" else rawOutput,
            "error" to if (isError) {
                rawOutput.removePrefix("ERROR:").trim().ifEmpty { rawOutput }
            } else {
                null
            },
        )
        if (action == "reclaim_ram" && availBeforeBytes != null && availAfterBytes != null) {
            response["availBeforeBytes"] = availBeforeBytes
            response["availAfterBytes"] = availAfterBytes
        }
        return response
    }

    /** Lazily binds [PaiosShizukuUserService] under [bindLock] with a [BIND_TIMEOUT_SECONDS] await timeout. */
    private fun ensureUserServiceBound(): IPaiosShizukuService? {
        val existing = userService
        if (existing != null && runCatching { existing.asBinder().isBinderAlive }.getOrDefault(false)) {
            return existing
        }

        synchronized(bindLock) {
            val current = userService
            if (current != null && runCatching { current.asBinder().isBinderAlive }.getOrDefault(false)) {
                return current
            }

            userService = null
            userServiceBound = false

            val args = userServiceArgs ?: Shizuku.UserServiceArgs(
                ComponentName(
                    appContext.packageName,
                    PaiosShizukuUserService::class.java.name,
                )
            )
                .daemon(false)
                .processNameSuffix("shizuku")
                .debuggable(false)
                .version(1)
                .also { userServiceArgs = it }

            val latch = CountDownLatch(1)
            pendingBindLatch = latch

            val bindStarted = runCatching {
                Shizuku.bindUserService(args, userServiceConnection)
                true
            }.onFailure { err ->
                Log.w(TAG, "bindUserService failed: ${err.message}")
            }.getOrDefault(false)

            if (!bindStarted) {
                pendingBindLatch = null
                return null
            }

            val connected = runCatching {
                latch.await(BIND_TIMEOUT_SECONDS, TimeUnit.SECONDS)
            }.getOrDefault(false)
            pendingBindLatch = null

            val bound = userService
            if (!connected || bound == null) {
                Log.w(TAG, "Timed out waiting for Shizuku user service bind")
                unbindUserServiceQuietly(force = true)
                return null
            }
            return bound
        }
    }

    private fun unbindUserServiceQuietly(force: Boolean = false) {
        val args = userServiceArgs
        val shouldUnbind = force || userServiceBound || userService != null
        userService = null
        userServiceBound = false
        pendingBindLatch?.countDown()
        pendingBindLatch = null
        if (args != null && shouldUnbind) {
            runCatching {
                Shizuku.unbindUserService(args, userServiceConnection, true)
            }.onFailure { err ->
                Log.w(TAG, "unbindUserService failed: ${err.message}")
            }
        }
    }

    private fun readAvailMemoryBytes(): Long = runCatching {
        val am = appContext.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
            ?: return@runCatching 0L
        val memInfo = ActivityManager.MemoryInfo()
        am.getMemoryInfo(memInfo)
        memInfo.availMem
    }.getOrDefault(0L)

    private fun createExecutor(): ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "paios-shizuku").apply { isDaemon = true }
    }

    companion object {
        private const val TAG = "PaiosShizuku"
        private const val METHOD_CHANNEL = "page.puzzak.paios/shizuku"
        private const val SHIZUKU_PACKAGE = "moe.shizuku.privileged.api"
        private const val REQUEST_CODE_BASE = 0x5348
        private const val BIND_TIMEOUT_SECONDS = 5L
        private const val RECLAIM_RAM_SETTLE_MS = 350L
    }
}
