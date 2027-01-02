package page.puzzak.geminilocal.llama

import android.content.Context
import android.os.Handler
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import page.puzzak.geminilocal.PaiosLlamaBridge
import page.puzzak.geminilocal.PaiosLlamaRuntime

/** Recursively converts a [JSONObject] into a Kotlin `Map` suitable for Flutter method channel replies. */
internal fun jsonObjectToMap(json: JSONObject): Map<String, Any?> {
    val map = LinkedHashMap<String, Any?>()
    val keys = json.keys()
    while (keys.hasNext()) {
        val key = keys.next()
        map[key] = jsonValueToKotlin(json.opt(key))
    }
    return map
}

private fun jsonValueToKotlin(value: Any?): Any? = when (value) {
    null, JSONObject.NULL -> null
    is JSONObject -> jsonObjectToMap(value)
    is JSONArray -> List(value.length()) { i -> jsonValueToKotlin(value.opt(i)) }
    else -> value
}

/**
 * Manages local GGUF model/kernel storage, cache cleanup, disk usage breakdowns, and serialized
 * llama.cpp KV/recurrent session state files (LRU-pruned to [MAX_SESSION_STATE_FILES]).
 * Filesystem work runs on [pluginScope]; JNI session state calls serialize on [PaiosLlamaRuntime.nativeExecutor].
 */
class LlamaStorageAndSessions(
    private val appContext: Context,
    private val modelsDir: File,
    private val kernelsDir: File,
    private val packCacheDir: File,
    private val stateCacheDir: File,
    private val mainHandler: Handler,
    private val pluginScope: CoroutineScope,
    private val telemetry: LlamaDeviceTelemetry
) {
    companion object {
        private const val TAG = "PaiosLlamaPlugin"
        private const val MAX_SESSION_STATE_FILES = 3
    }

    private fun dirSizeAndCount(dir: File): Pair<Long, Int> = runCatching {
        if (!dir.exists()) return@runCatching Pair(0L, 0)
        var totalBytes = 0L
        var fileCount = 0
        dir.walkTopDown()
            .onFail { _, _ -> }
            .forEach { file ->
                if (file.isFile) {
                    totalBytes += file.length()
                    fileCount += 1
                }
            }
        Pair(totalBytes, fileCount)
    }.getOrDefault(Pair(0L, 0))

    // ── Local Model & Kernel File Management ──────────────────────────────────

    /** Lists all `.gguf` files in [modelsDir] sorted by name with path and byte size. */
    fun handleListLocalModels(result: MethodChannel.Result) {
        pluginScope.launch {
            val models = try {
                if (!modelsDir.exists()) {
                    emptyList()
                } else {
                    modelsDir.listFiles()
                        ?.filter { it.isFile && it.name.endsWith(".gguf", ignoreCase = true) }
                        ?.sortedBy { it.name.lowercase() }
                        ?.map { file ->
                            mapOf<String, Any>(
                                "name" to file.name,
                                "path" to file.absolutePath,
                                "sizeBytes" to file.length()
                            )
                        }
                        ?: emptyList()
                }
            } catch (e: Exception) {
                Log.e(TAG, "listLocalModels failed", e)
                emptyList()
            }
            withContext(Dispatchers.Main) {
                result.success(models)
            }
        }
    }

    /** Deletes a GGUF file inside [modelsDir], first cancelling and unloading it if currently loaded in native memory. */
    fun handleDeleteLocalModel(path: String, result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                val canonicalBase = modelsDir.canonicalFile.path.trimEnd(File.separatorChar) + File.separator
                val targetFile = File(path).canonicalFile
                if (!targetFile.path.startsWith(canonicalBase)) {
                    withContext(Dispatchers.Main) {
                        result.error(
                            "INVALID_PATH",
                            "Refusing to delete file outside models directory",
                            null
                        )
                    }
                    return@launch
                }

                val currentlyLoaded = PaiosLlamaRuntime.loadedModelPath?.let {
                    runCatching { File(it).canonicalPath }.getOrNull()
                }
                if (currentlyLoaded != null && currentlyLoaded == targetFile.path) {
                    PaiosLlamaRuntime.cancelGeneration()
                    val unloadFuture = PaiosLlamaRuntime.nativeExecutor.submit {
                        PaiosLlamaRuntime.unloadModelSync()
                    }
                    unloadFuture.get()
                }

                val deleted = if (targetFile.exists() && targetFile.isFile) {
                    targetFile.delete()
                } else {
                    false
                }
                withContext(Dispatchers.Main) {
                    result.success(deleted)
                }
            } catch (e: Exception) {
                Log.e(TAG, "deleteLocalModel failed", e)
                withContext(Dispatchers.Main) {
                    result.error("DELETE_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    /** Removes Tensor G6 NPU kernels and their compiled pack cache directories. */
    fun handleDeleteNpuKernels(result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                if (kernelsDir.exists()) {
                    kernelsDir.deleteRecursively()
                }
                if (packCacheDir.exists()) {
                    packCacheDir.deleteRecursively()
                }
                withContext(Dispatchers.Main) {
                    result.success(true)
                }
            } catch (e: Exception) {
                Log.e(TAG, "deleteNpuKernels failed", e)
                withContext(Dispatchers.Main) {
                    result.error("DELETE_KERNELS_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    /** Removes Tensor G4 NPU kernels and their cache directory. */
    fun handleRemoveG4NpuKernels(result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                val g4Dir = telemetry.getG4KernelsDir()
                if (g4Dir.exists()) {
                    g4Dir.deleteRecursively()
                }
                val g4CacheDir = File(appContext.cacheDir, "g4npu")
                if (g4CacheDir.exists()) {
                    g4CacheDir.deleteRecursively()
                }
                withContext(Dispatchers.Main) {
                    result.success(true)
                }
            } catch (e: Exception) {
                Log.e(TAG, "removeG4NpuKernels failed", e)
                withContext(Dispatchers.Main) {
                    result.error("DELETE_G4_KERNELS_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    /** Computes byte totals across GGUF models, NPU kernels/caches, chat images, Hive DBs, and device storage/RAM. */
    fun handleGetStorageBreakdown(result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                var ggufModelsBytes = 0L
                var ggufModelsCount = 0
                if (modelsDir.exists()) {
                    runCatching {
                        modelsDir.listFiles()?.forEach { file ->
                            if (file.isFile && file.name.endsWith(".gguf", ignoreCase = true)) {
                                ggufModelsBytes += file.length()
                                ggufModelsCount += 1
                            }
                        }
                    }
                }

                val (g6KernelsBytes, _) = dirSizeAndCount(kernelsDir)
                val (g4KernelsBytes, _) = dirSizeAndCount(telemetry.getG4KernelsDir())
                val npuKernelsBytes = g6KernelsBytes + g4KernelsBytes
                val (g6PackCacheBytes, _) = dirSizeAndCount(packCacheDir)
                val (g4PackCacheBytes, _) = dirSizeAndCount(File(appContext.cacheDir, "g4npu"))
                val npuPackCacheBytes = g6PackCacheBytes + g4PackCacheBytes

                val chatImageDirs = listOfNotNull(
                    File(appContext.cacheDir, "paios_api_images"),
                    appContext.filesDir.parentFile?.let { File(it, "app_flutter/chat_images") },
                    File(appContext.filesDir, "chat_images")
                )
                var chatImagesBytes = 0L
                var chatImagesCount = 0
                for (dir in chatImageDirs) {
                    val (bytes, count) = dirSizeAndCount(dir)
                    chatImagesBytes += bytes
                    chatImagesCount += count
                }

                var hiveDbBytes = 0L
                val appFlutterDir = appContext.filesDir.parentFile?.let { File(it, "app_flutter") }
                if (appFlutterDir != null && appFlutterDir.exists()) {
                    runCatching {
                        appFlutterDir.listFiles()?.forEach { file ->
                            if (
                                file.isFile &&
                                (file.name.endsWith(".hive", ignoreCase = true) ||
                                    file.name.endsWith(".lock", ignoreCase = true))
                            ) {
                                hiveDbBytes += file.length()
                            }
                        }
                    }
                }

                val (freeStorageBytes, totalStorageBytes) = telemetry.readStorageStats()
                val memSnap = telemetry.readMemorySnapshot(appContext)
                val totalRamBytes = (memSnap["totalRamBytes"] as? Long) ?: 0L
                val availRamBytes = (memSnap["availRamBytes"] as? Long) ?: 0L

                val breakdown = mapOf<String, Any>(
                    "ggufModelsBytes" to ggufModelsBytes,
                    "ggufModelsCount" to ggufModelsCount,
                    "npuKernelsBytes" to npuKernelsBytes,
                    "npuPackCacheBytes" to npuPackCacheBytes,
                    "chatImagesBytes" to chatImagesBytes,
                    "chatImagesCount" to chatImagesCount,
                    "hiveDbBytes" to hiveDbBytes,
                    "freeStorageBytes" to freeStorageBytes,
                    "totalStorageBytes" to totalStorageBytes,
                    "totalRamBytes" to totalRamBytes,
                    "availRamBytes" to availRamBytes
                )
                mainHandler.post { result.success(breakdown) }
            } catch (e: Exception) {
                Log.e(TAG, "getStorageBreakdown failed", e)
                mainHandler.post {
                    result.error("STORAGE_BREAKDOWN_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    /** Clears compiled G6 and G4 NPU weight pack caches and returns the total bytes freed. */
    fun handleClearNpuPackCache(result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                var freedBytes = 0L
                val cacheDirs = listOf(packCacheDir, File(appContext.cacheDir, "g4npu"))
                for (cacheDir in cacheDirs) {
                    if (cacheDir.exists()) {
                        cacheDir.listFiles()?.forEach { child ->
                            if (child.isFile) {
                                val size = child.length()
                                if (child.delete()) {
                                    freedBytes += size
                                }
                            } else if (child.isDirectory) {
                                val (dirBytes, _) = dirSizeAndCount(child)
                                if (child.deleteRecursively()) {
                                    freedBytes += dirBytes
                                }
                            }
                        }
                    }
                }
                mainHandler.post { result.success(freedBytes) }
            } catch (e: Exception) {
                Log.e(TAG, "clearNpuPackCache failed", e)
                mainHandler.post {
                    result.error("CLEAR_CACHE_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    /** Clears temporary API images, partial `.part` downloads, and session state caches, returning total bytes freed. */
    fun handleClearTempMediaCache(result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                var freedBytes = 0L
                val apiImagesDir = File(appContext.cacheDir, "paios_api_images")
                if (apiImagesDir.exists()) {
                    apiImagesDir.listFiles()?.forEach { child ->
                        if (child.isFile) {
                            val size = child.length()
                            if (child.delete()) {
                                freedBytes += size
                            }
                        } else if (child.isDirectory) {
                            val (dirBytes, _) = dirSizeAndCount(child)
                            if (child.deleteRecursively()) {
                                freedBytes += dirBytes
                            }
                        }
                    }
                }
                if (modelsDir.exists()) {
                    modelsDir.listFiles()?.forEach { file ->
                        if (file.isFile && file.name.endsWith(".part", ignoreCase = true)) {
                            val size = file.length()
                            if (file.delete()) {
                                freedBytes += size
                            }
                        }
                    }
                }
                if (stateCacheDir.exists()) {
                    stateCacheDir.listFiles()?.forEach { child ->
                        if (child.isFile) {
                            val size = child.length()
                            if (child.delete()) {
                                freedBytes += size
                            }
                        } else if (child.isDirectory) {
                            val (dirBytes, _) = dirSizeAndCount(child)
                            if (child.deleteRecursively()) {
                                freedBytes += dirBytes
                            }
                        }
                    }
                }
                mainHandler.post { result.success(freedBytes) }
            } catch (e: Exception) {
                Log.e(TAG, "clearTempMediaCache failed", e)
                mainHandler.post {
                    result.error("CLEAR_TEMP_CACHE_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    // ── Serialized KV / Recurrent Session State Cache (#113) ──────────────────

    private fun resolveSessionStateFile(sessionId: String): File {
        val cleaned = sessionId
            .trim()
            .replace(Regex("[^a-zA-Z0-9._-]"), "_")
            .trimStart('.')
        val base = if (cleaned.isBlank()) "default" else cleaned
        val fileName = if (base.endsWith(".state", ignoreCase = true)) base else "$base.state"
        return File(stateCacheDir, fileName)
    }

    private fun pruneSessionStateCacheLru() {
        runCatching {
            if (!stateCacheDir.exists()) return
            val files = stateCacheDir.listFiles()
                ?.filter { it.isFile && it.name.endsWith(".state", ignoreCase = true) }
                ?.sortedByDescending { it.lastModified() }
                ?: return
            if (files.size > MAX_SESSION_STATE_FILES) {
                files.drop(MAX_SESSION_STATE_FILES).forEach { oldFile ->
                    oldFile.delete()
                }
            }
        }
    }

    /** Serializes the active llama.cpp KV/recurrent state to disk on [PaiosLlamaRuntime.nativeExecutor] and prunes old states. */
    fun handleSaveSessionState(sessionId: String, result: MethodChannel.Result) {
        if (!PaiosLlamaBridge.isLibraryLoaded) {
            result.success(
                mapOf(
                    "ok" to false,
                    "error" to (PaiosLlamaBridge.loadError ?: "Native library libpaios_llama.so is not loaded")
                )
            )
            return
        }

        PaiosLlamaRuntime.nativeExecutor.execute {
            try {
                stateCacheDir.mkdirs()
                val targetFile = resolveSessionStateFile(sessionId)
                val raw = PaiosLlamaBridge.nativeSaveSessionState(targetFile.absolutePath)
                val json = JSONObject(raw)
                val map = LinkedHashMap(jsonObjectToMap(json))
                if (json.optBoolean("ok", false)) {
                    targetFile.setLastModified(System.currentTimeMillis())
                    pruneSessionStateCacheLru()
                    map["path"] = targetFile.absolutePath
                } else if (targetFile.exists() && targetFile.length() == 0L) {
                    targetFile.delete()
                }
                mainHandler.post { result.success(map) }
            } catch (t: Throwable) {
                Log.e(TAG, "saveSessionState failed", t)
                mainHandler.post {
                    result.error("SAVE_STATE_ERROR", t.message ?: t.javaClass.simpleName, null)
                }
            }
        }
    }

    /** Restores a previously saved `.state` file into the active llama.cpp context on [PaiosLlamaRuntime.nativeExecutor]. */
    fun handleLoadSessionState(sessionId: String, result: MethodChannel.Result) {
        if (!PaiosLlamaBridge.isLibraryLoaded) {
            result.success(
                mapOf(
                    "ok" to false,
                    "error" to (PaiosLlamaBridge.loadError ?: "Native library libpaios_llama.so is not loaded")
                )
            )
            return
        }

        PaiosLlamaRuntime.nativeExecutor.execute {
            try {
                val targetFile = resolveSessionStateFile(sessionId)
                if (!targetFile.exists() || !targetFile.isFile) {
                    mainHandler.post {
                        result.success(mapOf("ok" to false, "error" to "Session state file not found"))
                    }
                    return@execute
                }
                val raw = PaiosLlamaBridge.nativeLoadSessionState(targetFile.absolutePath)
                val json = JSONObject(raw)
                val map = LinkedHashMap(jsonObjectToMap(json))
                if (json.optBoolean("ok", false)) {
                    targetFile.setLastModified(System.currentTimeMillis())
                }
                mainHandler.post { result.success(map) }
            } catch (t: Throwable) {
                Log.e(TAG, "loadSessionState failed", t)
                mainHandler.post {
                    result.error("LOAD_STATE_ERROR", t.message ?: t.javaClass.simpleName, null)
                }
            }
        }
    }

    /** Deletes all cached `.state` files in [stateCacheDir] and returns the total bytes freed. */
    fun handleClearSessionStateCache(result: MethodChannel.Result) {
        pluginScope.launch {
            try {
                var freedBytes = 0L
                if (stateCacheDir.exists()) {
                    stateCacheDir.listFiles()?.forEach { child ->
                        if (child.isFile) {
                            val size = child.length()
                            if (child.delete()) {
                                freedBytes += size
                            }
                        } else if (child.isDirectory) {
                            val (dirBytes, _) = dirSizeAndCount(child)
                            if (child.deleteRecursively()) {
                                freedBytes += dirBytes
                            }
                        }
                    }
                }
                mainHandler.post { result.success(freedBytes) }
            } catch (e: Exception) {
                Log.e(TAG, "clearSessionStateCache failed", e)
                mainHandler.post {
                    result.error("CLEAR_STATE_CACHE_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }
}
