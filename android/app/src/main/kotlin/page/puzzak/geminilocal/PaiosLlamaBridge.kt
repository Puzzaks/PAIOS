package page.puzzak.geminilocal

import android.util.Log
import androidx.annotation.Keep

/**
 * Low-level JNI bridge to `libpaios_llama.so` (llama.cpp + Tensor NPU/Vulkan backends).
 * All `native*` entrypoints are NOT thread-safe and MUST be serialized on
 * [PaiosLlamaRuntime.nativeExecutor] (except [nativeCancel], which sets an atomic stop flag).
 */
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

    /** Native-to-Kotlin streaming token callback invoked from the JNI generation thread. */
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
        npuMode: Int
    ): String

    external fun nativeLoadModel(
        modelPath: String,
        nCtx: Int,
        nThreads: Int,
        nThreadsBatch: Int,
        npuMode: Int,
        useGpu: Boolean,
        kvCacheType: Int,
        gpuLayerPercent: Int,
        mmprojPath: String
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
        grammar: String,
        imagePath: String
    )

    external fun nativeSaveSessionState(path: String): String

    external fun nativeLoadSessionState(path: String): String
}
