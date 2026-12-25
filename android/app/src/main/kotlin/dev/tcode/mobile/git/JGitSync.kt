package dev.tcode.mobile.git

import org.eclipse.jgit.api.Git
import org.eclipse.jgit.api.MergeCommand
import org.eclipse.jgit.api.MergeResult
import org.eclipse.jgit.api.errors.CheckoutConflictException
import org.eclipse.jgit.lib.Constants
import org.eclipse.jgit.lib.ObjectId
import org.eclipse.jgit.lib.PersonIdent
import org.eclipse.jgit.lib.RepositoryState
import org.eclipse.jgit.merge.MergeStrategy
import org.eclipse.jgit.revwalk.RevWalk

/**
 * Pull, in two steps: [download] uses the network and only moves
 * remote-tracking refs; [integrate] changes the branch and work tree and must
 * run on the thread that does every other local change.
 *
 * Policy: fast-forward when possible. Diverged histories are merged only when
 * the caller asked for it, and only if the merge has no conflicts. Nothing is
 * ever rebased, reset or stashed.
 */
object JGitSync {
    private const val TIMEOUT_SECONDS = 30

    class Downloaded(val branch: String, val remoteBranch: String, val tip: ObjectId)

    fun download(
        path: String,
        name: String,
        remoteBranch: String?,
        auth: JGitRemotes.Auth,
        cancelled: () -> Boolean,
        progress: (String, Int, Int) -> Unit,
    ): Downloaded =
        JGitRemotes.network(path, name, auth, push = false, cancelled = cancelled) { git, credentials ->
            val repository = git.repository
            val branch = JGitRemotes.currentBranch(repository) ?: throw JGitRemotes.detached()
            val config = repository.config
            val wanted = remoteBranch
                ?: config.getString("branch", branch, "merge")
                    ?.takeIf { config.getString("branch", branch, "remote") == name }
                    ?.removePrefix(Constants.R_HEADS)
                ?: throw GitFailure("noUpstream", "Set an upstream for $branch first.")
            val result = git.fetch()
                .setRemote(name)
                .setTimeout(TIMEOUT_SECONDS)
                .setCredentialsProvider(credentials)
                .setProgressMonitor(JGitClone.Monitor(cancelled, progress))
                .call()
            val tip = result.getAdvertisedRef(Constants.R_HEADS + wanted)?.objectId
                ?: throw GitFailure("remoteBranchMissing", "$name has no branch $wanted.")
            Downloaded(branch, wanted, tip)
        }

    /**
     * Fetches [name] and returns the tip of its branch [remoteBranch]. Only
     * remote-tracking refs move.
     */
    fun tip(
        path: String,
        name: String,
        remoteBranch: String,
        auth: JGitRemotes.Auth,
        cancelled: () -> Boolean,
        progress: (String, Int, Int) -> Unit,
    ): ObjectId =
        JGitRemotes.network(path, name, auth, push = false, cancelled = cancelled) { git, credentials ->
            val result = git.fetch()
                .setRemote(name)
                .setTimeout(TIMEOUT_SECONDS)
                .setCredentialsProvider(credentials)
                .setProgressMonitor(JGitClone.Monitor(cancelled, progress))
                .call()
            result.getAdvertisedRef(Constants.R_HEADS + remoteBranch)?.objectId
                ?: throw GitFailure("remoteBranchMissing", "$name has no branch $remoteBranch.")
        }

    fun integrate(
        path: String,
        name: String,
        downloaded: Downloaded,
        allowMerge: Boolean,
        cancelled: () -> Boolean,
    ): Map<String, Any?> = JGitRepository.open(path).use { git ->
        if (cancelled()) throw GitFailure("cancelled", "Cancelled.")
        JGitRepository.excludeAppFolder(git.repository)
        val repository = git.repository
        if (JGitRemotes.currentBranch(repository) != downloaded.branch) {
            throw GitFailure("unsupported", "The branch changed while downloading. Pull again.")
        }
        if (repository.repositoryState != RepositoryState.SAFE) {
            throw GitFailure("unsupported", "Finish or abort the merge or rebase first.")
        }
        val head = repository.resolve(Constants.HEAD)
            ?: throw GitFailure("unsupported", "This branch has no commit yet.")
        val (upToDate, forward) = RevWalk(repository).use { walk ->
            val ours = walk.parseCommit(head)
            val theirs = walk.parseCommit(downloaded.tip)
            val behind = walk.isMergedInto(theirs, ours)
            walk.reset()
            behind to walk.isMergedInto(ours, theirs)
        }
        if (upToDate) return@use answer("upToDate", downloaded)

        val status = git.status().call()
        if (status.hasUncommittedChanges() || status.conflicting.isNotEmpty()) {
            throw dirty("Commit or discard your changes before pulling.")
        }
        val cache = repository.readDirCache()
        val tracked = (0 until cache.entryCount).map { cache.getEntry(it).pathString }.toSet()
        val inTheWay = JGitHistory.blocked(repository, downloaded.tip, tracked)
        if (inTheWay.isNotEmpty()) {
            throw dirty("Untracked files would be overwritten: " + inTheWay.take(5).joinToString())
        }
        if (!forward) {
            if (!allowMerge) {
                throw GitFailure("diverged", "Both sides have new commits.")
            }
            // Tried in memory first, so a conflict leaves nothing behind.
            val merger = MergeStrategy.RECURSIVE.newMerger(repository, true)
            if (!merger.merge(head, downloaded.tip)) {
                throw GitFailure("pullConflict", "The merge would conflict.")
            }
        }
        merge(git, name, downloaded, forward)
    }

    private fun merge(git: Git, name: String, downloaded: Downloaded, forward: Boolean): Map<String, Any?> {
        val config = git.repository.config
        val person = if (forward) {
            null
        } else {
            val user = config.getString("user", null, "name")
            val email = config.getString("user", null, "email")
            if (user.isNullOrBlank() || email.isNullOrBlank()) {
                throw GitFailure("missingIdentity", "Set a name and email for this repository.")
            }
            PersonIdent(user, email)
        }
        val result = try {
            git.merge()
                .include(downloaded.tip)
                .setFastForward(
                    if (forward) MergeCommand.FastForwardMode.FF_ONLY
                    else MergeCommand.FastForwardMode.NO_FF,
                )
                .setCommit(false)
                .call()
        } catch (e: CheckoutConflictException) {
            throw dirty("Local files would be overwritten.")
        }
        if (result.mergeStatus == MergeResult.MergeStatus.CHECKOUT_CONFLICT) {
            throw dirty("Local files would be overwritten.")
        }
        if (!result.mergeStatus.isSuccessful) {
            throw GitFailure("engineError", "The pull failed: ${result.mergeStatus}")
        }
        if (person != null) {
            git.commit()
                .setMessage("Merge branch '${downloaded.remoteBranch}' of $name")
                .setAuthor(person)
                .setCommitter(person)
                .setNoVerify(true)
                .setSign(false)
                .call()
        }
        return answer(if (forward) "fastForward" else "merged", downloaded)
    }

    private fun answer(outcome: String, downloaded: Downloaded): Map<String, Any?> =
        mapOf("outcome" to outcome, "branch" to downloaded.remoteBranch)

    private fun dirty(message: String) = GitFailure("dirtyWorktree", message)
}
