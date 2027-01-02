package page.puzzak.geminilocal.model

import org.json.JSONArray
import org.json.JSONObject

/**
 * Stateless lenient JSON repair, brace matching, sanitization, recursive-descent parsing, and
 * `Map`-to-[JSONObject] serialization for recovering malformed or truncated LLM tool-call JSON.
 */
object PaiosLenientJsonParser {
    private val EMPTY_OBJECT_FALLBACK_KEYS = setOf("args", "arguments", "parameters", "params")

    /** Attempts to close unclosed quotes, dangling colons/commas, and open braces/brackets in a truncated JSON object. */
    fun closeTruncatedJsonObject(raw: String): String? {
        if (!raw.startsWith("{")) return null
        val stack = ArrayList<Char>()
        var quote: Char? = null
        var escaped = false

        for (ch in raw) {
            if (escaped) {
                escaped = false
                continue
            }
            if (quote != null) {
                if (ch == '\\') {
                    escaped = true
                } else if (ch == quote) {
                    quote = null
                }
                continue
            }
            when (ch) {
                '"', '\'' -> quote = ch
                '{' -> stack.add('{')
                '[' -> stack.add('[')
                '}' -> {
                    if (stack.lastOrNull() == '{') {
                        stack.removeAt(stack.lastIndex)
                    } else {
                        return null
                    }
                }
                ']' -> {
                    if (stack.lastOrNull() == '[') {
                        stack.removeAt(stack.lastIndex)
                    } else {
                        return null
                    }
                }
            }
        }
        if (stack.isEmpty()) return raw

        val sb = StringBuilder(raw.length + stack.size + 4)
        sb.append(raw)
        if (escaped && sb.isNotEmpty() && sb[sb.length - 1] == '\\') {
            sb.setLength(sb.length - 1)
        }
        if (quote != null) {
            sb.append(quote)
        }

        while (sb.isNotEmpty() && sb[sb.length - 1].isWhitespace()) {
            sb.setLength(sb.length - 1)
        }
        while (sb.isNotEmpty()) {
            val last = sb[sb.length - 1]
            if (last == ',') {
                sb.setLength(sb.length - 1)
                while (sb.isNotEmpty() && sb[sb.length - 1].isWhitespace()) {
                    sb.setLength(sb.length - 1)
                }
                continue
            }
            if (last == ':') {
                val prefixBeforeColon = sb.substring(0, sb.length - 1).trimEnd()
                val endsWithEmptyObjKey = EMPTY_OBJECT_FALLBACK_KEYS.any { key ->
                    prefixBeforeColon.endsWith("\"$key\"") || prefixBeforeColon.endsWith("'$key'")
                }
                if (endsWithEmptyObjKey) {
                    sb.append("{}")
                } else {
                    sb.setLength(sb.length - 1)
                    while (sb.isNotEmpty() && sb[sb.length - 1].isWhitespace()) {
                        sb.setLength(sb.length - 1)
                    }
                }
                break
            }
            break
        }

        for (idx in stack.lastIndex downTo 0) {
            sb.append(if (stack[idx] == '[') ']' else '}')
        }
        return sb.toString()
    }

    fun parseObjectRoot(input: String): Map<String, Any?>? =
        runCatching { SimpleJsonParser(input).parseObjectRoot() }.getOrNull()

    /** Parses a JSON-like object string, progressively retrying with unquoted-key and single-quote sanitization. */
    fun parseJsonLikeObject(candidate: String): Map<String, Any?>? {
        val attempts = listOf(
            candidate,
            sanitizeJsonLikeString(candidate, convertSingleQuotes = false),
            sanitizeJsonLikeString(candidate, convertSingleQuotes = true)
        )
        for (attempt in attempts) {
            val parsedMap = parseObjectRoot(attempt)
            if (parsedMap != null) return parsedMap
        }
        return null
    }

    /** Finds the index of the closing `}` matching the `{` at [start], ignoring braces inside quoted strings. */
    fun findMatchingBrace(source: String, start: Int): Int {
        var depth = 0
        var quote: Char? = null
        var escaped = false
        for (i in start until source.length) {
            val ch = source[i]
            if (escaped) {
                escaped = false
                continue
            }
            if (quote != null) {
                if (ch == '\\') {
                    escaped = true
                } else if (ch == quote) {
                    quote = null
                }
                continue
            }
            when (ch) {
                '"', '\'' -> quote = ch
                '{' -> depth++
                '}' -> {
                    depth--
                    if (depth == 0) return i
                }
            }
        }
        return -1
    }

    /** Normalizes LLM-produced JSON-like text (unquoted keys, raw newlines, missing values, trailing commas, dangling keys). */
    fun sanitizeJsonLikeString(raw: String, convertSingleQuotes: Boolean = false): String {
        val normalizedEscapes = raw.replace("\\_", "_")
        val quotedKeys = quoteUnquotedObjectKeys(normalizedEscapes)
        val escaped = escapeControlCharsAndQuotes(quotedKeys, convertSingleQuotes)
        val withValues = repairMissingPropertyValues(escaped)
        val withoutTrailingCommas = stripTrailingCommasOutsideStrings(withValues)
        return stripDanglingObjectKeys(withoutTrailingCommas)
    }

    /** Wraps bare identifier object keys (e.g. `{tool: "x"}`) in double quotes without touching string literals. */
    private fun quoteUnquotedObjectKeys(raw: String): String {
        val out = StringBuilder(raw.length + 16)
        val containerStack = ArrayList<Char>()
        var quote: Char? = null
        var escaped = false
        var expectingKey = false
        var i = 0

        while (i < raw.length) {
            val ch = raw[i]
            if (quote != null) {
                out.append(ch)
                if (escaped) {
                    escaped = false
                } else if (ch == '\\') {
                    escaped = true
                } else if (ch == quote) {
                    quote = null
                    expectingKey = false
                }
                i++
                continue
            }
            if (ch == '"' || ch == '\'') {
                quote = ch
                out.append(ch)
                i++
                continue
            }
            if (ch == '{') {
                containerStack.add('{')
                expectingKey = true
                out.append(ch)
                i++
                continue
            }
            if (ch == '[') {
                containerStack.add('[')
                expectingKey = false
                out.append(ch)
                i++
                continue
            }
            if (ch == '}' || ch == ']') {
                if (containerStack.isNotEmpty()) {
                    containerStack.removeAt(containerStack.lastIndex)
                }
                expectingKey = false
                out.append(ch)
                i++
                continue
            }
            if (ch == ',') {
                expectingKey = containerStack.lastOrNull() == '{'
                out.append(ch)
                i++
                continue
            }
            if (expectingKey && (ch.isLetter() || ch == '_')) {
                var j = i + 1
                while (j < raw.length && (raw[j].isLetterOrDigit() || raw[j] == '_')) {
                    j++
                }
                var k = j
                while (k < raw.length && raw[k].isWhitespace()) {
                    k++
                }
                if (k < raw.length && raw[k] == ':') {
                    out.append('"').append(raw, i, j).append('"')
                    expectingKey = false
                    i = j
                    continue
                }
            }
            if (!ch.isWhitespace()) {
                expectingKey = false
            }
            out.append(ch)
            i++
        }
        return out.toString()
    }

    /** Escapes literal newlines/tabs inside strings and optionally converts single-quoted strings to double quotes. */
    private fun escapeControlCharsAndQuotes(raw: String, convertSingleQuotes: Boolean): String {
        val out = StringBuilder(raw.length)
        var quote: Char? = null
        var i = 0
        while (i < raw.length) {
            val ch = raw[i]
            if (quote != null) {
                if (ch == '\\' && i + 1 < raw.length) {
                    val next = raw[i + 1]
                    if (convertSingleQuotes && quote == '\'' && next == '\'') {
                        out.append('\'')
                        i += 2
                        continue
                    }
                    out.append(ch).append(next)
                    i += 2
                    continue
                }
                if (ch == '\r') {
                    if (i + 1 < raw.length && raw[i + 1] == '\n') {
                        i++
                    }
                    out.append("\\n")
                    i++
                    continue
                }
                if (ch == '\n') {
                    out.append("\\n")
                    i++
                    continue
                }
                if (ch == '\t') {
                    out.append("\\t")
                    i++
                    continue
                }
                if (ch == quote) {
                    if (quote == '\'' && convertSingleQuotes && i + 1 < raw.length) {
                        val next = raw[i + 1]
                        if (next.isLetterOrDigit() || next == ' ') {
                            out.append('\'')
                            i++
                            continue
                        }
                    }
                    out.append(if (convertSingleQuotes) '"' else ch)
                    quote = null
                    i++
                    continue
                }
                if (convertSingleQuotes && quote == '\'' && ch == '"') {
                    out.append("\\\"")
                    i++
                    continue
                }
                out.append(ch)
                i++
                continue
            }
            if (ch == '"' || (convertSingleQuotes && ch == '\'')) {
                quote = ch
                out.append(if (convertSingleQuotes) '"' else ch)
                i++
                continue
            }
            out.append(ch)
            i++
        }
        return out.toString()
    }

    /** Inserts `{}` (for args keys) or `null` when a colon is immediately followed by `,`, `}`, or `]`. */
    private fun repairMissingPropertyValues(input: String): String {
        val out = StringBuilder(input.length)
        var quote: Char? = null
        var escaped = false
        var currentStringStart = -1
        var lastKey: String? = null

        for (i in input.indices) {
            val ch = input[i]
            if (quote != null) {
                out.append(ch)
                if (escaped) {
                    escaped = false
                } else if (ch == '\\') {
                    escaped = true
                } else if (ch == quote) {
                    if (currentStringStart >= 0) {
                        lastKey = input.substring(currentStringStart + 1, i)
                        currentStringStart = -1
                    }
                    quote = null
                }
                continue
            }
            if (ch == '"' || ch == '\'') {
                quote = ch
                currentStringStart = i
                out.append(ch)
                continue
            }
            if (ch == ':') {
                out.append(ch)
                var j = i + 1
                while (j < input.length && input[j].isWhitespace()) {
                    j++
                }
                if (j < input.length && (input[j] == ',' || input[j] == '}' || input[j] == ']')) {
                    val fallback = if (lastKey != null && EMPTY_OBJECT_FALLBACK_KEYS.contains(lastKey)) {
                        "{}"
                    } else {
                        "null"
                    }
                    out.append(fallback)
                }
                lastKey = null
                continue
            }
            if (!ch.isWhitespace()) {
                lastKey = null
            }
            out.append(ch)
        }
        return out.toString()
    }

    /** Removes commas that immediately precede a closing `}` or `]` outside string literals. */
    private fun stripTrailingCommasOutsideStrings(input: String): String {
        val out = StringBuilder(input.length)
        var quote: Char? = null
        var escaped = false

        for (i in input.indices) {
            val ch = input[i]
            if (quote != null) {
                out.append(ch)
                if (escaped) {
                    escaped = false
                } else if (ch == '\\') {
                    escaped = true
                } else if (ch == quote) {
                    quote = null
                }
                continue
            }
            if (ch == '"' || ch == '\'') {
                quote = ch
                out.append(ch)
                continue
            }
            if (ch == ',') {
                var j = i + 1
                while (j < input.length && input[j].isWhitespace()) {
                    j++
                }
                if (j < input.length && (input[j] == '}' || input[j] == ']')) {
                    continue
                }
            }
            out.append(ch)
        }
        return out.toString()
    }

    /** Drops trailing key-only entries (e.g. `{"tool":"x", "args"}`) that lack a colon and value before `}`. */
    private fun stripDanglingObjectKeys(input: String): String {
        val out = StringBuilder(input.length)
        val containerStack = ArrayList<Char>()
        var lastSignificant = '\u0000'
        var quote: Char? = null
        var escaped = false
        var i = 0

        while (i < input.length) {
            val ch = input[i]
            if (quote != null) {
                out.append(ch)
                if (escaped) {
                    escaped = false
                } else if (ch == '\\') {
                    escaped = true
                } else if (ch == quote) {
                    quote = null
                    lastSignificant = 's'
                }
                i++
                continue
            }

            if (ch == ',') {
                if (containerStack.lastOrNull() == '{') {
                    val afterDangling = findDanglingObjectKeyEnd(input, i + 1)
                    if (afterDangling != null) {
                        i = afterDangling
                        continue
                    }
                }
                lastSignificant = ','
                out.append(ch)
                i++
                continue
            }

            if (ch == '"' || ch == '\'') {
                if (containerStack.lastOrNull() == '{' && lastSignificant == '{') {
                    val afterDangling = findDanglingObjectKeyEnd(input, i)
                    if (afterDangling != null) {
                        i = afterDangling
                        continue
                    }
                }
                quote = ch
                out.append(ch)
                i++
                continue
            }

            if (ch == '{' || ch == '[') {
                containerStack.add(ch)
                lastSignificant = ch
                out.append(ch)
                i++
                continue
            }

            if (ch == '}' || ch == ']') {
                if (containerStack.isNotEmpty()) {
                    containerStack.removeAt(containerStack.lastIndex)
                }
                lastSignificant = ch
                out.append(ch)
                i++
                continue
            }

            if (!ch.isWhitespace()) {
                lastSignificant = ch
            }
            out.append(ch)
            i++
        }
        return out.toString()
    }

    private fun findDanglingObjectKeyEnd(input: String, startIndex: Int): Int? {
        var j = startIndex
        while (j < input.length && input[j].isWhitespace()) {
            j++
        }
        if (j >= input.length) return null
        val quote = input[j]
        if (quote != '"' && quote != '\'') return null

        j++
        var escaped = false
        while (j < input.length) {
            val ch = input[j]
            if (escaped) {
                escaped = false
            } else if (ch == '\\') {
                escaped = true
            } else if (ch == quote) {
                break
            }
            j++
        }
        if (j >= input.length || input[j] != quote) return null

        j++
        while (j < input.length && input[j].isWhitespace()) {
            j++
        }
        return if (j < input.length && input[j] == '}') j else null
    }

    private fun toJsonValue(value: Any?): Any = when (value) {
        null -> JSONObject.NULL
        is Map<*, *> -> {
            val obj = JSONObject()
            for ((k, v) in value) {
                if (k != null) {
                    obj.put(k.toString(), toJsonValue(v))
                }
            }
            obj
        }
        is List<*> -> {
            val arr = JSONArray()
            for (item in value) {
                arr.put(toJsonValue(item))
            }
            arr
        }
        else -> value
    }

    /** Recursively converts a Kotlin `Map<String, Any?>` (with nested maps/lists) into an Android [JSONObject]. */
    fun mapToJsonObject(map: Map<String, Any?>): JSONObject {
        val obj = JSONObject()
        for ((k, v) in map) {
            obj.put(k, toJsonValue(v))
        }
        return obj
    }

    /** Minimal strict RFC-8259 recursive-descent JSON parser returning Kotlin `Map`/`List` primitives without `org.json` quirks. */
    private class SimpleJsonParser(private val input: String) {
        private var pos = 0

        fun parseObjectRoot(): Map<String, Any?>? {
            skipWhitespace()
            if (pos >= input.length || input[pos] != '{') return null
            val obj = parseObject() ?: return null
            skipWhitespace()
            if (pos != input.length) return null
            return obj
        }

        private fun parseValue(): Any? {
            skipWhitespace()
            if (pos >= input.length) throw IllegalArgumentException("Unexpected end of JSON")
            return when (val ch = input[pos]) {
                '{' -> parseObject() ?: throw IllegalArgumentException("Invalid object")
                '[' -> parseArray()
                '"' -> parseString()
                't' -> parseLiteral("true", true)
                'f' -> parseLiteral("false", false)
                'n' -> parseLiteral("null", null)
                '-', in '0'..'9' -> parseNumber()
                else -> throw IllegalArgumentException("Unexpected char '$ch' at $pos")
            }
        }

        private fun parseObject(): Map<String, Any?>? {
            if (pos >= input.length || input[pos] != '{') return null
            pos++
            skipWhitespace()
            val result = LinkedHashMap<String, Any?>()
            if (pos < input.length && input[pos] == '}') {
                pos++
                return result
            }
            while (true) {
                skipWhitespace()
                if (pos >= input.length || input[pos] != '"') {
                    throw IllegalArgumentException("Expected object key at $pos")
                }
                val key = parseString()
                skipWhitespace()
                if (pos >= input.length || input[pos] != ':') {
                    throw IllegalArgumentException("Expected ':' after key at $pos")
                }
                pos++
                val value = parseValue()
                result[key] = value
                skipWhitespace()
                if (pos >= input.length) throw IllegalArgumentException("Unterminated object")
                when (input[pos]) {
                    ',' -> pos++
                    '}' -> {
                        pos++
                        return result
                    }
                    else -> throw IllegalArgumentException("Expected ',' or '}' at $pos")
                }
            }
        }

        private fun parseArray(): List<Any?> {
            pos++
            skipWhitespace()
            val result = ArrayList<Any?>()
            if (pos < input.length && input[pos] == ']') {
                pos++
                return result
            }
            while (true) {
                result.add(parseValue())
                skipWhitespace()
                if (pos >= input.length) throw IllegalArgumentException("Unterminated array")
                when (input[pos]) {
                    ',' -> pos++
                    ']' -> {
                        pos++
                        return result
                    }
                    else -> throw IllegalArgumentException("Expected ',' or ']' at $pos")
                }
            }
        }

        private fun parseString(): String {
            pos++
            val sb = StringBuilder()
            while (pos < input.length) {
                val ch = input[pos++]
                if (ch == '"') return sb.toString()
                if (ch == '\\') {
                    if (pos >= input.length) throw IllegalArgumentException("Unterminated escape")
                    when (val esc = input[pos++]) {
                        '"' -> sb.append('"')
                        '\\' -> sb.append('\\')
                        '/' -> sb.append('/')
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'n' -> sb.append('\n')
                        'r' -> sb.append('\r')
                        't' -> sb.append('\t')
                        'u' -> {
                            if (pos + 4 > input.length) throw IllegalArgumentException("Invalid unicode escape")
                            val hex = input.substring(pos, pos + 4)
                            sb.append(hex.toInt(16).toChar())
                            pos += 4
                        }
                        else -> sb.append(esc)
                    }
                } else {
                    if (ch.code < 0x20) throw IllegalArgumentException("Unescaped control char in string")
                    sb.append(ch)
                }
            }
            throw IllegalArgumentException("Unterminated string")
        }

        private fun parseLiteral(literal: String, value: Any?): Any? {
            if (!input.startsWith(literal, pos)) {
                throw IllegalArgumentException("Expected '$literal' at $pos")
            }
            pos += literal.length
            return value
        }

        private fun parseNumber(): Number {
            val start = pos
            if (input[pos] == '-') pos++
            if (pos >= input.length || !input[pos].isDigit()) {
                throw IllegalArgumentException("Invalid number at $start")
            }
            if (input[pos] == '0') {
                pos++
            } else {
                while (pos < input.length && input[pos].isDigit()) pos++
            }
            var isFloat = false
            if (pos < input.length && input[pos] == '.') {
                isFloat = true
                pos++
                if (pos >= input.length || !input[pos].isDigit()) {
                    throw IllegalArgumentException("Invalid fraction at $pos")
                }
                while (pos < input.length && input[pos].isDigit()) pos++
            }
            if (pos < input.length && (input[pos] == 'e' || input[pos] == 'E')) {
                isFloat = true
                pos++
                if (pos < input.length && (input[pos] == '+' || input[pos] == '-')) pos++
                if (pos >= input.length || !input[pos].isDigit()) {
                    throw IllegalArgumentException("Invalid exponent at $pos")
                }
                while (pos < input.length && input[pos].isDigit()) pos++
            }
            val raw = input.substring(start, pos)
            return if (isFloat) {
                raw.toDouble()
            } else {
                raw.toLongOrNull()?.let { l ->
                    if (l in Int.MIN_VALUE..Int.MAX_VALUE) l.toInt() else l
                } ?: raw.toDouble()
            }
        }

        private fun skipWhitespace() {
            while (pos < input.length && input[pos].isWhitespace()) {
                pos++
            }
        }
    }
}
