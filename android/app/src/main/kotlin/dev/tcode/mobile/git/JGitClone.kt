package dev.tcode.mobile.git

import org.eclipse.jgit.api.Git
import org.eclipse.jgit.errors.NoRemoteRepositoryException
import org.eclipse.jgit.lib.ProgressMonitor
import org.eclipse.jgit.transport.CredentialItem
import org.eclipse.jgit.transport.CredentialsProvider
import org.eclipse.jgit.transport.URIish
import java.io.EOFException
import java.io.File
import java.io.InterruptedIOException
import java.net.SocketException
import java.net.UnknownHostException
import java.util.UUID
import javax.net.ssl.SSLException

/**
 * Cloning. The repository is built in a temporary folder next to the
 * destination and renamed into place only when everything has succeeded, so a
 * failed or cancelled clone never looks like a working copy.
 */
object JGitClone {
    private const val TEMP_PREFIX = ".tcode-clone-"
    private const val TIMEOUT_SECONDS = 30
    private const val REPORT_EVERY_MS = 200L

    /**
     * [allowLocal] lets a folder path be the source. Only debuggable builds
     * pass it, for tests; everyone else gets HTTPS only.
     */
    fun clone(
        url: String,
        destination: String,
        username: String?,
        secret: String?,
        allowLocal: Boolean,
        cancelled: () -> Boolean,
        progress: (task: String, done: Int, total: Int) -> Unit,
    ) {
        JGitRepository.prepare()
        val host = if (allowLocal && url.startsWith("/")) null else httpsHost(url)
        val target = File(destination)
        if (!target.isAbsolute) {
            throw GitFailure("invalidPath", "The destination is not a full path.")
        }
        requireFree(target)
        val parent = target.parentFile
            ?: throw GitFailure("invalidPath", "The destination has no parent folder.")
        if (!parent.isDirectory && !parent.mkdirs()) {
            throw failureFor(java.io.IOException("Could not create ${parent.name}"))
        }
        // Left behind when Android killed the app mid-clone. Only one clone
        // runs at a time, so none of these can be in use.
        parent.listFiles { file -> file.name.startsWith(TEMP_PREFIX) }
            ?.forEach { it.deleteRecursively() }

        val temp = File(parent, TEMP_PREFIX + UUID.randomUUID())
        val credentials = if (host != null && !secret.isNullOrEmpty()) {
            HostCredentials(host, username.orEmpty(), secret.toCharArray())
        } else {
            null
        }
        try {
            Git.cloneRepository()
                .setURI(url)
                .setDirectory(temp)
                .setTimeout(TIMEOUT_SECONDS)
                .setCredentialsProvider(credentials)
                .setProgressMonitor(Monitor(cancelled, progress))
                .call()
                .use { JGitRepository.excludeAppFolder(it.repository) }
            if (cancelled()) throw GitFailure("cancelled", "Cancelled.")
            requireFree(target)
            if (target.isDirectory) target.delete()
            if (!temp.renameTo(target)) {
                throw GitFailure("engineError", "The clone could not be moved into place.")
            }
        } catch (e: GitFailure) {
            throw e
        } catch (e: Throwable) {
            if (cancelled()) throw GitFailure("cancelled", "Cancelled.")
            throw failureFor(e)
        } finally {
            credentials?.clear()
            if (temp.exists()) temp.deleteRecursively()
        }
    }

    /** An existing empty folder may be used; anything else is never touched. */
    private fun requireFree(target: File) {
        if (!target.exists()) return
        if (!target.isDirectory || target.list()?.isEmpty() != true) {
            throw GitFailure("alreadyExists", "Something is already at that destination.")
        }
    }

    private fun httpsHost(url: String): String {
        val uri = try {
            URIish(url)
        } catch (e: java.net.URISyntaxException) {
            throw GitFailure("invalidUrl", "That is not a repository address.")
        }
        val host = uri.host
        if (!"https".equals(uri.scheme, ignoreCase = true) || host.isNullOrEmpty()) {
            throw GitFailure("invalidUrl", "Only https:// addresses can be cloned.")
        }
        if (uri.user != null || uri.pass != null) {
            throw GitFailure("invalidUrl", "Remove the user name or token from the address.")
        }
        return host
    }

    private fun failureFor(error: Throwable): GitFailure {
        val causes = generateSequence(error) { it.cause }.take(8).toList()
        val text = causes.joinToString(" ") { it.message.orEmpty() }
        fun says(vararg words: String) = words.any { text.contains(it, ignoreCase = true) }
        return when {
            says("ENOSPC", "No space left") ->
                GitFailure("storageFull", "There is not enough storage space.")
            says("not authorized", "Authentication is required", "authentication not supported") ->
                GitFailure("authRequired", "The server asked for a sign-in.")
            causes.any {
                it is UnknownHostException || it is SocketException || it is SSLException ||
                    it is InterruptedIOException || it is EOFException
            } || says("timed out", "timeout") ->
                GitFailure("network", "The connection failed.")
            causes.any { it is NoRemoteRepositoryException } || says("not found") ->
                GitFailure("repositoryNotFound", "No repository was found there.")
            else ->
                GitFailure("engineError", "${error.javaClass.simpleName}: ${error.message}")
        }
    }

    /** Answers for the one HTTPS host the user typed, never for a redirect. */
    private class HostCredentials(
        private val host: String,
        private val username: String,
        private val secret: CharArray,
    ) : CredentialsProvider() {
        override fun isInteractive(): Boolean = false

        override fun supports(vararg items: CredentialItem): Boolean = items.all {
            it is CredentialItem.Username || it is CredentialItem.Password
        }

        override fun get(uri: URIish?, vararg items: CredentialItem): Boolean {
            if (uri == null || !"https".equals(uri.scheme, ignoreCase = true)) return false
            if (!host.equals(uri.host, ignoreCase = true)) return false
            for (item in items) {
                when (item) {
                    is CredentialItem.Username -> item.value = username
                    is CredentialItem.Password -> item.value = secret.copyOf()
                    else -> return false
                }
            }
            return true
        }

        fun clear() = secret.fill('\u0000')
    }

    private class Monitor(
        private val cancelled: () -> Boolean,
        private val report: (String, Int, Int) -> Unit,
    ) : ProgressMonitor {
        private var task = ""
        private var total = 0
        private var done = 0
        private var reportedAt = 0L

        override fun start(totalTasks: Int) = Unit

        override fun beginTask(title: String, totalWork: Int) {
            task = title
            total = totalWork
            done = 0
            reportedAt = System.currentTimeMillis()
            report(task, done, total)
        }

        override fun update(completed: Int) {
            done += completed
            val now = System.currentTimeMillis()
            if (now - reportedAt >= REPORT_EVERY_MS) {
                reportedAt = now
                report(task, done, total)
            }
        }

        override fun endTask() = Unit

        override fun isCancelled(): Boolean = cancelled()
    }
}
