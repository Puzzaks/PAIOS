package page.puzzak.geminilocal.model

import com.google.mlkit.genai.common.FunctionArgValue
import com.google.mlkit.genai.common.FunctionCall
import java.util.Locale
import org.json.JSONArray
import org.json.JSONObject
import page.puzzak.geminilocal.PaiosModelHelper

typealias ParsedToolCall = PaiosModelHelper.ParsedToolCall

/**
 * Stateless extractor and validator for LLM tool calls emitted as JSON objects, fenced JSON
 * blocks, `<ctrl..>call:...` control tags, or native ML Kit [FunctionCall] payloads.
 */
object PaiosToolCallExtractor {
    private val MARKDOWN_JSON_BLOCK_REGEX = Regex("""```(?:json)?\s*([\s\S]*?)\s*(?:```|$)""", RegexOption.IGNORE_CASE)
    private val JSON_FENCE_OPEN_BRACE_REGEX = Regex("""```json\s*\{""", RegexOption.IGNORE_CASE)
    private val TOOL_DRAFT_HINT_REGEX = Regex(
        """(?:["']action["']\s*:\s*["']tool(?:\\?_)?call["']|["'](?:tool|method|function|tool_calls)["']\s*:|\{\s*["'](?:action|tool|method|function|tool_calls)["'])""",
        RegexOption.IGNORE_CASE
    )
    private val NAME_DRAFT_KEY_REGEX = Regex("""["']name["']\s*:""", RegexOption.IGNORE_CASE)
    private val TOOL_ARGS_OR_APP_HINT_REGEX = Regex(
        """["'](?:args|arguments|parameters|params|app)["']\s*:|["']name["']\s*:\s*["']?[a-z][a-z0-9]*(?:_[a-z0-9]+)+""",
        RegexOption.IGNORE_CASE
    )
    private val CONTROL_TOOL_CALL_OPEN_REGEX = Regex(
        """<ctrl\d+>call:([a-zA-Z0-9_.:-]+)\s*\{"""
    )
    private val CONTROL_TOOL_STRIP_FULL_REGEX = Regex(
        """<ctrl\d+>call:[a-zA-Z0-9_.:-]+\s*\{[\s\S]*?\}(?:<ctrl\d+>)?"""
    )
    private val CONTROL_TOOL_STRIP_TAIL_REGEX = Regex("""<ctrl\d+>call:[\s\S]*$""")
    private val CONTROL_TAG_REGEX = Regex("""<ctrl\d+>""")
    private val CLOSED_TOOL_VALUE_REGEX = Regex(
        """["'](?:tool|name|method)["']\s*:\s*["'][^"']+["']""",
        RegexOption.IGNORE_CASE
    )
    private val REQUIRED_TOOL_ARGS = mapOf(
        "wikipedia_summary" to listOf("query"),
        "wikipedia_details" to listOf("query", "question"),
        "duckduckgo_search" to listOf("query"),
        "query_aicore_documentation" to listOf("query"),
        "weather_forecast" to listOf("location")
    )

    private fun functionArgValueToJson(value: FunctionArgValue): Any = when (value) {
        is FunctionArgValue.StringValue -> value.value
        is FunctionArgValue.IntValue -> value.value
        is FunctionArgValue.LongValue -> value.value
        is FunctionArgValue.DoubleValue -> value.value
        is FunctionArgValue.BoolValue -> value.value
        is FunctionArgValue.ListValue -> JSONArray().apply {
            for (item in value.values) {
                put(functionArgValueToJson(item))
            }
        }
        is FunctionArgValue.MapValue -> JSONObject().apply {
            for ((k, v) in value.map) {
                put(k, functionArgValueToJson(v))
            }
        }
    }

    /** Converts a native ML Kit [FunctionCall] into the normalized `{"tool": ..., "args": {...}}` JSON format. */
    fun functionCallToJsonObject(functionCall: FunctionCall): JSONObject {
        val argsObj = JSONObject()
        for ((k, v) in functionCall.arguments) {
            argsObj.put(k, functionArgValueToJson(v))
        }
        return JSONObject().apply {
            put("tool", functionCall.name)
            put("args", argsObj)
        }
    }

    /** Strips `<ctrl..>call:...` tool invocations and stray `<ctrl..>` tags from thought or prose text. */
    fun stripControlToolTags(text: String): String {
        if (text.isEmpty() || !text.contains("<ctrl", ignoreCase = true)) return text
        var cleaned = text.replace(CONTROL_TOOL_STRIP_FULL_REGEX, "")
        cleaned = cleaned.replace(CONTROL_TOOL_STRIP_TAIL_REGEX, "")
        cleaned = cleaned.replace(CONTROL_TAG_REGEX, "")
        return cleaned.trim()
    }

    /** Returns true if [text] contains an unclosed JSON/control tool-call draft that has not yet parsed completely. */
    fun looksLikeIncompleteToolCall(text: String): Boolean {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return false
        if (extractToolCallJson(trimmed, allowTruncatedRepair = false) != null) return false

        if (CONTROL_TOOL_CALL_OPEN_REGEX.containsMatchIn(trimmed)) {
            return true
        }

        for (match in JSON_FENCE_OPEN_BRACE_REGEX.findAll(text)) {
            val braceStart = text.indexOf('{', match.range.first)
            if (braceStart != -1 &&
                PaiosLenientJsonParser.findMatchingBrace(text, braceStart) == -1 &&
                TOOL_DRAFT_HINT_REGEX.containsMatchIn(text.substring(braceStart))
            ) {
                return true
            }
        }
        if (trimmed.startsWith("```json", ignoreCase = true) && !trimmed.contains("```", ignoreCase = false).let {
                trimmed.indexOf("```", startIndex = 3) != -1
            } && !trimmed.contains('{')
        ) {
            return true
        }

        val firstNonWs = text.indexOfFirst { !it.isWhitespace() }
        var i = 0
        while (i < text.length) {
            if (text[i] != '{') {
                i++
                continue
            }
            val end = PaiosLenientJsonParser.findMatchingBrace(text, i)
            if (end != -1) {
                i = end + 1
                continue
            }
            val tail = text.substring(i)
            if (i == firstNonWs && tail.trim() == "{") {
                return true
            }
            if (TOOL_DRAFT_HINT_REGEX.containsMatchIn(tail)) {
                return true
            }
            if (NAME_DRAFT_KEY_REGEX.containsMatchIn(tail) &&
                TOOL_ARGS_OR_APP_HINT_REGEX.containsMatchIn(tail)
            ) {
                return true
            }
            i++
        }
        return false
    }

    /** Extracts the first valid tool call from markdown JSON blocks, balanced objects, control tags, or optional truncated-JSON repair. */
    fun extractToolCallJson(text: String, allowTruncatedRepair: Boolean = true): ParsedToolCall? {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return null

        for (match in MARKDOWN_JSON_BLOCK_REGEX.findAll(trimmed)) {
            val block = match.groupValues[1].trim()
            val parsed = scanBalancedToolObjects(block)
            if (parsed != null) return parsed
        }
        val balanced = scanBalancedToolObjects(trimmed)
        if (balanced != null) return balanced

        val controlCall = parseControlToolCalls(trimmed, allowTruncatedRepair)
        if (controlCall != null) return controlCall

        if (allowTruncatedRepair) {
            return repairTruncatedToolJson(trimmed)
        }
        return null
    }

    /** Parses `<ctrl..>call:[app:]tool{...}` invocations, optionally repairing truncated argument objects when required args are present. */
    private fun parseControlToolCalls(source: String, allowTruncatedRepair: Boolean): ParsedToolCall? {
        if (!source.contains("<ctrl", ignoreCase = true)) return null
        for (match in CONTROL_TOOL_CALL_OPEN_REGEX.findAll(source)) {
            val rawTarget = match.groupValues[1].trim()
            if (rawTarget.isEmpty()) continue
            val braceStart = match.range.last
            val braceEnd = PaiosLenientJsonParser.findMatchingBrace(source, braceStart)
            val isRepaired: Boolean
            val candidateArgs = if (braceEnd != -1) {
                isRepaired = false
                source.substring(braceStart, braceEnd + 1)
            } else if (allowTruncatedRepair) {
                isRepaired = true
                val rawTail = source.substring(braceStart)
                val nextCtrl = CONTROL_TAG_REGEX.find(rawTail)?.range?.first ?: rawTail.length
                PaiosLenientJsonParser.closeTruncatedJsonObject(rawTail.substring(0, nextCtrl)) ?: continue
            } else {
                continue
            }

            val argsMap = PaiosLenientJsonParser.parseJsonLikeObject(candidateArgs) ?: continue
            val (resolvedApp, resolvedTool) = if (rawTarget.contains(':')) {
                val parts = rawTarget.split(':', limit = 2)
                parts[0].trim().ifEmpty { "paios" } to parts[1].trim()
            } else {
                "paios" to rawTarget
            }
            if (resolvedTool.isEmpty()) continue

            val rawMap = LinkedHashMap<String, Any?>().apply {
                put("tool", resolvedTool)
                put("app", resolvedApp)
                put("args", argsMap)
            }
            val parsed = normalizeToolCall(rawMap)
            if (!isRepaired || hasSatisfiedRequiredArgs(parsed)) {
                return parsed
            }
        }
        return null
    }

    /** Scans for an unclosed tool-call JSON object and attempts to close and parse it if required arguments are satisfied. */
    fun repairTruncatedToolJson(text: String): ParsedToolCall? {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return null

        for (match in MARKDOWN_JSON_BLOCK_REGEX.findAll(trimmed)) {
            val block = match.groupValues[1].trim()
            val repaired = scanAndRepairTruncatedToolObjects(block)
            if (repaired != null) return repaired
        }
        return scanAndRepairTruncatedToolObjects(trimmed)
    }

    private fun scanAndRepairTruncatedToolObjects(source: String): ParsedToolCall? {
        var i = 0
        while (i < source.length) {
            if (source[i] != '{') {
                i++
                continue
            }
            val end = PaiosLenientJsonParser.findMatchingBrace(source, i)
            if (end != -1) {
                i = end + 1
                continue
            }
            val tail = source.substring(i)
            if (CLOSED_TOOL_VALUE_REGEX.containsMatchIn(tail)) {
                val closedJson = PaiosLenientJsonParser.closeTruncatedJsonObject(tail)
                if (closedJson != null) {
                    val parsed = tryParseToolObject(closedJson)
                    if (parsed != null && hasSatisfiedRequiredArgs(parsed)) {
                        return parsed
                    }
                }
            }
            i++
        }
        return null
    }

    private fun hasSatisfiedRequiredArgs(parsed: ParsedToolCall): Boolean {
        val toolKey = parsed.tool.trim().lowercase(Locale.ROOT)
        if (toolKey.isEmpty()) return false
        val required = REQUIRED_TOOL_ARGS[toolKey] ?: return true
        return required.all { reqKey ->
            val value = parsed.args[reqKey] ?: return@all false
            when (value) {
                is String -> value.trim().isNotEmpty()
                else -> true
            }
        }
    }

    /** Scans [source] for balanced `{...}` objects and returns the first one recognized as a valid tool call. */
    fun scanBalancedToolObjects(source: String): ParsedToolCall? {
        var i = 0
        while (i < source.length) {
            if (source[i] != '{') {
                i++
                continue
            }
            val end = PaiosLenientJsonParser.findMatchingBrace(source, i)
            if (end == -1) {
                i++
                continue
            }
            val candidate = source.substring(i, end + 1)
            val parsed = tryParseToolObject(candidate)
            if (parsed != null) return parsed
            i = end + 1
        }
        return null
    }

    /** Parses a single candidate JSON string (with sanitization fallbacks) and returns a normalized tool call if matched. */
    fun tryParseToolObject(candidate: String): ParsedToolCall? {
        val attempts = listOf(
            candidate,
            PaiosLenientJsonParser.sanitizeJsonLikeString(candidate, convertSingleQuotes = false),
            PaiosLenientJsonParser.sanitizeJsonLikeString(candidate, convertSingleQuotes = true)
        )
        for (attempt in attempts) {
            val parsedMap = PaiosLenientJsonParser.parseObjectRoot(attempt)
                ?: continue
            if (isToolCallObject(parsedMap)) {
                return normalizeToolCall(parsedMap)
            }
        }
        return null
    }

    /** Returns true if a parsed JSON object carries recognizable tool-call keys (`action`, `tool`, `method`, or `name` + args). */
    fun isToolCallObject(obj: Map<String, Any?>): Boolean {
        val action = (obj["action"] as? String)?.trim()?.lowercase(Locale.ROOT)
        if (action == "tool_call" || action == "tool\\_call") return true

        val tool = (obj["tool"] as? String)?.trim()
        if (!tool.isNullOrEmpty()) return true

        val hasContainerOrMeta = obj.containsKey("args") ||
            obj.containsKey("arguments") ||
            obj.containsKey("parameters") ||
            obj.containsKey("params") ||
            obj.containsKey("app")

        val method = (obj["method"] as? String)?.trim()
        if (!method.isNullOrEmpty() && (hasContainerOrMeta || obj.containsKey("description"))) {
            return true
        }

        val name = (obj["name"] as? String)?.trim()
        if (!name.isNullOrEmpty() && hasContainerOrMeta) {
            return true
        }

        return false
    }

    /** Normalizes alias keys (`tool`/`name`/`method`, `args`/`arguments`/`parameters`/`params`) into a [ParsedToolCall]. */
    private fun normalizeToolCall(rawMap: Map<String, Any?>): ParsedToolCall {
        val normalized = LinkedHashMap(rawMap)
        val resolvedTool = listOf("tool", "name", "method")
            .firstNotNullOfOrNull { key ->
                (normalized[key] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            } ?: ""
        if (resolvedTool.isNotEmpty() &&
            (normalized["tool"] as? String)?.trim().isNullOrEmpty()
        ) {
            normalized["tool"] = resolvedTool
        }

        val resolvedApp = (normalized["app"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: "paios"
        val resolvedDesc = (normalized["description"] as? String)?.trim() ?: ""

        @Suppress("UNCHECKED_CAST")
        val resolvedArgs: Map<String, Any?> = listOf("args", "arguments", "parameters", "params")
            .firstNotNullOfOrNull { key ->
                normalized[key] as? Map<String, Any?>
            } ?: emptyMap()

        if (normalized["args"] !is Map<*, *> &&
            listOf("arguments", "parameters", "params").any { normalized[it] is Map<*, *> }
        ) {
            normalized["args"] = resolvedArgs
        }

        return ParsedToolCall(
            tool = resolvedTool,
            app = resolvedApp,
            description = resolvedDesc,
            args = resolvedArgs,
            raw = normalized
        )
    }
}
