package io.github.lnikitin.runleo.core

import java.io.IOException
import java.net.HttpURLConnection
import java.net.URI
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

sealed class ApiException : Exception() {
    class Offline : ApiException()
    class NotRunLeo : ApiException()
    /** The server has to be updated: it does not know this way of syncing yet. */
    class OldServer : ApiException()
    class WrongPassword : ApiException()
    class Unauthorized : ApiException()
    class SignInFailed : ApiException()
    class LimitReached : ApiException()
    class TooManyAttempts : ApiException()
    class TooManyRequests : ApiException()
    /** The browser came back with an error: cancelled, not_allowed, no_email, disabled, failed. */
    class Refused(val reason: String) : ApiException()
    class Server(val status: Int) : ApiException()
}

class SignIn(val server: String, val username: String, val token: String)

class AuthOptions(val providers: List<String> = emptyList(), val terms: Boolean = false)

/** All calls block, so they are made outside the main thread. */
class Api(address: String) {
    val server = normalize(address)

    @Volatile
    private var current: HttpURLConnection? = null

    /** Breaks off the call that is running in another thread: it ends with [ApiException.Offline]. */
    fun abort() { current?.disconnect() }

    private fun call(path: String, body: Row? = null, token: String? = null, timeout: Int = 30): Row {
        val url = runCatching { URI("$server/api/$path").toURL() }.getOrNull()?.takeIf { !it.host.isNullOrEmpty() } ?: throw ApiException.NotRunLeo()
        val connection = url.openConnection() as? HttpURLConnection ?: throw ApiException.NotRunLeo()
        val status: Int
        val reply: Row?
        current = connection
        try {
            connection.connectTimeout = 10_000
            connection.readTimeout = timeout * 1000
            connection.useCaches = false
            if (token != null) connection.setRequestProperty("Authorization", "Bearer $token")
            if (body != null) {
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json")
                connection.outputStream.use { it.write(json(body).toString().toByteArray()) }
            }
            status = connection.responseCode
            reply = (if (status < 400) connection.inputStream else connection.errorStream)?.use { parseObject(it.readBytes().decodeToString()) }
        } catch (_: IOException) {
            throw ApiException.Offline()
        } catch (_: RuntimeException) { // thrown by some versions of Android when the connection is broken off
            throw ApiException.Offline()
        } finally {
            current = null
            connection.disconnect()
        }
        // A proxy answers instead of a server that is being restarted.
        if (reply == null) throw if (status in 502..504) ApiException.Offline() else ApiException.NotRunLeo()
        throw when (status) {
            200 -> return reply
            401 -> if (path == "login") ApiException.WrongPassword() else if (path == "oauth/token") ApiException.SignInFailed() else ApiException.Unauthorized()
            413 -> ApiException.LimitReached()
            429 -> if (path == "login") ApiException.TooManyAttempts() else ApiException.TooManyRequests()
            else -> ApiException.Server(status)
        }
    }

    fun authOptions(): AuthOptions = try {
        val r = call("auth", timeout = 20)
        AuthOptions((r["providers"].array ?: throw ApiException.NotRunLeo()).mapNotNull { it.string }, r["terms"].bool == true)
    } catch (e: ApiException.Server) {
        if (e.status == 404) AuthOptions() else throw e // servers before version 1.1 accept only passwords
    }

    private fun signIn(path: String, body: Row): SignIn {
        val r = call(path, body)
        return SignIn(server, r["username"].string ?: throw ApiException.NotRunLeo(), r["token"].string ?: throw ApiException.NotRunLeo())
    }

    fun login(username: String, password: String, device: String) =
        signIn("login", row("username" to username, "password" to password, "device_name" to device))

    /** Finishes a sign-in in the browser with the one-time code. */
    fun exchange(code: String, verifier: String, device: String) =
        signIn("oauth/token", row("code" to code, "verifier" to verifier, "device_name" to device))

    fun signOut(token: String, everywhere: Boolean = false) { call(if (everywhere) "logout/all" else "logout", emptyMap(), token) }
    fun deleteAccount(token: String) { call("account/delete", emptyMap(), token) }

    /** Address that opens the sign-in page of [provider]. */
    fun startUrl(provider: String, state: String, verifier: String, language: String): String {
        val challenge = encode(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray()))
        val query = mapOf("redirect" to "runleo://auth", "state" to state, "challenge" to challenge, "lang" to language)
        return "$server/api/oauth/start/$provider?" + query.entries.joinToString("&") { (k, v) -> "$k=${URLEncoder.encode(v, "UTF-8")}" }
    }

    fun sync(cursor: String, changes: Changes, token: String, check: Boolean = false): Reply {
        val r = call("sync", row("protocol" to 2, "cursor" to cursor, "changes" to changes.mapKeys { it.key.key }, "check" to check), token)
        return Reply(
            r["cursor"].string ?: throw if ("rev" in r) ApiException.OldServer() else ApiException.NotRunLeo(),
            r["more"].bool == true, r["reset"].bool == true, r["changes"].obj.orEmpty(),
            r["rejected"].array.orEmpty().mapNotNullTo(HashSet()) { it.obj?.get("id").string }, r["now"].long ?: 0, r["digest"].string,
        )
    }

    /** Returns when something has changed after [revision] or after half a minute, with the revision of the last change. */
    fun waitForChange(revision: Long, token: String): Long =
        call("wait?rev=$revision", token = token, timeout = 40)["rev"].long ?: throw ApiException.NotRunLeo()

    companion object {
        fun normalize(address: String): String {
            val s = address.trim().trimEnd('/')
            return if (s.isEmpty() || "://" in s) s else "https://$s"
        }

        private fun encode(bytes: ByteArray) = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
        fun secret() = encode(ByteArray(32).also(SecureRandom()::nextBytes))
    }
}
