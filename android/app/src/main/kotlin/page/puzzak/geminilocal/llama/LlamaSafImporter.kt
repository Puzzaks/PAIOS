package page.puzzak.geminilocal.llama

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import page.puzzak.geminilocal.PaiosLlamaRuntime

/**
 * Handles Android Storage Access Framework (`ACTION_OPEN_DOCUMENT`) picking and copying of local
 * GGUF model files into [modelsDir], validating the 4-byte GGUF magic header before atomic rename.
 */
class LlamaSafImporter(
    private val appContext: Context,
    private val modelsDir: File,
    private val pluginScope: CoroutineScope,
    private val activityProvider: () -> Activity?
) {
    companion object {
        private const val TAG = "PaiosLlamaPlugin"
        private const val REQUEST_PICK_GGUF = 4209
    }

    private var pendingPickResult: MethodChannel.Result? = null

    /** Launches the system document picker for selecting a local `.gguf` file. */
    fun handlePickGgufFile(result: MethodChannel.Result) {
        val act = activityProvider() ?: return result.error("NO_ACTIVITY", "No activity attached", null)
        if (pendingPickResult != null) {
            result.error("PICK_IN_PROGRESS", "A file picker request is already in progress", null)
            return
        }
        pendingPickResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        act.startActivityForResult(intent, REQUEST_PICK_GGUF)
    }

    /** Processes the SAF picker result and kicks off asynchronous import when a URI is returned. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_PICK_GGUF) return false
        val result = pendingPickResult ?: return true
        pendingPickResult = null

        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            result.success(null)
            return true
        }

        val uri = data.data!!
        importGgufFromUri(uri, result)
        return true
    }

    /** Streams [uri] into a temporary file, verifies its GGUF magic header, and atomically moves it into [modelsDir]. */
    private fun importGgufFromUri(uri: Uri, result: MethodChannel.Result) {
        val ctx = appContext
        pluginScope.launch {
            var tempFile: File? = null
            try {
                modelsDir.mkdirs()
                val rawName = resolveDisplayName(ctx, uri)
                val safeName = sanitizeModelFileName(rawName)
                tempFile = File(modelsDir, ".import_${System.currentTimeMillis()}.tmp")

                val inputStream = ctx.contentResolver.openInputStream(uri)
                if (inputStream == null) {
                    withContext(Dispatchers.Main) {
                        result.error("READ_ERROR", "Cannot open selected file", null)
                    }
                    return@launch
                }

                var isValidGguf = false
                inputStream.use { input ->
                    val header = ByteArray(4)
                    var headerRead = 0
                    while (headerRead < 4) {
                        val n = input.read(header, headerRead, 4 - headerRead)
                        if (n <= 0) break
                        headerRead += n
                    }
                    if (headerRead == 4 && header.contentEquals(PaiosLlamaRuntime.GGUF_MAGIC)) {
                        isValidGguf = true
                        FileOutputStream(tempFile).use { output ->
                            output.write(header, 0, 4)
                            val buffer = ByteArray(1024 * 1024)
                            while (true) {
                                val read = input.read(buffer)
                                if (read <= 0) break
                                output.write(buffer, 0, read)
                            }
                            output.flush()
                        }
                    }
                }

                if (!isValidGguf) {
                    tempFile.delete()
                    withContext(Dispatchers.Main) {
                        result.error(
                            "NOT_GGUF",
                            "Selected file does not have a valid GGUF header",
                            null
                        )
                    }
                    return@launch
                }

                val destFile = File(modelsDir, safeName)
                if (destFile.exists()) {
                    destFile.delete()
                }
                if (!tempFile.renameTo(destFile)) {
                    tempFile.copyTo(destFile, overwrite = true)
                    tempFile.delete()
                }

                withContext(Dispatchers.Main) {
                    result.success(destFile.absolutePath)
                }
            } catch (e: Exception) {
                tempFile?.delete()
                Log.e(TAG, "importGgufFromUri failed", e)
                withContext(Dispatchers.Main) {
                    result.error("IMPORT_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    /** Queries [OpenableColumns.DISPLAY_NAME] for [uri], falling back to its last path segment or a timestamped name. */
    private fun resolveDisplayName(context: Context, uri: Uri): String {
        runCatching {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) {
                        val name = cursor.getString(idx)
                        if (!name.isNullOrBlank()) return name
                    }
                }
            }
        }
        val lastSeg = uri.lastPathSegment?.substringAfterLast('/')?.substringAfterLast(':')
        return if (!lastSeg.isNullOrBlank()) lastSeg else "model_${System.currentTimeMillis()}.gguf"
    }

    private fun sanitizeModelFileName(rawName: String): String {
        val cleaned = rawName
            .substringAfterLast('/')
            .substringAfterLast('\\')
            .replace(Regex("[^a-zA-Z0-9._-]"), "_")
            .trimStart('.')
        val base = if (cleaned.isBlank()) "model_${System.currentTimeMillis()}" else cleaned
        return if (base.endsWith(".gguf", ignoreCase = true)) base else "$base.gguf"
    }
}
