package dev.tcode.mobile.git

import org.eclipse.jgit.api.Git
import org.eclipse.jgit.api.CheckoutResult
import org.eclipse.jgit.api.errors.CheckoutConflictException
import org.eclipse.jgit.errors.IncorrectObjectTypeException
import org.eclipse.jgit.errors.MissingObjectException
import org.eclipse.jgit.lib.BranchTrackingStatus
import org.eclipse.jgit.lib.Constants
import org.eclipse.jgit.lib.ObjectId
import org.eclipse.jgit.lib.Ref
import org.eclipse.jgit.lib.RefUpdate
import org.eclipse.jgit.lib.Repository
import org.eclipse.jgit.lib.RepositoryState
import org.eclipse.jgit.revwalk.RevWalk
import org.eclipse.jgit.storage.file.FileBasedConfig
import org.eclipse.jgit.treewalk.TreeWalk
import org.eclipse.jgit.treewalk.filter.TreeFilter
import org.eclipse.jgit.util.FS
import java.io.File

/**
 * Local and remote-tracking branches. Every call runs on the single local
 * worker thread of [GitPlugin], so branch changes never race each other.
 *
 * Nothing here discards work: a switch never overwrites a changed or untracked
 * file, the current branch cannot be deleted, and an unmerged branch is only
 * deleted when the caller confirms the exact commit it points at.
 *
 * Config is edited through a fresh copy, so the in-memory settings added by
 * [JGitRepository.open] are never saved. That is why JGit's rename and delete
 * commands, which save the open config, are not used.
 */
object JGitBranches {
    private const val BRANCH = "branch"
    private const val REMOTE = "remote"
    private const val MERGE = "merge"
    private val FULL_ID = Regex("^[0-9a-f]{40}$")

    fun list(path: String): Map<String, Any?> = open(path) { git ->
        val repository = git.repository
        val config = repository.config
        val current = JGitRemotes.currentBranch(repository)
        val head = repository.resolve(Constants.HEAD)
        RevWalk(repository).use { walk ->
            fun summary(id: ObjectId) = walk.parseCommit(id).shortMessage.take(200)

            val local = repository.refDatabase.getRefsByPrefix(Constants.R_HEADS)
                .filter { !it.isSymbolic && it.objectId != null }
                .sortedBy { it.name }
                .map { ref ->
                    val name = ref.name.removePrefix(Constants.R_HEADS)
                    val remote = config.getString(BRANCH, name, REMOTE)
                    val merge = config.getString(BRANCH, name, MERGE)
                    val upstream = remote != null && merge != null
                    val tracking = if (upstream) BranchTrackingStatus.of(repository, name) else null
                    mapOf(
                        "name" to name,
                        "id" to ref.objectId.name,
                        "summary" to summary(ref.objectId),
                        "current" to (name == current),
                        "upstreamRemote" to if (upstream) remote else null,
                        "upstreamBranch" to
                            if (upstream) merge?.removePrefix(Constants.R_HEADS) else null,
                        "upstreamGone" to (upstream && tracking == null),
                        "ahead" to tracking?.aheadCount,
                        "behind" to tracking?.behindCount,
                        "merged" to merged(repository, name, ref.objectId),
                    )
                }
            val remotes = remoteNames(repository)
            val remote = repository.refDatabase.getRefsByPrefix(Constants.R_REMOTES)
                .filter { !it.isSymbolic && it.objectId != null }
                .sortedBy { it.name }
                .mapNotNull { ref ->
                    val name = ref.name.removePrefix(Constants.R_REMOTES)
                    val owner = owner(remotes, name) ?: return@mapNotNull null
                    mapOf(
                        "name" to name,
                        "remote" to owner,
                        "branch" to name.removePrefix("$owner/"),
                        "id" to ref.objectId.name,
                        "summary" to summary(ref.objectId),
                    )
                }
            mapOf(
                "current" to current,
                "head" to head?.name,
                "detached" to (current == null),
                "remotes" to remotes.sorted(),
                "local" to local,
                "remote" to remote,
            )
        }
    }

    /** A new branch at [start] (a full commit id), or at HEAD when null. */
    fun create(path: String, name: String, start: String?, checkout: Boolean, keep: Boolean) =
        open(path) { git ->
            val repository = git.repository
            requireFreeName(repository, name)
            val target = if (start == null) {
                repository.resolve(Constants.HEAD)
                    ?: throw GitFailure("unsupported", "Make a first commit before branching.")
            } else {
                commit(repository, start)
            }
            // Checked first, so a refused switch leaves no new branch behind.
            if (checkout) requireSafeSwitch(git, target, keep)
            createRef(repository, name, target)
            if (checkout) switchTo(git, name)
        }

    fun checkout(path: String, name: String, keep: Boolean) = open(path) { git ->
        val target = local(git.repository, name).objectId
        if (JGitRemotes.currentBranch(git.repository) != name) {
            requireSafeSwitch(git, target, keep)
            switchTo(git, name)
        }
    }

    /** Detaches HEAD at the commit [id]; the same safety rules as a branch switch. */
    fun checkoutCommit(path: String, id: String, keep: Boolean) = open(path) { git ->
        val repository = git.repository
        val target = commit(repository, id)
        requireSafeSwitch(git, target, keep)
        // Commits made on a detached HEAD would otherwise become unreachable.
        if (JGitRemotes.currentBranch(repository) == null) {
            repository.resolve(Constants.HEAD)?.let { backup(repository, it) }
        }
        val command = git.checkout().setName(target.name)
        try {
            command.call()
        } catch (e: CheckoutConflictException) {
            throw GitFailure("dirtyWorktree", "Local files would be overwritten.")
        }
        if (command.result.status == CheckoutResult.Status.CONFLICTS) {
            throw GitFailure("dirtyWorktree", "Local files would be overwritten.")
        }
    }

    /** Creates [name] from the tracking ref [remoteRef] and tracks it. */
    fun track(path: String, remoteRef: String, name: String, checkout: Boolean, keep: Boolean) =
        open(path) { git ->
            val repository = git.repository
            val remote = owner(remoteNames(repository), remoteRef)
                ?: throw missingBranch()
            val ref = repository.exactRef(Constants.R_REMOTES + remoteRef)
                ?.takeIf { !it.isSymbolic } ?: throw missingBranch()
            requireFreeName(repository, name)
            if (checkout) requireSafeSwitch(git, ref.objectId, keep)
            createRef(repository, name, ref.objectId)
            val config = freshConfig(repository)
            config.setString(BRANCH, name, REMOTE, remote)
            config.setString(BRANCH, name, MERGE,
                Constants.R_HEADS + remoteRef.removePrefix("$remote/"))
            config.save()
            if (checkout) switchTo(git, name)
        }

    fun rename(path: String, name: String, newName: String) = open(path) { git ->
        val repository = git.repository
        requireIdle(repository)
        local(repository, name)
        requireFreeName(repository, newName, renaming = name)
        if (name.equals(newName, ignoreCase = true)) {
            throw GitFailure("invalidArgument", "Names that differ only in case are not supported.")
        }
        val result = repository
            .renameRef(Constants.R_HEADS + name, Constants.R_HEADS + newName)
            .rename()
        if (result != RefUpdate.Result.RENAMED) throw refused(result)
        val config = freshConfig(repository)
        for (key in config.getNames(BRANCH, name)) {
            config.setStringList(BRANCH, newName, key,
                config.getStringList(BRANCH, name, key).toList())
        }
        config.unsetSection(BRANCH, name)
        config.save()
    }

    /**
     * Deletes a local branch. An unmerged one needs [confirmedTip]: the commit
     * the user was shown and agreed to give up.
     */
    fun delete(path: String, name: String, confirmedTip: String?) = open(path) { git ->
        val repository = git.repository
        requireIdle(repository)
        val ref = local(repository, name)
        if (JGitRemotes.currentBranch(repository) == name) {
            throw GitFailure("currentBranch", "Switch to another branch before deleting $name.")
        }
        val merged = merged(repository, name, ref.objectId)
        if (!merged) {
            if (confirmedTip != ref.objectId.name) {
                throw GitFailure("notMerged", "$name has commits that are not merged.")
            }
            // Keeps the commits reachable.
            backup(repository, ref.objectId)
        }
        val update = repository.updateRef(ref.name)
        update.setExpectedOldObjectId(ref.objectId)
        update.isForceUpdate = true
        val result = update.delete()
        if (result != RefUpdate.Result.FORCED && result != RefUpdate.Result.NO_CHANGE &&
            result != RefUpdate.Result.FAST_FORWARD
        ) {
            throw refused(result)
        }
        val config = freshConfig(repository)
        config.unsetSection(BRANCH, name)
        config.save()
    }

    fun setUpstream(path: String, name: String, remoteRef: String) = open(path) { git ->
        val repository = git.repository
        local(repository, name)
        val remote = owner(remoteNames(repository), remoteRef) ?: throw missingBranch()
        repository.exactRef(Constants.R_REMOTES + remoteRef) ?: throw missingBranch()
        val config = freshConfig(repository)
        config.setString(BRANCH, name, REMOTE, remote)
        config.setString(BRANCH, name, MERGE,
            Constants.R_HEADS + remoteRef.removePrefix("$remote/"))
        config.save()
    }

    fun removeUpstream(path: String, name: String) = open(path) { git ->
        local(git.repository, name)
        val config = freshConfig(git.repository)
        config.unset(BRANCH, name, REMOTE)
        config.unset(BRANCH, name, MERGE)
        config.save()
    }

    /**
     * Fast-forwards [name], which is not checked out, to [tip]. Only its ref
     * moves; the work tree and index are not touched.
     */
    fun advance(path: String, name: String, tip: ObjectId): String = open(path) { git ->
        val repository = git.repository
        val ref = local(repository, name)
        if (JGitRemotes.currentBranch(repository) == name) {
            throw GitFailure("unsupported", "The branch changed while downloading. Pull again.")
        }
        val (upToDate, forward) = RevWalk(repository).use { walk ->
            val ours = walk.parseCommit(ref.objectId)
            val theirs = walk.parseCommit(tip)
            val behind = walk.isMergedInto(theirs, ours)
            walk.reset()
            behind to walk.isMergedInto(ours, theirs)
        }
        if (upToDate) return@open "upToDate"
        if (!forward) throw GitFailure("diverged", "Both sides have new commits.")
        val update = repository.updateRef(ref.name)
        update.setExpectedOldObjectId(ref.objectId)
        update.setNewObjectId(tip)
        update.setRefLogMessage("pull: fast-forward", false)
        val result = update.update()
        if (result != RefUpdate.Result.FAST_FORWARD) throw refused(result)
        "fastForward"
    }

    /** The upstream of [name] as (remote, branch on the remote). */
    fun upstream(path: String, name: String): Pair<String, String> = open(path) { git ->
        local(git.repository, name)
        val config = git.repository.config
        val remote = config.getString(BRANCH, name, REMOTE)
        val merge = config.getString(BRANCH, name, MERGE)
        if (remote == null || merge == null) {
            throw GitFailure("noUpstream", "Set an upstream for $name first.")
        }
        remote to merge.removePrefix(Constants.R_HEADS)
    }

    /**
     * Refuses a switch that could lose work. Changes to files that are the same
     * on both sides can be carried over, but only when [keep] says so.
     */
    private fun requireSafeSwitch(git: Git, target: ObjectId, keep: Boolean) {
        val repository = git.repository
        requireIdle(repository)
        val status = git.status().call()
        if (status.conflicting.isNotEmpty()) {
            throw GitFailure("conflict", "Resolve the conflicts before switching.")
        }
        val head = repository.resolve(Constants.HEAD)
        if (head == target) return
        val tracked = status.added + status.changed + status.removed +
            status.modified + status.missing
        val dirty = tracked + status.untracked
        val differs = changedPaths(repository, head, target)
        val clash = dirty.filter { file ->
            differs.any { it == file || it.startsWith("$file/") || file.startsWith("$it/") }
        }
        val cache = repository.readDirCache()
        val indexed = (0 until cache.entryCount).map { cache.getEntry(it).pathString }.toSet()
        // Ignored files are not in the status, but must not be overwritten.
        val inTheWay = JGitHistory.blocked(repository, target, indexed)
        val lost = (clash + inTheWay).toSortedSet()
        if (lost.isNotEmpty()) {
            throw GitFailure(
                "dirtyWorktree",
                "Commit or move these first: " + lost.take(5).joinToString(", "),
            )
        }
        if (tracked.isNotEmpty() && !keep) {
            throw GitFailure("uncommittedChanges", "${tracked.size} file(s) have uncommitted changes.")
        }
    }

    private fun changedPaths(repository: Repository, from: ObjectId?, to: ObjectId): Set<String> =
        RevWalk(repository).use { revisions ->
            TreeWalk(repository).use { walk ->
                if (from == null) {
                    walk.addTree(org.eclipse.jgit.treewalk.EmptyTreeIterator())
                } else {
                    walk.addTree(revisions.parseCommit(from).tree)
                }
                walk.addTree(revisions.parseCommit(to).tree)
                walk.isRecursive = true
                walk.filter = TreeFilter.ANY_DIFF
                val found = mutableSetOf<String>()
                while (walk.next()) found.add(walk.pathString)
                found
            }
        }

    private fun switchTo(git: Git, name: String) {
        val repository = git.repository
        // Commits made on a detached HEAD would otherwise become unreachable.
        if (JGitRemotes.currentBranch(repository) == null) {
            repository.resolve(Constants.HEAD)?.let { backup(repository, it) }
        }
        val command = git.checkout().setName(Constants.R_HEADS + name)
        try {
            command.call()
        } catch (e: CheckoutConflictException) {
            throw GitFailure("dirtyWorktree", "Local files would be overwritten.")
        }
        if (command.result.status == CheckoutResult.Status.CONFLICTS) {
            throw GitFailure("dirtyWorktree", "Local files would be overwritten.")
        }
    }

    private fun backup(repository: Repository, id: ObjectId) {
        repository.updateRef("refs/tcode/backup/${System.currentTimeMillis()}").apply {
            setNewObjectId(id)
            forceUpdate()
        }
    }

    /** Reachable from HEAD or from the branch's own upstream. */
    private fun merged(repository: Repository, name: String, tip: ObjectId): Boolean {
        val config = repository.config
        val remote = config.getString(BRANCH, name, REMOTE)
        val merge = config.getString(BRANCH, name, MERGE)?.removePrefix(Constants.R_HEADS)
        val bases = listOfNotNull(
            repository.resolve(Constants.HEAD),
            if (remote != null && merge != null) {
                repository.exactRef("${Constants.R_REMOTES}$remote/$merge")?.objectId
            } else {
                null
            },
        )
        return RevWalk(repository).use { walk ->
            bases.any { base ->
                walk.reset()
                walk.isMergedInto(walk.parseCommit(tip), walk.parseCommit(base))
            }
        }
    }

    private fun createRef(repository: Repository, name: String, target: ObjectId) {
        val update = repository.updateRef(Constants.R_HEADS + name)
        update.setExpectedOldObjectId(ObjectId.zeroId())
        update.setNewObjectId(target)
        update.setRefLogMessage("branch: Created", false)
        val result = update.update()
        if (result != RefUpdate.Result.NEW) throw refused(result)
    }

    private fun requireFreeName(repository: Repository, name: String, renaming: String? = null) {
        if (name.startsWith("-") || name.startsWith("+") || name.startsWith("refs/") ||
            name == Constants.HEAD || name == "@" ||
            !Repository.isValidRefName(Constants.R_HEADS + name)
        ) {
            throw GitFailure("invalidArgument", "That is not a valid branch name.")
        }
        val taken = repository.refDatabase.getRefsByPrefix(Constants.R_HEADS)
            .map { it.name.removePrefix(Constants.R_HEADS) }
            .filter { it != renaming }
        val clash = taken.any {
            it.equals(name, ignoreCase = true) ||
                it.startsWith("$name/", ignoreCase = true) ||
                name.startsWith("$it/", ignoreCase = true)
        }
        if (clash) throw GitFailure("alreadyExists", "A branch with that name already exists.")
    }

    private fun local(repository: Repository, name: String): Ref =
        repository.exactRef(Constants.R_HEADS + name)?.takeIf { it.objectId != null }
            ?: throw missingBranch()

    private fun commit(repository: Repository, id: String): ObjectId {
        val missing = GitFailure("invalidArgument", "That commit does not exist.")
        if (!FULL_ID.matches(id)) throw missing
        return try {
            RevWalk(repository).use { it.parseCommit(ObjectId.fromString(id)).id }
        } catch (e: MissingObjectException) {
            throw missing
        } catch (e: IncorrectObjectTypeException) {
            throw missing
        }
    }

    private fun requireIdle(repository: Repository) {
        if (repository.repositoryState != RepositoryState.SAFE) {
            throw GitFailure("unsupported", "Finish or abort the merge or rebase first.")
        }
    }

    private fun remoteNames(repository: Repository): Set<String> =
        repository.config.getSubsections(REMOTE)

    /** The remote a tracking ref belongs to; the longest match wins. */
    private fun owner(remotes: Set<String>, ref: String): String? =
        remotes.filter { ref.startsWith("$it/") }.maxByOrNull { it.length }

    private fun freshConfig(repository: Repository): FileBasedConfig =
        FileBasedConfig(File(repository.directory, "config"), FS.DETECTED).apply { load() }

    private fun missingBranch() = GitFailure("invalidArgument", "That branch does not exist.")

    private fun refused(result: RefUpdate.Result): GitFailure =
        if (result == RefUpdate.Result.LOCK_FAILURE) {
            GitFailure("locked", "The repository is locked.")
        } else {
            GitFailure("engineError", "The branch could not be changed: $result")
        }

    private fun <T> open(path: String, block: (Git) -> T): T =
        JGitRepository.open(path).use { git ->
            JGitRepository.excludeAppFolder(git.repository)
            block(git)
        }
}
