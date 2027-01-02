package page.puzzak.geminilocal.overlay

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Looper
import android.util.Log
import android.view.View
import android.widget.ProgressBar
import android.widget.TextView
import java.util.Locale
import java.util.concurrent.Callable
import java.util.concurrent.ExecutionException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import page.puzzak.geminilocal.*

/**
 * Handles Mesh `ContentProvider` discovery and timeout-bounded IPC invocation,
 * built-in tool execution (`inspect_screen`, Wikipedia, weather, etc.), and
 * post-tool natural-language synthesis (`launchToolSynthesis`).
 */
class OverlayToolExecutor(
    private val activity: Activity,
    private val activityScope: CoroutineScope,
    private val state: OverlayState,
    private val translations: OverlayTranslations,
    private val themeAndPrefs: OverlayThemeAndPrefs,
    private val assistContextStore: OverlayAssistContextStore,
    private val bubbleRenderer: OverlayBubbleRenderer,
    private val speechController: OverlaySpeechController,
    private val ggufStreamBridge: OverlayGgufStreamBridge,
    private val getProgressBar: () -> ProgressBar?,
    private val onUpdateSendButtonUi: (Boolean) -> Unit,
    private val onUpdateContextBadge: () -> Unit,
    private val onScrollToBottom: () -> Unit,
    private val getOverlayResolvedClient: suspend () -> PaiosModelHelper.ResolvedModelClient,
    private val resolveOverlayAuthorLabel: (PaiosModelHelper.ResolvedModelClient?) -> String,
    private val runOneShotModelCall: suspend (
        promptPrefixText: String,
        userText: String,
        bitmap: Bitmap?,
        maxTokens: Int,
        temperatureValue: Float,
        shouldYield: (() -> Boolean)?
    ) -> String
) {
    companion object {
        private const val TAG = "MeshOverlayActivity"
        private const val MAX_EXTERNAL_TOOL_SCHEMA_CHARS = 3500
        private const val MESH_TOOL_QUERY_TIMEOUT_MS = 1500L
        private const val MESH_TOOL_CALL_TIMEOUT_MS = 8000L

        private val meshBinderExecutor: ExecutorService = Executors.newCachedThreadPool { runnable ->
            Thread(runnable, "PaiosMeshBinder").apply { isDaemon = true }
        }
    }

    // Cached dynamic Mesh app alias -> packageName and packageName -> authority maps
    @Volatile
    private var discoveredAppAliases: Map<String, String> = emptyMap()

    @Volatile
    private var discoveredAuthorities: Map<String, String> = emptyMap()

    /**
     * Queries the active foreground Puzzak Mesh node (if the user invoked the Assistant while
     * inside a Mesh-enabled app) on `Dispatchers.IO` to enrich the assistant bubble with live
     * environment/telemetry context without cold-spawning unrelated background apps.
     */
    fun discoverLiveMeshContext(targetPkg: String = state.rawCallerPackage) {
        if (!themeAndPrefs.isMeshEnabledInPrefs()) return
        val candidatePkg = targetPkg.trim()
        if (candidatePkg.isEmpty() ||
            candidatePkg == activity.packageName ||
            candidatePkg.contains("launcher", ignoreCase = true) ||
            candidatePkg == "com.android.settings" ||
            candidatePkg == "com.android.systemui"
        ) {
            return
        }
        activityScope.launch(Dispatchers.IO) {
            try {
                val pm = activity.packageManager
                val authority = "$candidatePkg.mesh"
                if (pm.resolveContentProvider(authority, 0) == null) {
                    return@launch
                }

                val collectedSnippets = mutableListOf<String>()
                var primaryMeshApp: String? = null

                try {
                    val uri = Uri.parse("content://$authority")
                    val toolsBundle = callContentProviderWithTimeout(
                        uri = uri,
                        method = "query_tools",
                        arg = null,
                        extras = null,
                        timeoutMs = MESH_TOOL_QUERY_TIMEOUT_MS
                    )
                    val toolsJsonStr = toolsBundle?.getString("response") ?: return@launch
                    val toolsArr = JSONArray(toolsJsonStr)
                    for (i in 0 until toolsArr.length()) {
                        val toolObj = toolsArr.optJSONObject(i) ?: continue
                        val toolName = toolObj.optString("name", "")
                        val isAutoContext = toolObj.optBoolean("autoContext", false)
                        val isContextTool = isAutoContext ||
                            toolName.contains("get_environment") ||
                            toolName.contains("get_status") ||
                            toolName.contains("get_state") ||
                            toolName.contains("get_components")
                        if (isContextTool) {
                            val callPayload = JSONObject().apply {
                                put("jsonrpc", "2.0")
                                put("id", "assist-ctx-$toolName")
                                put("method", toolName)
                                put("params", JSONObject())
                            }.toString()
                            val extras = Bundle().apply { putString("payload", callPayload) }
                            val resBundle = callContentProviderWithTimeout(
                                uri = uri,
                                method = "call_tool",
                                arg = callPayload,
                                extras = extras,
                                timeoutMs = MESH_TOOL_CALL_TIMEOUT_MS
                            )
                            val resStr = resBundle?.getString("response")
                            if (!resStr.isNullOrBlank() && !resStr.contains("HEADLESS_OVERLAY_REQUIRED")) {
                                val parsed = JSONObject(resStr)
                                val resultNode = parsed.opt("result")
                                if (resultNode != null) {
                                    val appShort = authority.removeSuffix(".mesh").substringAfterLast('.')
                                    if (primaryMeshApp == null) {
                                        primaryMeshApp = appShort.replaceFirstChar { it.uppercase() }
                                    }
                                    collectedSnippets.add("[$toolName]: $resultNode")
                                }
                            }
                        }
                    }
                } catch (e: Exception) {
                    Log.d(TAG, "Mesh context probe skipped for $authority: ${e.message}")
                }

                if (collectedSnippets.isNotEmpty()) {
                    val meshSummary = collectedSnippets.joinToString("\n").take(2500)
                    withContext(Dispatchers.Main) {
                        val isSelfCaller = state.rawCallerPackage.equals(activity.packageName, ignoreCase = true)
                        if (state.isDismissing || isSelfCaller) return@withContext
                        val defaultAssist = translations.tr("assistant_context_default")
                        if (state.callerName == defaultAssist && primaryMeshApp != null) {
                            state.callerName = primaryMeshApp!!
                        }
                        assistContextStore.pendingScreenMeshText = meshSummary
                        if (state.callerName.isNotBlank()) {
                            assistContextStore.pendingScreenCallerName = state.callerName
                        }
                        assistContextStore.pendingScreenAnalyzedSummary = null
                        assistContextStore.pendingScreenTurnsRemaining = OverlayAssistContextStore.SCREEN_CONTEXT_TTL_TURNS
                        onUpdateContextBadge()
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "discoverLiveMeshContext error: ${e.message}")
            }
        }
    }

    /** Discovers installed Mesh `ContentProvider`s via intent filter and `.mesh` authority scan, returning `package -> authority`. */
    fun discoverMeshProviders(): LinkedHashMap<String, String> {
        val providers = LinkedHashMap<String, String>()
        val pm = activity.packageManager

        try {
            val meshIntent = Intent("com.puzzak.m3x.mesh.ACTION_MESH_NODE")
            val resolveInfos = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.queryIntentContentProviders(
                    meshIntent,
                    PackageManager.ResolveInfoFlags.of(0)
                )
            } else {
                @Suppress("DEPRECATION")
                pm.queryIntentContentProviders(meshIntent, 0)
            }
            for (info in resolveInfos) {
                val providerInfo = info.providerInfo ?: continue
                val pkg = providerInfo.packageName ?: continue
                val auth = providerInfo.authority?.takeIf { it.isNotBlank() } ?: "$pkg.mesh"
                providers.putIfAbsent(pkg, auth)
            }
        } catch (e: Exception) {
            Log.w(TAG, "queryIntentContentProviders failed: ${e.message}")
        }

        try {
            val installedProviders = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.queryContentProviders(
                    null,
                    0,
                    PackageManager.ComponentInfoFlags.of(PackageManager.GET_META_DATA.toLong())
                )
            } else {
                @Suppress("DEPRECATION")
                pm.queryContentProviders(null, 0, PackageManager.GET_META_DATA)
            }
            for (p in installedProviders) {
                val auth = p.authority ?: continue
                val pkg = p.packageName ?: continue
                if (auth.endsWith(".mesh")) {
                    providers.putIfAbsent(pkg, auth)
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "queryContentProviders failed: ${e.message}")
        }

        return providers
    }

    /**
     * Executes a blocking `contentResolver.call` Binder IPC on [meshBinderExecutor] with a hard
     * [timeoutMs] bound so one stalled Mesh provider can never block `coroutineScope` or hang
     * every assistant reply.
     */
    fun callContentProviderWithTimeout(
        uri: Uri,
        method: String,
        arg: String?,
        extras: Bundle?,
        timeoutMs: Long
    ): Bundle? {
        val future = meshBinderExecutor.submit(Callable<Bundle?> {
            activity.contentResolver.call(uri, method, arg, extras)
        })
        return try {
            future.get(timeoutMs, TimeUnit.MILLISECONDS)
        } catch (e: TimeoutException) {
            future.cancel(true)
            Log.w(TAG, "Binder IPC timeout (${timeoutMs}ms) calling '$method' on $uri")
            null
        } catch (e: InterruptedException) {
            future.cancel(true)
            Thread.currentThread().interrupt()
            null
        } catch (e: ExecutionException) {
            Log.d(TAG, "Binder IPC error calling '$method' on $uri: ${e.cause?.message ?: e.message}")
            null
        } catch (e: Exception) {
            future.cancel(true)
            Log.d(TAG, "Binder IPC failed calling '$method' on $uri: ${e.message}")
            null
        }
    }

    /** Queries enabled external Mesh providers concurrently on [Dispatchers.IO] and formats their tool schemas within budget. */
    private suspend fun fetchExternalMeshToolEntries(): List<String> = withContext(Dispatchers.IO) {
        val providers = discoverMeshProviders()
        val aliasMap = HashMap<String, String>()
        val authorityMap = HashMap<String, String>()
        val selfLower = activity.packageName.lowercase(Locale.ROOT)

        val candidates = providers.entries.filter { (pkg, _) ->
            val pkgLower = pkg.lowercase(Locale.ROOT)
            val isSelf = pkgLower == selfLower ||
                pkgLower == "page.puzzak.paios" ||
                pkgLower == "com.puzzak.geminilocal"
            !isSelf && themeAndPrefs.isExtensionEnabledInPrefs(pkg, ::canonicalAppId)
        }

        val perAppResults = coroutineScope {
            candidates.map { (pkg, authority) ->
                async(Dispatchers.IO) {
                    val entries = mutableListOf<String>()
                    val localAliases = HashMap<String, String>()
                    try {
                        val uri = Uri.parse("content://$authority")
                        val toolsBundle = callContentProviderWithTimeout(
                            uri = uri,
                            method = "query_tools",
                            arg = null,
                            extras = null,
                            timeoutMs = MESH_TOOL_QUERY_TIMEOUT_MS
                        )
                        val toolsJsonStr = toolsBundle?.getString("response")
                        if (!toolsJsonStr.isNullOrBlank()) {
                            val arr = JSONArray(toolsJsonStr)
                            val shortPkg = pkg.substringAfterLast('.').lowercase(Locale.ROOT)
                            if (shortPkg.isNotEmpty()) {
                                localAliases[shortPkg] = pkg
                            }
                            for (i in 0 until arr.length()) {
                                val toolObj = arr.optJSONObject(i) ?: continue
                                val name = toolObj.optString("name", "").trim()
                                if (name.isEmpty() ||
                                    name == InternalToolsHelper.TOOL_INSPECT_SCREEN ||
                                    name == "query_aicore_documentation" ||
                                    name == "get_battery_status" ||
                                    name == "query_local_ai" ||
                                    name == "get_ai_status"
                                ) {
                                    continue
                                }
                                val declaredApp = toolObj.optString("app", "").trim()
                                if (declaredApp.isNotEmpty() && !declaredApp.contains('.')) {
                                    localAliases[declaredApp.lowercase(Locale.ROOT)] = pkg
                                }
                                val rawDesc = toolObj.optString("description", "")
                                    .trim()
                                    .replace(Regex("\\s+"), " ")
                                val desc = if (rawDesc.length > 140) {
                                    rawDesc.take(137) + "..."
                                } else {
                                    rawDesc
                                }
                                val compactParams = formatCompactToolParams(toolObj.optJSONObject("parameters"))
                                entries.add(
                                    "\n - $name (app: \"$pkg\"): $desc\n   args: $compactParams"
                                )
                            }
                        }
                    } catch (e: Exception) {
                        Log.d(TAG, "query_tools skipped for $pkg ($authority): ${e.message}")
                    }
                    Triple(pkg, authority, Pair(localAliases, entries))
                }
            }.awaitAll()
        }

        val collected = mutableListOf<String>()
        var charBudgetUsed = 0
        for (res in perAppResults) {
            val (pkg, authority, payload) = res
            authorityMap[pkg] = authority
            aliasMap.putAll(payload.first)
            for (entry in payload.second) {
                if (charBudgetUsed + entry.length > MAX_EXTERNAL_TOOL_SCHEMA_CHARS) {
                    Log.w(TAG, "External mesh tool schema budget ($MAX_EXTERNAL_TOOL_SCHEMA_CHARS chars) reached; truncating remaining schemas.")
                    break
                }
                collected.add(entry)
                charBudgetUsed += entry.length
            }
        }

        discoveredAppAliases = aliasMap
        discoveredAuthorities = authorityMap
        collected
    }

    /** Compacts a JSON Schema `properties` object into a short `{arg: type}` signature capped at 160 chars. */
    private fun formatCompactToolParams(paramsObj: JSONObject?): String {
        val props = paramsObj?.optJSONObject("properties") ?: return "{}"
        if (props.length() == 0) return "{}"

        val parts = mutableListOf<String>()
        var totalLen = 2 // "{}"
        val keys = props.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val propObj = props.optJSONObject(key)
            val baseType = propObj?.optString("type", "")?.trim()?.takeIf { it.isNotEmpty() } ?: "any"
            val enumArr = propObj?.optJSONArray("enum")
            val typeSpec = if (enumArr != null && enumArr.length() > 0) {
                val enums = (0 until enumArr.length())
                    .mapNotNull { idx -> enumArr.opt(idx)?.toString()?.trim()?.takeIf { it.isNotEmpty() } }
                if (enums.isNotEmpty()) "$baseType(${enums.joinToString("|")})" else baseType
            } else {
                baseType
            }
            val rawEntry = "$key: $typeSpec"
            val entry = if (parts.isEmpty() && rawEntry.length > 158) {
                rawEntry.take(155) + "..."
            } else {
                rawEntry
            }
            val addedLen = entry.length + if (parts.isEmpty()) 0 else 2
            if (totalLen + addedLen > 160 && parts.isNotEmpty()) {
                parts.add("...")
                break
            }
            parts.add(entry)
            totalLen += addedLen
        }
        return "{${parts.joinToString(", ")}}"
    }

    /** Assembles the `[AVAILABLE TOOLS]` prompt section combining built-in and enabled external Mesh tool schemas. */
    suspend fun getMeshToolSchemaPrompt(
        includeInspectScreen: Boolean = assistContextStore.hasActivePendingScreenContext()
    ): String {
        if (!themeAndPrefs.isMeshEnabledInPrefs() && !includeInspectScreen) return ""

        val internalSpecs = if (themeAndPrefs.isMeshEnabledInPrefs()) {
            InternalToolsHelper.getMeshToolPromptSpecs(
                context = activity,
                includeInspectScreen = includeInspectScreen
            )
        } else if (includeInspectScreen) {
            InternalToolsHelper.getInspectScreenPromptSpec()
        } else {
            ""
        }
        val externalEntries = if (themeAndPrefs.isMeshEnabledInPrefs()) {
            try {
                fetchExternalMeshToolEntries()
            } catch (e: Exception) {
                Log.w(TAG, "Failed to discover external mesh tools: ${e.message}")
                emptyList()
            }
        } else {
            emptyList()
        }

        if (internalSpecs.isBlank() && externalEntries.isEmpty()) {
            return ""
        }

        return buildString {
            append("### [AVAILABLE TOOLS]\n")
            append("Use a tool only when the user explicitly asks for live data or an app action covered below; otherwise reply directly in plain text.\n")
            append("When calling a tool, respond with ONLY a JSON object using double quotes:\n")
            append("""{"tool": "<tool>", "app": "<app>", "args": {}}""")
            append("\n\nTools:")
            if (internalSpecs.isNotBlank()) {
                append(internalSpecs)
            }
            for (entry in externalEntries) {
                append(entry)
            }
        }
    }

    /** Resolves a short app alias or package name to its canonical Android package ID using cached and discovered providers. */
    fun canonicalAppId(app: String): String {
        val trimmed = app.trim()
        val lower = trimmed.lowercase(Locale.ROOT)
        val selfPkg = activity.packageName
        if (lower == "paios" ||
            lower == "geminilocal" ||
            lower == selfPkg.lowercase(Locale.ROOT) ||
            lower == "page.puzzak.paios" ||
            lower == "com.puzzak.geminilocal" ||
            lower == "com.puzzak.paios"
        ) {
            return selfPkg
        }
        if (trimmed.contains('.')) {
            return trimmed
        }
        discoveredAppAliases[lower]?.let { return it }

        try {
            val providers = discoverMeshProviders()
            for (pkg in providers.keys) {
                if (pkg.equals(trimmed, ignoreCase = true) ||
                    pkg.substringAfterLast('.').equals(trimmed, ignoreCase = true)
                ) {
                    return pkg
                }
            }
            if (Looper.myLooper() != Looper.getMainLooper()) {
                for ((pkg, authority) in providers) {
                    if (pkg == selfPkg) continue
                    try {
                        val toolsBundle = callContentProviderWithTimeout(
                            uri = Uri.parse("content://$authority"),
                            method = "query_tools",
                            arg = null,
                            extras = null,
                            timeoutMs = MESH_TOOL_QUERY_TIMEOUT_MS
                        )
                        val toolsJson = toolsBundle?.getString("response") ?: continue
                        val arr = JSONArray(toolsJson)
                        for (i in 0 until arr.length()) {
                            val toolObj = arr.optJSONObject(i) ?: continue
                            val declaredApp = toolObj.optString("app", "").trim()
                            if (declaredApp.equals(trimmed, ignoreCase = true)) {
                                return pkg
                            }
                        }
                    } catch (_: Exception) {}
                }
            }
        } catch (_: Exception) {}
        return trimmed
    }

    /** Executes `inspect_screen` using the captured screenshot, AssistStructure text, and Mesh telemetry, recycling transient bitmaps. */
    private suspend fun executeInspectScreenTool(arguments: JSONObject): String {
        val snapshot = withContext(Dispatchers.Main) {
            assistContextStore.captureScreenInspectSnapshot()
        } ?: return JSONObject().apply {
            put("found", false)
            put("message", "No active screen context is available.")
        }.toString()

        val question = arguments.optString("question", "").trim()
        val sourceApp = snapshot.callerName.ifBlank { translations.tr("assistant_context_default") }
        val screenText = snapshot.assistText?.trim()?.take(1800)?.takeIf { it.isNotEmpty() }
        val meshTelemetry = snapshot.meshText?.trim()?.take(1200)?.takeIf { it.isNotEmpty() }

        var visualSummary = ""
        if (snapshot.bitmap != null && !themeAndPrefs.isLocalGgufBackendActive()) {
            try {
                if (question.isBlank() && !snapshot.cachedSummary.isNullOrBlank()) {
                    visualSummary = snapshot.cachedSummary
                } else {
                    val promptPrefix = if (question.isBlank()) {
                        "Summarize concisely and factually what app, content, and key UI elements are visible on this Android screen."
                    } else {
                        "Answer concisely and factually based only on what is directly visible on this Android screen."
                    }
                    val userText = if (question.isBlank()) {
                        "Describe what is currently shown on the user's screen."
                    } else {
                        "User question about the current screen: $question"
                    }
                    val rawSummary = try {
                        runOneShotModelCall(
                            promptPrefix,
                            userText,
                            snapshot.bitmap,
                            200,
                            0.2f
                        ) { state.isDismissing }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        Log.w(TAG, "inspect_screen vision call fell back to text context: ${e.message}")
                        ""
                    }
                    visualSummary = rawSummary.trim()
                    if (question.isBlank() && visualSummary.isNotBlank()) {
                        withContext(Dispatchers.Main) {
                            if (assistContextStore.pendingScreenBitmap === snapshot.bitmap &&
                                assistContextStore.pendingScreenTurnsRemaining > 0
                            ) {
                                assistContextStore.pendingScreenAnalyzedSummary = visualSummary
                            }
                        }
                    }
                }
            } finally {
                withContext(Dispatchers.Main + NonCancellable) {
                    assistContextStore.activeInspectScreenBitmap = null
                    if (snapshot.bitmap !== assistContextStore.pendingScreenBitmap) {
                        assistContextStore.recycleBitmapSafely(snapshot.bitmap)
                    }
                }
            }
        } else if (snapshot.bitmap != null) {
            withContext(Dispatchers.Main + NonCancellable) {
                assistContextStore.activeInspectScreenBitmap = null
                if (snapshot.bitmap !== assistContextStore.pendingScreenBitmap) {
                    assistContextStore.recycleBitmapSafely(snapshot.bitmap)
                }
            }
        }

        if (visualSummary.isBlank() && screenText.isNullOrBlank() && meshTelemetry.isNullOrBlank()) {
            return JSONObject().apply {
                put("found", false)
                put("source_app", sourceApp)
                put("message", "Visual screen inspection could not be completed and no screen text was captured.")
            }.toString()
        }

        return JSONObject().apply {
            put("found", true)
            put("source_app", sourceApp)
            if (visualSummary.isNotBlank()) {
                put("visual_summary", visualSummary)
            }
            if (!screenText.isNullOrBlank()) {
                put("screen_text", screenText)
            }
            if (!meshTelemetry.isNullOrBlank()) {
                put("mesh_telemetry", meshTelemetry)
            }
        }.toString()
    }

    /** Dispatches a tool call to `inspect_screen`, built-in [InternalToolsHelper], or an external Mesh `ContentProvider`. */
    private suspend fun executeMeshToolCall(tool: String, app: String, arguments: JSONObject): String {
        val rawApp = if (app.isNotBlank()) app else "paios"
        val canonApp = canonicalAppId(rawApp)
        val isSelfApp = canonApp == activity.packageName || canonApp == "page.puzzak.paios"
        if (tool.equals(InternalToolsHelper.TOOL_INSPECT_SCREEN, ignoreCase = true) && (isSelfApp || app.isBlank())) {
            return executeInspectScreenTool(arguments)
        }
        if (!isSelfApp && !themeAndPrefs.isExtensionEnabledInPrefs(canonApp, ::canonicalAppId)) {
            Log.w(TAG, "Extension '$canonApp' is disabled in PAIOS settings.")
            return JSONObject().apply {
                put("status", "error")
                put("message", "Extension '$canonApp' is disabled in PAIOS settings.")
            }.toString()
        }

        if (InternalToolsHelper.isInternalTool(tool)) {
            // For documentation queries when Flutter is alive, prefer its synced/cached doc store first;
            // otherwise fall through cleanly to InternalToolsHelper.
            if (tool.equals("query_aicore_documentation", ignoreCase = true) && isSelfApp) {
                val authority = discoveredAuthorities[canonApp] ?: "$canonApp.mesh"
                try {
                    val uri = Uri.parse("content://$authority")
                    val callPayload = JSONObject().apply {
                        put("jsonrpc", "2.0")
                        put("id", "call-${System.currentTimeMillis()}")
                        put("method", tool)
                        put("params", arguments)
                    }.toString()
                    val extras = Bundle().apply {
                        putString("payload", callPayload)
                        putString("call", callPayload)
                    }
                    val resBundle = callContentProviderWithTimeout(
                        uri = uri,
                        method = "call_tool",
                        arg = callPayload,
                        extras = extras,
                        timeoutMs = MESH_TOOL_CALL_TIMEOUT_MS
                    )
                    val resStr = resBundle?.getString("response")
                    if (!resStr.isNullOrBlank() && !resStr.contains("HEADLESS_OVERLAY_REQUIRED")) {
                        val parsed = JSONObject(resStr)
                        val resultNode = parsed.opt("result")
                        if (resultNode != null) {
                            return resultNode.toString()
                        }
                    }
                } catch (e: Exception) {
                    Log.d(TAG, "Cached doc ContentProvider fallback to InternalToolsHelper: ${e.message}")
                }
            }
            return executeBuiltInTool(tool, arguments)
        }

        val authority = discoveredAuthorities[canonApp] ?: "$canonApp.mesh"
        try {
            val uri = Uri.parse("content://$authority")
            val callPayload = JSONObject().apply {
                put("jsonrpc", "2.0")
                put("id", "call-${System.currentTimeMillis()}")
                put("method", tool)
                put("params", arguments)
            }.toString()
            val extras = Bundle().apply {
                putString("payload", callPayload)
                putString("call", callPayload)
            }
            val resBundle = callContentProviderWithTimeout(
                uri = uri,
                method = "call_tool",
                arg = callPayload,
                extras = extras,
                timeoutMs = MESH_TOOL_CALL_TIMEOUT_MS
            )
            val resStr = resBundle?.getString("response")
            if (!resStr.isNullOrBlank() && !resStr.contains("HEADLESS_OVERLAY_REQUIRED")) {
                val parsed = JSONObject(resStr)
                val resultNode = parsed.opt("result")
                if (resultNode != null) {
                    return resultNode.toString()
                }
                val errorNode = parsed.optJSONObject("error")
                if (errorNode != null) {
                    return JSONObject().apply {
                        put("error", errorNode.optString("message", errorNode.toString()))
                    }.toString()
                }
            }
        } catch (e: Exception) {
            Log.d(TAG, "ContentProvider call_tool failed for $authority: ${e.message}")
        }

        return executeBuiltInTool(tool, arguments)
    }

    private suspend fun executeBuiltInTool(tool: String, arguments: JSONObject): String {
        if (InternalToolsHelper.isInternalTool(tool)) {
            return withContext(Dispatchers.IO) {
                InternalToolsHelper.executeInternalTool(
                    context = activity,
                    toolName = tool,
                    argsJson = arguments,
                    readerCallback = { text, question ->
                        runOneShotModelCall(
                            "You extract factual answers from Wikipedia excerpts. Answer concisely in 2-4 factual sentences using only the provided text.",
                            "Question: $question\n\nWikipedia excerpt:\n$text",
                            null,
                            160,
                            0.2f,
                            null
                        )
                    }
                )
            }
        }
        return JSONObject().apply {
            put("status", "error")
            put("message", "Tool '$tool' not supported in offline fallback")
        }.toString()
    }

    /** Runs the selected tool on [Dispatchers.IO] and streams a natural-language synthesis reply into a new AI bubble. */
    fun launchToolSynthesis(
        userPrompt: String,
        toolBubble: TextView,
        toolName: String,
        appName: String,
        description: String,
        arguments: JSONObject,
        personaSystemPrompt: String,
        turnId: Long = state.overlayTurnSequence,
        submittedViaVoice: Boolean = false
    ) {
        state.toolSynthesisJob?.cancel()
        state.toolSynthesisJob = activityScope.launch(Dispatchers.IO) {
            val synthTurnId = turnId
            withContext(Dispatchers.Main) {
                if (state.overlayTurnSequence != synthTurnId || state.isDismissing) return@withContext
                bubbleRenderer.applyToolChipStyle(toolBubble, description)
                getProgressBar()?.visibility = View.VISIBLE
                onUpdateSendButtonUi(true)
            }
            if (state.overlayTurnSequence != synthTurnId || state.isDismissing) return@launch

            // 1. Execute tool call via ContentProvider or local handler
            val resultPayload = executeMeshToolCall(toolName, appName, arguments)
            if (state.overlayTurnSequence != synthTurnId || state.isDismissing) return@launch
            val isToolError = try {
                val parsed = JSONObject(resultPayload)
                parsed.has("error") && !parsed.has("statuspage") && !parsed.has("incidents") && !parsed.has("statuspages")
            } catch (_: Exception) {
                false
            }

            val toolResultBanner = if (isToolError) {
                "[TOOL ERROR — DATA UNAVAILABLE] Calling '$toolName' on '$appName' failed: $resultPayload."
            } else {
                "[TOOL RESULT: $resultPayload]"
            }
            val maxPromptToolResultChars = 2400
            val cappedPayload = if (resultPayload.length > maxPromptToolResultChars) {
                resultPayload.take(maxPromptToolResultChars) + "...(truncated)"
            } else {
                resultPayload
            }
            val promptToolResultBanner = if (isToolError) {
                "[TOOL ERROR — DATA UNAVAILABLE] Calling '$toolName' on '$appName' failed: $cappedPayload."
            } else {
                "[TOOL RESULT: $cappedPayload]"
            }

            val sysMsg = JSONObject().apply {
                put("user", "System")
                put("message", toolResultBanner)
                put("time", System.currentTimeMillis().toString())
            }

            // 2. Record tool result and add synthesis AI bubble on Dispatchers.Main (scoped to turnId)
            val synthesisBubbleViews = withContext(Dispatchers.Main) {
                if (state.overlayTurnSequence != synthTurnId || state.isDismissing) {
                    null
                } else {
                    state.sessionMessages.add(sysMsg)
                    bubbleRenderer.addAiThinkingBubble(translations.tr("assistant_thinking")).also { views ->
                        speechController.resetStreamingTtsForTurn(
                            turnId = synthTurnId,
                            bubbleViews = views,
                            enabled = submittedViaVoice && speechController.isSpeechAvailable
                        )
                    }
                }
            } ?: return@launch
            val synthesisBubble = synthesisBubbleViews.answerView

            // 3. Build natural language synthesis prompt
            val isShareLocale = themeAndPrefs.isShareLocaleEnabled()
            val synthesisUserBlock = buildString {
                append("User question: \"$userPrompt\"\n\n")
                append("Tool '$toolName' from '$appName' returned:\n")
                append("$promptToolResultBanner\n\n")

                if (isShareLocale) {
                    val appLang = translations.activeDict.optString("current_language", "en")
                    append("Respond in $appLang.\n")
                } else {
                    append("Respond in the same language as \"$userPrompt\".\n")
                }

                if (isToolError) {
                    append("Explain clearly in plain prose that live data could not be retrieved due to this error, without inventing results.")
                } else {
                    append("Summarize these results clearly in natural, conversational sentences to answer the user's question. Reply in plain prose only.")
                }
            }

            var synthText = ""
            var synthError: Throwable? = null
            var lastSynthFinishReason: String? = null
            var resolvedForAuthor: PaiosModelHelper.ResolvedModelClient? = null
            try {
                val temperatureValue = themeAndPrefs.resolveTemperatureSetting()
                val boundedPersona = PaiosModelHelper.trimSystemInstructionToWordLimit(personaSystemPrompt)
                if (themeAndPrefs.isLocalGgufBackendActive()) {
                    val ggufSynth = ggufStreamBridge.executeLocalGgufStreamAttempt(
                        systemBlock = boundedPersona.orEmpty(),
                        historyTurns = emptyList(),
                        userPrompt = synthesisUserBlock,
                        temperatureValue = temperatureValue,
                        turnId = synthTurnId,
                        aiBubbleView = synthesisBubble,
                        bubbleViews = synthesisBubbleViews,
                        enableThinking = false,
                        allowToolDetection = false
                    )
                    when (ggufSynth) {
                        is StreamAttemptResult.Completed -> synthText = ggufSynth.text
                        is StreamAttemptResult.Failed -> {
                            synthText = ggufSynth.partialText
                            synthError = ggufSynth.error
                        }
                    }
                } else {
                    val resolved = getOverlayResolvedClient()
                    resolvedForAuthor = resolved
                    val request = PaiosModelHelper.buildRequest(
                        prompt = synthesisUserBlock,
                        instructions = boundedPersona,
                        image = null,
                        maxTokens = null,
                        temperature = temperatureValue,
                        enableThinking = false,
                        useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
                        useThinkingCapability = false,
                        candidateCount = 1
                    )
                    PaiosModelHelper.inferenceMutex.withLock {
                        resolved.model.generateContentStream(request)
                            .onEach { chunk ->
                                val candidate = chunk.candidates.firstOrNull()
                                val piece = candidate?.text ?: ""
                                val chunkReason = PaiosModelHelper.normalizeFinishReason(candidate?.finishReason)
                                if (chunkReason != null) {
                                    lastSynthFinishReason = chunkReason
                                }
                                synthText += piece
                                val cleanPreview = PaiosModelHelper.stripControlToolTags(
                                    PaiosModelHelper.stripLeadingAssistantLabel(synthText)
                                )
                                if (cleanPreview.isNotBlank()) {
                                    val formatted = bubbleRenderer.formatMarkdownToSpannable(cleanPreview)
                                    withContext(Dispatchers.Main) {
                                        if (state.overlayTurnSequence != synthTurnId || state.isDismissing) return@withContext
                                        synthesisBubble.text = formatted
                                        speechController.feedOverlayStreamingTts(synthTurnId, synthesisBubbleViews, cleanPreview)
                                        onScrollToBottom()
                                    }
                                }
                            }
                            .catch { e ->
                                if (e is CancellationException) throw e
                                synthError = e
                            }
                            .collect {}
                    }

                    if (synthError != null &&
                        synthText.isBlank() &&
                        PaiosModelHelper.isPolicyCheckException(synthError!!) &&
                        boundedPersona != null
                    ) {
                        Log.w(TAG, "[POLICY FALLBACK RETRY] Tool synthesis retrying without persona instructions")
                        synthError = null
                        lastSynthFinishReason = null
                        val fallbackRequest = PaiosModelHelper.buildRequest(
                            prompt = synthesisUserBlock,
                            instructions = null,
                            image = null,
                            maxTokens = null,
                            temperature = temperatureValue,
                            enableThinking = false,
                            useNativeSystemInstruction = false,
                            useThinkingCapability = false,
                            candidateCount = 1
                        )
                        PaiosModelHelper.inferenceMutex.withLock {
                            resolved.model.generateContentStream(fallbackRequest)
                                .onEach { chunk ->
                                    val candidate = chunk.candidates.firstOrNull()
                                    val piece = candidate?.text ?: ""
                                    val chunkReason = PaiosModelHelper.normalizeFinishReason(candidate?.finishReason)
                                    if (chunkReason != null) {
                                        lastSynthFinishReason = chunkReason
                                    }
                                    synthText += piece
                                    if (synthText.isNotBlank()) {
                                        val snapshotSynth = synthText
                                        val formatted = bubbleRenderer.formatMarkdownToSpannable(snapshotSynth)
                                        withContext(Dispatchers.Main) {
                                            if (state.overlayTurnSequence != synthTurnId || state.isDismissing) return@withContext
                                            synthesisBubble.text = formatted
                                            speechController.feedOverlayStreamingTts(synthTurnId, synthesisBubbleViews, snapshotSynth)
                                            onScrollToBottom()
                                        }
                                    }
                                }
                                .catch { e ->
                                    if (e is CancellationException) throw e
                                    synthError = e
                                }
                                .collect {}
                        }
                    }

                    // Auto-continue tool synthesis on v3 / truncated outputs
                    var synthContinuationCount = 0
                    var synthNullReasonRetries = 0
                    var synthStopCutoffRetries = 0
                    var synthLastAddedNonWs = synthText.count { !it.isWhitespace() }
                    while (synthError == null &&
                        state.overlayTurnSequence == synthTurnId &&
                        !state.isDismissing &&
                        PaiosModelHelper.shouldContinuePartialResponse(
                            finishReason = lastSynthFinishReason,
                            partialText = synthText,
                            continuationCount = synthContinuationCount,
                            lastRoundAddedChars = synthLastAddedNonWs,
                            isNanoV4 = resolved.capabilities.isNanoV4,
                            nullReasonRetryCount = synthNullReasonRetries,
                            stopCutoffRetryCount = synthStopCutoffRetries
                        )
                    ) {
                        val normSynthReason = PaiosModelHelper.normalizeFinishReason(lastSynthFinishReason)
                            ?.uppercase(Locale.ROOT)
                        if (normSynthReason == null) {
                            synthNullReasonRetries++
                        } else if (normSynthReason == "0" || normSynthReason == "STOP") {
                            synthStopCutoffRetries++
                        }
                        synthContinuationCount++
                        Log.i(
                            TAG,
                            "[OVERLAY SYNTHESIS AUTO-CONTINUE #$synthContinuationCount] reason=$lastSynthFinishReason chars=${synthText.length}"
                        )
                        withContext(Dispatchers.Main) {
                            if (state.overlayTurnSequence == synthTurnId && !state.isDismissing) {
                                getProgressBar()?.visibility = View.VISIBLE
                            }
                        }
                        val contSpec = PaiosModelHelper.buildOverlayContinuationPrompt(
                            originalQuestion = synthesisUserBlock,
                            partialText = synthText,
                            personaAnchor = personaSystemPrompt,
                            languageCode = if (isShareLocale) translations.activeDict.optString("current_language", "en") else null,
                            maxQuestionChars = 1200
                        )
                        val contRequest = PaiosModelHelper.buildRequest(
                            prompt = contSpec.userPrompt,
                            instructions = contSpec.instructions,
                            image = null,
                            maxTokens = null,
                            temperature = temperatureValue,
                            enableThinking = false,
                            useNativeSystemInstruction = resolved.capabilities.isSystemPromptAvailable,
                            useThinkingCapability = false,
                            candidateCount = 1
                        )
                        var roundText = ""
                        var roundReason: String? = null
                        var roundError: Throwable? = null
                        PaiosModelHelper.inferenceMutex.withLock {
                            resolved.model.generateContentStream(contRequest)
                                .onEach { chunk ->
                                    val candidate = chunk.candidates.firstOrNull()
                                    val piece = candidate?.text ?: ""
                                    val chunkReason = PaiosModelHelper.normalizeFinishReason(candidate?.finishReason)
                                    if (chunkReason != null) {
                                        roundReason = chunkReason
                                    }
                                    roundText += piece
                                    val stitchedPreview = PaiosModelHelper.stitchOverlayContinuation(synthText, roundText)
                                    if (stitchedPreview.isNotBlank()) {
                                        val formatted = bubbleRenderer.formatMarkdownToSpannable(stitchedPreview)
                                        withContext(Dispatchers.Main) {
                                            if (state.overlayTurnSequence == synthTurnId && !state.isDismissing) {
                                                synthesisBubble.text = formatted
                                                speechController.feedOverlayStreamingTts(synthTurnId, synthesisBubbleViews, stitchedPreview)
                                                onScrollToBottom()
                                            }
                                        }
                                    }
                                }
                                .catch { e ->
                                    if (e is CancellationException) throw e
                                    roundError = e
                                }
                                .collect {}
                        }

                        val activeRoundError = roundError
                        if (activeRoundError != null) {
                            Log.w(TAG, "[OVERLAY SYNTHESIS AUTO-CONTINUE #$synthContinuationCount] failed: ${activeRoundError.message}")
                            if (roundText.isNotBlank()) {
                                synthText = PaiosModelHelper.stitchOverlayContinuation(synthText, roundText)
                            }
                            break
                        }
                        val prevNonWs = synthText.count { !it.isWhitespace() }
                        val stitched = PaiosModelHelper.stitchOverlayContinuation(synthText, roundText)
                        synthLastAddedNonWs = stitched.count { !it.isWhitespace() } - prevNonWs
                        synthText = stitched
                        lastSynthFinishReason = roundReason
                    }
                }

                val finalSynthErr = synthError
                if (finalSynthErr != null) {
                    Log.e(TAG, "[SYNTHESIS STREAM ERROR] ${finalSynthErr.message}", finalSynthErr)
                    withContext(Dispatchers.Main) {
                        if (state.overlayTurnSequence != synthTurnId || state.isDismissing) return@withContext
                        getProgressBar()?.visibility = View.GONE
                        val errMsg = if (PaiosModelHelper.isPolicyCheckException(finalSynthErr)) {
                            translations.resolvePolicyCheckFallbackMessage()
                        } else {
                            finalSynthErr.message?.takeIf { it.isNotBlank() } ?: translations.resolveEmptyResponseFallback()
                        }
                        val errText = if (synthText.isBlank()) errMsg else "$synthText\n\n*$errMsg*"
                        synthesisBubble.text = bubbleRenderer.formatMarkdownToSpannable(errText)
                    }
                } else {
                    val cleanSynthText = PaiosModelHelper.trimTrailingIncompleteSentence(
                        PaiosModelHelper.stripControlToolTags(
                            PaiosModelHelper.stripLeadingAssistantLabel(synthText)
                        )
                    )
                    withContext(Dispatchers.Main) {
                        if (state.overlayTurnSequence != synthTurnId || state.isDismissing) return@withContext
                        getProgressBar()?.visibility = View.GONE
                        if (cleanSynthText.isNotBlank()) {
                            if (cleanSynthText != synthText) {
                                synthesisBubble.text = bubbleRenderer.formatMarkdownToSpannable(cleanSynthText)
                            }
                            state.conversationHistoryPrompt += "\nUser: $userPrompt\nAssistant: $cleanSynthText\n"
                            state.sessionChatTurns.add("user" to userPrompt)
                            state.sessionChatTurns.add("assistant" to cleanSynthText)
                            state.lastResponseText = cleanSynthText
                            val aiMsg = JSONObject().apply {
                                put("user", "Gemini")
                                put("author", resolveOverlayAuthorLabel(resolvedForAuthor))
                                put("message", cleanSynthText)
                                put("time", System.currentTimeMillis().toString())
                            }
                            state.sessionMessages.add(aiMsg)
                            speechController.bindCompletedBubbleSpeech(
                                bubbleViews = synthesisBubbleViews,
                                responseText = cleanSynthText,
                                autoSpeak = submittedViaVoice && state.overlayTurnSequence == synthTurnId,
                                turnId = synthTurnId
                            )
                        } else {
                            val fallbackMsg = if (isToolError) {
                                translations.trWithFallback(
                                    "tool_fallback_partial_error",
                                    "Completed {tool}, but could not format the response."
                                ).replace("{tool}", toolName)
                            } else {
                                translations.resolveEmptyResponseFallback()
                            }
                            synthesisBubble.text = bubbleRenderer.formatMarkdownToSpannable(fallbackMsg)
                        }
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.e(TAG, "[SYNTHESIS INIT ERROR] ${e.message}", e)
                withContext(Dispatchers.Main) {
                    if (state.overlayTurnSequence != synthTurnId || state.isDismissing) return@withContext
                    getProgressBar()?.visibility = View.GONE
                    val errMsg = if (PaiosModelHelper.isPolicyCheckException(e)) {
                        translations.resolvePolicyCheckFallbackMessage()
                    } else {
                        e.message?.takeIf { it.isNotBlank() } ?: translations.resolveEmptyResponseFallback()
                    }
                    synthesisBubble.text = bubbleRenderer.formatMarkdownToSpannable(errMsg)
                }
            } finally {
                withContext(Dispatchers.Main + NonCancellable) {
                    assistContextStore.consumePendingScreenTurnIfNeeded(turnId)
                    onUpdateSendButtonUi(false)
                }
            }
        }
    }
}
