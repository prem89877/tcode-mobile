package dev.tcode.mobile.git

import org.eclipse.jgit.api.Git
import org.eclipse.jgit.lib.Config
import org.eclipse.jgit.lib.Constants
import org.eclipse.jgit.lib.PersonIdent
import org.eclipse.jgit.lib.Repository
import org.eclipse.jgit.revwalk.RevWalk
import org.eclipse.jgit.storage.file.WindowCacheConfig
import org.eclipse.jgit.storage.file.FileBasedConfig
import org.eclipse.jgit.storage.file.FileRepositoryBuilder
import org.eclipse.jgit.util.FS
import org.eclipse.jgit.util.SystemReader
import java.io.File

/** A failure with a stable code that the Dart side maps to an `AppFailure`. */
class GitFailure(val code: String, message: String) : Exception(message)

/**
 * Discovery and metadata, plus local init, status and commit. No network, no
 * credentials, no UI. Cloning is in [JGitClone], remotes in [JGitRemotes].
 */
object JGitRepository {
    /** The app's own metadata folder. It must never end up in a commit. */
    private const val APP_EXCLUDE = ".tcode/"

    /** `user:token@` in a remote URL. It must not leave this class. */
    private val URL_USER_INFO = Regex("^([A-Za-z][A-Za-z0-9+.-]*://)[^/?#]*@")

    init {
        // Android has no system git and no usable user.home. Without this JGit
        // probes for both and tries to write its own config there.
        SystemReader.setInstance(IsolatedSystemReader(SystemReader.getInstance()))
        // Keeps pack data and large files out of a phone's small Java heap.
        WindowCacheConfig().apply {
            packedGitLimit = 16L * 1024 * 1024
            deltaBaseCacheLimit = 8 * 1024 * 1024
            streamFileThreshold = 8 * 1024 * 1024
        }.install()
    }

    /** Runs the setup above before JGit is used from elsewhere. */
    fun prepare() = Unit

    fun init(path: String) {
        val folder = workTree(path)
        if (File(folder, ".git").exists()) {
            throw GitFailure("alreadyExists", "This folder is already a repository.")
        }
        Git.init().setDirectory(folder).setInitialBranch("main").call().use {
            excludeAppFolder(it.repository)
        }
    }

    /**
     * Finds the repository holding [path], looking no higher than [boundary],
     * and reads its metadata. Returns null when there is none. Writes nothing.
     */
    fun discover(
        path: String,
        boundary: String,
        checkpoint: () -> Unit,
        progress: (String) -> Unit,
    ): Map<String, Any?>? {
        progress("locating")
        val location = GitLocator.locate(path, boundary, checkpoint) ?: return null
        progress("opening")
        val info = readingRepository {
            FileRepositoryBuilder()
                .setGitDir(location.gitDir)
                .setWorkTree(location.workTree)
                .setMustExist(true)
                .build()
                .use { repository ->
                    requireOwnWorkTree(repository, location)
                    progress("reading")
                    metadata(repository, location)
                }
        }
        checkpoint()
        return info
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

    private fun metadata(repository: Repository, location: GitLocation): Map<String, Any?> {
        val head = repository.exactRef(Constants.HEAD)
            ?: throw GitFailure("corrupt", "HEAD cannot be read.")
        val detached = !head.isSymbolic
        val branch = if (detached) null else Repository.shortenRefName(head.target.name)
        // Null on a branch with no commit yet.
        val id = head.objectId
        val summary = id?.let { commit ->
            RevWalk(repository).use { it.parseCommit(commit).shortMessage }
        }
        val config = repository.config
        val remotes = config.getSubsections("remote").sorted().map { name ->
            mapOf(
                "name" to name,
                "url" to redact(config.getString("remote", name, "url")),
                "pushUrl" to redact(config.getString("remote", name, "pushurl")),
            )
        }
        return mapOf(
            "workTree" to location.workTree.path,
            "gitDir" to location.gitDir.path,
            "branch" to branch,
            "detached" to detached,
            "head" to id?.name,
            "headSummary" to summary,
            "state" to repository.repositoryState.name,
            "remotes" to remotes,
        )
    }

    internal fun redact(url: String?): String? {
        if (url == null || "://" !in url) return url
        val clean = URL_USER_INFO.replace(url, "$1")
        return if (clean.startsWith("http", ignoreCase = true)) {
            clean.substringBefore('?').substringBefore('#')
        } else {
            clean
        }
    }

    /** `core.worktree` must not point the engine at some other folder. */
    private fun requireOwnWorkTree(repository: Repository, location: GitLocation) {
        if (repository.config.getBoolean("core", null, "bare", false)) {
            throw GitFailure("unsupported", "Bare repositories are not supported.")
        }
        val configured = repository.config.getString("core", null, "worktree") ?: return
        val named = File(configured)
        val target = if (named.isAbsolute) named else File(location.gitDir, configured)
        if (target.canonicalFile != location.workTree) {
            throw GitFailure("unsupported", "This repository uses a work tree somewhere else.")
        }
    }

    /** Whatever JGit cannot parse means a damaged repository. */
    private fun <T> readingRepository(block: () -> T): T = try {
        block()
    } catch (e: GitFailure) {
        throw e
    } catch (e: Exception) {
        val causes = generateSequence<Throwable>(e) { it.cause }.take(8).toList()
        val denied = causes.any {
            it is SecurityException ||
                it is java.nio.file.AccessDeniedException ||
                it.message.orEmpty().contains("EACCES")
        }
        if (denied) throw GitFailure("permission", "Permission denied.")
        throw GitFailure("corrupt", "${e.javaClass.simpleName}: the repository is damaged.")
    }

    /** Opens exactly [path]; it never searches parent folders for a `.git`. */
    internal fun open(path: String): Git {
        val folder = workTree(path).canonicalFile
        val gitDir = File(folder, ".git")
        if (gitDir.isFile) {
            throw GitFailure("unsupported", "Linked worktrees and submodules are not supported.")
        }
        if (!gitDir.isDirectory) {
            throw GitFailure("notARepository", "This folder has no .git directory.")
        }
        GitLocator.gitDir(folder, gitDir, folder) {}
        val git = readingRepository { Git.open(folder) }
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

    internal fun excludeAppFolder(repository: Repository) {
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

        // A repository's links must not lead outside it, so they are checked
        // out as plain files.
        override fun openUserConfig(parent: Config?, fs: FS): FileBasedConfig =
            EmptyConfig(parent, fs).apply { setString("core", null, "symlinks", "false") }

        override fun openJGitConfig(parent: Config?, fs: FS): FileBasedConfig = EmptyConfig(parent, fs)
    }

    private class EmptyConfig(parent: Config?, fs: FS) :
        FileBasedConfig(parent, File("/dev/null"), fs) {
        override fun load() = Unit

        override fun save() = Unit

        override fun isOutdated(): Boolean = false
    }
}
