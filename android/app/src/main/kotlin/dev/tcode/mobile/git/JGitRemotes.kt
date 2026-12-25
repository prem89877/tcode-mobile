package dev.tcode.mobile.git

import org.eclipse.jgit.api.Git
import org.eclipse.jgit.lib.Config
import org.eclipse.jgit.lib.Constants
import org.eclipse.jgit.lib.ObjectId
import org.eclipse.jgit.lib.Repository
import org.eclipse.jgit.storage.file.FileBasedConfig
import org.eclipse.jgit.transport.RefSpec
import org.eclipse.jgit.transport.RemoteRefUpdate
import org.eclipse.jgit.util.FS
import java.io.File

/**
 * Remotes, upstream selection, fetch and push.
 *
 * No remote address may carry a sign-in: one is refused when it is saved, and
 * an existing one blocks fetch and push until it is edited.
 */
object JGitRemotes {
    private const val TIMEOUT_SECONDS = 30
    private const val REMOTE = "remote"
    private const val BRANCH = "branch"

    class Auth(
        val host: String?,
        val username: String?,
        val secret: String?,
        val allowLocal: Boolean,
    ) {
        override fun toString(): String = "Auth(redacted)"
    }

    fun list(path: String): Map<String, Any?> = JGitRepository.open(path).use { git ->
        val repository = git.repository
        val config = repository.config
        val branch = currentBranch(repository)
        val remotes = config.getSubsections(REMOTE).sorted().map { name ->
            val urls = config.getStringList(REMOTE, name, "url")
            val pushUrls = config.getStringList(REMOTE, name, "pushurl")
            mapOf(
                "name" to name,
                "url" to JGitRepository.redact(urls.firstOrNull()),
                "pushUrl" to JGitRepository.redact(pushUrls.firstOrNull()),
                "hasSignIn" to (urls + pushUrls).any(::hasSignIn),
                "extraUrls" to maxOf(0, urls.size - 1) + maxOf(0, pushUrls.size - 1),
            )
        }
        mapOf(
            "branch" to branch,
            "upstream" to branch?.let { config.getString(BRANCH, it, REMOTE) },
            "pushDefault" to config.getString(REMOTE, null, "pushdefault"),
            "defaultFetch" to defaultRemote(repository, push = false),
            "defaultPush" to defaultRemote(repository, push = true),
            "remotes" to remotes,
        )
    }

    fun add(path: String, name: String, url: String, pushUrl: String?) {
        requireName(name)
        requireAddress(url)
        if (!pushUrl.isNullOrEmpty()) requireAddress(pushUrl)
        edit(path) { _, config ->
            if (name in config.getSubsections(REMOTE)) throw exists()
            config.setString(REMOTE, name, "url", url)
            config.setString(REMOTE, name, "fetch",
                "+${Constants.R_HEADS}*:${Constants.R_REMOTES}$name/*")
            if (!pushUrl.isNullOrEmpty()) config.setString(REMOTE, name, "pushurl", pushUrl)
        }
    }

    /** Replaces every fetch and push address of [name]. */
    fun setUrl(path: String, name: String, url: String, pushUrl: String?) {
        requireAddress(url)
        if (!pushUrl.isNullOrEmpty()) requireAddress(pushUrl)
        edit(path) { _, config ->
            requireRemote(config, name)
            config.setString(REMOTE, name, "url", url)
            if (pushUrl.isNullOrEmpty()) {
                config.unset(REMOTE, name, "pushurl")
            } else {
                config.setString(REMOTE, name, "pushurl", pushUrl)
            }
        }
    }

    fun rename(path: String, name: String, newName: String) {
        requireName(newName)
        edit(path) { repository, config ->
            requireRemote(config, name)
            if (newName in config.getSubsections(REMOTE)) throw exists()
            for (key in config.getNames(REMOTE, name)) {
                var values = config.getStringList(REMOTE, name, key).toList()
                if (key.equals("fetch", ignoreCase = true)) {
                    values = values.map {
                        it.replace("${Constants.R_REMOTES}$name/", "${Constants.R_REMOTES}$newName/")
                    }
                }
                config.setStringList(REMOTE, newName, key, values)
            }
            config.unsetSection(REMOTE, name)
            for (branch in config.getSubsections(BRANCH)) {
                for (key in listOf(REMOTE, "pushremote")) {
                    if (config.getString(BRANCH, branch, key) == name) {
                        config.setString(BRANCH, branch, key, newName)
                    }
                }
            }
            if (config.getString(REMOTE, null, "pushdefault") == name) {
                config.setString(REMOTE, null, "pushdefault", newName)
            }
            moveTrackingRefs(repository, name, newName)
        }
    }

    fun remove(path: String, name: String) = edit(path) { repository, config ->
        requireRemote(config, name)
        config.unsetSection(REMOTE, name)
        for (branch in config.getSubsections(BRANCH)) {
            if (config.getString(BRANCH, branch, REMOTE) == name) {
                config.unset(BRANCH, branch, REMOTE)
                config.unset(BRANCH, branch, "merge")
            }
            if (config.getString(BRANCH, branch, "pushremote") == name) {
                config.unset(BRANCH, branch, "pushremote")
            }
        }
        if (config.getString(REMOTE, null, "pushdefault") == name) {
            config.unset(REMOTE, null, "pushdefault")
        }
        moveTrackingRefs(repository, name, null)
    }

    /** Makes [local] (default: current) track [remoteBranch] (default: same name) of [name]. */
    fun setUpstream(path: String, name: String, local: String? = null, remoteBranch: String? = null) =
        edit(path) { repository, config ->
            requireRemote(config, name)
            val branch = local ?: currentBranch(repository) ?: throw detached()
            requireBranchName(branch)
            val target = remoteBranch ?: branch
            requireBranchName(target)
            config.setString(BRANCH, branch, REMOTE, name)
            config.setString(BRANCH, branch, "merge", Constants.R_HEADS + target)
        }

    /** A plain branch name: no refspec, force or delete syntax. */
    private fun requireBranchName(name: String) {
        if (name.startsWith("-") || name.startsWith("+") || name.startsWith("refs/") ||
            !Repository.isValidRefName(Constants.R_HEADS + name)
        ) {
            throw GitFailure("invalidArgument", "That is not a valid branch name.")
        }
    }

    /** Null goes back to pushing to the upstream. */
    fun setPushDefault(path: String, name: String?) = edit(path) { _, config ->
        if (name == null) {
            config.unset(REMOTE, null, "pushdefault")
        } else {
            requireRemote(config, name)
            config.setString(REMOTE, null, "pushdefault", name)
        }
    }

    /**
     * Changes the repository's config file. It is loaded on its own so that
     * the in-memory settings [JGitRepository.open] adds are never saved.
     */
    private fun edit(path: String, change: (Repository, FileBasedConfig) -> Unit) {
        JGitRepository.open(path).use { git ->
            val config = FileBasedConfig(File(git.repository.directory, "config"), FS.DETECTED)
            config.load()
            change(git.repository, config)
            config.save()
        }
    }

    /** Downloads [name]'s branches. Nothing is merged; the work tree is not touched. */
    fun fetch(
        path: String,
        name: String,
        auth: Auth,
        cancelled: () -> Boolean,
        progress: (String, Int, Int) -> Unit,
    ) {
        network(path, name, auth, push = false, cancelled = cancelled) { git, credentials ->
            git.fetch()
                .setRemote(name)
                .setTimeout(TIMEOUT_SECONDS)
                .setCredentialsProvider(credentials)
                .setProgressMonitor(JGitClone.Monitor(cancelled, progress))
                .call()
        }
    }

    /**
     * Fetches from [name] and drops its tracking refs for branches that are
     * gone there. Local branches are never touched. Returns the dropped names.
     */
    fun prune(
        path: String,
        name: String,
        auth: Auth,
        cancelled: () -> Boolean,
        progress: (String, Int, Int) -> Unit,
    ): List<String> =
        network(path, name, auth, push = false, cancelled = cancelled) { git, credentials ->
            git.fetch()
                .setRemote(name)
                .setRemoveDeletedRefs(true)
                .setTimeout(TIMEOUT_SECONDS)
                .setCredentialsProvider(credentials)
                .setProgressMonitor(JGitClone.Monitor(cancelled, progress))
                .call()
                .trackingRefUpdates
                .filter { it.newObjectId == ObjectId.zeroId() }
                .map { it.localName.removePrefix(Constants.R_REMOTES) }
                .sorted()
        }

    /**
     * Pushes [local] (default: the current branch) to [remoteBranch] (default:
     * its upstream on [name], else the same name). Never by force.
     */
    fun push(
        path: String,
        name: String,
        auth: Auth,
        cancelled: () -> Boolean,
        progress: (String, Int, Int) -> Unit,
        local: String? = null,
        remoteBranch: String? = null,
    ): Map<String, Any?> =
        network(path, name, auth, push = true, cancelled = cancelled) { git, credentials ->
            val repository = git.repository
            val branch = local ?: currentBranch(repository) ?: throw detached()
            requireBranchName(branch)
            if (repository.resolve(Constants.R_HEADS + branch) == null) {
                throw GitFailure("pushRejected", "There is no commit to push on that branch.")
            }
            val config = repository.config
            val tracked = config.getString(BRANCH, branch, "merge")
                ?.takeIf { config.getString(BRANCH, branch, REMOTE) == name }
                ?.removePrefix(Constants.R_HEADS)
            val short = remoteBranch ?: tracked ?: branch
            requireBranchName(short)
            val updates = git.push()
                .setRemote(name)
                .setRefSpecs(RefSpec("${Constants.R_HEADS}$branch:${Constants.R_HEADS}$short"))
                .setForce(false)
                .setTimeout(TIMEOUT_SECONDS)
                .setCredentialsProvider(credentials)
                .setProgressMonitor(JGitClone.Monitor(cancelled, progress))
                .call()
                .flatMap { it.remoteUpdates }
            val refused = updates.firstOrNull {
                it.status != RemoteRefUpdate.Status.OK &&
                    it.status != RemoteRefUpdate.Status.UP_TO_DATE
            }
            if (refused != null) throw refusal(refused)
            mapOf(
                "branch" to short,
                "localBranch" to branch,
                "hasUpstream" to (config.getString(BRANCH, branch, REMOTE) != null),
                "upToDate" to updates.all { it.status == RemoteRefUpdate.Status.UP_TO_DATE },
            )
        }

    private fun refusal(update: RemoteRefUpdate): GitFailure {
        val message = GitAuth.scrub(update.message ?: update.status.name)
        return when {
            update.status == RemoteRefUpdate.Status.REJECTED_NONFASTFORWARD ||
                update.status == RemoteRefUpdate.Status.REJECTED_REMOTE_CHANGED ||
                message.contains("non-fast-forward", ignoreCase = true) ->
                GitFailure("nonFastForward", "The remote has commits that are not in this branch.")
            message.contains("protected", ignoreCase = true) ->
                GitFailure("protectedBranch", message)
            else -> GitFailure("pushRejected", message)
        }
    }

    internal fun <T> network(
        path: String,
        name: String,
        auth: Auth,
        push: Boolean,
        cancelled: () -> Boolean,
        action: (Git, GitAuth.HostCredentials?) -> T,
    ): T {
        if (cancelled()) throw GitFailure("cancelled", "Cancelled.")
        return JGitRepository.open(path).use { git ->
            val config = git.repository.config
            requireRemote(config, name)
            // This would send the request, or the token, somewhere unseen.
            if (config.getSubsections("url").isNotEmpty()) {
                throw GitFailure("unsupported", "Address rewriting (url.insteadOf) is not supported.")
            }
            // In memory only: the repository cannot turn off certificate
            // checks, add headers or keep cookies.
            config.getSubsections("http").forEach { config.unsetSection("http", it) }
            config.unsetSection("http", null)
            config.setBoolean("http", null, "sslVerify", true)
            val pushUrls =
                if (push) config.getStringList(REMOTE, name, "pushurl") else emptyArray<String>()
            val urls = if (pushUrls.isEmpty()) {
                config.getStringList(REMOTE, name, "url")
            } else {
                pushUrls
            }
            if (urls.isEmpty()) throw GitFailure("invalidUrl", "The remote has no address.")
            urls.forEach { GitAuth.networkHost(it, auth.allowLocal) }
            val credentials =
                GitAuth.credentials(auth.host, auth.username, auth.secret, auth.allowLocal)
            try {
                action(git, credentials)
            } catch (e: GitFailure) {
                throw e
            } catch (e: Throwable) {
                if (cancelled()) throw GitFailure("cancelled", "Cancelled.")
                throw GitAuth.failureFor(e, credentials != null)
            } finally {
                credentials?.clear()
            }
        }
    }

    /** Renames the remote-tracking refs, or deletes them when [to] is null. */
    private fun moveTrackingRefs(repository: Repository, from: String, to: String?) {
        val prefix = "${Constants.R_REMOTES}$from/"
        for (ref in repository.refDatabase.getRefsByPrefix(prefix)) {
            val id = ref.objectId
            // A symbolic ref (origin/HEAD) is dropped, never followed.
            if (to != null && !ref.isSymbolic && id != null) {
                val target = "${Constants.R_REMOTES}$to/" + ref.name.removePrefix(prefix)
                repository.updateRef(target).apply {
                    setNewObjectId(id)
                    isForceUpdate = true
                }.update()
            }
            repository.updateRef(ref.name, true).apply { isForceUpdate = true }.delete()
        }
    }

    private fun defaultRemote(repository: Repository, push: Boolean): String? {
        val config = repository.config
        val names = config.getSubsections(REMOTE)
        val branch = currentBranch(repository)
        val choices = listOf(
            if (push) branch?.let { config.getString(BRANCH, it, "pushremote") } else null,
            if (push) config.getString(REMOTE, null, "pushdefault") else null,
            branch?.let { config.getString(BRANCH, it, REMOTE) },
            Constants.DEFAULT_REMOTE_NAME,
            names.singleOrNull(),
        )
        return choices.firstOrNull { it != null && it in names }
    }

    internal fun currentBranch(repository: Repository): String? {
        val head = repository.exactRef(Constants.HEAD) ?: return null
        return if (head.isSymbolic) Repository.shortenRefName(head.target.name) else null
    }

    private fun hasSignIn(url: String): Boolean =
        "://" in url && url.substringAfter("://").substringBefore('/').contains('@')

    private fun requireName(name: String) {
        val valid = name.isNotEmpty() && '/' !in name && !name.startsWith("-") &&
            Repository.isValidRefName("${Constants.R_REMOTES}$name")
        if (!valid) throw GitFailure("invalidArgument", "That is not a valid remote name.")
    }

    /** What may be saved: HTTPS only, no sign-in, query or fragment. */
    private fun requireAddress(url: String) {
        GitAuth.networkHost(url, false)
        if (url.any { it == '?' || it == '#' || it.isWhitespace() }) {
            throw GitFailure("invalidUrl", "Remove spaces, ? and # from the address.")
        }
    }

    private fun requireRemote(config: Config, name: String) {
        if (name !in config.getSubsections(REMOTE)) {
            throw GitFailure("invalidArgument", "There is no remote with that name.")
        }
    }

    private fun exists() = GitFailure("alreadyExists", "A remote with that name already exists.")

    internal fun detached() =
        GitFailure("unsupported", "Check out a branch first; HEAD is detached.")
}
