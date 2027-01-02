package page.puzzak.geminilocal

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognitionService
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Log
import androidx.core.content.ContextCompat
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import org.json.JSONArray
import org.json.JSONObject

/**
 * Shared bridge between PAIOS (`MainActivity` & `MeshOverlayActivity`) and the external
 * `page.puzzak.speech` ("Speech Services") companion app.
 *
 * - Strictly gates all features on `page.puzzak.speech` being installed and resolving both
 *   `TinyAsrRecognitionService` and `page.puzzak.speech.mesh` (`M3xMeshContentProvider`).
 * - Runs Android's real on-device / system [SpeechRecognizer] directly inside PAIOS's foreground
 *   process (avoiding Android 11+ background-service microphone silencing from double-hop
 *   `RecognitionService` delegation) while honoring STT preferences from `page.puzzak.speech.mesh`.
 * - Marshals all [SpeechRecognizer] operations onto the main looper.
 * - Serializes `speak_text` / `stop_speaking` IPC calls onto a single-thread executor so
 *   queued sentences never arrive out of order.
 */
object PaiosSpeechBridge {

    private const val TAG = "PaiosSpeechBridge"
    const val SPEECH_PACKAGE = "page.puzzak.speech"
    const val SPEECH_RECOGNITION_CLASS = "page.puzzak.speech.TinyAsrRecognitionService"
    const val SPEECH_MESH_AUTHORITY = "page.puzzak.speech.mesh"
    private const val STOP_SPEAKING_GUARD_MS = 1000L
    private const val CONFIG_CACHE_TTL_MS = 30_000L
    private const val READY_TIMEOUT_MS = 2_500L

    private val EXCLUDED_RECOGNITION_PACKAGES = setOf(
        "page.puzzak.paios",
        "page.puzzak.geminilocal",
        SPEECH_PACKAGE,
    )
    private val PREFERRED_SYSTEM_RECOGNITION_PACKAGES = listOf(
        "com.google.android.tts",
        "com.google.android.as",
        "com.google.android.googlequicksearchbox",
    )

    val SPEECH_RECOGNITION_SERVICE = ComponentName(SPEECH_PACKAGE, SPEECH_RECOGNITION_CLASS)
    private val SPEECH_MESH_URI: Uri = Uri.parse("content://$SPEECH_MESH_AUTHORITY")

    private val LINK_REGEX = Regex("""!?\[([^\]]+)\]\([^)]+\)""")
    private val CODE_FENCE_REGEX = Regex("""```[a-zA-Z0-9_+\-]*""")
    private val HEADING_PREFIX_REGEX = Regex("""(?m)^\s{0,3}#{1,6}\s+""")
    private val BLOCKQUOTE_PREFIX_REGEX = Regex("""(?m)^\s*>\s+""")
    private val BULLET_PREFIX_REGEX = Regex("""(?m)^\s*[-*+]\s+""")
    private val ITALIC_ASTERISK_REGEX = Regex("""(?<!\*)\*([^*\n]+)\*(?!\*)""")
    private val ITALIC_UNDERSCORE_REGEX = Regex("""(^|\s)_([^_\n]+)_(?=\s|$|[.,!?;:])""")
    private val COLLAPSE_WHITESPACE_REGEX = Regex("""\s+""")
    private val LIST_NUMBER_ONLY_REGEX = Regex("""^\d+\.$""")
    private val CJK_SENTENCE_END_CHARS = charArrayOf('。', '！', '？')
    private val LATIN_SENTENCE_END_CHARS = charArrayOf('.', '!', '?')
    private val CLOSING_WRAPPER_CHARS = charArrayOf('"', '\'', '”', '’', ')', ']', '」', '』', '）', '*', '_')

    /** Callback contract for foreground STT lifecycle, RMS metering, and partial/final transcripts. */
    interface SpeechListener {
        fun onReady() {}
        fun onSpeechStart() {}
        fun onRmsChanged(rmsDb: Float) {}
        fun onPartialResult(text: String) {}
        fun onFinalResult(text: String, results: List<String>) {}
        fun onEndOfSpeech() {}
        fun onError(code: Int, message: String) {}
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ttsExecutor = Executors.newSingleThreadExecutor()
    private val stopExecutor = Executors.newSingleThreadExecutor()
    private val configExecutor = Executors.newSingleThreadExecutor()

    private val speechGenerationId = AtomicLong(0L)
    private val speakInFlight = AtomicBoolean(false)
    private val hasSpokenSinceLastStop = AtomicBoolean(false)
    private val lastStopDispatchMs = AtomicLong(0L)

    @Volatile
    private var cachedTargetSttLocale: String = "auto"

    @Volatile
    private var cachedOfflineSttTags: Set<String> = emptySet()

    private val lastConfigRefreshMs = AtomicLong(0L)
    private val configRefreshInFlight = AtomicBoolean(false)

    private var activeRecognizer: SpeechRecognizer? = null
    private var activeListener: SpeechListener? = null
    private var activeReadyWatchdog: Runnable? = null
    private val recognizerSessionId = AtomicLong(0L)

    private enum class RecognizerBackend {
        SYSTEM_DEFAULT,
        SYSTEM_SERVICE,
        ON_DEVICE,
    }

    /**
     * Verifies that `page.puzzak.speech` is installed AND resolves both
     * `TinyAsrRecognitionService` and the `page.puzzak.speech.mesh` provider.
     */
    fun isSpeechServicesAvailable(context: Context): Boolean {
        val pm = context.packageManager ?: return false
        return try {
            val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getPackageInfo(SPEECH_PACKAGE, PackageManager.PackageInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                pm.getPackageInfo(SPEECH_PACKAGE, 0)
            }
            if (pkgInfo.applicationInfo?.enabled == false) {
                return false
            }

            val serviceIntent = Intent(RecognitionService.SERVICE_INTERFACE).apply {
                component = SPEECH_RECOGNITION_SERVICE
            }
            val resolvedService = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.resolveService(serviceIntent, PackageManager.ResolveInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                pm.resolveService(serviceIntent, 0)
            }
            if (resolvedService == null) {
                return false
            }

            val providerInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.resolveContentProvider(
                    SPEECH_MESH_AUTHORITY,
                    PackageManager.ComponentInfoFlags.of(0)
                )
            } else {
                @Suppress("DEPRECATION")
                pm.resolveContentProvider(SPEECH_MESH_AUTHORITY, 0)
            }
            providerInfo != null && providerInfo.packageName == SPEECH_PACKAGE
        } catch (_: PackageManager.NameNotFoundException) {
            false
        } catch (e: Exception) {
            Log.w(TAG, "isSpeechServicesAvailable check failed: ${e.message}")
            false
        }
    }

    fun hasMicPermission(context: Context): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
    }

    /**
     * Strips markdown syntax (`# `, `**`, `__`, `` ` ``, code fences, `[label](url)`, bullets)
     * and collapses whitespace cleanly so TTS reads natural prose.
     */
    fun sanitizeTextForSpeech(markdown: String): String {
        if (markdown.isBlank()) return ""
        var text = markdown
        text = LINK_REGEX.replace(text, "$1")
        text = CODE_FENCE_REGEX.replace(text, " ")
        text = text.replace("`", "")
        text = HEADING_PREFIX_REGEX.replace(text, "")
        text = BLOCKQUOTE_PREFIX_REGEX.replace(text, "")
        text = BULLET_PREFIX_REGEX.replace(text, "")
        text = text.replace("**", "")
        text = text.replace("__", "")
        text = ITALIC_ASTERISK_REGEX.replace(text, "$1")
        text = ITALIC_UNDERSCORE_REGEX.replace(text, "$1$2")
        return COLLAPSE_WHITESPACE_REGEX.replace(text, " ").trim()
    }

    /**
     * Splits [buffer] cleanly at `. ! ? 。 ！ ？ \n` boundaries, returning
     * `(completedSentences, remainingPartialTail)`.
     *
     * Preserves decimals/URLs (e.g. `1.9.0`, `example.com`), list ordinals (`1.`),
     * and trailing incomplete tails until completed.
     */
    fun extractCompletedSentences(buffer: String): Pair<List<String>, String> {
        if (buffer.isBlank()) return Pair(emptyList(), "")

        val completed = mutableListOf<String>()
        var startIdx = 0
        var i = 0
        val n = buffer.length

        while (i < n) {
            val ch = buffer[i]
            if (ch == '\n' || ch == '\r') {
                val segment = buffer.substring(startIdx, i).trim()
                if (segment.isNotEmpty()) {
                    completed.add(segment)
                }
                while (i < n && (buffer[i] == '\n' || buffer[i] == '\r')) {
                    i++
                }
                startIdx = i
                continue
            }

            if (ch in CJK_SENTENCE_END_CHARS) {
                var endIdx = i + 1
                while (endIdx < n && buffer[endIdx] in CJK_SENTENCE_END_CHARS) {
                    endIdx++
                }
                while (endIdx < n && buffer[endIdx] in CLOSING_WRAPPER_CHARS) {
                    endIdx++
                }
                val segment = buffer.substring(startIdx, endIdx).trim()
                if (segment.isNotEmpty()) {
                    completed.add(segment)
                }
                startIdx = endIdx
                i = endIdx
                continue
            }

            if (ch in LATIN_SENTENCE_END_CHARS) {
                // Consume consecutive sentence punctuation such as "..." or "?!"
                var punctEnd = i + 1
                while (punctEnd < n && buffer[punctEnd] in LATIN_SENTENCE_END_CHARS) {
                    punctEnd++
                }
                var endIdx = punctEnd
                while (endIdx < n && buffer[endIdx] in CLOSING_WRAPPER_CHARS) {
                    endIdx++
                }

                val isAtEnd = endIdx >= n
                val nextCharIsSpaceOrNewline = !isAtEnd && buffer[endIdx].isWhitespace()

                if (isAtEnd || nextCharIsSpaceOrNewline) {
                    val candidate = buffer.substring(startIdx, endIdx).trim()
                    val isBareListNumber = LIST_NUMBER_ONLY_REGEX.matches(candidate)
                    if (candidate.isNotEmpty() && !isBareListNumber) {
                        completed.add(candidate)
                        startIdx = endIdx
                        i = endIdx
                        continue
                    }
                }
                i = endIdx
                continue
            }

            i++
        }

        val tail = if (startIdx < n) buffer.substring(startIdx).trim() else ""
        return Pair(completed, tail)
    }

    /**
     * Extracts the next speakable completed sentence/phrase chunk from [fullText] starting at
     * [spokenOffset] for real-time streaming TTS.
     *
     * Requires a true phrase boundary (`[.!?]` + whitespace, `[。！？]`, or paragraph break `\n\n`),
     * skips bare list ordinals like `1. `, and requires at least [minCleanChars] characters of
     * sanitized speech text before emitting so TTS starts smoothly on the first completed phrase.
     *
     * Returns `(sanitizedChunk, nextSpokenOffset)` or `null` if no complete chunk is ready yet.
     */
    fun extractStreamingTtsChunk(
        fullText: String,
        spokenOffset: Int,
        minCleanChars: Int = 24,
    ): Pair<String, Int>? {
        if (spokenOffset < 0 || spokenOffset >= fullText.length) return null
        val n = fullText.length
        var i = spokenOffset

        while (i < n) {
            val ch = fullText[i]
            var boundaryEnd = -1

            // Paragraph break (\n\n or \r\n\r\n, allowing spaces between blank lines)
            if (ch == '\n' || ch == '\r') {
                var j = i
                var newlineCount = 0
                while (j < n && (fullText[j] == '\n' || fullText[j] == '\r' || fullText[j] == ' ' || fullText[j] == '\t')) {
                    if (fullText[j] == '\n') newlineCount++
                    j++
                }
                if (newlineCount >= 2) {
                    boundaryEnd = j
                } else {
                    i++
                    continue
                }
            } else if (ch in CJK_SENTENCE_END_CHARS) {
                var endIdx = i + 1
                while (endIdx < n && fullText[endIdx] in CJK_SENTENCE_END_CHARS) {
                    endIdx++
                }
                while (endIdx < n && fullText[endIdx] in CLOSING_WRAPPER_CHARS) {
                    endIdx++
                }
                while (endIdx < n && (fullText[endIdx] == ' ' || fullText[endIdx] == '\t')) {
                    endIdx++
                }
                boundaryEnd = endIdx
            } else if (ch in LATIN_SENTENCE_END_CHARS) {
                var punctEnd = i + 1
                while (punctEnd < n && fullText[punctEnd] in LATIN_SENTENCE_END_CHARS) {
                    punctEnd++
                }
                var endIdx = punctEnd
                while (endIdx < n && fullText[endIdx] in CLOSING_WRAPPER_CHARS) {
                    endIdx++
                }
                if (endIdx < n && fullText[endIdx].isWhitespace()) {
                    var wsEnd = endIdx
                    while (wsEnd < n && fullText[wsEnd].isWhitespace()) {
                        wsEnd++
                    }
                    boundaryEnd = wsEnd
                } else {
                    i = endIdx
                    continue
                }
            } else {
                i++
                continue
            }

            if (boundaryEnd > spokenOffset) {
                val rawSlice = fullText.substring(spokenOffset, boundaryEnd)
                val trimmedSlice = rawSlice.trim()
                if (trimmedSlice.isNotEmpty() && !LIST_NUMBER_ONLY_REGEX.matches(trimmedSlice)) {
                    val clean = sanitizeTextForSpeech(rawSlice)
                    if (clean.length >= minCleanChars) {
                        return Pair(clean, boundaryEnd)
                    }
                }
                i = boundaryEnd
            } else {
                i++
            }
        }
        return null
    }

    /**
     * Enqueues a `speak_text` M3x Mesh call on the sequential [ttsExecutor].
     * When [queueMode] is `"flush"` (default), increments the speech generation id so any
     * previously queued sentences are skipped cleanly; when `"add"`, appends to the TTS queue.
     */
    fun speakTextAsync(
        context: Context,
        text: String,
        queueFlush: Boolean = true,
        queueMode: String = if (queueFlush) "flush" else "add",
    ) {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return
        val appCtx = context.applicationContext ?: context
        if (!isSpeechServicesAvailable(appCtx)) return

        val normalizedQueueMode = if (queueMode.equals("add", ignoreCase = true)) "add" else "flush"
        val effectiveFlush = normalizedQueueMode == "flush"

        val expectedGen = if (effectiveFlush) {
            speechGenerationId.incrementAndGet()
        } else {
            speechGenerationId.get()
        }
        hasSpokenSinceLastStop.set(true)

        ttsExecutor.execute {
            if (speechGenerationId.get() != expectedGen) {
                return@execute
            }
            speakInFlight.set(true)
            try {
                if (speechGenerationId.get() != expectedGen) {
                    return@execute
                }
                val args = JSONObject().apply {
                    put("text", trimmed)
                    put("queueMode", normalizedQueueMode)
                    put("queueFlush", effectiveFlush)
                }
                callSpeechMeshTool(appCtx, "speak_text", args)
            } finally {
                speakInFlight.set(false)
            }
        }
    }

    fun speakText(
        context: Context,
        text: String,
        queueMode: String = "flush",
    ) {
        val effectiveFlush = !queueMode.equals("add", ignoreCase = true)
        speakTextAsync(
            context = context,
            text = text,
            queueFlush = effectiveFlush,
            queueMode = if (effectiveFlush) "flush" else "add",
        )
    }

    /**
     * Cancels all pending queued `speak_text` tasks and dispatches `stop_speaking`
     * with a 1000ms duplicate-call guard so repeated lifecycle teardown calls don't spam IPC.
     */
    fun stopSpeakingAsync(context: Context) {
        val appCtx = context.applicationContext ?: context
        speechGenerationId.incrementAndGet()

        val now = System.currentTimeMillis()
        val prevStop = lastStopDispatchMs.get()
        val hadSpeech = hasSpokenSinceLastStop.getAndSet(false)
        if (!hadSpeech && now - prevStop < STOP_SPEAKING_GUARD_MS) {
            return
        }
        if (!isSpeechServicesAvailable(appCtx)) {
            return
        }
        lastStopDispatchMs.set(now)

        if (speakInFlight.get()) {
            stopExecutor.execute {
                callSpeechMeshTool(appCtx, "stop_speaking", JSONObject())
            }
        }
        ttsExecutor.execute {
            callSpeechMeshTool(appCtx, "stop_speaking", JSONObject())
        }
    }

    fun cancelAndStopSpeech(context: Context) {
        stopSpeakingAsync(context)
    }

    private fun callSpeechMeshTool(context: Context, toolName: String, args: JSONObject): String? {
        return try {
            val payload = JSONObject().apply {
                put("jsonrpc", "2.0")
                put("id", "paios-speech-${System.nanoTime()}")
                put("method", toolName)
                put("tool", toolName)
                put("params", args)
                put("args", args)
            }.toString()
            val extras = Bundle().apply {
                putString("payload", payload)
                putString("call", payload)
            }
            val bundle = context.contentResolver.call(
                SPEECH_MESH_URI,
                "call_tool",
                payload,
                extras
            )
            bundle?.getString("response")
        } catch (e: Exception) {
            Log.w(TAG, "Speech mesh call '$toolName' failed: ${e.message}")
            null
        }
    }

    /** Refreshes cached STT locale and installed offline language tags from `page.puzzak.speech.mesh` (30s TTL). */
    private fun refreshSpeechConfigAsync(context: Context) {
        val now = System.currentTimeMillis()
        if (now - lastConfigRefreshMs.get() < CONFIG_CACHE_TTL_MS) return
        if (!configRefreshInFlight.compareAndSet(false, true)) return
        val appCtx = context.applicationContext ?: context
        configExecutor.execute {
            try {
                val raw = callSpeechMeshTool(appCtx, "get_speech_capabilities", JSONObject())
                    ?: return@execute
                val root = JSONObject(raw)
                val result = root.optJSONObject("result") ?: root
                val targetLocale = result.optString("targetSttLocale", "auto").trim()
                if (targetLocale.isNotEmpty()) {
                    cachedTargetSttLocale = targetLocale
                }
                val offlineTags = LinkedHashSet<String>()
                val sttLangs: JSONArray? = result.optJSONArray("sttLanguages")
                if (sttLangs != null) {
                    for (i in 0 until sttLangs.length()) {
                        val item = sttLangs.optJSONObject(i) ?: continue
                        if (item.optBoolean("isInstalledOffline", false)) {
                            val tag = item.optString("tag", "").trim()
                            if (tag.isNotEmpty()) {
                                offlineTags.add(tag)
                            }
                        }
                    }
                }
                if (offlineTags.isNotEmpty()) {
                    cachedOfflineSttTags = offlineTags
                }
                lastConfigRefreshMs.set(System.currentTimeMillis())
            } catch (e: Exception) {
                Log.w(TAG, "refreshSpeechConfigAsync failed: ${e.message}")
            } finally {
                configRefreshInFlight.set(false)
            }
        }
    }

    /** Resolves the effective BCP-47 STT locale from Speech Services prefs, caller locale, and system default. */
    internal fun resolveEffectiveSttLocale(
        callerLocale: String?,
        speechServicesLocale: String?,
        systemDefaultTag: String = Locale.getDefault().toLanguageTag(),
    ): String? {
        val pref = speechServicesLocale?.trim().orEmpty()
        if (pref.isNotEmpty() && !pref.equals("auto", ignoreCase = true)) {
            return pref
        }
        val caller = callerLocale?.trim().orEmpty()
        if (caller.isEmpty() || caller.equals("auto", ignoreCase = true)) {
            return null
        }
        // Expand bare 2-letter UI language codes (e.g. "en") to full BCP-47 system tag ("en-US")
        // when they share the same base language, improving offline language-pack matching.
        val hasRegion = caller.contains('-') || caller.contains('_')
        if (!hasRegion && systemDefaultTag.isNotEmpty() && systemDefaultTag != "und") {
            val sysLang = Locale.forLanguageTag(systemDefaultTag).language.lowercase(Locale.ROOT)
            if (sysLang.isNotEmpty() && sysLang == caller.lowercase(Locale.ROOT)) {
                return systemDefaultTag
            }
        }
        return caller
    }

    internal fun isLocaleOffline(locale: String?, offlineTags: Set<String>): Boolean {
        if (offlineTags.isEmpty()) return true
        val target = locale?.trim().takeIf { !it.isNullOrEmpty() && !it.equals("auto", ignoreCase = true) }
            ?: Locale.getDefault().toLanguageTag()
        val targetLang = Locale.forLanguageTag(target).language.lowercase(Locale.ROOT)
        return offlineTags.any { tag ->
            tag.equals(target, ignoreCase = true) ||
                (targetLang.isNotEmpty() &&
                    Locale.forLanguageTag(tag).language.lowercase(Locale.ROOT) == targetLang)
        }
    }

    private fun resolveSystemRecognitionService(context: Context): ComponentName? {
        val pm = context.packageManager ?: return null
        val queryIntent = Intent(RecognitionService.SERVICE_INTERFACE)
        val services = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.queryIntentServices(queryIntent, PackageManager.ResolveInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                pm.queryIntentServices(queryIntent, 0)
            }
        } catch (e: Exception) {
            Log.w(TAG, "queryIntentServices(RecognitionService) failed: ${e.message}")
            emptyList()
        }

        val candidates = services
            .mapNotNull { it.serviceInfo }
            .filter { info ->
                val pkg = info.packageName
                pkg.isNotEmpty() &&
                    pkg != context.packageName &&
                    pkg !in EXCLUDED_RECOGNITION_PACKAGES
            }

        for (preferredPkg in PREFERRED_SYSTEM_RECOGNITION_PACKAGES) {
            val match = candidates.firstOrNull { it.packageName == preferredPkg }
            if (match != null) {
                return ComponentName(match.packageName, match.name)
            }
        }
        val first = candidates.firstOrNull() ?: return null
        return ComponentName(first.packageName, first.name)
    }

    private fun resolveRecognizerContext(context: Context): Context {
        var current: Context? = context
        while (current is ContextWrapper) {
            if (current is Activity) {
                return if (!current.isFinishing && !current.isDestroyed) {
                    current
                } else {
                    context.applicationContext ?: context
                }
            }
            current = current.baseContext
        }
        return context.applicationContext ?: context
    }

    private fun isDefaultRecognizerSelf(context: Context): Boolean {
        val raw = try {
            Settings.Secure.getString(context.contentResolver, "voice_recognition_service")
        } catch (_: Exception) {
            null
        }
        return raw?.contains("page.puzzak.") == true
    }

    private fun createRecognizerForBackend(
        recognizerContext: Context,
        appCtx: Context,
        backend: RecognizerBackend,
    ): Pair<SpeechRecognizer?, String> = when (backend) {
        RecognizerBackend.SYSTEM_DEFAULT -> {
            if (!isDefaultRecognizerSelf(appCtx) &&
                SpeechRecognizer.isRecognitionAvailable(appCtx)
            ) {
                Pair(
                    SpeechRecognizer.createSpeechRecognizer(recognizerContext),
                    "system(default)"
                )
            } else {
                Pair(null, "system(default-excluded)")
            }
        }
        RecognizerBackend.SYSTEM_SERVICE -> {
            val systemComp = resolveSystemRecognitionService(appCtx)
            if (systemComp != null) {
                Pair(
                    SpeechRecognizer.createSpeechRecognizer(recognizerContext, systemComp),
                    "system(${systemComp.flattenToShortString()})"
                )
            } else {
                Pair(null, "system(none)")
            }
        }
        RecognizerBackend.ON_DEVICE -> {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                SpeechRecognizer.isOnDeviceRecognitionAvailable(appCtx)
            ) {
                Pair(
                    SpeechRecognizer.createOnDeviceSpeechRecognizer(recognizerContext),
                    "on-device"
                )
            } else {
                Pair(null, "on-device(unavailable)")
            }
        }
    }

    /** Starts foreground STT on the main looper with automatic `ON_DEVICE -> SYSTEM_DEFAULT -> SYSTEM_SERVICE` fallback. */
    fun startListening(
        context: Context,
        listener: SpeechListener,
        locale: String? = null
    ) {
        val appCtx = context.applicationContext ?: context
        val recognizerContext = resolveRecognizerContext(context)
        refreshSpeechConfigAsync(appCtx)
        mainHandler.post {
            if (!isSpeechServicesAvailable(appCtx)) {
                listener.onError(
                    SpeechRecognizer.ERROR_CLIENT,
                    "Speech Services is not installed"
                )
                return@post
            }
            if (!hasMicPermission(appCtx)) {
                listener.onError(
                    SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS,
                    "Microphone permission is required"
                )
                return@post
            }

            destroyActiveRecognizerOnMain()

            val sessionId = recognizerSessionId.incrementAndGet()
            activeListener = listener

            val effectiveLocale = resolveEffectiveSttLocale(
                callerLocale = locale,
                speechServicesLocale = cachedTargetSttLocale,
            )
            val effectivePreferOffline = isLocaleOffline(effectiveLocale, cachedOfflineSttTags)

            // Honor PAIOS's offline-first privacy guarantee by trying ON_DEVICE first when
            // available, falling back automatically to SYSTEM_DEFAULT -> SYSTEM_SERVICE on
            // creation error, retryable recognition error, or 2500ms ready-timeout (preserving
            // Android 17+ compatibility).
            val backends = buildList {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                    SpeechRecognizer.isOnDeviceRecognitionAvailable(appCtx)
                ) {
                    add(RecognizerBackend.ON_DEVICE)
                }
                if (!isDefaultRecognizerSelf(appCtx) &&
                    SpeechRecognizer.isRecognitionAvailable(appCtx)
                ) {
                    add(RecognizerBackend.SYSTEM_DEFAULT)
                }
                if (resolveSystemRecognitionService(appCtx) != null) {
                    add(RecognizerBackend.SYSTEM_SERVICE)
                }
            }

            if (backends.isEmpty()) {
                destroyActiveRecognizerOnMain()
                listener.onError(
                    SpeechRecognizer.ERROR_CLIENT,
                    "Speech recognizer is unavailable on this device"
                )
                return@post
            }

            startForegroundRecognizerOnMain(
                recognizerContext = recognizerContext,
                appCtx = appCtx,
                sessionId = sessionId,
                listener = listener,
                effectiveLocale = effectiveLocale,
                effectivePreferOffline = effectivePreferOffline,
                backends = backends,
                backendIndex = 0,
            )
        }
    }

    /** Creates and starts a [SpeechRecognizer] for `backends[backendIndex]` with ready-timeout and error fallback chaining. */
    private fun startForegroundRecognizerOnMain(
        recognizerContext: Context,
        appCtx: Context,
        sessionId: Long,
        listener: SpeechListener,
        effectiveLocale: String?,
        effectivePreferOffline: Boolean,
        backends: List<RecognizerBackend>,
        backendIndex: Int,
    ) {
        if (recognizerSessionId.get() != sessionId) return
        val activeCtx = resolveRecognizerContext(recognizerContext)
        val backend = backends[backendIndex]
        val hasNextBackend = backendIndex + 1 < backends.size

        try {
            val (recognizer, backendLabel) = createRecognizerForBackend(activeCtx, appCtx, backend)

            if (recognizer == null) {
                if (hasNextBackend) {
                    startForegroundRecognizerOnMain(
                        recognizerContext = activeCtx,
                        appCtx = appCtx,
                        sessionId = sessionId,
                        listener = listener,
                        effectiveLocale = effectiveLocale,
                        effectivePreferOffline = effectivePreferOffline,
                        backends = backends,
                        backendIndex = backendIndex + 1,
                    )
                    return
                }
                destroyActiveRecognizerOnMain()
                listener.onError(
                    SpeechRecognizer.ERROR_CLIENT,
                    "Speech recognizer is unavailable on this device"
                )
                return
            }

            val ctxKind = if (activeCtx is Activity) "activity" else "app"
            Log.d(
                TAG,
                "startListening backend=$backendLabel ctx=$ctxKind locale=${effectiveLocale ?: "default"} preferOffline=$effectivePreferOffline"
            )
            cancelReadyWatchdogOnMain()
            activeRecognizer = recognizer
            var readyReceived = false
            var receivedAudioOrResults = false
            var fallbackDispatched = false

            fun advanceToNextBackend(reason: String) {
                if (fallbackDispatched || !hasNextBackend || recognizerSessionId.get() != sessionId) return
                fallbackDispatched = true
                cancelReadyWatchdogOnMain()
                Log.w(
                    TAG,
                    "STT backend=$backendLabel failed ($reason); falling back to ${backends[backendIndex + 1]}"
                )
                runCatching { recognizer.cancel() }
                runCatching { recognizer.destroy() }
                if (activeRecognizer === recognizer) {
                    activeRecognizer = null
                }
                startForegroundRecognizerOnMain(
                    recognizerContext = activeCtx,
                    appCtx = appCtx,
                    sessionId = sessionId,
                    listener = listener,
                    effectiveLocale = effectiveLocale,
                    effectivePreferOffline = effectivePreferOffline,
                    backends = backends,
                    backendIndex = backendIndex + 1,
                )
            }

            if (hasNextBackend) {
                val watchdog = Runnable {
                    if (recognizerSessionId.get() == sessionId &&
                        !readyReceived &&
                        !receivedAudioOrResults &&
                        !fallbackDispatched
                    ) {
                        advanceToNextBackend("onReadyForSpeech timeout after ${READY_TIMEOUT_MS}ms")
                    }
                }
                activeReadyWatchdog = watchdog
                mainHandler.postDelayed(watchdog, READY_TIMEOUT_MS)
            }

            recognizer.setRecognitionListener(object : RecognitionListener {
                private fun isActive(): Boolean = recognizerSessionId.get() == sessionId && !fallbackDispatched

                override fun onReadyForSpeech(params: Bundle?) {
                    if (!isActive()) return
                    readyReceived = true
                    cancelReadyWatchdogOnMain()
                    listener.onReady()
                }

                override fun onBeginningOfSpeech() {
                    if (!isActive()) return
                    readyReceived = true
                    receivedAudioOrResults = true
                    cancelReadyWatchdogOnMain()
                    listener.onSpeechStart()
                }

                override fun onRmsChanged(rmsdB: Float) {
                    if (isActive()) listener.onRmsChanged(rmsdB)
                }

                override fun onBufferReceived(buffer: ByteArray?) {}

                override fun onEndOfSpeech() {
                    if (isActive()) listener.onEndOfSpeech()
                }

                override fun onError(error: Int) {
                    if (!isActive()) return
                    cancelReadyWatchdogOnMain()
                    val isRetryableFailure = hasNextBackend &&
                        !receivedAudioOrResults &&
                        (error == SpeechRecognizer.ERROR_SERVER_DISCONNECTED ||
                            error == SpeechRecognizer.ERROR_CLIENT ||
                            error == SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE ||
                            error == SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED ||
                            (backend == RecognizerBackend.ON_DEVICE &&
                                (error == SpeechRecognizer.ERROR_SERVER ||
                                    error == SpeechRecognizer.ERROR_NETWORK ||
                                    error == SpeechRecognizer.ERROR_NETWORK_TIMEOUT ||
                                    error == SpeechRecognizer.ERROR_CANNOT_CHECK_SUPPORT)))
                    if (isRetryableFailure) {
                        advanceToNextBackend("error=$error (${mapRecognitionError(error)})")
                        return
                    }
                    Log.w(TAG, "STT onError($error): ${mapRecognitionError(error)} [backend=$backendLabel]")
                    listener.onError(error, mapRecognitionError(error))
                }

                override fun onResults(results: Bundle?) {
                    if (!isActive()) return
                    readyReceived = true
                    receivedAudioOrResults = true
                    cancelReadyWatchdogOnMain()
                    val matches = results
                        ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        ?: emptyList()
                    val top = matches.firstOrNull().orEmpty()
                    listener.onFinalResult(top, matches)
                }

                override fun onPartialResults(partialResults: Bundle?) {
                    if (!isActive()) return
                    readyReceived = true
                    receivedAudioOrResults = true
                    cancelReadyWatchdogOnMain()
                    val matches = partialResults
                        ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        ?: emptyList()
                    val top = matches.firstOrNull().orEmpty()
                    if (top.isNotEmpty()) {
                        listener.onPartialResult(top)
                    }
                }

                override fun onEvent(eventType: Int, params: Bundle?) {}
            })

            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, appCtx.packageName)
                putExtra(
                    RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                    RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
                )
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                val shouldPreferOffline =
                    effectivePreferOffline || backend == RecognizerBackend.ON_DEVICE
                if (shouldPreferOffline) {
                    putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                }
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 3)
                if (!effectiveLocale.isNullOrEmpty()) {
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE, effectiveLocale)
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, effectiveLocale)
                }
            }
            recognizer.startListening(intent)
        } catch (e: Exception) {
            Log.e(TAG, "startListening failed [backend=$backend]: ${e.message}", e)
            cancelReadyWatchdogOnMain()
            if (hasNextBackend) {
                startForegroundRecognizerOnMain(
                    recognizerContext = activeCtx,
                    appCtx = appCtx,
                    sessionId = sessionId,
                    listener = listener,
                    effectiveLocale = effectiveLocale,
                    effectivePreferOffline = effectivePreferOffline,
                    backends = backends,
                    backendIndex = backendIndex + 1,
                )
                return
            }
            destroyActiveRecognizerOnMain()
            listener.onError(
                SpeechRecognizer.ERROR_CLIENT,
                e.message ?: "Failed to start speech recognizer"
            )
        }
    }

    fun stopListening() {
        mainHandler.post {
            runCatching { activeRecognizer?.stopListening() }
                .onFailure { e -> Log.w(TAG, "stopListening failed: ${e.message}") }
        }
    }

    fun cancelListening() {
        recognizerSessionId.incrementAndGet()
        mainHandler.post {
            runCatching { activeRecognizer?.cancel() }
            destroyActiveRecognizerOnMain()
        }
    }

    fun destroy() {
        recognizerSessionId.incrementAndGet()
        mainHandler.post {
            destroyActiveRecognizerOnMain()
        }
    }

    fun destroy(owner: SpeechListener) {
        mainHandler.post {
            if (activeListener === owner) {
                recognizerSessionId.incrementAndGet()
                destroyActiveRecognizerOnMain()
            }
        }
    }

    private fun cancelReadyWatchdogOnMain() {
        val watchdog = activeReadyWatchdog
        activeReadyWatchdog = null
        if (watchdog != null) {
            mainHandler.removeCallbacks(watchdog)
        }
    }

    private fun destroyActiveRecognizerOnMain() {
        cancelReadyWatchdogOnMain()
        val rec = activeRecognizer
        activeRecognizer = null
        activeListener = null
        if (rec != null) {
            runCatching { rec.destroy() }
        }
    }

    internal fun mapRecognitionError(code: Int): String = when (code) {
        SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "Network timeout"
        SpeechRecognizer.ERROR_NETWORK -> "Network error"
        SpeechRecognizer.ERROR_AUDIO -> "Audio recording error"
        SpeechRecognizer.ERROR_SERVER -> "Recognition server error"
        SpeechRecognizer.ERROR_CLIENT -> "Speech client error"
        SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "No speech input"
        SpeechRecognizer.ERROR_NO_MATCH -> "No speech match"
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "Recognizer busy"
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "Microphone permission required"
        SpeechRecognizer.ERROR_TOO_MANY_REQUESTS -> "Too many requests"
        SpeechRecognizer.ERROR_SERVER_DISCONNECTED -> "Recognition service disconnected"
        SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED -> "Language not supported"
        SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE -> "Language unavailable offline"
        else -> "Speech recognition error ($code)"
    }
}
