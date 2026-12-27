package dev.tcode.mobile.git

import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.eclipse.jgit.errors.LockFailedException
import java.util.concurrent.Callable
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The method channel in front of [JGitRepository].
 *
 * Local operations run on one background thread, so two of them can never
 * race for `index.lock`. Clone, fetch and push have their own thread, so a slow download does
 * not hold up the rest. A pull or branch update changes the branch on the local thread. `cancel`
 * is answered on the main thread, so it reaches an operation that is queued or
 * running.
 */
class GitPlugin(
    private val channel: MethodChannel,
    private val debuggable: Boolean = false,
) : MethodChannel.MethodCallHandler {

    private val worker = Executors.newSingleThreadExecutor()
    private val cloneWorker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val cancellable = ConcurrentHashMap<String, AtomicBoolean>()

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "cancel") {
            call.argument<String>("id")?.let { cancellable[it]?.set(true) }
            result.success(null)
            return
        }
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
        val id = call.argument<String>("id")
        val cancelled = AtomicBoolean(false)
        if (id != null) cancellable[id] = cancelled
        (if (call.method in NETWORK) cloneWorker else worker).execute {
            try {
                val value = run(call, path, id, cancelled)
                main.post { result.success(value) }
            } catch (e: Throwable) {
                // Throwable on purpose: a missing Android API surfaces as an
                // Error, and an unanswered call would leave Dart waiting.
                val (code, message) = describe(e)
                main.post { result.error(code, message, null) }
            } finally {
                if (id != null) cancellable.remove(id)
            }
        }
    }

    /** Stops what can be stopped and accepts no new operations. */
    fun dispose() {
        // A clone nobody is waiting for is stopped and cleaned up.
        cancellable.values.forEach { it.set(true) }
        worker.shutdown()
        cloneWorker.shutdown()
    }

    // A channel reply must never be kotlin.Unit, so void results are null.
    private fun run(call: MethodCall, path: String, id: String?, cancelled: AtomicBoolean): Any? =
        when (call.method) {
            "init" -> {
                JGitRepository.init(path)
                null
            }
            "discover" -> discover(call, path, id, cancelled)
            "clone" -> {
                clone(call, path, id, cancelled)
                null
            }
            "status" -> JGitIndex.status(path)
            "stage" -> {
                JGitIndex.stage(path, files(call))
                null
            }
            "unstage" -> {
                JGitIndex.unstage(path, files(call))
                null
            }
            "stageAll" -> {
                JGitIndex.stageAll(path)
                null
            }
            "unstageAll" -> {
                JGitIndex.unstageAll(path)
                null
            }
            "getIdentity" -> JGitHistory.identity(path)
            "setIdentity" -> {
                JGitHistory.setIdentity(path, text(call, "name"), text(call, "email"))
                null
            }
            "commit" -> JGitHistory.commit(path, text(call, "message"))
            "diff" -> JGitHistory.diff(
                path,
                call.argument<Boolean>("staged") == true,
                call.argument<String>("file"),
            )
            "log" -> JGitHistory.log(
                path,
                call.argument<Int>("skip") ?: 0,
                call.argument<Int>("limit") ?: 30,
            )
            "show" -> JGitHistory.show(path, text(call, "commit"))
            "resetPreview" -> JGitHistory.resetPreview(path, text(call, "target"))
            "reset" -> JGitHistory.reset(
                path,
                text(call, "target"),
                text(call, "mode"),
                call.argument<String>("token"),
            )
            "remotes" -> JGitRemotes.list(path)
            "addRemote" -> {
                JGitRemotes.add(path, text(call, "name"), text(call, "url"),
                    call.argument<String>("pushUrl"))
                null
            }
            "setRemoteUrl" -> {
                JGitRemotes.setUrl(path, text(call, "name"), text(call, "url"),
                    call.argument<String>("pushUrl"))
                null
            }
            "renameRemote" -> {
                JGitRemotes.rename(path, text(call, "name"), text(call, "newName"))
                null
            }
            "removeRemote" -> {
                JGitRemotes.remove(path, text(call, "name"))
                null
            }
            "setUpstream" -> {
                JGitRemotes.setUpstream(path, text(call, "name"),
                    call.argument<String>("branch"), call.argument<String>("remoteBranch"))
                null
            }
            "setPushDefault" -> {
                JGitRemotes.setPushDefault(path, call.argument<String>("name"))
                null
            }
            "fetch" -> {
                JGitRemotes.fetch(path, text(call, "name"), auth(call), cancelled::get, reporter(id))
                null
            }
            "push" -> JGitRemotes.push(path, text(call, "name"), auth(call), cancelled::get,
                reporter(id), call.argument<String>("branch"),
                call.argument<String>("remoteBranch"))
            "pull" -> pull(call, path, id, cancelled)
            "branches" -> JGitBranches.list(path)
            "createBranch" -> {
                JGitBranches.create(path, text(call, "name"), call.argument<String>("start"),
                    flag(call, "checkout"), flag(call, "keep"))
                null
            }
            "checkoutBranch" -> {
                JGitBranches.checkout(path, text(call, "name"), flag(call, "keep"))
                null
            }
            "checkoutCommit" -> {
                JGitBranches.checkoutCommit(path, text(call, "commit"), flag(call, "keep"))
                null
            }
            "trackBranch" -> {
                JGitBranches.track(path, text(call, "remoteRef"), text(call, "name"),
                    flag(call, "checkout"), flag(call, "keep"))
                null
            }
            "renameBranch" -> {
                JGitBranches.rename(path, text(call, "name"), text(call, "newName"))
                null
            }
            "deleteBranch" -> {
                JGitBranches.delete(path, text(call, "name"),
                    call.argument<String>("confirmedTip"))
                null
            }
            "setBranchUpstream" -> {
                JGitBranches.setUpstream(path, text(call, "name"), text(call, "remoteRef"))
                null
            }
            "removeBranchUpstream" -> {
                JGitBranches.removeUpstream(path, text(call, "name"))
                null
            }
            "updateBranch" -> updateBranch(call, path, id, cancelled)
            "merge" -> JGitMerge.merge(path, text(call, "ref"), text(call, "mode"),
                cancelled::get)
            "mergeState" -> JGitMerge.state(path)
            "conflictDetail" -> JGitConflicts.detail(path, text(call, "file"))
            "acceptSide" -> {
                JGitConflicts.resolve(path, text(call, "file"), text(call, "side"))
                null
            }
            "abortMerge" -> JGitMerge.abort(path)
            "stashList" -> JGitAdvanced.stashList(path)
            "stashShow" -> JGitAdvanced.stashShow(path, text(call, "id"))
            "stashCreate" -> {
                JGitAdvanced.stashCreate(path, call.argument<String>("message").orEmpty(),
                    flag(call, "untracked"))
                null
            }
            "stashApply" -> JGitAdvanced.stashApply(path, text(call, "id"), flag(call, "drop"))
            "stashDrop" -> {
                JGitAdvanced.stashDrop(path, text(call, "id"))
                null
            }
            "pickableCommits" -> JGitAdvanced.commits(path)
            "revert" -> JGitAdvanced.revert(path, text(call, "id"))
            "cherryPick" -> JGitAdvanced.cherryPick(path, text(call, "id"))
            "operationState" -> JGitAdvanced.state(path)
            "abortOperation" -> {
                JGitAdvanced.abort(path)
                null
            }
            "pruneRemote" -> JGitRemotes.prune(path, text(call, "name"), auth(call),
                cancelled::get, reporter(id))
            else -> JGitRepository.commitAll(
                path,
                call.argument<String>("message").orEmpty(),
                call.argument<String>("name").orEmpty(),
                call.argument<String>("email").orEmpty(),
            )
        }

    private fun discover(
        call: MethodCall,
        path: String,
        id: String?,
        cancelled: AtomicBoolean,
    ): Map<String, Any?>? {
        val boundary = call.argument<String>("boundary")
            ?: throw GitFailure("invalidArgument", "No workspace folder was given.")
        val checkpoint = {
            if (cancelled.get()) throw GitFailure("cancelled", "Cancelled.")
        }
        return JGitRepository.discover(path, boundary, checkpoint) { stage ->
            checkpoint()
            if (id != null) {
                main.post {
                    channel.invokeMethod("progress", mapOf("id" to id, "stage" to stage))
                }
            }
        }
    }

    private fun clone(call: MethodCall, path: String, id: String?, cancelled: AtomicBoolean) {
        if (cancelled.get()) throw GitFailure("cancelled", "Cancelled.")
        JGitClone.clone(
            url = text(call, "url"),
            destination = path,
            username = call.argument<String>("username"),
            secret = call.argument<String>("secret"),
            allowLocal = allowLocal(call),
            cancelled = cancelled::get,
            progress = reporter(id),
        )
    }

    /** Downloads here; the branch is changed on the local thread. */
    private fun pull(
        call: MethodCall,
        path: String,
        id: String?,
        cancelled: AtomicBoolean,
    ): Map<String, Any?> {
        val name = text(call, "name")
        val downloaded = JGitSync.download(path, name, call.argument<String>("remoteBranch"),
            auth(call), cancelled::get, reporter(id))
        try {
            return worker.submit(Callable {
                JGitSync.integrate(path, name, downloaded,
                    call.argument<Boolean>("allowMerge") == true, cancelled::get)
            }).get()
        } catch (e: ExecutionException) {
            throw e.cause ?: e
        }
    }

    /** Fast-forwards a branch that is not checked out; same threads as [pull]. */
    private fun updateBranch(
        call: MethodCall,
        path: String,
        id: String?,
        cancelled: AtomicBoolean,
    ): String {
        val name = text(call, "name")
        val branch = text(call, "branch")
        val (remote, wanted) = JGitBranches.upstream(path, branch)
        if (remote != name) {
            throw GitFailure("noUpstream", "$branch does not track $name.")
        }
        val tip = JGitSync.tip(path, name, wanted, auth(call), cancelled::get, reporter(id))
        try {
            return worker.submit(Callable {
                if (cancelled.get()) throw GitFailure("cancelled", "Cancelled.")
                JGitBranches.advance(path, branch, tip)
            }).get()
        } catch (e: ExecutionException) {
            throw e.cause ?: e
        }
    }

    private fun flag(call: MethodCall, key: String): Boolean =
        call.argument<Boolean>(key) == true

    private fun text(call: MethodCall, key: String): String = call.argument<String>(key).orEmpty()

    private fun files(call: MethodCall): List<String> =
        call.argument<List<String>>("files").orEmpty()

    private fun allowLocal(call: MethodCall): Boolean =
        debuggable && call.argument<Boolean>("allowLocal") == true

    private fun auth(call: MethodCall) = JGitRemotes.Auth(
        host = call.argument<String>("credentialHost"),
        username = call.argument<String>("username"),
        secret = call.argument<String>("secret"),
        allowLocal = allowLocal(call),
    )

    private fun reporter(id: String?): (String, Int, Int) -> Unit = { task, done, total ->
        if (id != null) {
            val update = mapOf(
                "id" to id,
                "stage" to "cloning",
                "task" to task,
                "done" to done,
                "total" to total,
            )
            main.post { channel.invokeMethod("progress", update) }
        }
    }

    private fun describe(error: Throwable): Pair<String, String> {
        if (error is GitFailure) return error.code to error.message.orEmpty()
        val causes = generateSequence(error) { it.cause }.take(8).toList()
        return when {
            causes.any { it is LockFailedException } -> "locked" to "The repository is locked."
            causes.any { it is SecurityException || it is java.nio.file.AccessDeniedException } ->
                "permission" to "Permission denied."
            else -> "engineError" to GitAuth.scrub("${error.javaClass.simpleName}: ${error.message}")
        }
    }

    companion object {
        const val CHANNEL = "dev.tcode.mobile/git"
        private val NETWORK = setOf(
            "clone", "fetch", "push", "pull", "updateBranch", "pruneRemote",
        )
        private val METHODS = NETWORK + setOf(
            "init", "discover", "status", "commitAll", "stage", "unstage", "stageAll", "unstageAll", "remotes", "addRemote",
            "setRemoteUrl", "renameRemote", "removeRemote", "setUpstream", "setPushDefault",
            "getIdentity", "setIdentity", "commit", "diff", "log", "show", "resetPreview", "reset",
            "branches", "createBranch", "checkoutBranch", "checkoutCommit", "trackBranch", "renameBranch",
            "deleteBranch", "setBranchUpstream", "removeBranchUpstream",
            "merge", "mergeState", "abortMerge", "conflictDetail", "acceptSide",
            "stashList", "stashShow", "stashCreate", "stashApply", "stashDrop",
            "pickableCommits", "revert", "cherryPick", "operationState", "abortOperation",
        )
    }
}
