package page.puzzak.geminilocal

import android.content.Context
import androidx.annotation.Keep
import java.io.ByteArrayOutputStream
import java.nio.charset.StandardCharsets
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.system.exitProcess

/**
 * Shizuku-hosted AIDL [IPaiosShizukuService.Stub] running in a separate privileged process.
 * Strictly restricts execution to four hardcoded allowlisted shell commands (`reclaim_ram`,
 * `doze_whitelist`, `meminfo`, `logcat`) with 10s timeout and 16 KB output cap.
 */
@Keep
class PaiosShizukuUserService : IPaiosShizukuService.Stub {

    @Keep
    constructor() : super()

    @Keep
    constructor(@Suppress("UNUSED_PARAMETER") context: Context) : super()

    override fun destroy() {
        exitProcess(0)
    }

    override fun runAllowedAction(action: String?): String {
        val command: List<String> = when (action?.trim()) {
            ACTION_RECLAIM_RAM -> listOf("am", "kill-all")
            ACTION_DOZE_WHITELIST -> listOf(
                "dumpsys",
                "deviceidle",
                "whitelist",
                "+page.puzzak.paios",
            )
            ACTION_MEMINFO -> listOf("dumpsys", "meminfo", "page.puzzak.paios")
            ACTION_LOGCAT -> listOf(
                "logcat",
                "-d",
                "-t",
                "150",
                "-s",
                "PaiosLlama:V",
                "PaiosLlamaRuntime:V",
                "PaiosShizuku:V",
                "FlutterLocalAi:V",
            )
            else -> return "ERROR: unsupported action"
        }

        return executeCommand(command)
    }

    /** Executes an allowlisted [command] with merged stdout/stderr, 16 KB truncation, and 10s timeout. */
    private fun executeCommand(command: List<String>): String {
        return try {
            val process = ProcessBuilder(command)
                .redirectErrorStream(true)
                .start()

            val buffer = ByteArrayOutputStream()
            val truncated = AtomicBoolean(false)
            val readerThread = Thread {
                runCatching {
                    process.inputStream.use { input ->
                        val chunk = ByteArray(2048)
                        var totalRead = 0
                        while (true) {
                            val count = input.read(chunk)
                            if (count <= 0) break
                            val remaining = MAX_OUTPUT_BYTES - totalRead
                            if (remaining > 0) {
                                val toWrite = minOf(count, remaining)
                                buffer.write(chunk, 0, toWrite)
                                totalRead += toWrite
                                if (toWrite < count) {
                                    truncated.set(true)
                                }
                            } else {
                                truncated.set(true)
                            }
                        }
                    }
                }
            }.apply {
                isDaemon = true
                start()
            }

            val finished = process.waitFor(COMMAND_TIMEOUT_SECONDS, TimeUnit.SECONDS)
            if (!finished) {
                process.destroyForcibly()
                readerThread.join(500L)
                return "ERROR: command timed out after ${COMMAND_TIMEOUT_SECONDS}s"
            }

            readerThread.join(1_000L)
            val rawText = buffer.toString(StandardCharsets.UTF_8.name())
            val output = if (truncated.get()) {
                "$rawText\n... [truncated at 16 KB]"
            } else {
                rawText
            }
            val exitCode = process.exitValue()
            if (exitCode != 0) {
                val detail = output.trim()
                if (detail.isNotEmpty()) {
                    "ERROR: exit code $exitCode: $detail"
                } else {
                    "ERROR: exit code $exitCode"
                }
            } else {
                output
            }
        } catch (t: Throwable) {
            "ERROR: ${t.message ?: t.javaClass.simpleName}"
        }
    }

    companion object {
        private const val ACTION_RECLAIM_RAM = "reclaim_ram"
        private const val ACTION_DOZE_WHITELIST = "doze_whitelist"
        private const val ACTION_MEMINFO = "meminfo"
        private const val ACTION_LOGCAT = "logcat"
        private const val MAX_OUTPUT_BYTES = 16 * 1024
        private const val COMMAND_TIMEOUT_SECONDS = 10L
    }
}
