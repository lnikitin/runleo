package io.github.lnikitin.asterleo.core

import java.io.IOException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

sealed class ApiException : Exception() {
    class Offline : ApiException()
    class NotAsterleo : ApiException()
    /** Passwords and tokens would travel through the internet without protection. */
    class NotProtected : ApiException()
    /** The server has to be updated: it does not know this way of syncing yet. */
    class OldServer : ApiException()
    /** The server is newer: it does not know the way of syncing of this app any more. */
    class OldApp : ApiException()
    /** The server is at another address now: what it says about that, see [Syncer.follow]. */
    class Moved(val said: String) : ApiException()
    /** The data of this account is encrypted with a key that is not on this device: it needs the recovery code. */
    class NeedsKey : ApiException()
    class WrongPassword : ApiException()
    class Unauthorized : ApiException()
    class SignInFailed : ApiException()
    class LimitReached : ApiException()
    class TooManyAttempts : ApiException()
    class TooManyRequests : ApiException()
    /** A file is not what it was when it was added. */
    class Damaged : ApiException()
    class DiskFull : ApiException()
    /** The browser came back with an error: cancelled, not_allowed, no_email, disabled, failed. */
    class Refused(val reason: String) : ApiException()
    class Server(val status: Int) : ApiException()
}

class SignIn(val server: String, val username: String, val token: String)

/** @property todo null if the server is not set up for the import from Microsoft To Do */
class AuthOptions(
    val providers: List<String> = emptyList(), val terms: Boolean = false, val todo: TodoAccess? = null,
    /** The address of the web version, for links to shared lists. Empty if there is none. */
    val web: String = "",
    /** The project at Google through which the server wakes phones up, see Push.kt */
    val push: Row? = null,
)

/** Who asks: a device, or somebody who only has the link to a shared list and knows its word. */
internal sealed interface Who {
    class Token(val token: String) : Who
    class Link(val word: String) : Who
}

/** Answers instead of a server: path, body and word -> status and answer, null without a connection */
internal typealias StandIn = (String, Row?, String?) -> Pair<Int, Row>?

/**
 * How long a sync waits for an answer. It usually comes at once, so a request that the network has swallowed must not hold up
 * the next one for long. A connection that is only slow gets twice the time after every failure.
 */
internal object Patience {
    @Volatile
    private var factor = 1

    fun millis(size: Int) = (6000 + size / 16) * factor
    fun answered() { factor = 1 }
    fun lost() { factor = minOf(factor * 2, 8) }
}

/** All calls block, so they are made outside the main thread. */
class Api internal constructor(address: String, private val standIn: StandIn?) {
    constructor(address: String) : this(address, null)

    val server = normalize(address)

    @Volatile
    private var current: HttpURLConnection? = null

    /** Breaks off the call that is running in another thread: it ends with [ApiException.Offline]. */
    fun abort() { current?.disconnect() }

    internal fun call(path: String, body: Row? = null, who: Who? = null, timeout: Int = 30, sync: Boolean = false): Row {
        if (standIn != null) return (standIn.invoke(path, body, (who as? Who.Link)?.word) ?: throw ApiException.Offline()).let { (status, reply) -> judge(path, status, reply) }
        val (status, reply) = exchange(path, body?.let { json(it).toString().toByteArray() }, "application/json", who, if (sync) null else timeout)
        return judge(path, status, parseObject(reply.decodeToString()))
    }

    /** Sends a sealed part of a file, or gets it. */
    internal fun part(id: String, n: Int, token: String, data: ByteArray? = null): ByteArray {
        val (status, reply) = exchange("files/$id/$n", data, "application/octet-stream", Who.Token(token), null, "PUT")
        if (status != 200) judge("files/$id/$n", status, parseObject(reply.decodeToString()))
        return reply
    }

    /** Without a [timeout] it is a sync or a part of a file: they wait as long as is usual at the moment. */
    private fun exchange(path: String, data: ByteArray?, kind: String, who: Who?, timeout: Int?, method: String = "POST"): Pair<Int, ByteArray> {
        val url = runCatching { URI("$server/api/$path").toURL() }.getOrNull()?.takeIf { !it.host.isNullOrEmpty() } ?: throw ApiException.NotAsterleo()
        if (!isProtected(server)) throw if (url.protocol == "http") ApiException.NotProtected() else ApiException.NotAsterleo()
        val connection = url.openConnection() as? HttpURLConnection ?: throw ApiException.NotAsterleo()
        val sync = timeout == null
        current = connection
        try {
            connection.connectTimeout = 10_000
            connection.readTimeout = timeout?.times(1000) ?: Patience.millis(data?.size ?: 0)
            connection.useCaches = false
            when (who) {
                is Who.Token -> connection.setRequestProperty("Authorization", "Bearer ${who.token}")
                is Who.Link -> connection.setRequestProperty("Authorization", "Link ${who.word}")
                null -> Unit
            }
            if (data != null) {
                connection.doOutput = true
                connection.requestMethod = method
                connection.setRequestProperty("Content-Type", kind)
                connection.outputStream.use { it.write(data) }
            }
            val status = connection.responseCode
            val reply = (if (status < 400) connection.inputStream else connection.errorStream)?.use { it.readBytes() } ?: ByteArray(0)
            if (sync) Patience.answered()
            return status to reply
        } catch (_: SocketTimeoutException) {
            if (sync) Patience.lost()
            throw ApiException.Offline()
        } catch (_: IOException) {
            throw ApiException.Offline()
        } catch (_: RuntimeException) { // thrown by some versions of Android when the connection is broken off
            throw ApiException.Offline()
        } finally {
            current = null
            connection.disconnect()
        }
    }

    private fun judge(path: String, status: Int, reply: Row?): Row {
        // A proxy answers instead of a server that is being restarted.
        if (reply == null) throw if (status in 502..504) ApiException.Offline() else ApiException.NotAsterleo()
        if (status == 410) reply["moved"].string?.let { throw ApiException.Moved(it) }
        throw when (status) {
            200 -> return reply
            401 -> if (path == "login") ApiException.WrongPassword() else if (path == "oauth/token") ApiException.SignInFailed() else ApiException.Unauthorized()
            409 -> if (path.startsWith("files")) ApiException.Server(409) else ApiException.NeedsKey()
            426 -> ApiException.OldApp()
            413 -> ApiException.LimitReached()
            429 -> if (path == "login") ApiException.TooManyAttempts() else ApiException.TooManyRequests()
            else -> ApiException.Server(status)
        }
    }

    fun authOptions(): AuthOptions = try {
        val r = call("auth", timeout = 20)
        val todo = r["todo"].obj?.let { TodoAccess(it["client"].string.orEmpty(), it["tenant"].string.orEmpty()) }
        AuthOptions((r["providers"].array ?: throw ApiException.NotAsterleo()).mapNotNull { it.string }, r["terms"].bool == true, todo, r["web"].string.orEmpty(), r["push"].obj?.get("google").obj)
    } catch (e: ApiException.Server) {
        if (e.status == 404) AuthOptions() else throw e // servers before version 1.1 accept only passwords
    }

    private fun signIn(path: String, body: Row): SignIn {
        val r = call(path, body)
        return SignIn(server, r["username"].string ?: throw ApiException.NotAsterleo(), r["token"].string ?: throw ApiException.NotAsterleo())
    }

    fun login(username: String, password: String, device: String) =
        signIn("login", row("username" to username, "password" to password, "device_name" to device))

    /** Finishes a sign-in in the browser with the one-time code. */
    fun exchange(code: String, verifier: String, device: String) =
        signIn("oauth/token", row("code" to code, "verifier" to verifier, "device_name" to device))

    fun signOut(token: String, everywhere: Boolean = false) { call(if (everywhere) "logout/all" else "logout", emptyMap(), Who.Token(token)) }
    fun wake(token: String, address: String?) { call("push", row("service" to if (address == null) null else "google", "token" to address), Who.Token(token)) }
    fun deleteAccount(token: String) { call("account/delete", emptyMap(), Who.Token(token)) }

    /** Address that opens the sign-in page of [provider]. */
    fun startUrl(provider: String, state: String, verifier: String, language: String): String {
        val challenge = encode(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray()))
        val query = mapOf("redirect" to "asterleo://auth", "state" to state, "challenge" to challenge, "lang" to language)
        return "$server/api/oauth/start/$provider?" + query.entries.joinToString("&") { (k, v) -> "$k=${URLEncoder.encode(v, "UTF-8")}" }
    }

    /**
     * Tells the server which key this device has made, if it is the first one of the account, and returns the mark of the
     * key in use. With [replaces] the user starts over because that key is lost: the server deletes all rows.
     */
    fun key(token: String, check: String? = null, replaces: String? = null): String? = try {
        call("key", row("check" to check, "replaces" to replaces), Who.Token(token), sync = true)["check"].string
    } catch (e: ApiException.Server) {
        throw if (e.status == 404) ApiException.OldServer() else e
    }

    /** The rows of the account, or with [list] those of a shared list */
    internal fun sync(list: String?, keys: Keys, cursor: String, changes: Changes, who: Who, check: Boolean = false, tell: Boolean = false): Reply {
        val mine = if (list == null) Table.ACCOUNT else Table.SHARED
        val names = changes.flatMap { (t, rows) -> rows.map { r -> r["id"].string!!.let { keys.name(t, it) to RowId(t, it) } } }.toMap()
        val items = changes.flatMap { (t, rows) -> rows.map { r -> row("id" to keys.name(t, r["id"].string!!), "rev" to maxOf(r.rev, 0), "data" to keys.seal(t, r)) +
            (if (t == Table.TASKS) r.needed else emptyList()).let { if (it.isEmpty()) emptyMap() else row("files" to it) } } }
        val r = call(if (list == null) "sync" else "spaces/$list/sync", row("protocol" to 3, "key" to keys.check, "cursor" to cursor, "items" to items, "check" to check) + if (tell) row("tell" to true) else emptyMap(), who, sync = true)
        val damaged = HashMap<String, Long>()
        val newer = HashMap<String, Long>()
        return Reply(
            r["cursor"].string ?: throw ApiException.NotAsterleo(),
            r["more"].bool == true, r["reset"].bool == true, r["now"].long ?: 0, r["copy"].long ?: 0,
            r["accepted"].obj.orEmpty().entries.mapNotNull { (name, rev) -> names[name]?.let { it to (rev.long ?: 0) } }.toMap(),
            r["items"].array.orEmpty().mapNotNull { x ->
                val item = x.obj.orEmpty()
                val name = item["id"].string.orEmpty()
                val data = item["data"].string.orEmpty()
                val open = keys.open(name, data)?.takeIf { it.first in mine } // rows of other tables have no business there
                if (open == null) (if (Keys.isNewer(data)) newer else damaged)[name] = item["rev"].long ?: 0
                open?.let { (t, row) -> t to row + row("rev" to item["rev"]) }
            },
            r["rejected"].obj.orEmpty().keys.mapNotNullTo(HashSet(), names::get), damaged, newer, r["digest"].string, r["ends"].string.orEmpty(),
        )
    }

    companion object {
        fun normalize(address: String): String {
            val s = address.trim().trimEnd('/')
            return if (s.isEmpty() || "://" in s) s else "https://$s"
        }

        /** Passwords and tokens may go to this address: over HTTPS, or without it if nobody on the internet can listen in. */
        fun isProtected(server: String): Boolean {
            val address = runCatching { URI(server) }.getOrNull() ?: return false
            return !address.host.isNullOrEmpty() && (address.scheme == "https" || address.scheme == "http" && isPrivate(address.host))
        }

        /** This device, a private network or a VPN such as Tailscale. */
        fun isPrivate(host: String): Boolean {
            val name = host.trim('[', ']').trimEnd('.').lowercase()
            Regex("""(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}""").matchEntire(name)?.let { m ->
                val (a, b) = m.destructured.toList().map(String::toInt)
                return a == 10 || a == 127 || a == 192 && b == 168 || a == 169 && b == 254 || a == 172 && b in 16..31 || a == 100 && b in 64..127
            }
            if (':' in name) return name == "::1" || Regex("(f[cd][0-9a-f]{2}|fe[89ab][0-9a-f]):.*").matches(name)
            // A name without a dot belongs to the local network, unless it is a number in disguise.
            return Regex("[a-z][a-z0-9_-]*").matches(name) || listOf(".local", ".lan", ".home.arpa", ".internal", ".ts.net").any(name::endsWith)
        }

        private fun encode(bytes: ByteArray) = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
        fun secret() = encode(ByteArray(32).also(SecureRandom()::nextBytes))
    }
}
