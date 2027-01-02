package page.puzzak.geminilocal

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Process-wide singleton owner of the shared [FlutterEngine] (`paios_shared_engine`) used by both
 * [MainActivity] and [PaiosBubbleActivity]. Registers engine-scoped plugins and channels so speech
 * events and bubble-to-main transitions survive Activity recreation.
 */
object PaiosFlutterEngineHolder {
    const val ENGINE_ID = "paios_shared_engine"

    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var speechEventSink: EventChannel.EventSink? = null

    @Volatile
    private var activeHostActivityRef: WeakReference<Activity>? = null

    @Volatile
    private var bubbleActivityRef: WeakReference<PaiosBubbleActivity>? = null

    fun setActiveHostActivity(activity: Activity) {
        activeHostActivityRef = WeakReference(activity)
    }

    fun clearActiveHostActivity(activity: Activity) {
        if (activeHostActivityRef?.get() === activity) {
            activeHostActivityRef = null
        }
    }

    fun setBubbleActivity(activity: PaiosBubbleActivity) {
        bubbleActivityRef = WeakReference(activity)
    }

    fun clearBubbleActivity(activity: PaiosBubbleActivity) {
        if (bubbleActivityRef?.get() === activity) {
            bubbleActivityRef = null
        }
    }

    /** Posts a speech recognition event to the engine-scoped `speech_events` sink on the main looper. */
    fun emitSpeechEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            speechEventSink?.success(payload)
        }
    }

    /** Returns the cached [FlutterEngine] or creates, configures, and starts the Dart entrypoint once. */
    @Synchronized
    fun getOrCreateEngine(context: Context): FlutterEngine {
        FlutterEngineCache.getInstance().get(ENGINE_ID)?.let { return it }

        val appCtx = context.applicationContext
        val engine = FlutterEngine(appCtx)
        try {
            engine.plugins.add(FlutterLocalAiPlugin())
        } catch (e: Exception) {
            Log.e("PaiosEngineHolder", "Error registering FlutterLocalAiPlugin", e)
        }
        try {
            engine.plugins.add(FileAccessPlugin())
        } catch (e: Exception) {
            Log.e("PaiosEngineHolder", "Error registering FileAccessPlugin", e)
        }
        try {
            engine.plugins.add(PaiosLlamaPlugin())
        } catch (e: Exception) {
            Log.e("PaiosEngineHolder", "Error registering PaiosLlamaPlugin", e)
        }
        try {
            engine.plugins.add(PaiosShizukuPlugin())
        } catch (e: Exception) {
            Log.e("PaiosEngineHolder", "Error registering PaiosShizukuPlugin", e)
        }

        // Engine-scoped speech EventChannel so speechEventSink survives Activity recreation.
        EventChannel(
            engine.dartExecutor.binaryMessenger,
            "page.puzzak.paios/speech_events"
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                speechEventSink = events
            }

            override fun onCancel(arguments: Any?) {
                speechEventSink = null
            }
        })

        // Engine-scoped bubble MethodChannel so PaiosBubbleActivity never clobbers MainActivity
        // or retains a stale Activity reference.
        MethodChannel(
            engine.dartExecutor.binaryMessenger,
            "page.puzzak.paios/bubble"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "openInMainApp" -> {
                    val launcherCtx: Context = bubbleActivityRef?.get()
                        ?: activeHostActivityRef?.get()
                        ?: appCtx
                    val launchIntent = Intent(launcherCtx, MainActivity::class.java).apply {
                        addFlags(
                            Intent.FLAG_ACTIVITY_NEW_TASK or
                                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                                Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
                        )
                    }
                    launcherCtx.startActivity(launchIntent)
                    FlutterLocalAiPlugin.deliverBubbleMode(isBubble = false, chatId = null)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        return engine
    }
}
