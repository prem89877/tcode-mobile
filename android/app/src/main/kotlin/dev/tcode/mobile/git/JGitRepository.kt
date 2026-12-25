package dev.tcode.mobile.git

import org.eclipse.jgit.api.Git
import org.eclipse.jgit.lib.Config
import org.eclipse.jgit.lib.PersonIdent
import org.eclipse.jgit.lib.Repository
import org.eclipse.jgit.storage.file.FileBasedConfig
import org.eclipse.jgit.util.FS
import org.eclipse.jgit.util.SystemReader
import java.io.File

/** A failure with a stable code that the Dart side maps to an `AppFailure`. */
class GitFailure(val code: String, message: String) : Exception(message)

/**
 * The only class that knows about JGit. Feasibility spike: local init, status
 * and commit. No network, no credentials, no UI.
 */
object JGitRepository {
    /** The app's own metadata folder. It must never end up in a commit. */
    private const val APP_EXCLUDE = ".tcode/"

    init {
        // Android has no system git and no usable user.home. Without this JGit
        // probes for both and tries to write its own config there.
        SystemReader.setInstance(IsolatedSystemReader(SystemReader.getInstance()))
    }

    fun init(path: String) {
        val folder = workTree(path)
        if (File(folder, ".git").exists()) {
            throw GitFailure("alreadyExists", "This folder is already a repository.")
        }
        Git.init().setDirectory(folder).setInitialBranch("main").call().use {
            excludeAppFolder(it.repository)
        }
    }

    fun status(path: String): Map<String, Any?> = open(path).use { git ->
        excludeAppFolder(git.repository)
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
        )
    }

    /** Stages every change, deletions included, and commits it. */
    fun commitAll(path: String, message: String, name: String, email: String): Map<String, Any?> {
        if (message.isBlank() || name.isBlank() || email.isBlank()) {
            throw GitFailure("invalidArgument", "A message, name and email are required.")
        }
        return open(path).use { git ->
            excludeAppFolder(git.repository)
            val before = git.status().call()
            if (before.conflicting.isNotEmpty()) {
                throw GitFailure("conflict", "Resolve the conflicts before committing.")
            }
            if (before.isClean) {
                throw GitFailure("nothingToCommit", "There is nothing to commit.")
            }
            git.add().addFilepattern(".").call()
            git.add().setUpdate(true).addFilepattern(".").call()
            val person = PersonIdent(name, email)
            val commit = git.commit()
                .setMessage(message)
                .setAuthor(person)
                .setCommitter(person)
                .setNoVerify(true)
                .setSign(false)
                .call()
            mapOf("id" to commit.name, "message" to commit.fullMessage)
        }
    }

    /** Opens exactly [path]; it never searches parent folders for a `.git`. */
    private fun open(path: String): Git {
        val folder = workTree(path)
        val gitDir = File(folder, ".git")
        if (gitDir.isFile) {
            throw GitFailure("unsupported", "Linked worktrees and submodules are not supported.")
        }
        if (!gitDir.isDirectory) {
            throw GitFailure("notARepository", "This folder has no .git directory.")
        }
        val git = Git.open(folder)
        val config = git.repository.config
        // Filters run external commands named by the repository's own config.
        if (config.getSubsections("filter").isNotEmpty()) {
            git.close()
            throw GitFailure("unsupported", "Repositories with content filters are not supported.")
        }
        // In memory only (never saved): no hooks, no automatic garbage collection.
        config.setString("core", null, "hooksPath", "/dev/null")
        config.setInt("gc", null, "auto", 0)
        return git
    }

    private fun workTree(path: String): File {
        if (path.startsWith("content:")) {
            throw GitFailure("unsupported", "Git needs a real folder path, not a SAF content URI.")
        }
        val folder = File(path)
        if (!folder.isAbsolute || !folder.isDirectory) {
            throw GitFailure("invalidPath", "That folder does not exist.")
        }
        return folder
    }

    private fun excludeAppFolder(repository: Repository) {
        val info = File(repository.directory, "info")
        info.mkdirs()
        val exclude = File(info, "exclude")
        val text = if (exclude.isFile) exclude.readText() else ""
        if (text.lineSequence().any { it.trim() == APP_EXCLUDE }) return
        val separator = if (text.isEmpty() || text.endsWith("\n")) "" else "\n"
        exclude.appendText("$separator$APP_EXCLUDE\n")
    }

    /** The default reader, except that no config outside the repository exists. */
    private class IsolatedSystemReader(private val delegate: SystemReader) : SystemReader() {
        override fun getHostname(): String = delegate.hostname

        override fun getenv(variable: String?): String? = delegate.getenv(variable)

        override fun getProperty(key: String?): String? = delegate.getProperty(key)

        override fun getCurrentTime(): Long = delegate.currentTime

        override fun getTimezone(`when`: Long): Int = delegate.getTimezone(`when`)

        override fun openSystemConfig(parent: Config?, fs: FS): FileBasedConfig = EmptyConfig(parent, fs)

        override fun openUserConfig(parent: Config?, fs: FS): FileBasedConfig = EmptyConfig(parent, fs)

        override fun openJGitConfig(parent: Config?, fs: FS): FileBasedConfig = EmptyConfig(parent, fs)
    }

    private class EmptyConfig(parent: Config?, fs: FS) :
        FileBasedConfig(parent, File("/dev/null"), fs) {
        override fun load() = Unit

        override fun save() = Unit

        override fun isOutdated(): Boolean = false
    }
}
