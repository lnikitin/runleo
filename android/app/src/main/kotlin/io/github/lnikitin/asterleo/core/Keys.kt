package io.github.lnikitin.asterleo.core

import java.math.BigInteger
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlinx.serialization.json.JsonObject

/**
 * The key of an account and what is made with it. The first device makes the secret, 16 random bytes, and it never leaves
 * the devices of the user: a new one gets it from a QR code or from the recovery code. See server/tools/asterleo.py.
 */
class Keys(val secret: ByteArray) {
    private val names = derive("ids")
    private val rows = SecretKeySpec(derive("rows"), "AES")

    /** What the server knows: it tells a right code from a wrong one. */
    val check = derive("check").copyOf(16).hex()

    /** For a shared list: whoever says it to the server has the link. */
    internal val word = derive("word").copyOf(16).hex()

    private fun derive(purpose: String) = derive(secret, purpose)

    /** The name of a row on the server. Nobody can tell the id or the table from it. */
    fun name(table: Table, id: String) = hmac(names, "${table.key}/$id".toByteArray()).copyOf(16).hex()

    /** The id and the key of a file from another app. They are the same at every import and on every device, so that nothing comes twice. */
    internal fun file(source: String): Pair<String, String> {
        val (id, key) = listOf("file", "file key").map { hmac(names, "$it/$source".toByteArray()) }
        return id.copyOf(16).hex() to Base64.getUrlEncoder().withoutPadding().encodeToString(key)
    }

    fun seal(table: Table, row: Row, nonce: ByteArray = ByteArray(12).also(random::nextBytes)): String {
        val text = JsonObject(row("t" to table.key) + row.wire()).toString().toByteArray()
        val step = if (text.size <= 1024) 128 else 1024
        val padded = text.copyOf((text.size + step - 1) / step * step) // the length of a title is nobody's business
        padded.fill(' '.code.toByte(), text.size)
        val cipher = cipher(Cipher.ENCRYPT_MODE, nonce, name(table, row["id"].string!!))
        return Base64.getEncoder().encodeToString(byteArrayOf(1) + nonce + cipher.doFinal(padded))
    }

    /** Null if this is not something that a device with the same key has made. */
    fun open(name: String, data: String): Pair<Table, Row>? = try {
        val raw = Base64.getDecoder().decode(data)
        if (raw.size < 13 || raw[0] != 1.toByte()) null
        else {
            val text = cipher(Cipher.DECRYPT_MODE, raw.copyOfRange(1, 13), name).doFinal(raw, 13, raw.size - 13)
            val row = parseObject(text.decodeToString())
            val table = Table.entries.find { it.key == row?.get("t").string }
            if (table != null && name(table, row!!["id"].string.orEmpty()) == name) table to row - "t" else null
        }
    } catch (_: GeneralSecurityException) { null } catch (_: IllegalArgumentException) { null }

    private fun cipher(mode: Int, nonce: ByteArray, name: String): Cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
        init(mode, rows, GCMParameterSpec(128, nonce))
        updateAAD("asterleo/1/$name".toByteArray())
    }

    val recoveryCode: String get() {
        val n = BigInteger(1, secret).shiftLeft(12).or(checksum(secret).toBigInteger())
        return (27 downTo 0).map { LETTERS[n.shiftRight(5 * it).toInt() and 31] }.chunked(4) { it.joinToString("") }.joinToString("-")
    }

    /** What the QR code says. */
    val qrText get() = QR + recoveryCode.replace("-", "")

    companion object {
        private const val LETTERS = "0123456789ABCDEFGHJKMNPQRSTVWXYZ" // no I, L, O and U: they are easily misread
        private const val QR = "ASTERLEO:"
        private val random = SecureRandom()

        fun new() = Keys(bytes(16))
        internal fun bytes(count: Int) = ByteArray(count).also(random::nextBytes)

        /** Sealed by an app that is newer than this one: it cannot be read here, but it is not damaged either. */
        fun isNewer(data: String): Boolean = data.length % 4 == 0 && runCatching { Base64.getDecoder().decode(data) }.getOrNull()?.firstOrNull()?.let { it != 1.toByte() } == true

        /** HKDF with SHA-256. */
        internal fun derive(secret: ByteArray, purpose: String) = hmac(hmac("asterleo".toByteArray(), secret), purpose.toByteArray() + 1)

        /** The key from what the user has typed or scanned, or null if there is a mistake in it. */
        fun read(text: String): Keys? {
            val digits = text.trim().uppercase().removePrefix(QR).filterNot { it.isWhitespace() || it in "-\u2010\u2011\u2013\u2014\u00a0" }
                .map { LETTERS.indexOf(when (it) { 'O' -> '0'; 'I', 'L' -> '1'; else -> it }) }
            if (digits.size != 28 || -1 in digits) return null
            val n = digits.fold(BigInteger.ZERO) { n, d -> n.shiftLeft(5).or(d.toBigInteger()) }
            val bytes = n.shiftRight(12).toByteArray()
            val secret = ByteArray(16)
            for (i in 1..minOf(16, bytes.size)) secret[16 - i] = bytes[bytes.size - i]
            return if (checksum(secret) == n.toInt() and 0xfff) Keys(secret) else null
        }

        private fun checksum(secret: ByteArray): Int {
            val hash = sha256("asterleo code".toByteArray() + secret)
            return (hash[0].toInt() and 255 shl 8 or (hash[1].toInt() and 255)) shr 4
        }

        private fun hmac(key: ByteArray, message: ByteArray): ByteArray =
            Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(key, "HmacSHA256")); doFinal(message) }

    }
}

internal fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
internal fun unhex(text: String): ByteArray? = runCatching { text.chunked(2).map { it.toInt(16).toByte() }.toByteArray() }.getOrNull()
internal fun sha256(bytes: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(bytes)

/** Where the secret is kept on this device. */
interface Vault {
    fun load(): ByteArray?
    /** Null deletes it. */
    fun save(secret: ByteArray?)
}
