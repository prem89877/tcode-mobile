package dev.tcode.mobile.git

import org.eclipse.jgit.errors.NoRemoteRepositoryException
import org.eclipse.jgit.transport.CredentialItem
import org.eclipse.jgit.transport.CredentialsProvider
import org.eclipse.jgit.transport.URIish
import java.io.EOFException
import java.io.InterruptedIOException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import javax.net.ssl.SSLException

/**
 * Sign-ins, address checks and error messages for everything that uses the
 * network. A secret lives only as long as one operation.
 */
object GitAuth {
    private val USER_INFO = Regex("([A-Za-z][A-Za-z0-9+.-]*://)[^/\\s?#'\"]*@")

    /** Removes `user:token@` from any address inside [text]. */
    fun scrub(text: String): String = USER_INFO.replace(text, "$1")

    /**
     * The host of an address the engine may connect to: HTTPS with no sign-in
     * in it. [allowLocal] (debug builds, tests) also lets plain HTTP to this
     * device through, and a folder path, for which the answer is null.
     */
    fun networkHost(url: String, allowLocal: Boolean): String? {
        if (allowLocal && url.startsWith("/")) return null
        val uri = try {
            URIish(url)
        } catch (e: java.net.URISyntaxException) {
            throw GitFailure("invalidUrl", "That is not a repository address.")
        }
        val host = uri.host
        val allowedScheme = "https".equals(uri.scheme, ignoreCase = true) ||
            (allowLocal && "http".equals(uri.scheme, ignoreCase = true) && host == "127.0.0.1")
        if (!allowedScheme || host.isNullOrEmpty()) {
            throw GitFailure("invalidUrl", "Only https:// addresses are supported. SSH is not.")
        }
        if (uri.user != null || uri.pass != null) {
            throw GitFailure("invalidUrl", "Remove the user name or token from the address.")
        }
        return host
    }

    /** Null when there is nothing to send, or no one host to send it to. */
    fun credentials(
        host: String?,
        username: String?,
        secret: String?,
        allowLocal: Boolean,
    ): HostCredentials? =
        if (host == null || secret.isNullOrEmpty()) {
            null
        } else {
            HostCredentials(host, username.orEmpty(), secret.toCharArray(), allowLocal)
        }

    /** [signedIn] says whether a secret was offered to the server. */
    fun failureFor(error: Throwable, signedIn: Boolean): GitFailure {
        val causes = generateSequence(error) { it.cause }.take(8).toList()
        val text = causes.joinToString(" ") { it.message.orEmpty() }
        fun says(vararg words: String) = words.any { text.contains(it, ignoreCase = true) }
        return when {
            says("ENOSPC", "No space left") ->
                GitFailure("storageFull", "There is not enough storage space.")
            says("not permitted", "403 Forbidden") ->
                GitFailure("authForbidden", "The server refused access.")
            says("not authorized", "Authentication is required", "authentication not supported") ->
                if (signedIn) {
                    GitFailure("authRejected", "The server rejected the token.")
                } else {
                    GitFailure("authRequired", "The server asked for a sign-in.")
                }
            causes.any { it is UnknownHostException } ->
                GitFailure("dns", "The server's address could not be found.")
            causes.any { it is SocketTimeoutException } || says("timed out", "timeout") ->
                GitFailure("timeout", "The server did not answer in time.")
            causes.any {
                it is SocketException || it is SSLException ||
                    it is InterruptedIOException || it is EOFException
            } ->
                GitFailure("network", "The connection failed.")
            causes.any { it is NoRemoteRepositoryException } || says("not found") ->
                GitFailure("repositoryNotFound", "No repository was found there.")
            else -> GitFailure(
                "engineError",
                scrub("${error.javaClass.simpleName}: ${error.message}"),
            )
        }
    }

    /** Answers for one host on its HTTPS port, never for a redirect elsewhere. */
    class HostCredentials(
        private val host: String,
        private val username: String,
        private val secret: CharArray,
        private val allowLocal: Boolean,
    ) : CredentialsProvider() {
        override fun isInteractive(): Boolean = false

        override fun supports(vararg items: CredentialItem): Boolean = items.all {
            it is CredentialItem.Username || it is CredentialItem.Password
        }

        override fun get(uri: URIish?, vararg items: CredentialItem): Boolean {
            if (uri == null || !host.equals(uri.host, ignoreCase = true)) return false
            val secure = "https".equals(uri.scheme, ignoreCase = true) &&
                (uri.port == -1 || uri.port == 443)
            if (!secure && !(allowLocal && uri.host == "127.0.0.1")) return false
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

        override fun toString(): String = "HostCredentials(redacted)"
    }
}
