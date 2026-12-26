package page.puzzak.geminilocal

import android.util.Log
import androidx.annotation.Keep

@Keep
object PaiosLlamaBridge {
    private const val TAG = "PaiosLlamaBridge"

    @Volatile
    var isLibraryLoaded: Boolean = false
        private set

    @Volatile
    var loadError: String? = null
        private set

    init {
        try {
            System.loadLibrary("paios_llama")
            isLibraryLoaded = true
            loadError = null
        } catch (e: UnsatisfiedLinkError) {
            isLibraryLoaded = false
            loadError = e.message ?: "UnsatisfiedLinkError loading libpaios_llama.so"
            Log.e(TAG, "Failed to load native library paios_llama", e)
        } catch (e: SecurityException) {
            isLibraryLoaded = false
            loadError = e.message ?: "SecurityException loading libpaios_llama.so"
            Log.e(TAG, "Security error loading native library paios_llama", e)
        }
    }

    @Keep
    interface StreamCallback {
        fun onPrefillProgress(processed: Int, total: Int) {}
        fun onToken(token: String)
        fun onDone(promptTokens: Int, genTokens: Int, ttftMs: Long, tps: Double)
        fun onError(error: String)
    }

    external fun nativeInitBackend(
        kernelDir: String,
        packCacheDir: String,
        enableG6Npu: Boolean
    ): String

    external fun nativeLoadModel(
        modelPath: String,
        nCtx: Int,
        nThreads: Int,
        nThreadsBatch: Int,
        useNpu: Boolean,
        useGpu: Boolean,
        kvCacheType: Int,
        gpuLayerPercent: Int
    ): String

    external fun nativeUnloadModel()

    external fun nativeCancel()

    external fun nativeFormatChat(
        roles: Array<String>,
        contents: Array<String>
    ): String

    external fun nativeGenerateStream(
        prompt: String,
        maxTokens: Int,
        temperature: Float,
        topK: Int,
        seed: Int,
        callback: Any,
        nKeep: Int,
        seqId: Int,
        grammar: String
    )

    external fun nativeSaveSessionState(path: String): String

    external fun nativeLoadSessionState(path: String): String
}
