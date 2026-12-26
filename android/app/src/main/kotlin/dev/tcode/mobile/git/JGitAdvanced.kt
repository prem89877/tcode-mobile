package dev.tcode.mobile.git

import org.eclipse.jgit.api.CherryPickResult
import org.eclipse.jgit.api.Git
import org.eclipse.jgit.api.ResetCommand
import org.eclipse.jgit.api.errors.CheckoutConflictException
import org.eclipse.jgit.api.errors.StashApplyFailureException
import org.eclipse.jgit.lib.Constants
import org.eclipse.jgit.lib.PersonIdent
import org.eclipse.jgit.lib.Repository
import org.eclipse.jgit.lib.RepositoryState
import org.eclipse.jgit.revwalk.RevCommit
import org.eclipse.jgit.revwalk.RevSort
import org.eclipse.jgit.revwalk.RevWalk
import org.eclipse.jgit.treewalk.TreeWalk
import org.eclipse.jgit.treewalk.filter.TreeFilter
import java.io.File

/**
 * Stash, revert and cherry-pick. Runs on the single local worker of [GitPlugin],
 * so operations that change the index, work tree or refs never interleave.
 */
object JGitAdvanced {
    private const val MAX_LISTED = 100

    /** Names the stash whose apply left conflicts; Git itself records nothing. */
    private const val MARKER = "tcode-stash-apply"

    fun stashList(path: String): List<Map<String, Any?>> = open(path) { git ->
        git.stashList().call().map { describe(it) }
    }

    /** The files a stash holds. */
    fun stashShow(path: String, id: String): List<String> = open(path) { git ->
        val stash = stash(git, id).second
        touched(git.repository, stash).sorted().take(500)
    }

    fun stashCreate(path: String, message: String, untracked: Boolean): Unit = open(path) { git ->
        requireIdle(git)
        val create = git.stashCreate()
            .setPerson(person(git.repository))
            .setIncludeUntracked(untracked)
        if (message.isNotBlank()) {
            // JGit runs the text through MessageFormat.
            val literal = message.trim().replace("'", "''")
                .replace(Regex("[{}]")) { "'${it.value}'" }
            create.setWorkingDirectoryMessage(literal)
        }
        if (create.call() == null) {
            throw GitFailure("nothingToCommit", "There are no changes to stash.")
        }
    }

    /** With [drop] (pop) the stash is removed only if it applied without conflicts. */
    fun stashApply(path: String, id: String, drop: Boolean): Map<String, Any?> = open(path) { git ->
        val repository = git.repository
        requireIdle(git)
        requireClean(git)
        val stash = stash(git, id).second
        requireNoneInTheWay(repository, touched(repository, stash))
        val marker = File(repository.directory, MARKER)
        marker.writeText(stash.name)
        var failed = false
        try {
            git.stashApply().setStashRef(stash.name).call()
        } catch (e: StashApplyFailureException) {
            failed = true
        } catch (e: CheckoutConflictException) {
            marker.delete()
            throw GitFailure("dirtyWorktree", "Local files would be overwritten.")
        }
        val conflicts = git.status().call().conflicting.sorted()
        if (conflicts.isNotEmpty()) return@open answer("conflicts", conflicts)
        marker.delete()
        if (failed) {
            throw GitFailure("engineError", "The stash could not be applied. It was kept.")
        }
        if (drop) dropStash(git, stash.name)
        answer("completed")
    }

    fun stashDrop(path: String, id: String): Unit = open(path) { git -> dropStash(git, id) }

    /** Recent commits of every branch, and whether the current one has them. */
    fun commits(path: String): List<Map<String, Any?>> = open(path) { git ->
        val repository = git.repository
        val head = repository.resolve(Constants.HEAD)
        val tips = (repository.refDatabase.getRefsByPrefix(Constants.R_HEADS) +
            repository.refDatabase.getRefsByPrefix(Constants.R_REMOTES))
            .filter { !it.isSymbolic }
            .mapNotNull { it.objectId } + listOfNotNull(head)
        val found = RevWalk(repository).use { walk ->
            for (tip in tips) walk.markStart(walk.parseCommit(tip))
            walk.sort(RevSort.COMMIT_TIME_DESC)
            walk.asSequence().take(MAX_LISTED).toList()
        }
        RevWalk(repository).use { check ->
            found.map { commit ->
                check.reset()
                val inHead = head != null &&
                    check.isMergedInto(check.parseCommit(commit.id), check.parseCommit(head))
                describe(commit) + mapOf("inHead" to inHead, "parents" to commit.parentCount)
            }
        }
    }

    /** Commits the inverse of [id] on the current branch. */
    fun revert(path: String, id: String): Map<String, Any?> = open(path) { git ->
        val commit = prepare(git, id)
        val head = git.repository.resolve(Constants.HEAD)
        val command = git.revert().include(commit)
        val made = try {
            command.call()
        } catch (e: CheckoutConflictException) {
            throw GitFailure("dirtyWorktree", "Local files would be overwritten.")
        }
        val conflicts = git.status().call().conflicting.sorted()
        when {
            conflicts.isNotEmpty() -> answer("conflicts", conflicts)
            made == null || command.failingResult != null ->
                throw GitFailure("dirtyWorktree", "The commit could not be reverted.")
            git.repository.resolve(Constants.HEAD) == head -> answer("empty")
            else -> answer("completed")
        }
    }

    /** Applies the change of [id] as a new commit with the original author. */
    fun cherryPick(path: String, id: String): Map<String, Any?> = open(path) { git ->
        val commit = prepare(git, id)
        val head = git.repository.resolve(Constants.HEAD)
        val result = try {
            git.cherryPick().include(commit).call()
        } catch (e: CheckoutConflictException) {
            throw GitFailure("dirtyWorktree", "Local files would be overwritten.")
        }
        when (result.status) {
            CherryPickResult.CherryPickStatus.CONFLICTING ->
                answer("conflicts", git.status().call().conflicting.sorted())
            CherryPickResult.CherryPickStatus.FAILED ->
                throw GitFailure("dirtyWorktree", "The commit could not be applied.")
            else -> answer(
                if (git.repository.resolve(Constants.HEAD) == head) "empty" else "completed",
            )
        }
    }

    /** What is waiting to be finished. Only forgets a finished stash marker. */
    fun state(path: String): Map<String, Any?> = open(path) { git ->
        val repository = git.repository
        val state = repository.repositoryState
        val conflicts = git.status().call().conflicting.sorted()
        val marker = File(repository.directory, MARKER)
        val kind = when {
            isCherryPick(state) -> "cherryPick"
            isRevert(state) -> "revert"
            state == RepositoryState.SAFE && conflicts.isNotEmpty() ->
                if (marker.isFile) "stash" else "unmerged"
            state == RepositoryState.SAFE -> {
                marker.delete()
                "none"
            }
            else -> "other"
        }
        mapOf(
            "kind" to kind,
            "conflicts" to conflicts,
            "message" to if (kind == "cherryPick" || kind == "revert") {
                repository.readMergeCommitMsg()
            } else {
                null
            },
        )
    }

    /**
     * Undoes a stopped revert, cherry-pick or stash apply. Refused when that
     * would also throw away changes the operation did not make.
     */
    fun abort(path: String): Unit = open(path) { git ->
        val repository = git.repository
        val state = repository.repositoryState
        val marker = File(repository.directory, MARKER)
        val source = when {
            isCherryPick(state) -> repository.readCherryPickHead()
            isRevert(state) -> repository.readRevertHead()
            state == RepositoryState.SAFE && marker.isFile ->
                repository.resolve(marker.readText().trim())
            else -> null
        } ?: throw GitFailure("unsupported", "There is nothing to abort.")
        val mine = RevWalk(repository).use { touched(repository, it.parseCommit(source)) }
        val status = git.status().call()
        val lost = (status.added + status.changed + status.removed + status.modified +
            status.missing + status.conflicting).filter { it !in mine }
        if (lost.isNotEmpty()) {
            throw GitFailure(
                "dirtyWorktree",
                "Aborting would lose other changes. Commit or move these first: " +
                    lost.sorted().take(5).joinToString(),
            )
        }
        git.reset().setMode(ResetCommand.ResetType.HARD).setRef(Constants.HEAD).call()
        marker.delete()
        Unit
    }

    /** Paths a commit changes from its first parent; a stash adds untracked ones. */
    private fun touched(repository: Repository, commit: RevCommit): Set<String> =
        RevWalk(repository).use { walk ->
            val full = walk.parseCommit(commit.id)
            val found = mutableSetOf<String>()
            if (full.parentCount > 0) {
                TreeWalk(repository).use { tree ->
                    tree.addTree(walk.parseCommit(full.getParent(0).id).tree)
                    tree.addTree(full.tree)
                    tree.isRecursive = true
                    tree.filter = TreeFilter.ANY_DIFF
                    while (tree.next()) found.add(tree.pathString)
                }
            }
            // Only a stash has three parents here: the third holds untracked files.
            if (full.parentCount == 3) {
                TreeWalk(repository).use { tree ->
                    tree.addTree(walk.parseCommit(full.getParent(2).id).tree)
                    tree.isRecursive = true
                    while (tree.next()) found.add(tree.pathString)
                }
            }
            found
        }

    private fun prepare(git: Git, id: String): RevCommit {
        val repository = git.repository
        requireIdle(git)
        requireClean(git)
        person(repository)
        val objectId = repository.resolve("$id^{commit}")
            ?: throw GitFailure("invalidArgument", "That commit does not exist.")
        val commit = RevWalk(repository).use { it.parseCommit(objectId) }
        if (commit.parentCount != 1) {
            throw GitFailure("unsupported", "Merge commits and the first commit are not supported.")
        }
        requireNoneInTheWay(repository, touched(repository, commit))
        return commit
    }

    private fun requireIdle(git: Git) {
        val repository = git.repository
        if (repository.repositoryState != RepositoryState.SAFE) {
            throw GitFailure("unsupported", "Finish or abort the current operation first.")
        }
        if (git.status().call().conflicting.isNotEmpty()) {
            throw GitFailure("conflict", "Resolve the conflicts first.")
        }
        if (File(repository.directory, "index.lock").exists()) {
            throw GitFailure("locked", "The repository is locked.")
        }
        if (repository.resolve(Constants.HEAD) == null) {
            throw GitFailure("unsupported", "This branch has no commit yet.")
        }
    }

    private fun requireClean(git: Git) {
        if (git.status().call().hasUncommittedChanges()) {
            throw GitFailure("dirtyWorktree", "Commit or stash your changes first.")
        }
    }

    /** A file Git does not track, standing where the operation would write. */
    private fun requireNoneInTheWay(repository: Repository, paths: Set<String>) {
        val cache = repository.readDirCache()
        val indexed = (0 until cache.entryCount).map { cache.getEntry(it).pathString }.toSet()
        val inTheWay = paths.filter { it !in indexed && File(repository.workTree, it).exists() }
        if (inTheWay.isNotEmpty()) {
            throw GitFailure(
                "dirtyWorktree",
                "Untracked files would be overwritten: " + inTheWay.sorted().take(5).joinToString(),
            )
        }
    }

    private fun person(repository: Repository): PersonIdent {
        val name = repository.config.getString("user", null, "name")
        val email = repository.config.getString("user", null, "email")
        if (name.isNullOrBlank() || email.isNullOrBlank()) {
            throw GitFailure("missingIdentity", "Set a name and email for this repository.")
        }
        return PersonIdent(name, email)
    }

    /** Looked up by id, so a list that moved cannot select another stash. */
    private fun stash(git: Git, id: String): Pair<Int, RevCommit> {
        val all = git.stashList().call().toList()
        val index = all.indexOfFirst { it.name == id }
        if (index < 0) throw GitFailure("invalidArgument", "That stash no longer exists.")
        return index to all[index]
    }

    private fun dropStash(git: Git, id: String) {
        git.stashDrop().setStashRef(stash(git, id).first).call()
    }

    private fun describe(commit: RevCommit): Map<String, Any?> = mapOf(
        "id" to commit.name,
        "summary" to commit.shortMessage,
        "author" to commit.authorIdent.name,
        "time" to commit.commitTime * 1000L,
    )

    private fun answer(outcome: String, conflicts: List<String> = emptyList()) =
        mapOf("outcome" to outcome, "conflicts" to conflicts)

    private fun isCherryPick(state: RepositoryState) =
        state == RepositoryState.CHERRY_PICKING || state == RepositoryState.CHERRY_PICKING_RESOLVED

    private fun isRevert(state: RepositoryState) =
        state == RepositoryState.REVERTING || state == RepositoryState.REVERTING_RESOLVED

    private fun <T> open(path: String, block: (Git) -> T): T =
        JGitRepository.open(path).use { git ->
            JGitRepository.excludeAppFolder(git.repository)
            block(git)
        }
}
