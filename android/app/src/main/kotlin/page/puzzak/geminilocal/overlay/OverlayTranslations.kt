package page.puzzak.geminilocal.overlay

import android.content.Context
import android.util.Log
import java.util.Locale
import org.json.JSONArray
import org.json.JSONObject

/**
 * Asset preloading, locale resolution, and localized string lookup (`tr` / `trWithFallback`)
 * backed by `flutter_assets/assets/translations/<lang>.json` with static in-memory caching.
 */
class OverlayTranslations(private val context: Context) {

    companion object {
        private const val TAG = "MeshOverlayActivity"

        @Volatile
        private var cachedEnDict: JSONObject? = null

        @Volatile
        private var cachedLangCode: String? = null

        @Volatile
        private var cachedActiveDict: JSONObject? = null

        @Volatile
        private var cachedSupportedLangs: Set<String>? = null

        private fun getSupportedLanguages(context: Context): Set<String> {
            cachedSupportedLangs?.let { return it }
            val loaded = LinkedHashSet<String>()
            try {
                val langsText = context.assets.open("flutter_assets/assets/translations/languages.json")
                    .bufferedReader()
                    .use { it.readText() }
                val arr = JSONArray(langsText)
                for (i in 0 until arr.length()) {
                    val id = arr.optJSONObject(i)?.optString("id", "")?.trim()?.lowercase(Locale.ROOT)
                    if (!id.isNullOrEmpty()) {
                        loaded.add(id)
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "Failed to load languages.json: ${e.message}")
            }
            if (loaded.isEmpty()) {
                loaded.add("en")
            }
            cachedSupportedLangs = loaded
            return loaded
        }

        private fun resolveSupportedLang(context: Context): String {
            val prefs = try {
                context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            } catch (_: Exception) {
                null
            }
            val prefLang = try {
                (prefs?.getString("flutter.language", null) ?: prefs?.getString("language", null))?.trim().orEmpty()
            } catch (_: Exception) {
                ""
            }

            if (prefLang.isNotEmpty() && !prefLang.equals("system", ignoreCase = true)) {
                if (prefLang.equals("zh-Hans", ignoreCase = true) ||
                    prefLang.equals("zh_Hans", ignoreCase = true) ||
                    prefLang.equals("zh-CN", ignoreCase = true) ||
                    prefLang.equals("zh_CN", ignoreCase = true)
                ) {
                    return "zh-Hans"
                }
                val normPref = prefLang.lowercase(Locale.ROOT)
                val supported = getSupportedLanguages(context)
                return if (supported.contains(normPref)) normPref else "en"
            }

            val defaultLocale = Locale.getDefault()
            val rawLang = defaultLocale.language.lowercase(Locale.ROOT)
            if (rawLang == "zh") {
                val script = defaultLocale.script
                val country = defaultLocale.country.uppercase(Locale.ROOT)
                if (script.equals("Hans", ignoreCase = true) || country in setOf("CN", "SG")) {
                    return "zh-Hans"
                }
            }
            val supported = getSupportedLanguages(context)
            return if (supported.contains(rawLang)) rawLang else "en"
        }

        private fun loadTranslationAsset(
            context: Context,
            langCode: String,
            fallbackEn: JSONObject
        ): JSONObject {
            val candidates = if (langCode.equals("zh-Hans", ignoreCase = true)) {
                listOf("zh-Hans", "zh")
            } else {
                listOf(langCode)
            }
            for (candidate in candidates) {
                try {
                    val langText = context.assets
                        .open("flutter_assets/assets/translations/$candidate.json")
                        .bufferedReader()
                        .use { it.readText() }
                    return JSONObject(langText)
                } catch (e: Exception) {
                    Log.w(TAG, "Failed to load $candidate.json: ${e.message}")
                }
            }
            return fallbackEn
        }

        /** Warms the static English and active-locale translation dictionaries on a background thread. */
        fun preloadTranslationsAsync(context: Context) {
            val supportedLang = resolveSupportedLang(context)
            if (cachedEnDict != null && cachedActiveDict != null && cachedLangCode == supportedLang) return
            Thread {
                try {
                    val enText = context.assets.open("flutter_assets/assets/translations/en.json")
                        .bufferedReader()
                        .use { it.readText() }
                    val enJson = JSONObject(enText)
                    cachedEnDict = enJson

                    if (supportedLang == "en") {
                        cachedLangCode = "en"
                        cachedActiveDict = enJson
                    } else {
                        cachedActiveDict = loadTranslationAsset(context, supportedLang, enJson)
                        cachedLangCode = supportedLang
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "preloadTranslationsAsync warning: ${e.message}")
                }
            }.start()
        }
    }

    var activeDict: JSONObject = JSONObject()
        private set
    var fallbackEnDict: JSONObject = JSONObject()
        private set

    /**
     * Loads localized strings from bundled Flutter assets (`flutter_assets/assets/translations/<lang>.json`)
     * with English fallback (`en.json`) and static in-memory caching so subsequent launches take 0ms.
     */
    fun loadTranslations() {
        val supportedLang = resolveSupportedLang(context)

        val existingEn = cachedEnDict
        val existingActive = cachedActiveDict
        if (existingEn != null && existingActive != null && cachedLangCode == supportedLang) {
            fallbackEnDict = existingEn
            activeDict = existingActive
            return
        }

        try {
            val enJson = existingEn ?: JSONObject(
                context.assets.open("flutter_assets/assets/translations/en.json")
                    .bufferedReader()
                    .use { it.readText() }
            ).also { cachedEnDict = it }
            fallbackEnDict = enJson
        } catch (e: Exception) {
            Log.w(TAG, "Failed to load fallback en.json: ${e.message}")
        }

        if (supportedLang == "en") {
            activeDict = fallbackEnDict
            cachedLangCode = "en"
            cachedActiveDict = fallbackEnDict
            return
        }

        activeDict = loadTranslationAsset(context, supportedLang, fallbackEnDict)
        cachedLangCode = supportedLang
        cachedActiveDict = activeDict
    }

    /** Looks up a localized string for [key], falling back to English and finally [key] itself. */
    fun tr(key: String): String {
        val localized = activeDict.optString(key, "")
        if (localized.isNotEmpty()) return localized
        return fallbackEnDict.optString(key, key)
    }

    fun trWithFallback(key: String, fallback: String): String {
        val resolved = tr(key)
        return if (resolved != key && resolved.isNotBlank()) resolved else fallback
    }

    /** Formats a raw calling package or assist label into a concise display name for the overlay badge. */
    fun formatShortCaller(rawCaller: String): String {
        val defaultAssist = tr("assistant_context_default")
        val cleaned = rawCaller
            .removePrefix("System Assist (")
            .removeSuffix(")")
            .substringAfterLast('.')
            .trim()
        return when {
            cleaned.isEmpty() || cleaned.equals("external_app", ignoreCase = true) -> defaultAssist
            cleaned.equals("System Assist", ignoreCase = true) -> defaultAssist
            cleaned.equals("Assist", ignoreCase = true) -> defaultAssist
            cleaned.equals("nexuslauncher", ignoreCase = true) -> defaultAssist
            else -> cleaned.replaceFirstChar { it.uppercase() }
        }
    }

    fun resolveEmptyResponseFallback(): String {
        return tr("error_no_response").takeIf { it != "error_no_response" }
            ?: "Could not generate a response. Please try again."
    }

    fun resolvePolicyCheckFallbackMessage(): String {
        return tr("error_policy_check").takeIf { it != "error_policy_check" }
            ?: "This request couldn't be processed by the on-device safety check. Try rephrasing or clearing screen context."
    }
}
