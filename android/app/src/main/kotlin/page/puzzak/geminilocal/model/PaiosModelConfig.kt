package page.puzzak.geminilocal.model

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.prompt.Feature
import com.google.mlkit.genai.prompt.Generation
import com.google.mlkit.genai.prompt.GenerativeModel
import com.google.mlkit.genai.prompt.ModelPreference
import com.google.mlkit.genai.prompt.ModelReleaseStage
import com.google.mlkit.genai.prompt.generationConfig
import com.google.mlkit.genai.prompt.modelConfig
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import page.puzzak.geminilocal.PaiosModelHelper

typealias ModelCapabilities = PaiosModelHelper.ModelCapabilities
typealias ResolvedModelClient = PaiosModelHelper.ResolvedModelClient
typealias ModelVariantInfo = PaiosModelHelper.ModelVariantInfo
typealias ComboStatuses = PaiosModelHelper.ComboStatuses

/**
 * AICore variant configuration, Flutter SharedPreferences readers, capability probing, and
 * [GenerativeModel] client resolution with automatic Preview/Fast -> Stable+Full fallback.
 * All AICore status/capability probes execute on [Dispatchers.IO].
 */
object PaiosModelConfig {
    const val STAGE_STABLE = "stable"
    const val STAGE_PREVIEW = "preview"
    const val PREF_FAST = "fast"
    const val PREF_FULL = "full"

    private const val FLUTTER_PREFS = "FlutterSharedPreferences"
    private const val COMBO_PROBE_TIMEOUT_MS = 3000L

    private val NANO_V4_REGEX = Regex("""(?:^|[^a-z0-9])(v4|nano[\s\-_]?4)(?:[^a-z0-9]|$)""", RegexOption.IGNORE_CASE)
    private val NANO_V3_REGEX = Regex("""(?:^|[^a-z0-9])(v3|nano[\s\-_]?3)(?:[^a-z0-9]|$)""", RegexOption.IGNORE_CASE)
    private val NANO_V2_REGEX = Regex("""(?:^|[^a-z0-9])(v2|nano[\s\-_]?2)(?:[^a-z0-9]|$)""", RegexOption.IGNORE_CASE)
    private val GENERAL_NANO_VERSION_REGEX = Regex("""v?(\d+(?:\.\d+)?)""", RegexOption.IGNORE_CASE)

    private fun flutterPrefs(context: Context): SharedPreferences =
        context.getSharedPreferences(FLUTTER_PREFS, Context.MODE_PRIVATE)

    fun normalizeReleaseStage(raw: String?): String {
        return when (raw?.trim()?.lowercase(Locale.ROOT)) {
            STAGE_PREVIEW -> STAGE_PREVIEW
            else -> STAGE_STABLE
        }
    }

    fun normalizePreference(raw: String?): String {
        return when (raw?.trim()?.lowercase(Locale.ROOT)) {
            PREF_FAST -> PREF_FAST
            else -> PREF_FULL
        }
    }

    fun hasModelReleaseStagePref(context: Context): Boolean = runCatching {
        val prefs = flutterPrefs(context)
        prefs.contains("flutter.modelReleaseStage") || prefs.contains("modelReleaseStage")
    }.getOrDefault(false)

    fun getModelReleaseStage(context: Context): String = runCatching {
        val prefs = flutterPrefs(context)
        val raw = prefs.getString("flutter.modelReleaseStage", null)
            ?: prefs.getString("modelReleaseStage", null)
        normalizeReleaseStage(raw)
    }.getOrDefault(STAGE_STABLE)

    fun hasModelPreferencePref(context: Context): Boolean = runCatching {
        val prefs = flutterPrefs(context)
        prefs.contains("flutter.modelPreference") || prefs.contains("modelPreference")
    }.getOrDefault(false)

    fun getModelPreference(context: Context): String = runCatching {
        val prefs = flutterPrefs(context)
        val raw = prefs.getString("flutter.modelPreference", null)
            ?: prefs.getString("modelPreference", null)
        normalizePreference(raw)
    }.getOrDefault(PREF_FULL)

    fun hasEnableThinkingPref(context: Context): Boolean = runCatching {
        val prefs = flutterPrefs(context)
        prefs.contains("flutter.enableThinking") || prefs.contains("enableThinking")
    }.getOrDefault(false)

    fun getEnableThinking(context: Context, defaultValue: Boolean = false): Boolean = runCatching {
        val prefs = flutterPrefs(context)
        when {
            prefs.contains("flutter.enableThinking") -> prefs.getBoolean("flutter.enableThinking", defaultValue)
            prefs.contains("enableThinking") -> prefs.getBoolean("enableThinking", defaultValue)
            else -> defaultValue
        }
    }.getOrDefault(defaultValue)

    fun statusCodeToString(statusCode: Int): String = when (statusCode) {
        FeatureStatus.AVAILABLE -> "available"
        FeatureStatus.DOWNLOADABLE -> "downloadable"
        FeatureStatus.DOWNLOADING -> "downloading"
        else -> "unavailable"
    }

    fun sanitizeBaseModelName(raw: String?): String? {
        val trimmed = raw?.trim() ?: return null
        if (trimmed.isEmpty() ||
            trimmed.equals("Unknown", ignoreCase = true) ||
            trimmed.equals("null", ignoreCase = true)
        ) {
            return null
        }
        return trimmed
    }

    /** Formats a user-facing Gemini Nano display name (e.g. `"Gemini Nano v4"`) from raw model metadata. */
    fun formatNanoAuthor(
        baseModelName: String?,
        isNanoV4: Boolean = false
    ): String {
        if (isNanoV4) return "Gemini Nano v4"
        val clean = sanitizeBaseModelName(baseModelName) ?: return "Gemini Nano"
        if (NANO_V4_REGEX.containsMatchIn(clean)) return "Gemini Nano v4"
        if (NANO_V3_REGEX.containsMatchIn(clean)) return "Gemini Nano v3"
        if (NANO_V2_REGEX.containsMatchIn(clean)) return "Gemini Nano v2"
        val match = GENERAL_NANO_VERSION_REGEX.find(clean)
        if (match != null) {
            val ver = match.groupValues[1]
            if (ver.isNotEmpty()) return "Gemini Nano v$ver"
        }
        return "Gemini Nano"
    }

    /** Instantiates a new ML Kit [GenerativeModel] client for the normalized release stage and preference. */
    fun buildClient(releaseStage: String, preference: String): GenerativeModel {
        val normStage = normalizeReleaseStage(releaseStage)
        val normPref = normalizePreference(preference)
        val stageValue = if (normStage == STAGE_PREVIEW) {
            ModelReleaseStage.PREVIEW
        } else {
            ModelReleaseStage.STABLE
        }
        val prefValue = if (normPref == PREF_FAST) {
            ModelPreference.FAST
        } else {
            ModelPreference.FULL
        }
        val config = generationConfig {
            modelConfig = modelConfig {
                this.releaseStage = stageValue
                this.preference = prefValue
            }
        }
        return Generation.getClient(config)
    }

    /** Queries base model name, feature flags, and token limit for an `AVAILABLE` client (returns empty capabilities otherwise). */
    suspend fun probeCapabilities(model: GenerativeModel, statusCode: Int): ModelCapabilities {
        if (statusCode != FeatureStatus.AVAILABLE) {
            return ModelCapabilities(
                baseModelName = "Unknown",
                availableFeatures = emptyList(),
                isSystemPromptAvailable = false,
                isThinkingModeAvailable = false,
                isCachingAvailable = false,
                tokenLimit = 0,
                isNanoV4 = false,
                isStructuredOutputAvailable = false,
                isFunctionCallingAvailable = false
            )
        }
        val rawBaseModelName = runCatching { model.getBaseModelName() }
            .onFailure { e ->
                Log.w("FlutterLocalAi", "getBaseModelName() failed: ${e.javaClass.simpleName} - ${e.message}")
            }
            .getOrNull()
            ?.trim()
        val baseModelName = rawBaseModelName?.takeIf { it.isNotEmpty() } ?: "Unknown"
        val availableFeatures = runCatching { model.getAvailableFeatures() }
            .getOrDefault(emptyList())
        val isSystemPromptAvailable = availableFeatures.contains(Feature.SYSTEM_PROMPT)
        val isThinkingModeAvailable = availableFeatures.contains(Feature.THINKING_MODE)
        val isCachingAvailable = availableFeatures.contains(Feature.PREFIX_CACHING)
        val isStructuredOutputAvailable = availableFeatures.contains(Feature.STRUCTURED_OUTPUT)
        val isFunctionCallingAvailable = availableFeatures.contains(Feature.FUNCTION_CALLING)
        val tokenLimit = runCatching { model.getTokenLimit() }
            .getOrDefault(0)
        val isNanoV4 = isThinkingModeAvailable ||
            baseModelName.contains("v4", ignoreCase = true) ||
            baseModelName.contains("nano 4", ignoreCase = true) ||
            baseModelName.contains("nano-4", ignoreCase = true)

        return ModelCapabilities(
            baseModelName = baseModelName,
            availableFeatures = availableFeatures,
            isSystemPromptAvailable = isSystemPromptAvailable,
            isThinkingModeAvailable = isThinkingModeAvailable,
            isCachingAvailable = isCachingAvailable,
            tokenLimit = tokenLimit,
            isNanoV4 = isNanoV4,
            isStructuredOutputAvailable = isStructuredOutputAvailable,
            isFunctionCallingAvailable = isFunctionCallingAvailable
        )
    }

    private data class ComboProbeResult(
        val statusCode: Int,
        val baseModelName: String? = null
    )

    private suspend fun probeComboDetails(
        releaseStage: String,
        preference: String,
        activeResolved: ResolvedModelClient? = null
    ): ComboProbeResult = withContext(Dispatchers.IO) {
        val normStage = normalizeReleaseStage(releaseStage)
        val normPref = normalizePreference(preference)
        if (activeResolved != null &&
            activeResolved.activeStage == normStage &&
            activeResolved.activePreference == normPref
        ) {
            val cachedName = sanitizeBaseModelName(activeResolved.capabilities.baseModelName)
            val resolvedName = cachedName ?: if (
                activeResolved.statusCode == FeatureStatus.DOWNLOADABLE ||
                activeResolved.statusCode == FeatureStatus.DOWNLOADING
            ) {
                runCatching { sanitizeBaseModelName(activeResolved.model.getBaseModelName()) }
                    .getOrNull()
            } else {
                null
            }
            return@withContext ComboProbeResult(
                statusCode = activeResolved.statusCode,
                baseModelName = resolvedName
            )
        }
        val tempModel = buildClient(normStage, normPref)
        try {
            val code = runCatching { tempModel.checkStatus() }
                .getOrDefault(FeatureStatus.UNAVAILABLE)
            val baseName = if (code == FeatureStatus.AVAILABLE ||
                code == FeatureStatus.DOWNLOADABLE ||
                code == FeatureStatus.DOWNLOADING
            ) {
                runCatching { sanitizeBaseModelName(tempModel.getBaseModelName()) }
                    .getOrNull()
            } else {
                null
            }
            ComboProbeResult(statusCode = code, baseModelName = baseName)
        } finally {
            runCatching { tempModel.close() }
        }
    }

    suspend fun probeComboStatus(releaseStage: String, preference: String): Int =
        probeComboDetails(releaseStage, preference).statusCode

    /** Probes all four `(stable|preview) x (full|fast)` AICore combinations concurrently with per-combo timeouts. */
    suspend fun probeAllComboStatuses(
        activeResolved: ResolvedModelClient? = null
    ): ComboStatuses = withContext(Dispatchers.IO) {
        coroutineScope {
            val combos = listOf(
                STAGE_STABLE to PREF_FULL,
                STAGE_STABLE to PREF_FAST,
                STAGE_PREVIEW to PREF_FULL,
                STAGE_PREVIEW to PREF_FAST
            )
            val results = combos.map { (stage, pref) ->
                async {
                    val result = try {
                        withTimeoutOrNull(COMBO_PROBE_TIMEOUT_MS) {
                            probeComboDetails(stage, pref, activeResolved)
                        }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Throwable) {
                        Log.w(
                            "FlutterLocalAi",
                            "probeComboDetails($stage/$pref) failed: ${e.javaClass.simpleName} - ${e.message}"
                        )
                        null
                    }
                    if (result == null) {
                        Log.w(
                            "FlutterLocalAi",
                            "probeComboDetails($stage/$pref) timed out or failed; defaulting to UNAVAILABLE"
                        )
                        ComboProbeResult(statusCode = FeatureStatus.UNAVAILABLE, baseModelName = null)
                    } else {
                        result
                    }
                }
            }.awaitAll()

            val stableFull = results[0]
            val stableFast = results[1]
            val previewFull = results[2]
            val previewFast = results[3]
            ComboStatuses(
                stableFullStatus = stableFull.statusCode,
                stableFastStatus = stableFast.statusCode,
                previewFullStatus = previewFull.statusCode,
                previewFastStatus = previewFast.statusCode,
                stableFullBaseModelName = stableFull.baseModelName,
                stableFastBaseModelName = stableFast.baseModelName,
                previewFullBaseModelName = previewFull.baseModelName,
                previewFastBaseModelName = previewFast.baseModelName
            )
        }
    }

    /** Resolves the requested AICore client, falling back to `stable/full` when a non-default combo is unavailable. */
    suspend fun resolveClient(
        requestedStage: String,
        requestedPreference: String,
        allowDownloadable: Boolean = true
    ): ResolvedModelClient = withContext(Dispatchers.IO) {
        val normRequestedStage = normalizeReleaseStage(requestedStage)
        val normRequestedPref = normalizePreference(requestedPreference)

        var activeStage = normRequestedStage
        var activePref = normRequestedPref
        var fellBackToStable = false

        var model = buildClient(activeStage, activePref)
        var statusCode = runCatching { model.checkStatus() }
            .getOrDefault(FeatureStatus.UNAVAILABLE)

        val isNonDefaultCombo = normRequestedStage != STAGE_STABLE || normRequestedPref != PREF_FULL
        val shouldFallback = isNonDefaultCombo && (
            statusCode == FeatureStatus.UNAVAILABLE ||
                (!allowDownloadable && statusCode != FeatureStatus.AVAILABLE)
        )

        if (shouldFallback) {
            val originalStatus = statusCode
            runCatching { model.close() }
            activeStage = STAGE_STABLE
            activePref = PREF_FULL
            fellBackToStable = true
            model = buildClient(activeStage, activePref)
            statusCode = runCatching { model.checkStatus() }
                .getOrDefault(FeatureStatus.UNAVAILABLE)
            Log.i(
                "FlutterLocalAi",
                "resolveClient fallback: $normRequestedStage/$normRequestedPref (status=$originalStatus) -> " +
                    "$activeStage/$activePref (status=$statusCode)"
            )
        }

        val capabilities = probeCapabilities(model, statusCode)

        ResolvedModelClient(
            model = model,
            requestedStage = normRequestedStage,
            requestedPreference = normRequestedPref,
            activeStage = activeStage,
            activePreference = activePref,
            fellBackToStable = fellBackToStable,
            statusCode = statusCode,
            capabilities = capabilities
        )
    }
}
