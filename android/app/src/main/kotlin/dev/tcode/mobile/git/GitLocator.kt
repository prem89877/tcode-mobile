package dev.tcode.mobile.git

import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption

/** A repository found on disk. Both folders are canonical and inside the boundary. */
class GitLocation(val workTree: File, val gitDir: File)

/**
 * Finds a repository and refuses anything that would make the engine read
 * outside the boundary (the open workspace). Plain files only: no JGit here.
 */
object GitLocator {
    private const val MAX_GITFILE_BYTES = 4096L
    private const val MAX_CONFIG_BYTES = 1L shl 20

    /** `[include]` and `[includeIf]` make the engine read any file they name. */
    private val INCLUDE = Regex("\\[\\s*include", RegexOption.IGNORE_CASE)

    /**
     * Looks for `.git` in [path] and then in each parent up to and including
     * [boundary]. Nothing above [boundary] and no sibling folder is looked at.
     * Returns null when there is no repository in that range.
     */
    fun locate(path: String, boundary: String, checkpoint: () -> Unit): GitLocation? {
        val ceiling = directory(boundary)
        var folder = directory(path)
        if (!isWithin(folder, ceiling)) throw outside()
        while (true) {
            checkpoint()
            val dotGit = File(folder, ".git")
            // NOFOLLOW: a dangling link is a broken repository, not "no repository".
            if (Files.exists(dotGit.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                return GitLocation(folder, gitDir(folder, dotGit, ceiling, checkpoint))
            }
            if (folder == ceiling) return null
            folder = folder.parentFile ?: return null
        }
    }

    /** Resolves a `.git` directory or gitfile and checks what is inside it. */
    fun gitDir(folder: File, dotGit: File, ceiling: File, checkpoint: () -> Unit): File {
        val real = contained(dotGit, ceiling)
        val gitDir = when {
            real.isDirectory -> real
            real.isFile -> fromGitFile(folder, real, ceiling)
            else -> throw corrupt("The .git entry points to something that does not exist.")
        }
        check(gitDir, ceiling, checkpoint)
        return gitDir
    }

    private fun directory(path: String): File {
        if (path.startsWith("content:")) {
            throw GitFailure("unsupported", "Git needs a real folder path, not a SAF content URI.")
        }
        val folder = File(path)
        if (!folder.isAbsolute) throw GitFailure("invalidPath", "That folder does not exist.")
        val real = folder.canonicalFile
        if (!real.isDirectory) throw GitFailure("invalidPath", "That folder does not exist.")
        requireReadable(real)
        return real
    }

    private fun fromGitFile(folder: File, file: File, ceiling: File): File {
        requireReadable(file)
        if (file.length() > MAX_GITFILE_BYTES) throw corrupt("The .git file is too large.")
        val text = file.readText().trim()
        val target = text.removePrefix("gitdir:").trim()
        if (!text.startsWith("gitdir:") || target.isEmpty() || '\n' in target) {
            throw corrupt("The .git file does not name a Git directory.")
        }
        val named = File(target)
        val real = contained(if (named.isAbsolute) named else File(folder, target), ceiling)
        if (!real.isDirectory) throw corrupt("The Git directory named by .git is missing.")
        return real
    }

    private fun check(gitDir: File, ceiling: File, checkpoint: () -> Unit) {
        requireReadable(gitDir)
        if (File(gitDir, "commondir").exists()) {
            throw GitFailure("unsupported", "Linked worktrees are not supported.")
        }
        checkLinks(gitDir, ceiling, 0, mutableSetOf(), checkpoint)
        // Depth: every ref, and objects/<xx>/<name> plus objects/pack/<name>.
        checkLinks(File(gitDir, "refs"), ceiling, Int.MAX_VALUE, mutableSetOf(), checkpoint)
        checkLinks(File(gitDir, "objects"), ceiling, 1, mutableSetOf(), checkpoint)
        checkLinks(File(gitDir, "info"), ceiling, 0, mutableSetOf(), checkpoint)

        if (!File(gitDir, "HEAD").isFile) throw corrupt("HEAD is missing.")
        if (!File(gitDir, "objects").isDirectory) throw corrupt("The object store is missing.")

        val alternates = File(gitDir, "objects/info/alternates")
        if (Files.exists(alternates.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            val real = contained(alternates, ceiling)
            requireReadable(real)
            if (real.length() > 0) {
                throw GitFailure("unsupported", "Repositories that borrow objects are not supported.")
            }
        }

        val config = File(gitDir, "config")
        if (config.exists()) {
            requireReadable(config)
            if (!config.isFile || config.length() > MAX_CONFIG_BYTES) {
                throw corrupt("The repository config cannot be used.")
            }
            if (INCLUDE.containsMatchIn(config.readText())) {
                throw GitFailure("unsupported", "Repositories with included config files are not supported.")
            }
        }
    }

    /** Every symbolic link under [folder] must stay inside [ceiling]. */
    private fun checkLinks(
        folder: File,
        ceiling: File,
        depth: Int,
        visited: MutableSet<String>,
        checkpoint: () -> Unit,
    ) {
        if (!folder.isDirectory || !visited.add(folder.canonicalPath)) return
        checkpoint()
        val children = folder.listFiles()
            ?: throw GitFailure("permission", "Permission denied.")
        for (child in children) {
            if (Files.isSymbolicLink(child.toPath())) contained(child, ceiling)
            if (depth > 0 && child.isDirectory) {
                checkLinks(child, ceiling, depth - 1, visited, checkpoint)
            }
        }
    }

    private fun contained(file: File, ceiling: File): File {
        val real = file.canonicalFile
        if (!isWithin(real, ceiling)) throw outside()
        return real
    }

    private fun isWithin(file: File, ceiling: File): Boolean =
        file == ceiling || file.path.startsWith(ceiling.path.trimEnd('/') + "/")

    private fun requireReadable(file: File) {
        if (!file.canRead() || (file.isDirectory && !file.canExecute())) {
            throw GitFailure("permission", "Permission denied.")
        }
    }

    private fun outside() =
        GitFailure("outsideWorkspace", "The repository reaches outside the open folder.")

    private fun corrupt(message: String) = GitFailure("corrupt", message)
}
