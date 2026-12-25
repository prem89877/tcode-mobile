package dev.tcode.mobile.git

import org.eclipse.jgit.api.Git
import org.eclipse.jgit.lib.ProgressMonitor
import java.io.File
import java.util.UUID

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
        val host = GitAuth.networkHost(url, allowLocal)
        val target = File(destination)
        if (!target.isAbsolute) {
            throw GitFailure("invalidPath", "The destination is not a full path.")
        }
        requireFree(target)
        val parent = target.parentFile
            ?: throw GitFailure("invalidPath", "The destination has no parent folder.")
        if (!parent.isDirectory && !parent.mkdirs()) {
            throw GitAuth.failureFor(java.io.IOException("Could not create ${parent.name}"), false)
        }
        // Left behind when Android killed the app mid-clone. Only one clone
        // runs at a time, so none of these can be in use.
        parent.listFiles { file -> file.name.startsWith(TEMP_PREFIX) }
            ?.forEach { it.deleteRecursively() }

        val temp = File(parent, TEMP_PREFIX + UUID.randomUUID())
        val credentials = GitAuth.credentials(host, username, secret, allowLocal)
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
            throw GitAuth.failureFor(e, credentials != null)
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

    internal class Monitor(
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
