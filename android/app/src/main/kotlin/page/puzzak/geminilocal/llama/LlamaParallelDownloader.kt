package page.puzzak.geminilocal.llama

import android.content.Context
import android.os.Handler
import android.os.StatFs
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import page.puzzak.geminilocal.PaiosBackgroundService
import page.puzzak.geminilocal.PaiosLlamaRuntime

/**
 * Downloads GGUF model files into [modelsDir] using multi-connection HTTP range requests with
 * resumable `.part` / `.part.meta` checkpoints, single-stream fallback, and GGUF magic-header
 * verification. Runs network/disk I/O on [Dispatchers.IO] and posts progress events to [mainHandler].
 */
class LlamaParallelDownloader(
    private val appContext: Context,
    private val modelsDir: File,
    private val mainHandler: Handler,
    private val pluginScope: CoroutineScope
) {
    companion object {
        private const val TAG = "PaiosLlamaPlugin"
        private const val PARALLEL_CONNECTIONS = 3
        private const val PARALLEL_MIN_BYTES = 8L * 1024L * 1024L
        private const val DOWNLOAD_BUFFER_BYTES = 1024 * 1024
        private const val STORAGE_HEADROOM_BYTES = 256L * 1024L * 1024L
        private const val MAX_REDIRECTS = 8
        private const val PROGRESS_EMIT_INTERVAL_MS = 250L
    }

    @Volatile
    var downloadEventSink: EventChannel.EventSink? = null

    @Volatile
    private var activeDownloadJob: Job? = null

    @Volatile
    private var activeDownloadId: String? = null

    private val downloadGen = AtomicLong(0L)
    private val activeDownloadCancelDeletePartial = AtomicBoolean(false)
    private val activeDownloadConnections = CopyOnWriteArrayList<HttpURLConnection>()
    private val downloadMetaLock = Any()

    private data class DownloadProbe(
        val resolvedUrl: String,
        val totalBytes: Long,
        val acceptRanges: Boolean
    )

    private data class ResolvedHttpConnection(
        val finalUrl: String,
        val connection: HttpURLConnection
    )

    /** Aborts active HTTP connections, cancels any running download job, and clears foreground service state. */
    fun dispose() {
        downloadEventSink = null
        abortActiveDownloadConnections()
        activeDownloadJob?.cancel()
        activeDownloadJob = null
        activeDownloadId = null
        PaiosBackgroundService.setDownloadActive(appContext, false, null)
    }

    private fun emitDownloadEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            downloadEventSink?.success(payload)
        }
    }

    private fun abortActiveDownloadConnections() {
        val snapshot = activeDownloadConnections.toList()
        activeDownloadConnections.clear()
        for (conn in snapshot) {
            runCatching { conn.disconnect() }
        }
    }

    private fun isHuggingFaceHost(host: String?): Boolean {
        if (host.isNullOrBlank()) return false
        val lower = host.lowercase()
        return lower == "huggingface.co" || lower.endsWith(".huggingface.co")
    }

    /** Cancels the active download and optionally marks partial `.part`/`.part.meta` files for deletion. */
    fun handleCancelParallelDownload(deletePartial: Boolean, result: MethodChannel.Result) {
        activeDownloadCancelDeletePartial.set(deletePartial)
        abortActiveDownloadConnections()
        activeDownloadJob?.cancel()
        result.success(true)
    }

    /** Validates the target filename, checks free storage headroom, and launches a parallel or single-stream GGUF download. */
    fun handleStartParallelDownload(
        id: String,
        name: String,
        filename: String,
        url: String,
        hfToken: String?,
        result: MethodChannel.Result
    ) {
        val safeFilename = filename
            .substringAfterLast('/')
            .substringAfterLast('\\')
            .trim()
        if (safeFilename.isBlank() || safeFilename == "." || safeFilename == "..") {
            result.error("BAD_ARGS", "Invalid filename", null)
            return
        }

        modelsDir.mkdirs()
        val canonicalBase = modelsDir.canonicalFile.path.trimEnd(File.separatorChar) + File.separator
        val destFile = File(modelsDir, safeFilename).canonicalFile
        if (!destFile.path.startsWith(canonicalBase)) {
            result.error("INVALID_PATH", "Filename escapes models directory", null)
            return
        }

        // Cancel any prior active download without deleting its partial files unless explicitly cancelled.
        activeDownloadCancelDeletePartial.set(false)
        abortActiveDownloadConnections()
        activeDownloadJob?.cancel()

        val myGen = downloadGen.incrementAndGet()
        activeDownloadId = id
        PaiosBackgroundService.setDownloadActive(appContext, true, name)

        val partFile = File(modelsDir, "$safeFilename.part")
        val metaFile = File(modelsDir, "$safeFilename.part.meta")

        activeDownloadJob = pluginScope.launch(Dispatchers.IO) {
            var chunkProgress: Array<AtomicLong>? = null
            var probedTotalBytes = -1L

            try {
                emitDownloadEvent(
                    mapOf(
                        "id" to id,
                        "name" to name,
                        "status" to "downloading",
                        "receivedBytes" to 0L,
                        "totalBytes" to 0L,
                        "bytesPerSec" to 0L
                    )
                )

                val probe = probeDownloadTarget(url, hfToken)
                probedTotalBytes = probe.totalBytes
                ensureActive()

                val useParallel = probe.totalBytes > PARALLEL_MIN_BYTES && probe.acceptRanges

                var chunkRanges: Array<LongRange>? = null
                var resumedBytes = 0L
                var isResuming = false

                if (useParallel) {
                    val ranges = computeChunkRanges(probe.totalBytes, PARALLEL_CONNECTIONS)
                    val lengths = LongArray(ranges.size) { i -> ranges[i].last - ranges[i].first + 1L }
                    val saved = loadResumeProgress(metaFile, partFile, probe.totalBytes, ranges.size, lengths)
                    chunkRanges = ranges
                    if (saved != null) {
                        isResuming = true
                        chunkProgress = Array(ranges.size) { i -> AtomicLong(saved[i]) }
                        resumedBytes = saved.sum()
                    } else {
                        chunkProgress = Array(ranges.size) { AtomicLong(0L) }
                    }
                }

                // Check available storage (totalBytes + 256MB headroom, accounting for already-allocated .part on resume).
                val availableBytes = runCatching { StatFs(modelsDir.absolutePath).availableBytes }
                    .getOrDefault(Long.MAX_VALUE)
                val alreadyAllocated = if (isResuming && partFile.exists()) partFile.length() else 0L
                val bytesNeeded = if (probe.totalBytes > 0L) {
                    (probe.totalBytes - alreadyAllocated).coerceAtLeast(0L) + STORAGE_HEADROOM_BYTES
                } else {
                    STORAGE_HEADROOM_BYTES
                }
                if (availableBytes < bytesNeeded) {
                    emitDownloadEvent(
                        mapOf(
                            "id" to id,
                            "name" to name,
                            "status" to "error",
                            "error" to "insufficient_storage"
                        )
                    )
                    return@launch
                }

                val totalReceived = AtomicLong(resumedBytes)

                if (useParallel && chunkRanges != null && chunkProgress != null) {
                    if (!isResuming) {
                        RandomAccessFile(partFile, "rw").use { raf ->
                            raf.setLength(probe.totalBytes)
                        }
                        saveResumeProgress(metaFile, probe.totalBytes, chunkProgress!!)
                    }

                    val progressArray = chunkProgress!!
                    val ranges = chunkRanges

                    coroutineScope {
                        val reporter = launch(Dispatchers.IO) {
                            var lastTimeMs = SystemClock.elapsedRealtime()
                            var lastBytes = totalReceived.get()
                            var smoothedSpeed = 0.0
                            var tick = 0
                            while (isActive) {
                                delay(PROGRESS_EMIT_INTERVAL_MS)
                                val nowMs = SystemClock.elapsedRealtime()
                                val currentBytes = totalReceived.get()
                                val deltaMs = (nowMs - lastTimeMs).coerceAtLeast(1L)
                                val deltaBytes = (currentBytes - lastBytes).coerceAtLeast(0L)
                                val instantSpeed = (deltaBytes.toDouble() * 1000.0) / deltaMs.toDouble()
                                smoothedSpeed = if (smoothedSpeed <= 0.0) {
                                    instantSpeed
                                } else {
                                    (smoothedSpeed * 0.65) + (instantSpeed * 0.35)
                                }
                                lastTimeMs = nowMs
                                lastBytes = currentBytes

                                emitDownloadEvent(
                                    mapOf(
                                        "id" to id,
                                        "name" to name,
                                        "status" to "downloading",
                                        "receivedBytes" to currentBytes,
                                        "totalBytes" to probe.totalBytes,
                                        "bytesPerSec" to smoothedSpeed.toLong()
                                    )
                                )

                                tick += 1
                                if (tick % 4 == 0) {
                                    saveResumeProgress(metaFile, probe.totalBytes, progressArray)
                                }
                            }
                        }

                        try {
                            val jobs = ranges.indices.map { chunkIdx ->
                                async(Dispatchers.IO) {
                                    downloadChunkWithRetry(
                                        chunkIndex = chunkIdx,
                                        range = ranges[chunkIdx],
                                        resolvedUrl = probe.resolvedUrl,
                                        originalUrl = url,
                                        hfToken = hfToken,
                                        partFile = partFile,
                                        chunkCounter = progressArray[chunkIdx],
                                        totalReceived = totalReceived
                                    )
                                }
                            }
                            jobs.awaitAll()
                        } finally {
                            reporter.cancel()
                            saveResumeProgress(metaFile, probe.totalBytes, progressArray)
                        }
                    }
                } else {
                    // Single buffered 512 KB stream fallback.
                    if (metaFile.exists()) {
                        metaFile.delete()
                    }
                    totalReceived.set(0L)

                    coroutineScope {
                        val reporter = launch(Dispatchers.IO) {
                            var lastTimeMs = SystemClock.elapsedRealtime()
                            var lastBytes = 0L
                            var smoothedSpeed = 0.0
                            while (isActive) {
                                delay(PROGRESS_EMIT_INTERVAL_MS)
                                val nowMs = SystemClock.elapsedRealtime()
                                val currentBytes = totalReceived.get()
                                val deltaMs = (nowMs - lastTimeMs).coerceAtLeast(1L)
                                val deltaBytes = (currentBytes - lastBytes).coerceAtLeast(0L)
                                val instantSpeed = (deltaBytes.toDouble() * 1000.0) / deltaMs.toDouble()
                                smoothedSpeed = if (smoothedSpeed <= 0.0) {
                                    instantSpeed
                                } else {
                                    (smoothedSpeed * 0.65) + (instantSpeed * 0.35)
                                }
                                lastTimeMs = nowMs
                                lastBytes = currentBytes

                                emitDownloadEvent(
                                    mapOf(
                                        "id" to id,
                                        "name" to name,
                                        "status" to "downloading",
                                        "receivedBytes" to currentBytes,
                                        "totalBytes" to probe.totalBytes.coerceAtLeast(0L),
                                        "bytesPerSec" to smoothedSpeed.toLong()
                                    )
                                )
                            }
                        }

                        try {
                            downloadSingleStream(
                                targetUrl = probe.resolvedUrl,
                                hfToken = hfToken,
                                partFile = partFile,
                                totalReceived = totalReceived
                            )
                        } finally {
                            reporter.cancel()
                        }
                    }
                }

                ensureActive()

                if (!verifyGgufHeader(partFile)) {
                    partFile.delete()
                    metaFile.delete()
                    emitDownloadEvent(
                        mapOf(
                            "id" to id,
                            "name" to name,
                            "status" to "error",
                            "error" to "invalid_gguf_header"
                        )
                    )
                    return@launch
                }

                if (destFile.exists()) {
                    destFile.delete()
                }
                if (!partFile.renameTo(destFile)) {
                    partFile.copyTo(destFile, overwrite = true)
                    partFile.delete()
                }
                metaFile.delete()

                val finalSize = destFile.length()
                val reportedTotal = if (probe.totalBytes > 0L) probe.totalBytes else finalSize
                emitDownloadEvent(
                    mapOf(
                        "id" to id,
                        "name" to name,
                        "status" to "done",
                        "path" to destFile.absolutePath,
                        "receivedBytes" to finalSize,
                        "totalBytes" to reportedTotal
                    )
                )
            } catch (_: CancellationException) {
                if (activeDownloadCancelDeletePartial.get()) {
                    runCatching { partFile.delete() }
                    runCatching { metaFile.delete() }
                } else if (chunkProgress != null && probedTotalBytes > 0L) {
                    saveResumeProgress(metaFile, probedTotalBytes, chunkProgress!!)
                }
                emitDownloadEvent(
                    mapOf(
                        "id" to id,
                        "name" to name,
                        "status" to "cancelled"
                    )
                )
            } catch (t: Throwable) {
                if (chunkProgress != null && probedTotalBytes > 0L) {
                    saveResumeProgress(metaFile, probedTotalBytes, chunkProgress!!)
                }
                Log.e(TAG, "Parallel download failed for $id", t)
                emitDownloadEvent(
                    mapOf(
                        "id" to id,
                        "name" to name,
                        "status" to "error",
                        "error" to (t.message ?: t.javaClass.simpleName)
                    )
                )
            } finally {
                if (myGen == downloadGen.get()) {
                    activeDownloadJob = null
                    activeDownloadId = null
                    PaiosBackgroundService.setDownloadActive(appContext, false, null)
                }
            }
        }

        result.success(true)
    }

    /** Manually follows up to [MAX_REDIRECTS] redirects while attaching the Hugging Face bearer token only to HF hosts. */
    private fun openResolvedConnection(
        startUrl: String,
        method: String,
        hfToken: String?,
        extraHeaders: Map<String, String> = emptyMap()
    ): ResolvedHttpConnection {
        var currentUrl = startUrl
        for (hop in 0..MAX_REDIRECTS) {
            val urlObj = URL(currentUrl)
            val conn = (urlObj.openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                requestMethod = method
                connectTimeout = 20_000
                readTimeout = 30_000
                setRequestProperty("User-Agent", "PAIOS-Android/1.0")
                setRequestProperty("Accept-Encoding", "identity")
                if (!hfToken.isNullOrBlank() && isHuggingFaceHost(urlObj.host)) {
                    setRequestProperty("Authorization", "Bearer $hfToken")
                }
                for ((k, v) in extraHeaders) {
                    setRequestProperty(k, v)
                }
            }

            activeDownloadConnections.add(conn)
            val code = try {
                conn.responseCode
            } catch (e: Throwable) {
                activeDownloadConnections.remove(conn)
                runCatching { conn.disconnect() }
                throw e
            }

            if (code == HttpURLConnection.HTTP_MOVED_PERM ||
                code == HttpURLConnection.HTTP_MOVED_TEMP ||
                code == HttpURLConnection.HTTP_SEE_OTHER ||
                code == 307 ||
                code == 308
            ) {
                val location = conn.getHeaderField("Location")
                activeDownloadConnections.remove(conn)
                runCatching { conn.disconnect() }
                if (location.isNullOrBlank()) {
                    throw IOException("Redirect ($code) missing Location header")
                }
                currentUrl = URL(urlObj, location).toString()
                continue
            }

            return ResolvedHttpConnection(currentUrl, conn)
        }
        throw IOException("Too many redirects (>$MAX_REDIRECTS)")
    }

    /** Probes content length and byte-range support via `HEAD`, falling back to `GET Range: bytes=0-0`. */
    private fun probeDownloadTarget(url: String, hfToken: String?): DownloadProbe {
        // 1. Try HEAD first (following up to 8 redirects manually).
        val headProbe = runCatching {
            val resolved = openResolvedConnection(url, "HEAD", hfToken)
            val conn = resolved.connection
            try {
                val code = conn.responseCode
                if (code == 401 || code == 403) {
                    throw IOException("HTTP $code")
                }
                if (code in 200..299) {
                    val contentLength = conn.contentLengthLong.takeIf { it > 0L }
                        ?: conn.getHeaderField("Content-Length")?.toLongOrNull()
                        ?: -1L
                    val acceptRanges = conn.getHeaderField("Accept-Ranges")
                        ?.contains("bytes", ignoreCase = true) == true
                    if (contentLength > 0L && acceptRanges) {
                        return@runCatching DownloadProbe(resolved.finalUrl, contentLength, true)
                    }
                }
                null
            } finally {
                activeDownloadConnections.remove(conn)
                runCatching { conn.disconnect() }
            }
        }
        headProbe.exceptionOrNull()?.let { err ->
            if (err.message == "HTTP 401" || err.message == "HTTP 403") {
                throw err
            }
        }
        headProbe.getOrNull()?.let { return it }

        // 2. Fallback to GET with Range: bytes=0-0.
        val resolved = openResolvedConnection(
            startUrl = url,
            method = "GET",
            hfToken = hfToken,
            extraHeaders = mapOf("Range" to "bytes=0-0")
        )
        val conn = resolved.connection
        try {
            val code = conn.responseCode
            when (code) {
                HttpURLConnection.HTTP_PARTIAL -> {
                    val contentRange = conn.getHeaderField("Content-Range") ?: ""
                    val totalBytes = contentRange.substringAfter('/', "").trim().toLongOrNull() ?: -1L
                    return DownloadProbe(resolved.finalUrl, totalBytes, totalBytes > 0L)
                }
                HttpURLConnection.HTTP_OK -> {
                    val contentLength = conn.contentLengthLong.takeIf { it > 0L }
                        ?: conn.getHeaderField("Content-Length")?.toLongOrNull()
                        ?: -1L
                    val acceptRanges = conn.getHeaderField("Accept-Ranges")
                        ?.contains("bytes", ignoreCase = true) == true
                    return DownloadProbe(resolved.finalUrl, contentLength, acceptRanges)
                }
                else -> throw IOException("HTTP $code")
            }
        } finally {
            activeDownloadConnections.remove(conn)
            runCatching { conn.disconnect() }
        }
    }

    private fun computeChunkRanges(totalBytes: Long, chunkCount: Int): Array<LongRange> {
        val baseSize = totalBytes / chunkCount
        return Array(chunkCount) { i ->
            val start = i * baseSize
            val end = if (i == chunkCount - 1) totalBytes - 1L else ((i + 1) * baseSize) - 1L
            start..end
        }
    }

    /** Downloads a single byte range into [partFile] using a 1 MB write buffer, re-resolving expired CDN URLs on retry. */
    private suspend fun downloadChunkWithRetry(
        chunkIndex: Int,
        range: LongRange,
        resolvedUrl: String,
        originalUrl: String,
        hfToken: String?,
        partFile: File,
        chunkCounter: AtomicLong,
        totalReceived: AtomicLong
    ) {
        val chunkLength = range.last - range.first + 1L
        var currentUrl = resolvedUrl
        var attempt = 0
        val maxAttempts = 4

        while (true) {
            coroutineContext.ensureActive()
            var written = chunkCounter.get()
            if (written >= chunkLength) return

            val rangeStart = range.first + written
            val rangeEnd = range.last

            try {
                val resolved = openResolvedConnection(
                    startUrl = currentUrl,
                    method = "GET",
                    hfToken = hfToken,
                    extraHeaders = mapOf("Range" to "bytes=$rangeStart-$rangeEnd")
                )
                val conn = resolved.connection
                try {
                    val code = conn.responseCode
                    if ((code == 401 || code == 403 || code == 410) && currentUrl != originalUrl) {
                        currentUrl = originalUrl
                        throw IOException("CDN URL expired ($code), re-resolving")
                    }
                    if (code != HttpURLConnection.HTTP_PARTIAL) {
                        throw IOException("Chunk $chunkIndex expected HTTP 206, got $code")
                    }

                    RandomAccessFile(partFile, "rw").use { raf ->
                        raf.seek(rangeStart)
                        conn.inputStream.use { input ->
                            // Accumulate TCP packets into a 1 MB userspace write buffer so we only
                            // issue 1 random-offset flash write syscall per 1 MB instead of per 4-16 KB packet.
                            val writeBuf = ByteArray(DOWNLOAD_BUFFER_BYTES)
                            var buffered = 0
                            while (written < chunkLength) {
                                coroutineContext.ensureActive()
                                val remaining = chunkLength - written - buffered
                                if (remaining <= 0L) break
                                val space = minOf((writeBuf.size - buffered).toLong(), remaining).toInt()
                                val read = input.read(writeBuf, buffered, space)
                                if (read <= 0) break
                                buffered += read
                                totalReceived.addAndGet(read.toLong())
                                if (buffered >= writeBuf.size || (written + buffered) >= chunkLength) {
                                    raf.write(writeBuf, 0, buffered)
                                    written += buffered
                                    chunkCounter.set(written)
                                    buffered = 0
                                }
                            }
                            if (buffered > 0) {
                                raf.write(writeBuf, 0, buffered)
                                written += buffered
                                chunkCounter.set(written)
                            }
                        }
                    }

                    if (written >= chunkLength) {
                        return
                    }
                    throw IOException("Chunk $chunkIndex ended prematurely ($written/$chunkLength)")
                } finally {
                    activeDownloadConnections.remove(conn)
                    runCatching { conn.disconnect() }
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: IOException) {
                attempt += 1
                if (attempt >= maxAttempts) {
                    throw e
                }
                delay(1000L * attempt)
            }
        }
    }

    /** Fallback sequential buffered download for servers that do not support byte ranges or small files. */
    private suspend fun downloadSingleStream(
        targetUrl: String,
        hfToken: String?,
        partFile: File,
        totalReceived: AtomicLong
    ) {
        val resolved = openResolvedConnection(targetUrl, "GET", hfToken)
        val conn = resolved.connection
        try {
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IOException("HTTP $code")
            }
            BufferedOutputStream(FileOutputStream(partFile), DOWNLOAD_BUFFER_BYTES).use { output ->
                conn.inputStream.use { input ->
                    val buffer = ByteArray(DOWNLOAD_BUFFER_BYTES)
                    while (true) {
                        coroutineContext.ensureActive()
                        val read = input.read(buffer)
                        if (read <= 0) break
                        output.write(buffer, 0, read)
                        totalReceived.addAndGet(read.toLong())
                    }
                }
                output.flush()
            }
        } finally {
            activeDownloadConnections.remove(conn)
            runCatching { conn.disconnect() }
        }
    }

    /** Restores validated per-chunk byte offsets from [metaFile] if it matches [partFile] size and chunk layout. */
    private fun loadResumeProgress(
        metaFile: File,
        partFile: File,
        totalBytes: Long,
        chunkCount: Int,
        chunkLengths: LongArray
    ): LongArray? = runCatching {
        if (!metaFile.exists() || !partFile.exists()) return@runCatching null
        if (partFile.length() != totalBytes) return@runCatching null
        val json = JSONObject(metaFile.readText())
        if (json.optLong("totalBytes", -1L) != totalBytes) return@runCatching null
        if (json.optInt("chunks", -1) != chunkCount) return@runCatching null
        val arr = json.optJSONArray("progress") ?: return@runCatching null
        if (arr.length() != chunkCount) return@runCatching null
        val result = LongArray(chunkCount)
        for (i in 0 until chunkCount) {
            val v = arr.optLong(i, -1L)
            if (v < 0L || v > chunkLengths[i]) return@runCatching null
            result[i] = v
        }
        result
    }.getOrNull()

    /** Atomically persists per-chunk resume offsets to [metaFile] via a temporary file rename. */
    private fun saveResumeProgress(
        metaFile: File,
        totalBytes: Long,
        chunkProgress: Array<AtomicLong>
    ) {
        synchronized(downloadMetaLock) {
            runCatching {
                val arr = JSONArray()
                for (counter in chunkProgress) {
                    arr.put(counter.get())
                }
                val json = JSONObject().apply {
                    put("totalBytes", totalBytes)
                    put("chunks", chunkProgress.size)
                    put("progress", arr)
                }
                val tmp = File(metaFile.parentFile, "${metaFile.name}.tmp")
                tmp.writeText(json.toString())
                if (!tmp.renameTo(metaFile)) {
                    metaFile.writeText(json.toString())
                    tmp.delete()
                }
            }
        }
    }

    /** Verifies that the first 4 bytes of [file] match the `GGUF` magic header. */
    private fun verifyGgufHeader(file: File): Boolean = runCatching {
        if (!file.exists() || file.length() < 4L) return@runCatching false
        val header = ByteArray(4)
        FileInputStream(file).use { input ->
            var readTotal = 0
            while (readTotal < 4) {
                val n = input.read(header, readTotal, 4 - readTotal)
                if (n <= 0) break
                readTotal += n
            }
            readTotal == 4 && header.contentEquals(PaiosLlamaRuntime.GGUF_MAGIC)
        }
    }.getOrDefault(false)
}
