package io.github.lnikitin.asterleo.core

import java.net.HttpURLConnection
import java.net.URI
import java.security.GeneralSecurityException
import java.security.Signature
import java.time.LocalDate
import java.util.Base64
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive

/**
 * What an app knows about the service that it is made for, from design/service.json: how it learns that the server has another
 * address, and where the user gets a new version. Only what the operator has signed counts, with a key that is not on any server.
 */
class Service(
    /** The public halves of the keys that the apps believe. Without one, nothing here ever happens. */
    val keys: List<String> = emptyList(),
    /** The last message about a move, so that a new version of the app knows of it from the start */
    val moved: String = "",
    /** Pages with the last message, for when the server does not answer any more */
    val places: List<String> = emptyList(),
    /** Where the user gets a new version of this app if it comes from Google Play, and where if it was installed from a file */
    val store: String = "", val files: String = "",
) {
    companion object {
        fun read(text: String): Service = parseObject(text).orEmpty().let { o ->
            fun list(name: String) = o[name].array.orEmpty().mapNotNull { it.string }
            Service(list("keys"), o["moved"].string.orEmpty(), list("places"), o["stores"].obj?.get("android").string.orEmpty(), o["stores"].obj?.get("android-file").string.orEmpty())
        }
    }
}

/** What is signed in this line for this [purpose] by one of these [keys] */
private fun signed(purpose: String, line: String, keys: List<String>): Row? {
    val parts = line.trim().split('.')
    if (line.length > 10_000 || parts.size < 2 || parts.any { it.isEmpty() || '=' in it }) return null
    val bytes = parts.map { p -> runCatching { Base64.getUrlDecoder().decode(p) }.getOrNull() ?: return null }
    val message = "asterleo/$purpose/1\n".toByteArray() + bytes[0]
    val isRight = keys.mapNotNull(Pocket::point).any { key ->
        bytes.drop(1).any { mark ->
            mark.size == 64 && try {
                Signature.getInstance("SHA256withECDSA").run { initVerify(key); update(message); verify(der(mark)) }
            } catch (_: GeneralSecurityException) { false }
        }
    }
    return if (isRight) parseObject(bytes[0].decodeToString()) else null
}

/** The two numbers of a signature the way Java wants them */
private fun der(mark: ByteArray): ByteArray {
    val numbers = listOf(mark.copyOf(32), mark.copyOfRange(32, 64)).map { java.math.BigInteger(1, it).toByteArray() }
    val inner = numbers.fold(ByteArray(0)) { all, n -> all + byteArrayOf(2, n.size.toByte()) + n }
    return byteArrayOf(0x30, inner.size.toByte()) + inner
}

/** https:// with a host and perhaps a port, and nothing else */
private val address = Regex("https://[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?")

private val JsonElement?.whole get() = (this as? JsonPrimitive)?.takeIf { it !is JsonNull && !it.isString }?.content?.toLongOrNull()

/**
 * Where the server is now for an app whose server is [here], and the number of this message. [number] is that of the last one that
 * the app has followed: an older message never counts again.
 */
internal fun moved(line: String, keys: List<String>, here: String, number: Long): Pair<String, Long>? {
    val m = signed("moved", line, keys) ?: return null
    val server = m["server"].string ?: return null
    val new = m["number"].whole ?: return null
    val old = m["from"].array ?: return null
    return (server to new).takeIf { address.matches(server) && new > number && new < 1L shl 31 && (server == here || old.any { it.string == here }) }
}

/** What the user has to know about the app and its server */
sealed interface Notice {
    /** It does not sync any more. */
    data object Outdated : Notice
    /** Another device has a newer app, and what it has written cannot be read here. */
    data object Behind : Notice
    /** It syncs until the end of this day. */
    data class Ends(val day: LocalDate) : Notice
    /** The user's own server says that it has another address. Nobody has signed that, so the user decides. */
    data class Moved(val server: String) : Notice
}

/** How many days before the end the user hears of it */
private const val EARLY = 60L

fun Database.notice(error: ApiException?, today: LocalDate): Notice? = when {
    error is ApiException.OldApp -> Notice.Outdated
    error is ApiException.Moved -> error.said.let { if (Api.isProtected(it) && Api.normalize(it) == it && it.none { c -> c in "?#@" }) Notice.Moved(it) else Notice.Outdated }
    isBehind -> Notice.Behind
    else -> parseDay(settings["ends"].string)?.takeIf { it <= today.plusDays(EARLY) }?.let { Notice.Ends(it) }
}

/** The text of a page, or null without an answer */
internal fun page(address: String): String? = try {
    (URI(address).toURL().openConnection() as HttpURLConnection).run {
        connectTimeout = 10_000
        readTimeout = 10_000
        useCaches = false
        try {
            if (responseCode != 200) null
            else inputStream.use { input ->
                val room = ByteArray(1 shl 16)
                var size = 0
                while (size < room.size) {
                    val n = input.read(room, size, room.size - size)
                    if (n < 0) break
                    size += n
                }
                room.decodeToString(0, size)
            }
        } finally { disconnect() }
    }
} catch (_: Exception) { null } // no connection, or an address that is none
