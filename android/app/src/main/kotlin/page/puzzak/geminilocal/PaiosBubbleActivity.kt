package page.puzzak.geminilocal

import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.annotation.NonNull
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class PaiosBubbleActivity : FlutterActivity() {

    override fun provideFlutterEngine(context: Context): FlutterEngine =
        PaiosFlutterEngineHolder.getOrCreateEngine(context)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "page.puzzak.paios/bubble"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "openInMainApp" -> {
                    val launchIntent = Intent(this, MainActivity::class.java).apply {
                        addFlags(
                            Intent.FLAG_ACTIVITY_NEW_TASK or
                                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                                Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
                        )
                    }
                    startActivity(launchIntent)
                    FlutterLocalAiPlugin.deliverBubbleMode(isBubble = false, chatId = null)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        notifyBubbleMode(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        notifyBubbleMode(intent)
    }

    override fun onResume() {
        super.onResume()
        notifyBubbleMode(intent)
    }

    override fun onDestroy() {
        if (isFinishing) {
            FlutterLocalAiPlugin.deliverBubbleMode(isBubble = false, chatId = null)
        }
        super.onDestroy()
    }

    private fun notifyBubbleMode(sourceIntent: Intent?) {
        val chatId = sourceIntent?.getStringExtra("chat_id")
        FlutterLocalAiPlugin.deliverBubbleMode(isBubble = true, chatId = chatId)
    }
}
