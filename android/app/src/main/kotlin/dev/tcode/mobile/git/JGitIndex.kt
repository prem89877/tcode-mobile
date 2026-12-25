package dev.tcode.mobile.git

import org.eclipse.jgit.api.Git
import org.eclipse.jgit.api.Status
import org.eclipse.jgit.diff.DiffEntry
import org.eclipse.jgit.diff.RenameDetector
import org.eclipse.jgit.dircache.DirCacheIterator
import org.eclipse.jgit.lib.Repository
import org.eclipse.jgit.treewalk.CanonicalTreeParser
import org.eclipse.jgit.treewalk.TreeWalk
import org.eclipse.jgit.treewalk.filter.AndTreeFilter
import org.eclipse.jgit.treewalk.filter.PathFilterGroup
import org.eclipse.jgit.treewalk.filter.TreeFilter
import java.io.File

/**
 * Working-tree status and index changes. Nothing here writes to a file of the
 * work tree. Calls are serialized by the single worker thread of [GitPlugin].
 */
object JGitIndex {
    fun status(path: String): Map<String, Any?> = open(path) { git ->
        val status = git.status().call()
        mapOf(
            "branch" to git.repository.branch,
            "added" to status.added.sorted(),
            "changed" to status.changed.sorted(),
            "modified" to status.modified.sorted(),
            "removed" to status.removed.sorted(),
            "missing" to status.missing.sorted(),
            "untracked" to status.untracked.sorted(),
            "conflicting" to status.conflicting.sorted(),
            "entries" to entries(git.repository, status),
        )
    }

    fun stage(path: String, files: List<String>) = open(path) { git ->
        add(git, checked(git, files))
    }

    fun stageAll(path: String) = open(path) { git ->
        val status = git.status().call()
        if (status.conflicting.isEmpty()) {
            add(git, listOf("."))
        } else {
            // Conflicts are resolved one file at a time, never by "stage all".
            val files = status.modified + status.missing + status.untracked
            add(git, (files - status.conflicting).toList())
        }
    }

    fun unstage(path: String, files: List<String>) = open(path) { git ->
        val wanted = checked(git, files)
        val cache = git.repository.readDirCache()
        val unmerged = (0 until cache.entryCount).map { cache.getEntry(it) }
            .filter { it.stage != 0 }.map { it.pathString }
        if (unmerged.any { u -> wanted.any { u == it || u.startsWith("$it/") } }) {
            throw GitFailure("conflict", "Resolve the conflict by staging the file.")
        }
        reset(git, wanted)
    }

    fun unstageAll(path: String) = open(path) { git ->
        val status = git.status().call()
        // Always by path: a reset without paths would also drop a merge in progress.
        reset(git, (status.added + status.changed + status.removed - status.conflicting).toList())
    }

    private fun <T> open(path: String, block: (Git) -> T): T =
        JGitRepository.open(path).use { git ->
            JGitRepository.excludeAppFolder(git.repository)
            block(git)
        }

    private fun add(git: Git, files: List<String>) {
        if (files.isEmpty()) return
        // Two passes: new and changed files, then deletions of tracked ones.
        for (update in listOf(false, true)) {
            val command = git.add().setUpdate(update)
            files.forEach { command.addFilepattern(it) }
            command.call()
        }
    }

    private fun reset(git: Git, files: List<String>) {
        // An empty list would mean "reset everything" to JGit.
        if (files.isEmpty()) return
        val command = git.reset()
        files.forEach { command.addPath(it) }
        command.call()
    }

    /** Repository-relative literal paths only; nothing outside the work tree. */
    private fun checked(git: Git, files: List<String>): List<String> {
        val root = git.repository.workTree.canonicalFile
        return files.onEach { file ->
            val parts = file.split('/')
            val bad = file.isEmpty() || '\u0000' in file ||
                parts.any { it.isEmpty() || it == "." || it == ".." } ||
                parts.any { it.equals(".git", ignoreCase = true) }
            // The parent is resolved so that a linked folder cannot lead outside.
            val parent = if (bad) null else File(root, file).parentFile?.canonicalFile
            if (parent == null || (parent != root && !parent.path.startsWith(root.path + "/"))) {
                throw GitFailure("invalidArgument", "That path is not inside the repository.")
            }
        }
    }

    private fun entries(repository: Repository, status: Status): List<Map<String, Any?>> {
        val conflicts = status.conflictingStageState
        val paths = sortedSetOf<String>()
        listOf(
            status.added, status.changed, status.removed, status.modified,
            status.missing, status.untracked, status.conflicting,
        ).forEach { paths.addAll(it) }

        val moves = moves(repository, status).associateBy { it.newPath }
        val renamedFrom = moves.values
            .filter { it.changeType == DiffEntry.ChangeType.RENAME }
            .map { it.oldPath }.toSet()

        return paths.mapNotNull { path ->
            val conflict = conflicts[path]?.name
            val move = moves[path]
            var staged = when {
                conflict != null -> null
                move?.changeType == DiffEntry.ChangeType.RENAME -> "renamed"
                move?.changeType == DiffEntry.ChangeType.COPY -> "copied"
                path in status.added -> "added"
                path in status.changed -> "modified"
                path in status.removed -> "deleted"
                else -> null
            }
            val unstaged = when {
                conflict != null -> null
                path in status.modified -> "modified"
                path in status.missing -> "deleted"
                path in status.untracked -> "untracked"
                else -> null
            }
            // The old side of a rename is part of the renamed entry.
            if (path in renamedFrom && staged == "deleted") staged = null
            if (staged == null && unstaged == null && conflict == null) {
                null
            } else {
                mapOf(
                    "path" to path,
                    "oldPath" to move?.oldPath,
                    "staged" to staged,
                    "unstaged" to unstaged,
                    "conflict" to conflict,
                )
            }
        }
    }

    /** Renames and copies between HEAD and the index, by content. */
    private fun moves(repository: Repository, status: Status): List<DiffEntry> {
        if (status.added.isEmpty() || status.removed.isEmpty()) return emptyList()
        val head = repository.resolve("HEAD^{tree}") ?: return emptyList()
        return TreeWalk(repository).use { walk ->
            val tree = CanonicalTreeParser()
            tree.reset(walk.objectReader, head)
            walk.addTree(tree)
            walk.addTree(DirCacheIterator(repository.readDirCache()))
            walk.isRecursive = true
            walk.filter = AndTreeFilter.create(
                PathFilterGroup.createFromStrings(status.added + status.removed),
                TreeFilter.ANY_DIFF,
            )
            val detector = RenameDetector(repository)
            detector.addAll(DiffEntry.scan(walk))
            detector.compute().filter {
                it.changeType == DiffEntry.ChangeType.RENAME ||
                    it.changeType == DiffEntry.ChangeType.COPY
            }
        }
    }
}
