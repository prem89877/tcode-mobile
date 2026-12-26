package dev.tcode.mobile.git

import org.eclipse.jgit.api.CheckoutCommand
import org.eclipse.jgit.api.Git
import org.eclipse.jgit.diff.RawText
import org.eclipse.jgit.dircache.DirCacheEntry
import org.eclipse.jgit.lib.Constants
import org.eclipse.jgit.lib.FileMode
import org.eclipse.jgit.lib.Repository
import org.eclipse.jgit.lib.RepositoryState
import java.io.File

/**
 * The unmerged index entries of one path, and "take ours / theirs". Stage 1 is
 * the merge base, 2 is ours, 3 is theirs. Runs on the single local worker of
 * [GitPlugin].
 */
object JGitConflicts {
    private const val MAX_TEXT = 256 * 1024

    /** Reads blobs from the object database. Writes nothing. */
    fun detail(path: String, file: String): Map<String, Any?> = open(path) { git ->
        val repository = git.repository
        val stages = stages(repository, file)
        mapOf(
            "path" to file,
            "base" to side(repository, stages[DirCacheEntry.STAGE_1]),
            "ours" to side(repository, stages[DirCacheEntry.STAGE_2]),
            "theirs" to side(repository, stages[DirCacheEntry.STAGE_3]),
            "workingExists" to File(repository.workTree, file).isFile,
            // Ours is HEAD and theirs the incoming change, except during a rebase.
            "canAccept" to canTake(repository.repositoryState),
        )
    }

    /**
     * Replaces the work tree file with one side and marks the path resolved.
     * A side that has no entry deleted the file, so taking it removes it.
     */
    fun resolve(path: String, file: String, side: String) = open(path) { git ->
        val repository = git.repository
        val (number, stage) = when (side) {
            "ours" -> DirCacheEntry.STAGE_2 to CheckoutCommand.Stage.OURS
            "theirs" -> DirCacheEntry.STAGE_3 to CheckoutCommand.Stage.THEIRS
            else -> throw GitFailure("invalidArgument", "Unknown side.")
        }
        if (!canTake(repository.repositoryState)) {
            throw GitFailure("unsupported", "Taking a side is not supported during this operation.")
        }
        if (File(repository.directory, "index.lock").exists()) {
            throw GitFailure("locked", "The repository is locked.")
        }
        val stages = stages(repository, file)
        if (stages.values.any { !isRegular(it) }) {
            throw GitFailure("unsupported", "Links and submodules cannot be resolved here.")
        }
        if (stages.containsKey(number)) {
            git.checkout().setStage(stage).addPath(file).call()
            git.add().addFilepattern(file).call()
        } else {
            git.rm().addFilepattern(file).call()
        }
        Unit
    }

    /** Only paths that are unmerged in the index are accepted. */
    private fun stages(repository: Repository, file: String): Map<Int, DirCacheEntry> {
        val cache = repository.readDirCache()
        val found = (0 until cache.entryCount).map { cache.getEntry(it) }
            .filter { it.stage != 0 && it.pathString == file }
            .associateBy { it.stage }
        if (found.isEmpty()) {
            throw GitFailure("invalidArgument", "That file has no conflict.")
        }
        return found
    }

    private fun isRegular(entry: DirCacheEntry) =
        entry.fileMode == FileMode.REGULAR_FILE || entry.fileMode == FileMode.EXECUTABLE_FILE

    private fun side(repository: Repository, entry: DirCacheEntry?): Map<String, Any?>? {
        if (entry == null) return null
        if (!isRegular(entry)) {
            return mapOf("size" to 0L, "binary" to true, "text" to null)
        }
        val loader = repository.open(entry.objectId, Constants.OBJ_BLOB)
        val size = loader.size
        // Never load a large blob whole; its start decides whether it is binary.
        val head = loader.openStream().use { stream ->
            val buffer = ByteArray(minOf(size, MAX_TEXT.toLong()).toInt())
            var read = 0
            while (read < buffer.size) {
                val count = stream.read(buffer, read, buffer.size - read)
                if (count < 0) break
                read += count
            }
            buffer.copyOf(read)
        }
        val binary = RawText.isBinary(head)
        return mapOf(
            "size" to size,
            "binary" to binary,
            "text" to if (binary || size > MAX_TEXT) null else String(head, Charsets.UTF_8),
        )
    }

    /** SAFE with unmerged paths is what a stash apply leaves. */
    private fun canTake(state: RepositoryState) = state == RepositoryState.SAFE ||
        state == RepositoryState.MERGING || state == RepositoryState.MERGING_RESOLVED ||
        state == RepositoryState.CHERRY_PICKING ||
        state == RepositoryState.CHERRY_PICKING_RESOLVED ||
        state == RepositoryState.REVERTING || state == RepositoryState.REVERTING_RESOLVED

    private fun <T> open(path: String, block: (Git) -> T): T =
        JGitRepository.open(path).use { git ->
            JGitRepository.excludeAppFolder(git.repository)
            block(git)
        }
}
