@file:OptIn(com.google.mlkit.genai.common.ExperimentalGenAiApi::class)

package page.puzzak.geminilocal.aicore

import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.util.Log
import com.google.mlkit.genai.common.FeatureStatus
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import page.puzzak.geminilocal.PaiosModelHelper

/**
 * Aggregates AICore package metadata, network connectivity flags, and Gemini Nano variant
 * availability into serializable maps for Flutter method channels. Blocking probes run on
 * [Dispatchers.IO]; pure map-building helpers are thread-safe.
 */
internal class AiCoreStatusReporter(
    private val contextProvider: () -> Context?
) {
    companion object {
        private const val TAG = "FlutterLocalAi"
    }

    /** Reads active network transport, metered, and roaming flags for download gating. */
    fun getNetworkStatusMap(): Map<String, Any> {
        return try {
            val ctx = contextProvider()
            val cm = ctx?.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            val caps = cm?.getNetworkCapabilities(cm.activeNetwork)
            val isWifi = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
            val isEthernet = caps?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true
            val isCellular = caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true
            val isVpn = caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
            val isRoaming = caps != null && !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_ROAMING)
            val isMetered = cm?.isActiveNetworkMetered ?: false
            val isUnmeteredWifiOrEthernet = (isWifi || isEthernet) && !isMetered && !isRoaming
            mapOf(
                "isMetered" to isMetered,
                "isRoaming" to isRoaming,
                "isWifi" to isWifi,
                "isEthernet" to isEthernet,
                "isCellular" to isCellular,
                "isVpn" to isVpn,
                "isUnmeteredWifiOrEthernet" to isUnmeteredWifiOrEthernet
            )
        } catch (e: Exception) {
            Log.w(TAG, "getNetworkStatusMap failed: ${e.message}")
            mapOf(
                "isMetered" to false,
                "isRoaming" to false,
                "isWifi" to false,
                "isEthernet" to false,
                "isCellular" to false,
                "isVpn" to false,
                "isUnmeteredWifiOrEthernet" to false
            )
        }
    }

    /** Builds the Flutter-facing AICore status payload from a resolved client and optional variant probe matrix. */
    fun buildModelStatusMap(
        resolved: PaiosModelHelper.ResolvedModelClient,
        comboStatuses: PaiosModelHelper.ComboStatuses? = null,
        extraFields: Map<String, Any?> = emptyMap()
    ): Map<String, Any?> {
        var aicoreInstalled = false
        var aicoreVersion = "Unknown"
        var isBeta = resolved.activeStage == PaiosModelHelper.STAGE_PREVIEW || resolved.capabilities.isNanoV4
        try {
            val ctx = contextProvider()
            if (ctx != null) {
                val packageInfo = ctx.packageManager.getPackageInfo(AiCoreSettingsIntents.AICORE_PACKAGE, 0)
                aicoreInstalled = true
                aicoreVersion = packageInfo.versionName ?: "Unknown"
                val lowerVersion = aicoreVersion.lowercase()
                val lowerModelVersion = resolved.capabilities.baseModelName.lowercase()
                val hasSettingsActivity = AiCoreSettingsIntents.hasAiCoreSettingsActivity(ctx)
                isBeta = isBeta ||
                    lowerVersion.contains("rc") ||
                    lowerVersion.contains("preview") ||
                    lowerVersion.contains("beta") ||
                    lowerVersion.contains("dev") ||
                    lowerVersion.contains("canary") ||
                    lowerVersion.contains("test") ||
                    lowerVersion.contains("exp") ||
                    lowerModelVersion.contains("v4") ||
                    lowerModelVersion.contains("preview") ||
                    hasSettingsActivity
            }
        } catch (_: PackageManager.NameNotFoundException) {
            aicoreInstalled = false
            aicoreVersion = "Not Installed"
        } catch (e: Exception) {
            Log.w(TAG, "Error inspecting AICore package: ${e.message}")
        }

        val available = resolved.statusCode == FeatureStatus.AVAILABLE
        val exposedBaseModelName: String? = resolved.capabilities.baseModelName
            .trim()
            .takeIf { it.isNotEmpty() && !it.equals("Unknown", ignoreCase = true) }
        if (available && exposedBaseModelName == null) {
            Log.w(TAG, "AICore reported AVAILABLE with unknown baseModelName; falling back to gemini-nano")
        }
        val effectiveVersion = exposedBaseModelName ?: if (available) "gemini-nano" else null

        val stableFastAvailable = comboStatuses?.stableFastAvailable ?: false
        val previewAvailable = comboStatuses?.previewAvailable ?: false
        val previewFastAvailable = comboStatuses?.previewFastAvailable ?: false
        val previewFullAvailable = comboStatuses?.previewFullAvailable ?: false
        val fastAvailable = comboStatuses?.isFastAvailableFor(resolved.activeStage) ?: false
        val variantStatuses = comboStatuses ?: PaiosModelHelper.ComboStatuses(
            stableFullStatus = if (resolved.activeStage == PaiosModelHelper.STAGE_STABLE && resolved.activePreference == PaiosModelHelper.PREF_FULL) resolved.statusCode else FeatureStatus.UNAVAILABLE,
            stableFastStatus = if (resolved.activeStage == PaiosModelHelper.STAGE_STABLE && resolved.activePreference == PaiosModelHelper.PREF_FAST) resolved.statusCode else FeatureStatus.UNAVAILABLE,
            previewFullStatus = if (resolved.activeStage == PaiosModelHelper.STAGE_PREVIEW && resolved.activePreference == PaiosModelHelper.PREF_FULL) resolved.statusCode else FeatureStatus.UNAVAILABLE,
            previewFastStatus = if (resolved.activeStage == PaiosModelHelper.STAGE_PREVIEW && resolved.activePreference == PaiosModelHelper.PREF_FAST) resolved.statusCode else FeatureStatus.UNAVAILABLE
        )
        val variantInfoList = variantStatuses.toVariantList(
            activeStage = resolved.activeStage,
            activePreference = resolved.activePreference,
            activeBaseModelName = effectiveVersion
        )
        val modelVariants = variantInfoList.map { it.toMap() }
        val hasAnySupportedModel = variantStatuses.hasAnySupportedModel
        val hasAnyAvailableModel = variantStatuses.hasAnyAvailableModel

        val map = mutableMapOf<String, Any?>(
            "available" to available,
            "status" to PaiosModelHelper.statusCodeToString(resolved.statusCode),
            "statusCode" to resolved.statusCode,
            "version" to effectiveVersion,
            "baseModelName" to effectiveVersion,
            "isBeta" to isBeta,
            "releaseStage" to resolved.activeStage,
            "preference" to resolved.activePreference,
            "requestedReleaseStage" to resolved.requestedStage,
            "requestedPreference" to resolved.requestedPreference,
            "fellBackToStable" to resolved.fellBackToStable,
            "stableFastAvailable" to stableFastAvailable,
            "previewAvailable" to previewAvailable,
            "previewFastAvailable" to previewFastAvailable,
            "previewFullAvailable" to previewFullAvailable,
            "fastAvailable" to fastAvailable,
            "hasAnySupportedModel" to hasAnySupportedModel,
            "hasAnyAvailableModel" to hasAnyAvailableModel,
            "modelVariants" to modelVariants,
            "isSystemPromptAvailable" to resolved.capabilities.isSystemPromptAvailable,
            "isThinkingModeAvailable" to resolved.capabilities.isThinkingModeAvailable,
            "isCachingAvailable" to resolved.capabilities.isCachingAvailable,
            "isStructuredOutputAvailable" to resolved.capabilities.isStructuredOutputAvailable,
            "isFunctionCallingAvailable" to resolved.capabilities.isFunctionCallingAvailable,
            "isNanoV4" to resolved.capabilities.isNanoV4,
            "tokenLimit" to resolved.capabilities.tokenLimit,
            "availableFeatures" to resolved.capabilities.availableFeatures,
            "aicoreInstalled" to aicoreInstalled,
            "aicoreVersion" to aicoreVersion,
            "deviceModel" to "${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL}",
            "osVersion" to "Android ${android.os.Build.VERSION.RELEASE} (API ${android.os.Build.VERSION.SDK_INT})"
        )
        map.putAll(extraFields)
        return map
    }

    /** Probes all stage/preference variant combinations on [Dispatchers.IO] and merges them into the status map. */
    suspend fun buildFullModelStatusMap(
        resolved: PaiosModelHelper.ResolvedModelClient,
        extraFields: Map<String, Any?> = emptyMap(),
        logContext: String? = null
    ): Map<String, Any?> = withContext(Dispatchers.IO) {
        val combos = PaiosModelHelper.probeAllComboStatuses(resolved)
        if (logContext != null) {
            Log.i(
                TAG,
                "$logContext: activeStage=${resolved.activeStage}, activePreference=${resolved.activePreference}, " +
                    "requested=${resolved.requestedStage}/${resolved.requestedPreference}, " +
                    "fellBackToStable=${resolved.fellBackToStable}, " +
                    "statusCode=${resolved.statusCode} (${PaiosModelHelper.statusCodeToString(resolved.statusCode)}), " +
                    "baseModelName=${resolved.capabilities.baseModelName}, " +
                    "isThinkingModeAvailable=${resolved.capabilities.isThinkingModeAvailable}, " +
                    "isSystemPromptAvailable=${resolved.capabilities.isSystemPromptAvailable}, " +
                    "combos=[stableFull=${combos.stableFullStatus}, stableFast=${combos.stableFastStatus}, " +
                    "previewFull=${combos.previewFullStatus}, previewFast=${combos.previewFastStatus}]"
            )
        }
        buildModelStatusMap(resolved, combos, extraFields)
    }

    /** Refreshes the requested AICore client and returns its full status map, falling back to an unavailable payload on error. */
    suspend fun getModelInfo(
        stage: String,
        preference: String,
        ensureClient: suspend (stage: String, preference: String, allowDownloadable: Boolean, forceRefresh: Boolean) -> PaiosModelHelper.ResolvedModelClient
    ): Map<String, Any?> = withContext(Dispatchers.IO) {
        try {
            val resolved = ensureClient(stage, preference, true, true)
            buildFullModelStatusMap(resolved, logContext = "getModelInfo")
        } catch (e: Exception) {
            Log.e(TAG, "getModelInfo error: ${e.javaClass.simpleName} - ${e.message}", e)
            mapOf(
                "available" to false,
                "status" to "unavailable",
                "statusCode" to FeatureStatus.UNAVAILABLE,
                "version" to null,
                "baseModelName" to null,
                "isBeta" to false,
                "releaseStage" to stage,
                "preference" to preference,
                "requestedReleaseStage" to stage,
                "requestedPreference" to preference,
                "fellBackToStable" to false,
                "stableFastAvailable" to false,
                "previewAvailable" to false,
                "previewFastAvailable" to false,
                "previewFullAvailable" to false,
                "fastAvailable" to false,
                "hasAnySupportedModel" to false,
                "hasAnyAvailableModel" to false,
                "modelVariants" to PaiosModelHelper.ComboStatuses(
                    stableFullStatus = FeatureStatus.UNAVAILABLE,
                    stableFastStatus = FeatureStatus.UNAVAILABLE,
                    previewFullStatus = FeatureStatus.UNAVAILABLE,
                    previewFastStatus = FeatureStatus.UNAVAILABLE
                ).toVariantList().map { it.toMap() },
                "isSystemPromptAvailable" to false,
                "isThinkingModeAvailable" to false,
                "isCachingAvailable" to false,
                "isStructuredOutputAvailable" to false,
                "isFunctionCallingAvailable" to false,
                "isNanoV4" to false,
                "tokenLimit" to 0,
                "aicoreInstalled" to false,
                "aicoreVersion" to "Unknown",
                "deviceModel" to "${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL}",
                "osVersion" to "Android ${android.os.Build.VERSION.RELEASE} (API ${android.os.Build.VERSION.SDK_INT})"
            )
        }
    }
}
