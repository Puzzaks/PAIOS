@file:OptIn(com.google.mlkit.genai.common.ExperimentalGenAiApi::class)

package page.puzzak.geminilocal.aicore

import android.util.Log
import com.google.mlkit.genai.common.DownloadStatus
import com.google.mlkit.genai.common.FeatureStatus
import io.flutter.plugin.common.EventChannel
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import page.puzzak.geminilocal.PaiosModelHelper

/**
 * Manages AICore model variant downloads, deduplicated per-variant coroutine jobs, and progress
 * streaming to Flutter's download [EventChannel]. Download work runs on [Dispatchers.IO] while
 * EventChannel callbacks are marshaled onto [Dispatchers.Main].
 */
internal class AiCoreVariantDownloader(
    private val coroutineScope: CoroutineScope,
    private val statusReporter: AiCoreStatusReporter,
    private val resolveRequestedStage: () -> String,
    private val resolveRequestedPreference: () -> String,
    private val getActiveClient: () -> PaiosModelHelper.ResolvedModelClient?,
    private val ensureClient: suspend (stage: String, preference: String, allowDownloadable: Boolean, forceRefresh: Boolean) -> PaiosModelHelper.ResolvedModelClient,
    private val triggerWarmupIfIdle: (PaiosModelHelper.ResolvedModelClient) -> Unit
) {
    companion object {
        private const val TAG = "FlutterLocalAi"
    }

    private data class VariantDownloadOutcome(
        val downloadedBytes: Long = 0L,
        val bytesToDownload: Long = 0L,
        val error: String? = null
    )

    val activeDownloadCount = AtomicInteger(0)
    private val variantDownloadJobs = ConcurrentHashMap<String, Job>()
    private val variantDownloadOutcomes = ConcurrentHashMap<String, VariantDownloadOutcome>()
    private val downloadJobsLock = Any()
    @Volatile
    private var downloadEventSink: EventChannel.EventSink? = null

    fun variantKey(stage: String, preference: String): String =
        "${PaiosModelHelper.normalizeReleaseStage(stage)}:${PaiosModelHelper.normalizePreference(preference)}"

    /** Creates the [EventChannel.StreamHandler] that binds the download sink and optionally triggers auto-init. */
    fun createDownloadStreamHandler(): EventChannel.StreamHandler =
        object : EventChannel.StreamHandler {
            private var downloadScope: CoroutineScope? = null

            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                if (events == null) return
                downloadEventSink = events

                val triggerInit = (arguments as? Map<*, *>)?.get("triggerInit") as? Boolean ?: true
                if (!triggerInit) return

                downloadScope?.cancel()
                downloadScope = CoroutineScope(Dispatchers.Main + SupervisorJob())
                downloadScope?.launch {
                    initAiCoreFlow()
                        .catch { e -> events.error("FlowError", e.message, null) }
                        .collect { statusEvent ->
                            events.success(statusEvent)
                        }
                }
            }

            override fun onCancel(arguments: Any?) {
                downloadEventSink = null
                downloadScope?.cancel()
                downloadScope = null
            }
        }

    private suspend fun emitDownloadEvent(event: Any) {
        val sink = downloadEventSink ?: return
        withContext(Dispatchers.Main) {
            runCatching { sink.success(event) }
        }
    }

    /** Starts a deduplicated download job for `(stage, preference)` or returns the already-active job. */
    fun startOrGetVariantDownloadJob(
        stage: String,
        preference: String
    ): Pair<Job, Boolean> {
        val normStage = PaiosModelHelper.normalizeReleaseStage(stage)
        val normPref = PaiosModelHelper.normalizePreference(preference)
        val key = variantKey(normStage, normPref)

        synchronized(downloadJobsLock) {
            val existing = variantDownloadJobs[key]
            if (existing != null && existing.isActive) {
                return existing to false
            }

            variantDownloadOutcomes.remove(key)
            val job = coroutineScope.launch(Dispatchers.IO) {
                val currentJob = coroutineContext[Job]
                val model = PaiosModelHelper.buildClient(normStage, normPref)
                var knownTotalBytes = 0L
                var lastDownloadedBytes = 0L
                var downloadError: String? = null

                try {
                    val statusCode = runCatching { model.checkStatus() }
                        .getOrDefault(FeatureStatus.UNAVAILABLE)
                    when (statusCode) {
                        FeatureStatus.AVAILABLE -> {
                            emitDownloadEvent(
                                mapOf(
                                    "status" to "completed",
                                    "variantKey" to key,
                                    "releaseStage" to normStage,
                                    "preference" to normPref,
                                    "bytes" to 0L,
                                    "bytesToDownload" to 0L
                                )
                            )
                            variantDownloadOutcomes[key] = VariantDownloadOutcome()
                            return@launch
                        }
                        FeatureStatus.UNAVAILABLE -> {
                            val msg = "Model variant $key is unavailable"
                            downloadError = msg
                            emitDownloadEvent(
                                mapOf(
                                    "status" to "failed",
                                    "variantKey" to key,
                                    "releaseStage" to normStage,
                                    "preference" to normPref,
                                    "error" to msg
                                )
                            )
                            variantDownloadOutcomes[key] = VariantDownloadOutcome(error = msg)
                            return@launch
                        }
                    }

                    model.download().collect { downloadStatus ->
                        when (downloadStatus) {
                            is DownloadStatus.DownloadStarted -> {
                                knownTotalBytes = runCatching { downloadStatus.bytesToDownload }
                                    .getOrDefault(0L)
                                    .coerceAtLeast(0L)
                                emitDownloadEvent(
                                    mapOf(
                                        "status" to "started",
                                        "variantKey" to key,
                                        "releaseStage" to normStage,
                                        "preference" to normPref,
                                        "bytes" to 0L,
                                        "bytesToDownload" to knownTotalBytes
                                    )
                                )
                            }
                            is DownloadStatus.DownloadProgress -> {
                                lastDownloadedBytes = downloadStatus.totalBytesDownloaded.coerceAtLeast(0L)
                                emitDownloadEvent(
                                    mapOf(
                                        "status" to "downloading",
                                        "variantKey" to key,
                                        "releaseStage" to normStage,
                                        "preference" to normPref,
                                        "bytes" to lastDownloadedBytes,
                                        "bytesToDownload" to knownTotalBytes
                                    )
                                )
                            }
                            is DownloadStatus.DownloadCompleted -> {
                                val completedBytes = if (knownTotalBytes > 0L) knownTotalBytes else lastDownloadedBytes
                                emitDownloadEvent(
                                    mapOf(
                                        "status" to "completed",
                                        "variantKey" to key,
                                        "releaseStage" to normStage,
                                        "preference" to normPref,
                                        "bytes" to completedBytes,
                                        "bytesToDownload" to knownTotalBytes
                                    )
                                )
                            }
                            is DownloadStatus.DownloadFailed -> {
                                val msg = downloadStatus.e.message ?: "Download failed"
                                downloadError = msg
                                emitDownloadEvent(
                                    mapOf(
                                        "status" to "failed",
                                        "variantKey" to key,
                                        "releaseStage" to normStage,
                                        "preference" to normPref,
                                        "error" to msg
                                    )
                                )
                            }
                        }
                    }
                    val finalBytes = if (lastDownloadedBytes > 0L) lastDownloadedBytes else knownTotalBytes
                    variantDownloadOutcomes[key] = VariantDownloadOutcome(
                        downloadedBytes = finalBytes,
                        bytesToDownload = knownTotalBytes,
                        error = downloadError
                    )
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    val msg = e.message ?: "Download failed"
                    downloadError = msg
                    variantDownloadOutcomes[key] = VariantDownloadOutcome(
                        downloadedBytes = lastDownloadedBytes,
                        bytesToDownload = knownTotalBytes,
                        error = msg
                    )
                    emitDownloadEvent(
                        mapOf(
                            "status" to "failed",
                            "variantKey" to key,
                            "releaseStage" to normStage,
                            "preference" to normPref,
                            "error" to msg
                        )
                    )
                } finally {
                    runCatching { model.close() }
                    if (currentJob != null) {
                        variantDownloadJobs.remove(key, currentJob)
                    } else {
                        variantDownloadJobs.remove(key)
                    }
                }
            }
            variantDownloadJobs[key] = job
            return job to true
        }
    }

    /** Cancels an in-flight download job for the given variant key (or normalized stage/preference). */
    fun cancelVariantDownload(
        explicitKey: String?,
        stage: String,
        preference: String
    ): Map<String, Any> {
        val key = explicitKey ?: variantKey(stage, preference)
        val job = variantDownloadJobs.remove(key)
        val wasActive = job?.isActive == true
        job?.cancel()
        return mapOf(
            "cancelled" to wasActive,
            "variantKey" to key
        )
    }

    /** Initializes AICore and auto-downloads on unmetered Wi-Fi/Ethernet, emitting legacy and structured progress events. */
    fun initAiCoreFlow(): Flow<Any> = flow {
        try {
            val resolved = ensureClient(
                resolveRequestedStage(),
                resolveRequestedPreference(),
                true,
                true
            )
            val activeStage = resolved.activeStage
            val activePref = resolved.activePreference
            val key = variantKey(activeStage, activePref)
            when (resolved.statusCode) {
                FeatureStatus.AVAILABLE -> {
                    triggerWarmupIfIdle(resolved)
                    emit("Available=Available=0")
                }
                FeatureStatus.UNAVAILABLE -> emit("Error=AICore=Unavailable")
                FeatureStatus.DOWNLOADING,
                FeatureStatus.DOWNLOADABLE -> {
                    if (resolved.statusCode == FeatureStatus.DOWNLOADABLE) {
                        val net = statusReporter.getNetworkStatusMap()
                        val allowAutoDownload = (net["isUnmeteredWifiOrEthernet"] as? Boolean) == true
                        if (!allowAutoDownload) {
                            Log.i(TAG, "initAiCoreFlow: skipping auto-download on metered/roaming network: $net")
                            emit("Download=waiting_network=0")
                            return@flow
                        }
                    }
                    emit("Download=downloading_model=0")
                    var knownTotalBytes = 0L
                    var lastDownloadedBytes = 0L
                    val downloadClient = PaiosModelHelper.buildClient(activeStage, activePref)
                    activeDownloadCount.incrementAndGet()
                    try {
                        downloadClient.download().collect { downloadStatus ->
                            when (downloadStatus) {
                                is DownloadStatus.DownloadStarted -> {
                                    knownTotalBytes = runCatching { downloadStatus.bytesToDownload }
                                        .getOrDefault(0L)
                                        .coerceAtLeast(0L)
                                    emit(
                                        mapOf(
                                            "status" to "started",
                                            "variantKey" to key,
                                            "releaseStage" to activeStage,
                                            "preference" to activePref,
                                            "bytes" to 0L,
                                            "bytesToDownload" to knownTotalBytes
                                        )
                                    )
                                    emit("Download=downloading_model=0")
                                }
                                is DownloadStatus.DownloadProgress -> {
                                    lastDownloadedBytes = downloadStatus.totalBytesDownloaded.coerceAtLeast(0L)
                                    emit(
                                        mapOf(
                                            "status" to "downloading",
                                            "variantKey" to key,
                                            "releaseStage" to activeStage,
                                            "preference" to activePref,
                                            "bytes" to lastDownloadedBytes,
                                            "bytesToDownload" to knownTotalBytes
                                        )
                                    )
                                    emit("Download=downloading_model=$lastDownloadedBytes")
                                }
                                is DownloadStatus.DownloadCompleted -> {
                                    val completedBytes = if (knownTotalBytes > 0L) knownTotalBytes else lastDownloadedBytes
                                    emit(
                                        mapOf(
                                            "status" to "completed",
                                            "variantKey" to key,
                                            "releaseStage" to activeStage,
                                            "preference" to activePref,
                                            "bytes" to completedBytes,
                                            "bytesToDownload" to knownTotalBytes
                                        )
                                    )
                                    emit("Available=Download=0")
                                }
                                is DownloadStatus.DownloadFailed -> {
                                    val msg = downloadStatus.e.message ?: "Download failed"
                                    emit(
                                        mapOf(
                                            "status" to "failed",
                                            "variantKey" to key,
                                            "releaseStage" to activeStage,
                                            "preference" to activePref,
                                            "error" to msg
                                        )
                                    )
                                    emit("Error=Download=$msg")
                                }
                            }
                        }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        val msg = e.message ?: "Download failed"
                        emit(
                            mapOf(
                                "status" to "failed",
                                "variantKey" to key,
                                "releaseStage" to activeStage,
                                "preference" to activePref,
                                "error" to msg
                            )
                        )
                        emit("Error=Download=$msg")
                    } finally {
                        activeDownloadCount.decrementAndGet()
                        runCatching { downloadClient.close() }
                    }
                }
                else -> emit("Error=Unknown=${resolved.statusCode}")
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            emit("Error=Unknown=${e.message}")
        }
    }.flowOn(Dispatchers.IO)

    /** Initializes the requested AICore variant synchronously, downloading if downloadable and triggering idle warmup. */
    suspend fun initAiCore(
        stage: String,
        preference: String,
        forceRefresh: Boolean = false
    ): String = withContext(Dispatchers.IO) {
        try {
            val existing = getActiveClient()
            if (!forceRefresh &&
                existing != null &&
                existing.requestedStage == stage &&
                existing.requestedPreference == preference &&
                existing.statusCode == FeatureStatus.AVAILABLE
            ) {
                return@withContext "Available=Available=0"
            }
            val resolved = ensureClient(stage, preference, true, forceRefresh)
            when (resolved.statusCode) {
                FeatureStatus.AVAILABLE -> {
                    triggerWarmupIfIdle(resolved)
                    "Available=Available=0"
                }
                FeatureStatus.UNAVAILABLE -> "Error=AICore=Unavailable"
                FeatureStatus.DOWNLOADING -> "Download=In Progress=0"
                FeatureStatus.DOWNLOADABLE -> {
                    var downloadMessage = "Download=In Progress=0"
                    resolved.model.download().collect { downloadStatus ->
                        when (downloadStatus) {
                            is DownloadStatus.DownloadStarted -> downloadMessage = "Download=In Progress=0"
                            is DownloadStatus.DownloadProgress -> downloadMessage = "Download=In Progress=${downloadStatus.totalBytesDownloaded}"
                            is DownloadStatus.DownloadCompleted -> downloadMessage = "Available=Download=0"
                            is DownloadStatus.DownloadFailed -> downloadMessage = "Error=Download=${downloadStatus.e.message}"
                        }
                    }
                    downloadMessage
                }
                else -> "Error=Unknown=${resolved.statusCode}"
            }
        } catch (e: Exception) {
            "Error=Unknown=${e.message}"
        }
    }

    /** Downloads the requested variant to completion and returns the refreshed full model status map. */
    suspend fun downloadModel(
        stage: String,
        preference: String
    ): Map<String, Any?> = withContext(Dispatchers.IO) {
        val normStage = PaiosModelHelper.normalizeReleaseStage(stage)
        val normPref = PaiosModelHelper.normalizePreference(preference)
        val key = variantKey(normStage, normPref)
        val currentActive = getActiveClient()
        val matchesActive = currentActive == null ||
            (currentActive.activeStage == normStage && currentActive.activePreference == normPref)

        if (currentActive != null &&
            matchesActive &&
            currentActive.statusCode == FeatureStatus.AVAILABLE
        ) {
            return@withContext statusReporter.buildFullModelStatusMap(currentActive, logContext = "downloadModel")
        }

        val (job, _) = startOrGetVariantDownloadJob(normStage, normPref)
        job.join()

        val outcome = variantDownloadOutcomes[key] ?: VariantDownloadOutcome()
        val extras = mutableMapOf<String, Any?>(
            "downloadedBytes" to outcome.downloadedBytes,
            "bytesToDownload" to outcome.bytesToDownload,
            "variantKey" to key
        )
        outcome.error?.let { extras["downloadError"] = it }

        val activeAfter = getActiveClient()
        val shouldRefreshActive = activeAfter == null ||
            (activeAfter.activeStage == normStage && activeAfter.activePreference == normPref)

        if (shouldRefreshActive) {
            val refreshed = ensureClient(normStage, normPref, true, true)
            return@withContext statusReporter.buildFullModelStatusMap(refreshed, extras, logContext = "downloadModel")
        }

        statusReporter.buildFullModelStatusMap(activeAfter, extras, logContext = "downloadModel")
    }

    /** Cancels all active variant download jobs and clears the download event sink. */
    fun dispose() {
        variantDownloadJobs.values.forEach { it.cancel() }
        variantDownloadJobs.clear()
        variantDownloadOutcomes.clear()
        downloadEventSink = null
    }
}
