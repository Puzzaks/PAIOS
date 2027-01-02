package page.puzzak.geminilocal.model

import com.google.mlkit.genai.common.GenAiException

/**
 * AICore / MLKit GenAI exception classification, retry delay extraction,
 * context-overflow detection, and policy-check detection.
 */
object PaiosErrorClassifier {
    private val BUSY_ERROR_CODE_REGEX = Regex(
        """(?:\[\s*|\b)(?:Error(?:\s*code)?|ErrorCode|code)\s*[:=]?\s*(?<![-\d])9\b""",
        RegexOption.IGNORE_CASE
    )
    private val POLICY_ERROR_CODE_REGEX = Regex(
        """(?:\[\s*|\b)(?:ErrorCode|Error)\s*[:=]?\s*4\b""",
        RegexOption.IGNORE_CASE
    )

    fun isBusyException(e: Throwable): Boolean {
        var current: Throwable? = e
        while (current != null) {
            if (current is GenAiException) {
                if (current.errorCode == GenAiException.ErrorCode.BUSY) {
                    return true
                }
                if (current.errorCode == GenAiException.ErrorCode.AICORE_INCOMPATIBLE) {
                    return false
                }
            }
            val message = current.message ?: ""
            if (!message.contains("-101") &&
                !message.contains("AICORE_INCOMPATIBLE", ignoreCase = true) &&
                (message.contains("BUSY", ignoreCase = true) ||
                    BUSY_ERROR_CODE_REGEX.containsMatchIn(message))
            ) {
                return true
            }
            current = current.cause
        }
        return false
    }

    fun extractRetryDelayMs(e: Throwable): Long? {
        var current: Throwable? = e
        while (current != null) {
            if (current is GenAiException) {
                val retryDelay: java.time.Duration? = current.retryDelay
                val millis = retryDelay?.toMillis()
                if (millis != null && millis > 0L) {
                    return millis
                }
            }
            current = current.cause
        }
        return null
    }

    fun extractGenAiErrorDetails(e: Throwable): Map<String, Any?> {
        var genAiEx: GenAiException? = null
        var isContextOverflow = false
        var current: Throwable? = e
        while (current != null) {
            if (current is GenAiException) {
                if (genAiEx == null) genAiEx = current
                if (current.errorCode == GenAiException.ErrorCode.REQUEST_TOO_LARGE ||
                    current.errorCode == GenAiException.ErrorCode.MAX_TURNS_EXCEEDED
                ) {
                    isContextOverflow = true
                }
            }
            val msg = current.message ?: ""
            if (msg.contains("too large", ignoreCase = true) ||
                msg.contains("context", ignoreCase = true) ||
                msg.contains("REQUEST_TOO_LARGE", ignoreCase = true) ||
                msg.contains("MAX_TURNS_EXCEEDED", ignoreCase = true)
            ) {
                isContextOverflow = true
            }
            current = current.cause
        }
        return mapOf(
            "errorCode" to genAiEx?.errorCode,
            "aiCoreErrorCode" to genAiEx?.aiCoreErrorCode,
            "aiCoreErrorType" to genAiEx?.aiCoreErrorType,
            "retryDelayMs" to extractRetryDelayMs(e),
            "isContextOverflow" to isContextOverflow
        )
    }

    fun isPolicyCheckException(e: Throwable): Boolean {
        var current: Throwable? = e
        while (current != null) {
            if (current is GenAiException &&
                current.errorCode == GenAiException.ErrorCode.REQUEST_PROCESSING_ERROR
            ) {
                return true
            }
            val message = current.message ?: ""
            if (message.contains("policy check", ignoreCase = true) ||
                message.contains("REQUEST_PROCESSING_ERROR", ignoreCase = true) ||
                POLICY_ERROR_CODE_REGEX.containsMatchIn(message)
            ) {
                return true
            }
            current = current.cause
        }
        return false
    }
}
