package dev.tcode.mobile.git

import org.eclipse.jgit.api.Git
import org.eclipse.jgit.api.ResetCommand
import org.eclipse.jgit.diff.DiffEntry
import org.eclipse.jgit.diff.DiffFormatter
import org.eclipse.jgit.diff.Edit
import org.eclipse.jgit.diff.HistogramDiff
import org.eclipse.jgit.diff.RawText
import org.eclipse.jgit.diff.RawTextComparator
import org.eclipse.jgit.dircache.DirCacheIterator
import org.eclipse.jgit.errors.IncorrectObjectTypeException
import org.eclipse.jgit.errors.MissingObjectException
import org.eclipse.jgit.lib.Constants
import org.eclipse.jgit.lib.FileMode
import org.eclipse.jgit.lib.ObjectId
import org.eclipse.jgit.lib.ObjectInserter
import org.eclipse.jgit.lib.PersonIdent
import org.eclipse.jgit.lib.Repository
import org.eclipse.jgit.lib.RepositoryState
import org.eclipse.jgit.revwalk.RevCommit
import org.eclipse.jgit.revwalk.RevSort
import org.eclipse.jgit.revwalk.RevWalk
import org.eclipse.jgit.storage.file.FileBasedConfig
import org.eclipse.jgit.treewalk.AbstractTreeIterator
import org.eclipse.jgit.treewalk.CanonicalTreeParser
import org.eclipse.jgit.treewalk.EmptyTreeIterator
import org.eclipse.jgit.treewalk.FileTreeIterator
import org.eclipse.jgit.treewalk.TreeWalk
import org.eclipse.jgit.util.FS
import org.eclipse.jgit.util.io.DisabledOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.file.Files
import java.security.MessageDigest

/**
 * Identity, commit of the index, diffs, history and reset. Arguments go to
 * JGit as values; nothing is ever run through a shell. Calls are serialized by
 * the single worker thread of [GitPlugin].
 */
object JGitHistory {
    private const val MAX_FILE_BYTES = 1L * 1024 * 1024
    private const val MAX_FILES = 200
    private const val MAX_DIFF_LINES = 5000
    private const val MAX_LINE_CHARS = 2000
    private const val MAX_COMMIT_FILES = 50
    private const val MAX_MESSAGE_CHARS = 10_000
    private const val MAX_LOG = 100
    private const val MAX_DROPPED = 1000
    private const val CONTEXT = 3
    private val FULL_ID = Regex("^[0-9a-f]{40}$")

    // Identity and commit

    fun identity(path: String): Map<String, Any?> = open(path) { git ->
        val config = git.repository.config
        mapOf(
            "name" to config.getString("user", null, "name"),
            "email" to config.getString("user", null, "email"),
        )
    }

    /** Writes `user.name` and `user.email` to `.git/config` only. */
    fun setIdentity(path: String, name: String, email: String) = open(path) { git ->
        if (!validIdentity(name) || !validIdentity(email)) {
            throw GitFailure("invalidArgument", "Enter a name and email without < > or line breaks.")
        }
        // A fresh copy: the open repository's config holds in-memory overrides.
        val config = FileBasedConfig(File(git.repository.directory, "config"), FS.DETECTED)
        config.load()
        config.setString("user", null, "name", name.trim())
        config.setString("user", null, "email", email.trim())
        config.save()
    }

    /** Commits what is staged, as the identity saved in the repository. */
    fun commit(path: String, message: String): Map<String, Any?> = open(path) { git ->
        if (message.isBlank()) {
            throw GitFailure("invalidArgument", "Enter a commit message.")
        }
        val repository = git.repository
        val state = repository.repositoryState
        val status = git.status().call()
        if (status.conflicting.isNotEmpty()) {
            throw GitFailure("conflict", "Resolve the conflicts before committing.")
        }
        val concluding = state == RepositoryState.MERGING_RESOLVED ||
            state == RepositoryState.CHERRY_PICKING_RESOLVED ||
            state == RepositoryState.REVERTING_RESOLVED
        if (state != RepositoryState.SAFE && !concluding) {
            throw GitFailure("unsupported", "Committing during this operation is not supported.")
        }
        if (state != RepositoryState.MERGING_RESOLVED && status.added.isEmpty() && status.changed.isEmpty() &&
            status.removed.isEmpty()
        ) {
            throw GitFailure(
                "nothingToCommit",
                if (concluding) "The change is empty. Abort instead." else "Nothing is staged.",
            )
        }
        val name = repository.config.getString("user", null, "name")
        val email = repository.config.getString("user", null, "email")
        if (name == null || email == null || !validIdentity(name) || !validIdentity(email)) {
            throw GitFailure("missingIdentity", "Set a name and email for this repository.")
        }
        val person = PersonIdent(name, email)
        // A finished cherry-pick keeps who wrote the change.
        val author = repository.readCherryPickHead()?.let { id ->
            RevWalk(repository).use { it.parseCommit(id).authorIdent }
        } ?: person
        val commit = git.commit()
            .setMessage(message)
            .setAuthor(author)
            .setCommitter(person)
            .setNoVerify(true)
            .setSign(false)
            .call()
        mapOf("id" to commit.name, "message" to commit.fullMessage)
    }

    private fun validIdentity(value: String) =
        value.isNotBlank() && value.none { it == '<' || it == '>' || it == '\n' || it == '\r' || it == '\u0000' }

    // Diff

    /** HEAD to index when [staged], otherwise index to work tree. */
    fun diff(path: String, staged: Boolean, file: String?): Map<String, Any?> = open(path) { git ->
        val repository = git.repository
        val cache = repository.readDirCache()
        val conflicted = (0 until cache.entryCount).map { cache.getEntry(it) }
            .filter { it.stage != 0 }.map { it.pathString }.toSortedSet()
        repository.newObjectReader().use { reader ->
            val old: AbstractTreeIterator
            val new: AbstractTreeIterator
            if (staged) {
                val head = repository.resolve("HEAD^{tree}")
                old = if (head == null) {
                    EmptyTreeIterator()
                } else {
                    CanonicalTreeParser().apply { reset(reader, head) }
                }
                new = DirCacheIterator(cache)
            } else {
                old = DirCacheIterator(cache)
                new = FileTreeIterator(repository)
            }
            // Renames are found between HEAD and the index only.
            val entries = scan(repository, old, new, staged)
                .filter { file == null || it.newPath == file || it.oldPath == file }
                .filter { pathOf(it) !in conflicted }
            var budget = MAX_DIFF_LINES
            val files = entries.take(MAX_FILES).map { entry ->
                val result = fileDiff(repository, entry, !staged, budget)
                budget -= result.second
                result.first
            }
            mapOf(
                "files" to files,
                "truncated" to (entries.size > MAX_FILES),
                "conflicted" to conflicted.toList(),
            )
        }
    }

    private fun scan(
        repository: Repository,
        old: AbstractTreeIterator,
        new: AbstractTreeIterator,
        renames: Boolean,
    ): List<DiffEntry> = DiffFormatter(DisabledOutputStream.INSTANCE).use { formatter ->
        formatter.setRepository(repository)
        formatter.isDetectRenames = renames
        formatter.scan(old, new)
    }

    private fun pathOf(entry: DiffEntry): String =
        if (entry.changeType == DiffEntry.ChangeType.DELETE) entry.oldPath else entry.newPath

    private fun changeName(entry: DiffEntry, workTree: Boolean): String = when (entry.changeType) {
        DiffEntry.ChangeType.ADD -> if (workTree) "untracked" else "added"
        DiffEntry.ChangeType.DELETE -> "deleted"
        DiffEntry.ChangeType.RENAME -> "renamed"
        DiffEntry.ChangeType.COPY -> "copied"
        else -> "modified"
    }

    private fun summary(entry: DiffEntry, workTree: Boolean): Map<String, Any?> {
        val moved = entry.changeType == DiffEntry.ChangeType.RENAME ||
            entry.changeType == DiffEntry.ChangeType.COPY
        return mapOf(
            "path" to pathOf(entry),
            "oldPath" to if (moved) entry.oldPath else null,
            "change" to changeName(entry, workTree),
        )
    }

    /** Null means too large to load. */
    private fun blob(repository: Repository, mode: FileMode, id: ObjectId): ByteArray? {
        if (mode == FileMode.MISSING) return ByteArray(0)
        val loader = repository.open(id, Constants.OBJ_BLOB)
        return if (loader.size > MAX_FILE_BYTES) null else loader.getCachedBytes(MAX_FILE_BYTES.toInt())
    }

    /** The file's diff and the number of lines it used. */
    private fun fileDiff(
        repository: Repository,
        entry: DiffEntry,
        workTree: Boolean,
        budget: Int,
    ): Pair<Map<String, Any?>, Int> {
        val result = summary(entry, workTree).toMutableMap()
        result["binary"] = false
        result["tooLarge"] = false
        result["truncated"] = false
        result["lossyEncoding"] = false
        result["newlineAtEndChanged"] = false
        result["modeChanged"] = entry.oldMode != FileMode.MISSING &&
            entry.newMode != FileMode.MISSING && entry.oldMode != entry.newMode
        result["unsupported"] = null
        result["hunks"] = emptyList<Any>()

        if (entry.oldMode == FileMode.GITLINK || entry.newMode == FileMode.GITLINK) {
            result["unsupported"] = "Submodule changes cannot be shown."
            return result to 0
        }
        val newFile = File(repository.workTree, entry.newPath)
        val present = entry.newMode != FileMode.MISSING
        if (workTree && present && Files.isSymbolicLink(newFile.toPath())) {
            result["unsupported"] = "Symbolic links cannot be shown."
            return result to 0
        }
        val before = blob(repository, entry.oldMode, entry.oldId.toObjectId() ?: ObjectId.zeroId())
        val after = when {
            !workTree -> blob(repository, entry.newMode, entry.newId.toObjectId() ?: ObjectId.zeroId())
            !present || !newFile.isFile -> ByteArray(0)
            newFile.length() > MAX_FILE_BYTES -> null
            else -> newFile.readBytes()
        }
        if (before == null || after == null) {
            result["tooLarge"] = true
            return result to 0
        }
        if (RawText.isBinary(before) || RawText.isBinary(after)) {
            result["binary"] = true
            return result to 0
        }
        result["lossyEncoding"] = !isUtf8(before) || !isUtf8(after)
        val a = RawText(before)
        val b = RawText(after)
        val edits = HistogramDiff().diff(RawTextComparator.DEFAULT, a, b)
        result["newlineAtEndChanged"] = edits.isEmpty() && !before.contentEquals(after)

        var used = 0
        var truncated = false
        val hunks = mutableListOf<Map<String, Any?>>()
        for (group in groups(edits)) {
            if (used >= budget) {
                truncated = true
                break
            }
            val first = group.first()
            val last = group.last()
            val aStart = maxOf(0, first.beginA - CONTEXT)
            val aEnd = minOf(a.size(), last.endA + CONTEXT)
            val bStart = first.beginB - (first.beginA - aStart)
            val bEnd = last.endB + (aEnd - last.endA)
            val lines = mutableListOf<Map<String, Any?>>()

            fun add(kind: String, text: RawText, index: Int, oldNo: Int?, newNo: Int?) {
                if (used >= budget) {
                    truncated = true
                    return
                }
                used++
                val line = text.getString(index)
                if (line.length > MAX_LINE_CHARS) truncated = true
                lines.add(
                    mapOf(
                        "kind" to kind,
                        "text" to line.take(MAX_LINE_CHARS),
                        "oldLine" to oldNo,
                        "newLine" to newNo,
                        "noNewline" to (index == text.size() - 1 && text.isMissingNewlineAtEnd),
                    ),
                )
            }

            var x = aStart
            var y = bStart
            for (edit in group) {
                while (x < edit.beginA) {
                    add("context", a, x, x + 1, y + 1)
                    x++
                    y++
                }
                for (i in edit.beginA until edit.endA) add("removed", a, i, i + 1, null)
                for (j in edit.beginB until edit.endB) add("added", b, j, null, j + 1)
                x = edit.endA
                y = edit.endB
            }
            while (x < aEnd) {
                add("context", a, x, x + 1, y + 1)
                x++
                y++
            }
            hunks.add(
                mapOf(
                    "oldStart" to if (aEnd == aStart) aStart else aStart + 1,
                    "oldLines" to aEnd - aStart,
                    "newStart" to if (bEnd == bStart) bStart else bStart + 1,
                    "newLines" to bEnd - bStart,
                    "lines" to lines,
                ),
            )
        }
        result["hunks"] = hunks
        result["truncated"] = truncated
        return result to used
    }

    /** Edits whose context would touch share a hunk. */
    private fun groups(edits: List<Edit>): List<List<Edit>> {
        val groups = mutableListOf<MutableList<Edit>>()
        for (edit in edits) {
            val current = groups.lastOrNull()
            if (current != null && edit.beginA - current.last().endA <= 2 * CONTEXT) {
                current.add(edit)
            } else {
                groups.add(mutableListOf(edit))
            }
        }
        return groups
    }

    private fun isUtf8(bytes: ByteArray): Boolean = try {
        Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes))
        true
    } catch (e: CharacterCodingException) {
        false
    }

    // History

    fun log(path: String, skip: Int, limit: Int): Map<String, Any?> = open(path) { git ->
        if (skip < 0 || limit < 1) {
            throw GitFailure("invalidArgument", "That history page does not exist.")
        }
        val repository = git.repository
        val head = repository.resolve(Constants.HEAD)
        val commits = mutableListOf<Map<String, Any?>>()
        var more = false
        if (head != null) {
            RevWalk(repository).use { walk ->
                walk.markStart(walk.parseCommit(head))
                walk.sort(RevSort.COMMIT_TIME_DESC)
                var skipped = 0
                while (skipped < skip && walk.next() != null) skipped++
                while (commits.size < minOf(limit, MAX_LOG)) {
                    val commit = walk.next() ?: break
                    commits.add(describe(repository, commit.id))
                }
                more = walk.next() != null
            }
        }
        mapOf("commits" to commits, "hasMore" to more)
    }

    /** One commit with its diff against the first parent. */
    fun show(path: String, id: String): Map<String, Any?> = open(path) { git ->
        val repository = git.repository
        val commitId = commitId(repository, id)
        RevWalk(repository).use { walk ->
            val commit = walk.parseCommit(commitId)
            val entries = changes(repository, walk, commit)
            var budget = MAX_DIFF_LINES
            val files = entries.take(MAX_FILES).map { entry ->
                val result = fileDiff(repository, entry, false, budget)
                budget -= result.second
                result.first
            }
            mapOf(
                "commit" to describe(repository, commit.id),
                "diff" to mapOf(
                    "files" to files,
                    "truncated" to (entries.size > MAX_FILES),
                    "conflicted" to emptyList<String>(),
                ),
            )
        }
    }

    private fun changes(repository: Repository, walk: RevWalk, commit: RevCommit): List<DiffEntry> =
        repository.newObjectReader().use { reader ->
            val old: AbstractTreeIterator = if (commit.parentCount == 0) {
                EmptyTreeIterator()
            } else {
                val parent = walk.parseCommit(commit.getParent(0).id)
                CanonicalTreeParser().apply { reset(reader, parent.tree) }
            }
            val new = CanonicalTreeParser().apply { reset(reader, commit.tree) }
            scan(repository, old, new, true)
        }

    /** Uses its own walk, so that a running log is not disturbed. */
    private fun describe(repository: Repository, id: ObjectId): Map<String, Any?> =
        RevWalk(repository).use { walk ->
            val commit = walk.parseCommit(id)
            val entries = changes(repository, walk, commit)
            val author = commit.authorIdent
            val committer = commit.committerIdent
            mapOf(
                "id" to commit.name,
                "parents" to commit.parents.map { it.name },
                "authorName" to author.name,
                "authorEmail" to author.emailAddress,
                "time" to author.getWhen().time,
                "tzOffsetMinutes" to author.timeZoneOffset,
                "committerName" to committer.name,
                "committerEmail" to committer.emailAddress,
                "commitTime" to committer.getWhen().time,
                "summary" to commit.shortMessage.take(MAX_LINE_CHARS),
                "message" to commit.fullMessage.take(MAX_MESSAGE_CHARS),
                "files" to entries.take(MAX_COMMIT_FILES).map { summary(it, false) },
                "filesTruncated" to (entries.size > MAX_COMMIT_FILES),
            )
        }

    private fun commitId(repository: Repository, id: String): ObjectId {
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

    // Reset

    private class Plan(
        val head: ObjectId,
        val target: ObjectId,
        val dropped: Int,
        val lost: List<String>,
        val blocked: List<String>,
        val token: String,
    )

    /** What a reset to [target] (a full id or `HEAD`) would do. Writes nothing. */
    fun resetPreview(path: String, target: String): Map<String, Any?> = open(path) { git ->
        val plan = plan(git, target)
        mapOf(
            "head" to plan.head.name,
            "target" to plan.target.name,
            "droppedCommits" to plan.dropped,
            "lostFiles" to plan.lost,
            "blockedFiles" to plan.blocked,
            "token" to plan.token,
        )
    }

    /**
     * A hard reset needs the token of a preview that still describes the
     * repository, and never writes over a file Git has no copy of.
     */
    fun reset(path: String, target: String, mode: String, token: String?): Map<String, Any?> =
        open(path) { git ->
            val type = when (mode) {
                "soft" -> ResetCommand.ResetType.SOFT
                "mixed" -> ResetCommand.ResetType.MIXED
                "hard" -> ResetCommand.ResetType.HARD
                else -> throw GitFailure("invalidArgument", "Unknown reset mode.")
            }
            val plan = plan(git, target)
            if (type == ResetCommand.ResetType.HARD) {
                if (plan.blocked.isNotEmpty()) {
                    throw GitFailure(
                        "resetBlocked",
                        "Untracked files would be overwritten. Move them first: " +
                            plan.blocked.take(5).joinToString(", "),
                    )
                }
                if (token != plan.token) {
                    throw GitFailure(
                        "confirmationRequired",
                        "Review what will be lost and confirm the reset again.",
                    )
                }
            }
            // Keeps the old commits reachable.
            val backup = "refs/tcode/backup/${System.currentTimeMillis()}"
            git.repository.updateRef(backup).apply {
                setNewObjectId(plan.head)
                forceUpdate()
            }
            git.reset().setMode(type).setRef(plan.target.name).call()
            mapOf("head" to plan.target.name, "backupRef" to backup)
        }

    private fun plan(git: Git, target: String): Plan {
        val repository = git.repository
        if (repository.repositoryState != RepositoryState.SAFE) {
            throw GitFailure("unsupported", "Finish or abort the merge or rebase first.")
        }
        val status = git.status().call()
        if (status.conflicting.isNotEmpty()) {
            throw GitFailure("conflict", "Resolve the conflicts before resetting.")
        }
        val head = repository.resolve(Constants.HEAD)
            ?: throw GitFailure("invalidArgument", "There is no commit to reset to.")
        val to = if (target == Constants.HEAD) head else commitId(repository, target)
        val dropped = RevWalk(repository).use { walk ->
            walk.markStart(walk.parseCommit(head))
            walk.markUninteresting(walk.parseCommit(to))
            var count = 0
            while (count < MAX_DROPPED && walk.next() != null) count++
            count
        }
        val lost = (status.added + status.changed + status.removed + status.modified + status.missing)
            .toSortedSet().toList()
        val cache = repository.readDirCache()
        val indexed = (0 until cache.entryCount).map { cache.getEntry(it) }
            .associate { it.pathString to it.objectId.name }
        val blocked = blocked(repository, to, indexed.keys)

        val digest = MessageDigest.getInstance("SHA-1")
        fun feed(value: String) {
            digest.update(value.toByteArray(Charsets.UTF_8))
            digest.update(0)
        }
        feed(head.name)
        feed(to.name)
        for (file in lost) {
            feed(file)
            feed(indexed[file] ?: "-")
            val onDisk = File(repository.workTree, file)
            feed(if (onDisk.isFile) blobId(onDisk).name else "-")
        }
        val token = digest.digest().joinToString("") { "%02x".format(it) }
        return Plan(head, to, dropped, lost, blocked, token)
    }

    private fun blobId(file: File): ObjectId = file.inputStream().use { input ->
        ObjectInserter.Formatter().idFor(Constants.OBJ_BLOB, file.length(), input)
    }

    /** Files outside the index that checking out [target] would replace. */
    internal fun blocked(repository: Repository, target: ObjectId, tracked: Set<String>): List<String> {
        val root = repository.workTree
        val found = sortedSetOf<String>()
        val tree = RevWalk(repository).use { it.parseCommit(target).tree.id }
        TreeWalk(repository).use { walk ->
            walk.addTree(tree)
            walk.isRecursive = true
            while (walk.next()) {
                val path = walk.pathString
                if (path in tracked || walk.getFileMode(0) == FileMode.GITLINK) continue
                // A file standing where the target needs a folder.
                var parent = path.substringBeforeLast('/', "")
                while (parent.isNotEmpty()) {
                    val file = File(root, parent)
                    if (parent !in tracked &&
                        (file.isFile || Files.isSymbolicLink(file.toPath()))
                    ) {
                        found.add(parent)
                    }
                    parent = parent.substringBeforeLast('/', "")
                }
                val file = File(root, path)
                if (Files.isSymbolicLink(file.toPath())) {
                    found.add(path)
                } else if (file.isFile) {
                    // The same content loses nothing.
                    if (blobId(file) != walk.getObjectId(0)) found.add(path)
                } else if (file.isDirectory) {
                    val untracked = file.walkTopDown()
                        .onEnter { !Files.isSymbolicLink(it.toPath()) }
                        .any { it.isFile && it.relativeTo(root).invariantSeparatorsPath !in tracked }
                    if (untracked) found.add(path)
                }
            }
        }
        return found.toList()
    }

    private fun <T> open(path: String, block: (Git) -> T): T =
        JGitRepository.open(path).use { git ->
            JGitRepository.excludeAppFolder(git.repository)
            block(git)
        }
}
