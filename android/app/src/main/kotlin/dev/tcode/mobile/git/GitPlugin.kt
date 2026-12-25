package dev.tcode.mobile.git

import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.eclipse.jgit.errors.LockFailedException
import java.util.concurrent.Executors

/**
 * The method channel in front of [JGitRepository].
 *
 * Every operation runs on one background thread, so two Git operations can
 * never race for `index.lock`, and none of them blocks the UI thread.
 */
class GitPlugin : MethodChannel.MethodCallHandler {

    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method !in METHODS) {
            result.notImplemented()
            return
        }
        // Checked before JGitRepository is first touched: JGit needs java.nio.file.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            result.error("unsupported", "Git needs Android 8.0 or newer.", null)
            return
        }
        val path = call.argument<String>("path")
        if (path == null) {
            result.error("invalidArgument", "No folder was given.", null)
            return
        }
        worker.execute {
            try {
                val value = run(call, path)
                main.post { result.success(value) }
            } catch (e: Throwable) {
                // Throwable on purpose: a missing Android API surfaces as an
                // Error, and an unanswered call would leave Dart waiting.
                val (code, message) = describe(e)
                main.post { result.error(code, message, null) }
            }
        }
    }

    /** Lets a running operation finish and accepts no new ones. */
    fun dispose() = worker.shutdown()

    // A channel reply must never be kotlin.Unit, so void results are null.
    private fun run(call: MethodCall, path: String): Any? = when (call.method) {
        "init" -> {
            JGitRepository.init(path)
            null
        }
        "status" -> JGitRepository.status(path)
        else -> JGitRepository.commitAll(
            path,
            call.argument<String>("message").orEmpty(),
            call.argument<String>("name").orEmpty(),
            call.argument<String>("email").orEmpty(),
        )
    }

    private fun describe(error: Throwable): Pair<String, String> {
        if (error is GitFailure) return error.code to error.message.orEmpty()
        val causes = generateSequence(error) { it.cause }.take(8).toList()
        return when {
            causes.any { it is LockFailedException } -> "locked" to "The repository is locked."
            causes.any { it is SecurityException || it is java.nio.file.AccessDeniedException } ->
                "permission" to "Permission denied."
            else -> "engineError" to "${error.javaClass.simpleName}: ${error.message}"
        }
    }

    companion object {
        const val CHANNEL = "dev.tcode.mobile/git"
        private val METHODS = setOf("init", "status", "commitAll")
    }
}
