package page.puzzak.geminilocal

import android.content.Context
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor

object PaiosFlutterEngineHolder {
    const val ENGINE_ID = "paios_shared_engine"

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
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        return engine
    }
}
