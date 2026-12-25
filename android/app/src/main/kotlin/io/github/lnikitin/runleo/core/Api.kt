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
    /** The server is newer: it does not know the way of syncing of this app any more. */
    class OldApp : ApiException()
    /** The data of this account is encrypted with a key that is not on this device: it needs the recovery code. */
    class NeedsKey : ApiException()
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

/** @property todo null if the server is not set up for the import from Microsoft To Do */
class AuthOptions(val providers: List<String> = emptyList(), val terms: Boolean = false, val todo: TodoAccess? = null)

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
            409 -> ApiException.NeedsKey()
            426 -> ApiException.OldApp()
            413 -> ApiException.LimitReached()
            429 -> if (path == "login") ApiException.TooManyAttempts() else ApiException.TooManyRequests()
            else -> ApiException.Server(status)
        }
    }

    fun authOptions(): AuthOptions = try {
        val r = call("auth", timeout = 20)
        val todo = r["todo"].obj?.let { TodoAccess(it["client"].string.orEmpty(), it["tenant"].string.orEmpty()) }
        AuthOptions((r["providers"].array ?: throw ApiException.NotRunLeo()).mapNotNull { it.string }, r["terms"].bool == true, todo)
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

    /**
     * Tells the server which key this device has made, if it is the first one of the account, and returns the mark of the
     * key in use. With [replaces] the user starts over because that key is lost: the server deletes all rows.
     */
    fun key(token: String, check: String? = null, replaces: String? = null): String? = try {
        call("key", row("check" to check, "replaces" to replaces), token)["check"].string
    } catch (e: ApiException.Server) {
        throw if (e.status == 404) ApiException.OldServer() else e
    }

    fun sync(keys: Keys, cursor: String, changes: Changes, token: String, check: Boolean = false): Reply {
        val names = changes.flatMap { (t, rows) -> rows.map { r -> r["id"].string!!.let { keys.name(t, it) to RowId(t, it) } } }.toMap()
        val items = changes.flatMap { (t, rows) -> rows.map { r -> row("id" to keys.name(t, r["id"].string!!), "rev" to maxOf(r.rev, 0), "data" to keys.seal(t, r)) } }
        val r = call("sync", row("protocol" to 3, "key" to keys.check, "cursor" to cursor, "items" to items, "check" to check), token)
        val damaged = HashMap<String, Long>()
        return Reply(
            r["cursor"].string ?: throw ApiException.NotRunLeo(),
            r["more"].bool == true, r["reset"].bool == true, r["now"].long ?: 0, r["copy"].long ?: 0,
            r["accepted"].obj.orEmpty().entries.mapNotNull { (name, rev) -> names[name]?.let { it to (rev.long ?: 0) } }.toMap(),
            r["items"].array.orEmpty().mapNotNull { x ->
                val item = x.obj.orEmpty()
                val name = item["id"].string.orEmpty()
                val open = keys.open(name, item["data"].string.orEmpty())
                if (open == null) damaged[name] = item["rev"].long ?: 0
                open?.let { (t, row) -> t to row + row("rev" to item["rev"]) }
            },
            r["rejected"].obj.orEmpty().keys.mapNotNullTo(HashSet(), names::get), damaged, r["digest"].string,
        )
    }

    /** Returns when something has changed after [revision] or after half a minute, with the revision of the last change. */
    fun waitForChange(revision: Long, keys: Keys, token: String): Long =
        call("wait?rev=$revision&key=${keys.check}", token = token, timeout = 40)["rev"].long ?: throw ApiException.NotRunLeo()

    companion object {
        fun normalize(address: String): String {
            val s = address.trim().trimEnd('/')
            return if (s.isEmpty() || "://" in s) s else "https://$s"
        }

        private fun encode(bytes: ByteArray) = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
        fun secret() = encode(ByteArray(32).also(SecureRandom()::nextBytes))
    }
}
