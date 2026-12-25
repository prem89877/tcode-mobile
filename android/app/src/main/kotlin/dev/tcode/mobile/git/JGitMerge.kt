package dev.tcode.mobile.git

import org.eclipse.jgit.api.Git
import org.eclipse.jgit.api.MergeCommand
import org.eclipse.jgit.api.MergeResult
import org.eclipse.jgit.api.ResetCommand
import org.eclipse.jgit.api.errors.CheckoutConflictException
import org.eclipse.jgit.lib.Constants
import org.eclipse.jgit.lib.ObjectId
import org.eclipse.jgit.lib.Ref
import org.eclipse.jgit.lib.Repository
import org.eclipse.jgit.lib.RepositoryState
import org.eclipse.jgit.merge.MergeStrategy
import org.eclipse.jgit.revwalk.RevWalk
import org.eclipse.jgit.revwalk.filter.RevFilter
import org.eclipse.jgit.treewalk.TreeWalk
import org.eclipse.jgit.treewalk.filter.TreeFilter
import java.io.File

/**
 * Branch merges, merge state and abort. Runs on the single local worker of
 * [GitPlugin], so no other local change can interleave.
 *
 * A merge never commits: a true merge stops with `MERGE_HEAD` set, and the
 * normal commit ([JGitHistory.commit]) concludes it. All state is read and
 * written through JGit.
 */
object JGitMerge {
    private const val MAX_LISTED = 500

    private val MODES = mapOf(
        "auto" to MergeCommand.FastForwardMode.FF,
        "fastForwardOnly" to MergeCommand.FastForwardMode.FF_ONLY,
        "noFastForward" to MergeCommand.FastForwardMode.NO_FF,
    )

    /** [ref] is a full name under `refs/heads/` or `refs/remotes/`. */
    fun merge(
        path: String,
        ref: String,
        mode: String,
        cancelled: () -> Boolean,
    ): Map<String, Any?> = open(path) { git ->
        val repository = git.repository
        val fastForward = MODES[mode]
            ?: throw GitFailure("invalidArgument", "Unknown merge mode.")
        requireNoOperation(repository)
        if (File(repository.directory, "index.lock").exists()) {
            throw GitFailure("locked", "The repository is locked.")
        }
        if (JGitRemotes.currentBranch(repository) == null) {
            throw GitFailure("unsupported", "Switch to a branch before merging.")
        }
        val head = repository.resolve(Constants.HEAD)
            ?: throw GitFailure("unsupported", "This branch has no commit yet.")
        val source = source(repository, ref)
        val theirs = source.objectId

        val (upToDate, forward) = RevWalk(repository).use { walk ->
            val ours = walk.parseCommit(head)
            val other = walk.parseCommit(theirs)
            val behind = walk.isMergedInto(other, ours)
            walk.reset()
            behind to walk.isMergedInto(ours, other)
        }
        if (upToDate) return@open answer("upToDate", head = head.name)
        if (bases(repository, head, theirs).isEmpty()) {
            throw GitFailure("unsupported", "The branches have no common history.")
        }
        if (!forward && fastForward == MergeCommand.FastForwardMode.FF_ONLY) {
            throw GitFailure("diverged", "Both sides have new commits.")
        }

        // Required clean, so that abort can restore exactly what was there.
        val status = git.status().call()
        if (status.conflicting.isNotEmpty()) {
            throw GitFailure("conflict", "Resolve the conflicts first.")
        }
        if (status.hasUncommittedChanges()) {
            throw GitFailure("dirtyWorktree", "Commit or discard your changes before merging.")
        }
        val inTheWay = JGitHistory.blocked(repository, theirs, indexed(repository))
        if (inTheWay.isNotEmpty()) {
            throw GitFailure(
                "dirtyWorktree",
                "Untracked files would be overwritten: " + inTheWay.take(5).joinToString(),
            )
        }
        // The last point where stopping leaves nothing half done.
        if (cancelled()) throw GitFailure("cancelled", "Cancelled.")

        val result = try {
            git.merge()
                .include(source)
                .setStrategy(MergeStrategy.RECURSIVE)
                .setFastForward(fastForward)
                .setCommit(false)
                .call()
        } catch (e: CheckoutConflictException) {
            throw GitFailure("dirtyWorktree", "Local files would be overwritten.")
        }
        val now = repository.resolve(Constants.HEAD)?.name
        when (result.mergeStatus) {
            MergeResult.MergeStatus.ALREADY_UP_TO_DATE -> answer("upToDate", head = now)
            MergeResult.MergeStatus.FAST_FORWARD,
            MergeResult.MergeStatus.FAST_FORWARD_SQUASHED,
            -> answer("completed", head = now, fastForward = true)
            MergeResult.MergeStatus.MERGED_NOT_COMMITTED,
            MergeResult.MergeStatus.MERGED,
            -> answer("completed", head = now)
            MergeResult.MergeStatus.CONFLICTING -> answer(
                "conflicts",
                head = now,
                conflicts = result.conflicts?.keys?.sorted()?.take(MAX_LISTED).orEmpty(),
            )
            MergeResult.MergeStatus.CHECKOUT_CONFLICT ->
                throw GitFailure("dirtyWorktree", "Local files would be overwritten.")
            else -> answer(
                "failed",
                head = now,
                reason = result.mergeStatus.toString() +
                    result.failingPaths?.keys?.sorted()?.take(5)
                        ?.joinToString(prefix = ": ").orEmpty(),
            )
        }
    }

    /** What is in progress, if anything. Writes nothing to the repository. */
    fun state(path: String): Map<String, Any?> = open(path) { git ->
        val repository = git.repository
        val state = repository.repositoryState
        val merging = isMerging(state)
        val mergeHead = if (merging) mergeHead(repository) else null
        val conflicts = if (state == RepositoryState.SAFE) {
            emptyList()
        } else {
            git.status().call().conflicting.sorted().take(MAX_LISTED)
        }
        mapOf(
            "state" to state.name,
            "branch" to JGitRemotes.currentBranch(repository),
            "head" to repository.resolve(Constants.HEAD)?.name,
            "mergeHead" to mergeHead?.name,
            "message" to if (merging) {
                runCatching { repository.readMergeCommitMsg() }.getOrNull()
            } else {
                null
            },
            "conflicts" to conflicts,
            // False when MERGE_HEAD is there but cannot be used.
            "valid" to (!merging || mergeHead != null),
        )
    }

    /**
     * Returns HEAD, index and work tree to how they were before the merge.
     * Refused when that would also throw away changes the merge did not make.
     */
    fun abort(path: String): Map<String, Any?> = open(path) { git ->
        val repository = git.repository
        if (!isMerging(repository.repositoryState)) {
            throw GitFailure("unsupported", "There is no merge to abort.")
        }
        val head = repository.resolve(Constants.HEAD)
            ?: throw GitFailure("corrupt", "HEAD cannot be read.")
        val theirs = mergeHead(repository)
        val touched = if (theirs == null) {
            emptySet()
        } else {
            val bases = bases(repository, head, theirs).ifEmpty { listOf(head) }
            bases.flatMap { changedPaths(repository, it, theirs) }.toSet()
        }
        val status = git.status().call()
        val changed = status.added + status.changed + status.removed +
            status.modified + status.missing + status.conflicting
        val lost = changed.filter { it !in touched }.toMutableSet()
        // Files outside the index that restoring HEAD would overwrite.
        lost.addAll(JGitHistory.blocked(repository, head, indexed(repository)))
        if (lost.isNotEmpty()) {
            throw GitFailure(
                "dirtyWorktree",
                "Aborting would lose changes made outside the merge. Commit or move " +
                    "these first: " + lost.sorted().take(5).joinToString(),
            )
        }
        git.reset().setMode(ResetCommand.ResetType.HARD).setRef(Constants.HEAD).call()
        answer("aborted", head = head.name)
    }

    private fun answer(
        outcome: String,
        head: String?,
        fastForward: Boolean = false,
        conflicts: List<String> = emptyList(),
        reason: String? = null,
    ): Map<String, Any?> = mapOf(
        "outcome" to outcome,
        "head" to head,
        "fastForward" to fastForward,
        "conflicts" to conflicts,
        "reason" to reason,
    )

    private fun requireNoOperation(repository: Repository) {
        val state = repository.repositoryState
        if (state == RepositoryState.SAFE) return
        throw GitFailure(
            "unsupported",
            if (isMerging(state)) {
                "A merge is already in progress. Commit or abort it first."
            } else {
                "Finish or abort the current operation first (${state.description})."
            },
        )
    }

    private fun isMerging(state: RepositoryState) =
        state == RepositoryState.MERGING || state == RepositoryState.MERGING_RESOLVED

    /** Null when `MERGE_HEAD` is unreadable or names no commit. */
    private fun mergeHead(repository: Repository): ObjectId? = runCatching {
        repository.readMergeHeads()?.singleOrNull()?.let { id ->
            RevWalk(repository).use { it.parseCommit(id).id }
        }
    }.getOrNull()

    private fun source(repository: Repository, name: String): Ref {
        val missing = GitFailure("invalidArgument", "That branch does not exist.")
        if (!name.startsWith(Constants.R_HEADS) && !name.startsWith(Constants.R_REMOTES)) {
            throw missing
        }
        return repository.exactRef(name)?.takeIf { !it.isSymbolic && it.objectId != null }
            ?: throw missing
    }

    private fun bases(repository: Repository, a: ObjectId, b: ObjectId): List<ObjectId> =
        RevWalk(repository).use { walk ->
            walk.revFilter = RevFilter.MERGE_BASE
            walk.markStart(walk.parseCommit(a))
            walk.markStart(walk.parseCommit(b))
            walk.map { it.id }
        }

    private fun changedPaths(repository: Repository, from: ObjectId, to: ObjectId): Set<String> =
        RevWalk(repository).use { revisions ->
            TreeWalk(repository).use { walk ->
                walk.addTree(revisions.parseCommit(from).tree)
                walk.addTree(revisions.parseCommit(to).tree)
                walk.isRecursive = true
                walk.filter = TreeFilter.ANY_DIFF
                val found = mutableSetOf<String>()
                while (walk.next()) found.add(walk.pathString)
                found
            }
        }

    private fun indexed(repository: Repository): Set<String> {
        val cache = repository.readDirCache()
        return (0 until cache.entryCount).map { cache.getEntry(it).pathString }.toSet()
    }

    private fun <T> open(path: String, block: (Git) -> T): T =
        JGitRepository.open(path).use { git ->
            JGitRepository.excludeAppFolder(git.repository)
            block(git)
        }
}
