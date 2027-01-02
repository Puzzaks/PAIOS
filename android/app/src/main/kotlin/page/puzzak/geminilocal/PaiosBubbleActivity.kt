package page.puzzak.geminilocal

import android.content.Context
import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * Floating Android Conversation Bubble [FlutterActivity] sharing [PaiosFlutterEngineHolder]'s
 * singleton engine. Notifies Dart of bubble mode and `chat_id` on launch/resume, and recreates
 * itself if the shared engine was detached by [MainActivity].
 */
class PaiosBubbleActivity : FlutterActivity() {

    private var detachedFromEngine = false

    override fun provideFlutterEngine(context: Context): FlutterEngine =
        PaiosFlutterEngineHolder.getOrCreateEngine(context)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        PaiosFlutterEngineHolder.setBubbleActivity(this)
        notifyBubbleMode(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        notifyBubbleMode(intent)
    }

    override fun onResume() {
        super.onResume()
        if (detachedFromEngine && !isFinishing) {
            detachedFromEngine = false
            recreate()
            return
        }
        PaiosFlutterEngineHolder.setBubbleActivity(this)
        PaiosFlutterEngineHolder.setActiveHostActivity(this)
        notifyBubbleMode(intent)
    }

    override fun detachFromFlutterEngine() {
        detachedFromEngine = true
        super.detachFromFlutterEngine()
    }

    override fun onDestroy() {
        PaiosFlutterEngineHolder.clearBubbleActivity(this)
        PaiosFlutterEngineHolder.clearActiveHostActivity(this)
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
