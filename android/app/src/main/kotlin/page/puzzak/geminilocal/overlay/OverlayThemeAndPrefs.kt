package page.puzzak.geminilocal.overlay

import android.app.Activity
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Color
import android.os.Build
import android.util.Log
import java.io.File
import java.util.Locale
import kotlinx.coroutines.Job
import org.json.JSONObject
import page.puzzak.geminilocal.*

/** Resolved Material 3 color tokens used by the native Android overlay sheet and bubbles. */
data class ThemePalette(
    val cardBg: Int,
    val surfaceContainer: Int,
    val aiBubbleBg: Int,
    val aiBubbleBorder: Int,
    val userBubbleBg: Int,
    val userBubbleText: Int,
    val chipBg: Int,
    val cardBorder: Int,
    val sheetBorder: Int,
    val accent: Int,
    val onAccent: Int,
    val subtitle: Int,
    val bodyText: Int,
    val dragHandle: Int
)

/**
 * Shared mutable session state accessed by the overlay collaborators to avoid circular dependencies.
 */
class OverlayState {
    lateinit var palette: ThemePalette

    var activeStreamJob: Job? = null
    var toolSynthesisJob: Job? = null
    var visualSummaryJob: Job? = null

    @Volatile
    var aicoreUnavailableFallback: Boolean = false

    @Volatile
    var overlayTurnSequence: Long = 0L

    var callbackFired: Boolean = false
    var callId: Any = "overlay-${System.currentTimeMillis()}"
    var isInteractiveMode: Boolean = false
    var isLaunchingImagePicker: Boolean = false
    var isRequestingMicPermission: Boolean = false
    var isDismissing: Boolean = false
    var skipPendingArchiveOnDismiss: Boolean = false
    var lastLaunchTimestampMs: Long = 0L

    var currentBitmap: Bitmap? = null
    val attachedBitmaps = mutableListOf<Bitmap>()
    val userBitmaps = mutableListOf<Bitmap>()
    val activeSessionBitmaps = mutableListOf<Bitmap>()
    var activeTurnIdPendingTtlConsume: Long = -1L
    var pendingCameraPhotoFile: File? = null
    var downsampleSetting: Boolean = true
    val maxImagesAllowed: Int
        get() = if (downsampleSetting) 5 else 3

    var rawCallerPackage: String = ""
    var callerName: String = ""
    var contextData: String = ""
    var conversationHistoryPrompt: String = ""
    var visualContextMemory: String = ""
    var activeVisualNote: String = ""
    var lastResponseText: String = ""
    val sessionMessages = mutableListOf<JSONObject>()
    val sessionChatTurns = mutableListOf<Pair<String, String>>()

    fun isGenerationActive(): Boolean {
        return activeStreamJob?.isActive == true || toolSynthesisJob?.isActive == true
    }
}

/**
 * Theme palette resolution, FlutterSharedPreferences lookups, GGUF/extension checks,
 * persona resolution, and signing-certificate verification.
 */
class OverlayThemeAndPrefs(
    private val activity: Activity,
    private val state: OverlayState
) {
    companion object {
        private const val TAG = "MeshOverlayActivity"
    }

    fun dp(value: Int): Int = (value * activity.resources.displayMetrics.density).toInt()

    /**
     * Flutter's shared_preferences_android persists integer values as java.lang.Long in XML.
     * Calling prefs.getInt() directly throws ClassCastException: java.lang.Long cannot be cast to java.lang.Integer.
     * This helper gracefully attempts getInt, catches ClassCastException, and falls back to getLong().toInt().
     */
    private fun getSafeColorPref(prefs: SharedPreferences, key: String): Int {
        return try {
            prefs.getInt(key, 0)
        } catch (_: ClassCastException) {
            try {
                prefs.getLong(key, 0L).toInt()
            } catch (_: Exception) {
                0
            }
        } catch (_: Exception) {
            0
        }
    }

    fun resolveDownsampleSetting(): Boolean {
        return try {
            val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            if (prefs.contains("flutter.downsampleImages")) {
                prefs.getBoolean("flutter.downsampleImages", true)
            } else if (prefs.contains("downsampleImages")) {
                prefs.getBoolean("downsampleImages", true)
            } else {
                val defPrefs = activity.getSharedPreferences("${activity.packageName}_preferences", Context.MODE_PRIVATE)
                defPrefs.getBoolean("downsampleImages", true)
            }
        } catch (_: Exception) {
            true
        }
    }

    /** Resolves Material You dynamic colors (API 31+) merged with Flutter theme prefs, or a dark teal fallback palette. */
    fun resolveThemePalette(): ThemePalette {
        val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val cachedPrimary = getSafeColorPref(prefs, "flutter.theme_color_primary")
        val cachedSurface = getSafeColorPref(prefs, "flutter.theme_color_surface")
        @Suppress("UNUSED_VARIABLE")
        val cachedBg = getSafeColorPref(prefs, "flutter.theme_color_background")
        val cachedOnSurface = getSafeColorPref(prefs, "flutter.theme_color_on_surface")

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                val sysSurface = activity.resources.getColor(android.R.color.system_neutral1_900, activity.theme)
                val sysSurfaceContainer = activity.resources.getColor(android.R.color.system_neutral1_800, activity.theme)
                val sysAccent = activity.resources.getColor(android.R.color.system_accent1_200, activity.theme)
                val sysPrimaryContainer = activity.resources.getColor(android.R.color.system_accent1_700, activity.theme)
                val sysOnPrimaryContainer = activity.resources.getColor(android.R.color.system_accent1_100, activity.theme)
                val sysBody = activity.resources.getColor(android.R.color.system_neutral1_100, activity.theme)
                val sysSubtitle = activity.resources.getColor(android.R.color.system_neutral2_200, activity.theme)
                val sysOutline = activity.resources.getColor(android.R.color.system_neutral2_400, activity.theme)
                val sysOutlineVariant = activity.resources.getColor(android.R.color.system_neutral2_700, activity.theme)

                val effectiveCardBg = if (cachedSurface != 0) cachedSurface else sysSurface
                val effectiveAccent = if (cachedPrimary != 0) cachedPrimary else sysAccent

                return ThemePalette(
                    cardBg = effectiveCardBg,
                    surfaceContainer = sysSurfaceContainer,
                    aiBubbleBg = sysSurfaceContainer,
                    aiBubbleBorder = sysOutlineVariant,
                    userBubbleBg = sysPrimaryContainer,
                    userBubbleText = sysOnPrimaryContainer,
                    chipBg = sysSurfaceContainer,
                    cardBorder = sysOutlineVariant,
                    sheetBorder = sysOutlineVariant,
                    accent = effectiveAccent,
                    onAccent = Color.BLACK,
                    subtitle = sysSubtitle,
                    bodyText = if (cachedOnSurface != 0) cachedOnSurface else sysBody,
                    dragHandle = sysOutline
                )
            } catch (e: Exception) {
                Log.w(TAG, "Monet system dynamic color lookup failed: ${e.message}")
            }
        }

        // Fallback to Flutter cached or dark teal palette
        val cardBg = if (cachedSurface != 0) cachedSurface else Color.parseColor("#0E1715")
        val surfaceContainer = Color.parseColor("#14221E")
        val accent = if (cachedPrimary != 0) cachedPrimary else Color.parseColor("#80CBC4")
        val userBubbleBg = Color.parseColor("#004F47")
        val userBubbleText = Color.parseColor("#A7FFEB")
        val body = if (cachedOnSurface != 0) cachedOnSurface else Color.parseColor("#E2F1EE")
        val subtitle = Color.parseColor("#A7C4BE")
        val border = Color.parseColor("#1F332E")
        val chipBorder = Color.parseColor("#263E38")
        val dragHandle = Color.parseColor("#5C7872")

        return ThemePalette(
            cardBg = cardBg,
            surfaceContainer = surfaceContainer,
            aiBubbleBg = surfaceContainer,
            aiBubbleBorder = border,
            userBubbleBg = userBubbleBg,
            userBubbleText = userBubbleText,
            chipBg = Color.parseColor("#182825"),
            cardBorder = chipBorder,
            sheetBorder = border,
            accent = accent,
            onAccent = Color.parseColor("#003731"),
            subtitle = subtitle,
            bodyText = body,
            dragHandle = dragHandle
        )
    }

    fun getConfiguredGgufModelPath(): String {
        return try {
            val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            (prefs.getString("flutter.llamaModelPath", null)
                ?: prefs.getString("llamaModelPath", null))?.trim().orEmpty()
        } catch (_: Exception) {
            ""
        }
    }

    /** Returns true when `libpaios_llama.so` is loaded and the configured GGUF model file exists on disk. */
    fun hasValidConfiguredGgufModel(): Boolean {
        if (!PaiosLlamaBridge.isLibraryLoaded) return false
        val path = getConfiguredGgufModelPath()
        if (path.isEmpty()) return false
        val file = File(path)
        return file.exists() && file.isFile
    }

    /** Returns true if local GGUF inference is explicitly selected or active via AICore-unavailable fallback. */
    fun isLocalGgufBackendActive(): Boolean {
        if (!hasValidConfiguredGgufModel()) return false
        val backend = try {
            val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            (prefs.getString("flutter.inferenceBackend", null)
                ?: prefs.getString("inferenceBackend", null))?.trim()?.lowercase(Locale.ROOT) ?: "aicore"
        } catch (_: Exception) {
            "aicore"
        }
        return backend == "llama_cpp" || state.aicoreUnavailableFallback
    }

    fun isShareLocaleEnabled(): Boolean {
        return try {
            val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            if (prefs.contains("flutter.shareLocale")) {
                prefs.getBoolean("flutter.shareLocale", false)
            } else if (prefs.contains("shareLocale")) {
                prefs.getBoolean("shareLocale", false)
            } else {
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    fun isAddCurrentTimeEnabled(): Boolean {
        return try {
            val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            if (prefs.contains("flutter.addCurrentTimeToRequests")) {
                prefs.getBoolean("flutter.addCurrentTimeToRequests", false)
            } else if (prefs.contains("addCurrentTimeToRequests")) {
                prefs.getBoolean("addCurrentTimeToRequests", false)
            } else {
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    fun isMeshEnabledInPrefs(): Boolean {
        return try {
            val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            if (prefs.contains("flutter.enableMesh")) {
                prefs.getBoolean("flutter.enableMesh", true)
            } else if (prefs.contains("enableMesh")) {
                prefs.getBoolean("enableMesh", true)
            } else {
                true
            }
        } catch (_: Exception) {
            true
        }
    }

    /** Reads the Flutter-persisted sampling temperature (including Flutter's base64-prefixed double format), clamped to `[0, 1]`. */
    fun resolveTemperatureSetting(): Float {
        return try {
            val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val raw = prefs.all["flutter.temperature"] ?: prefs.all["temperature"]
            val parsed = when (raw) {
                is Number -> raw.toFloat()
                is String -> raw
                    .removePrefix("VGhpcyBpcyB0aGUgcHJlZml4IGZvciBEb3VibGUu")
                    .toFloatOrNull()
                else -> null
            }
            (parsed ?: 0.7f).coerceIn(0.0f, 1.0f)
        } catch (_: Exception) {
            0.7f
        }
    }

    /** Returns true if [targetPkg] shares this app's signing certificate. */
    fun hasMatchingSigningCertificate(targetPkg: String): Boolean {
        if (targetPkg.isBlank()) return false
        if (targetPkg == activity.packageName) return true
        return try {
            @Suppress("DEPRECATION")
            activity.packageManager.checkSignatures(activity.packageName, targetPkg) == PackageManager.SIGNATURE_MATCH
        } catch (e: Exception) {
            Log.w(TAG, "Signature check failed for $targetPkg: ${e.message}")
            false
        }
    }

    /** Checks whether a Mesh extension package is enabled in prefs (defaulting to true for same-signature sibling apps). */
    fun isExtensionEnabledInPrefs(
        appPackage: String,
        canonicalAppIdResolver: (String) -> String
    ): Boolean {
        val canon = canonicalAppIdResolver(appPackage)
        if (canon == activity.packageName) return true
        return try {
            val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val specificKeyFlutter = "flutter.mesh_extension_${canon}_enabled"
            val specificKeyDirect = "mesh_extension_${canon}_enabled"
            val rawKeyFlutter = "flutter.mesh_extension_${appPackage}_enabled"
            if (prefs.contains(specificKeyFlutter)) {
                prefs.getBoolean(specificKeyFlutter, false)
            } else if (prefs.contains(specificKeyDirect)) {
                prefs.getBoolean(specificKeyDirect, false)
            } else if (prefs.contains(rawKeyFlutter)) {
                prefs.getBoolean(rawKeyFlutter, false)
            } else {
                val allowAllKeyFlutter = "flutter.mesh_allow_all_new"
                val allowAllKeyDirect = "mesh_allow_all_new"
                val allowAllNew = if (prefs.contains(allowAllKeyFlutter)) {
                    prefs.getBoolean(allowAllKeyFlutter, false)
                } else if (prefs.contains(allowAllKeyDirect)) {
                    prefs.getBoolean(allowAllKeyDirect, false)
                } else {
                    false
                }
                if (hasMatchingSigningCertificate(canon)) {
                    true
                } else {
                    allowAllNew
                }
            }
        } catch (_: Exception) {
            false
        }
    }

    fun resolveActivePersona(): String {
        val fromIntent = activity.intent?.getStringExtra("persona")
            ?: activity.intent?.getStringExtra("prompt_id")
        if (!fromIntent.isNullOrBlank()) return fromIntent.lowercase(Locale.ROOT)

        try {
            val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val prefPersona = prefs.getString("flutter.defaultPromptId", null)
            if (!prefPersona.isNullOrBlank()) return prefPersona.lowercase(Locale.ROOT)
        } catch (_: Exception) {}

        return "system_default"
    }

    /** Loads and interpolates the active persona markdown (`%appname%`, `%appversion%`, `%devname%`) from assets or prefs. */
    fun resolveActivePersonaContent(): String {
        val personaId = resolveActivePersona()
        if (personaId == "system_blank") return ""
        var rawContent = ""

        if (personaId == "system_default") {
            try {
                val assetPath = "flutter_assets/assets/prompts/system_default.md"
                val content = activity.assets.open(assetPath).bufferedReader().use { it.readText() }.trim()
                if (content.isNotBlank()) {
                    rawContent = content
                }
            } catch (_: Exception) {}
        }

        if (rawContent.isEmpty()) {
            try {
                val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                val prefContent = prefs.getString("flutter.defaultPromptContent", null)
                if (!prefContent.isNullOrBlank()) {
                    rawContent = prefContent.trim()
                }
            } catch (e: Exception) {
                Log.w(TAG, "Failed to read defaultPromptContent from prefs: ${e.message}")
            }
        }

        if (rawContent.isEmpty() && personaId != "system_default") {
            try {
                val assetPath = "flutter_assets/assets/prompts/$personaId.md"
                val content = activity.assets.open(assetPath).bufferedReader().use { it.readText() }.trim()
                if (content.isNotBlank()) {
                    rawContent = content
                }
            } catch (_: Exception) {}
        }

        if (rawContent.isEmpty()) return ""

        val appName = try {
            val label = activity.packageManager.getApplicationLabel(activity.applicationInfo)?.toString()
            if (!label.isNullOrBlank()) label else "PAIOS"
        } catch (_: Exception) {
            "PAIOS"
        }
        val appVersion = try {
            val pInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                activity.packageManager.getPackageInfo(
                    activity.packageName,
                    PackageManager.PackageInfoFlags.of(0)
                )
            } else {
                @Suppress("DEPRECATION")
                activity.packageManager.getPackageInfo(activity.packageName, 0)
            }
            pInfo.versionName ?: ""
        } catch (_: Exception) {
            ""
        }

        return rawContent
            .replace("%devname%", "Puzzak")
            .replace("%appname%", appName)
            .replace("%appversion%", appVersion)
            .replace(Regex("%\\w+%"), "")
            .trim()
    }

    /** Resolves the OS-verified launching package via `callingActivity` or `launchedFromPackage` (API 34+). */
    fun resolveVerifiedCallingPackage(): String? {
        val fromCallingActivity = activity.callingActivity?.packageName?.trim()
        if (!fromCallingActivity.isNullOrEmpty()) return fromCallingActivity
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val fromLaunched = try {
                activity.launchedFromPackage?.trim()
            } catch (_: Exception) {
                null
            }
            if (!fromLaunched.isNullOrEmpty()) return fromLaunched
        }
        return null
    }

    /** Verifies whether [callerPkg] is permitted to invoke silent headless RPC mode without UI. */
    fun isCallerAuthorizedForSilentMode(
        callerPkg: String?,
        canonicalAppIdResolver: (String) -> String
    ): Boolean {
        if (callerPkg.isNullOrBlank()) return false
        if (callerPkg == activity.packageName) return true
        if (hasMatchingSigningCertificate(callerPkg)) {
            return isExtensionEnabledInPrefs(callerPkg, canonicalAppIdResolver)
        }
        return try {
            val canon = canonicalAppIdResolver(callerPkg)
            val prefs = activity.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val specificKeyFlutter = "flutter.mesh_extension_${canon}_enabled"
            val specificKeyDirect = "mesh_extension_${canon}_enabled"
            val rawKeyFlutter = "flutter.mesh_extension_${callerPkg}_enabled"
            when {
                prefs.contains(specificKeyFlutter) -> prefs.getBoolean(specificKeyFlutter, false)
                prefs.contains(specificKeyDirect) -> prefs.getBoolean(specificKeyDirect, false)
                prefs.contains(rawKeyFlutter) -> prefs.getBoolean(rawKeyFlutter, false)
                else -> false
            }
        } catch (_: Exception) {
            false
        }
    }
}
