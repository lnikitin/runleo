package io.github.lnikitin.asterleo.core

import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.GeneralSecurityException
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.PublicKey
import java.security.interfaces.ECPrivateKey
import java.security.interfaces.ECPublicKey
import java.security.spec.ECFieldFp
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPrivateKeySpec
import java.security.spec.ECPublicKeySpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Links to shared lists, and the envelopes in which their members get a new secret. */

private fun url(bytes: ByteArray) = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
private fun unUrl(text: String): ByteArray? = runCatching { Base64.getUrlDecoder().decode(text) }.getOrNull()

/** The list and the secret from which its keys come */
class Link(val list: String, internal val secret: ByteArray) {
    /** [web] is the address of the web version. Without one the link opens the app. */
    internal fun text(web: String): String {
        val data = unhex(list.replace("-", ""))!! + secret
        return (if (web.isEmpty()) "asterleo://share/" else "$web#share=") + url(data + mark(data))
    }

    companion object {
        private val form = Regex("(?:#share=|asterleo://share/)([A-Za-z0-9_-]+)")
        private fun mark(data: ByteArray) = sha256("asterleo share".toByteArray() + data).copyOf(2)

        /** From a link, from the address that opens the app, or from a text with one of them in it */
        fun find(text: String): Link? = form.findAll(text).firstNotNullOfOrNull { m ->
            val data = m.groupValues[1].takeIf { it.length == 46 }?.let(::unUrl)?.takeIf { it.size == 34 } ?: return@firstNotNullOfOrNull null
            val h = data.copyOf(16).hex()
            if (!mark(data.copyOf(32)).contentEquals(data.copyOfRange(32, 34))) null
            else Link(listOf(h.take(8), h.substring(8, 12), h.substring(12, 16), h.substring(16, 20), h.substring(20)).joinToString("-"), data.copyOfRange(16, 32))
        }
    }
}

/** The keys of a member on P-256: a number, and the two coordinates of the point that belongs to it */
internal class Pocket(val private: String, val public: String) {
    companion object {
        private val curve: ECParameterSpec by lazy {
            AlgorithmParameters.getInstance("EC").run {
                init(ECGenParameterSpec("secp256r1"))
                getParameterSpec(ECParameterSpec::class.java)
            }
        }

        private fun BigInteger.bytes() = toByteArray().let { b -> ByteArray(32).also { for (i in 1..minOf(32, b.size)) it[32 - i] = b[b.size - i] } }

        fun new(): Pocket = KeyPairGenerator.getInstance("EC").run {
            initialize(ECGenParameterSpec("secp256r1"))
            val pair = generateKeyPair()
            val point = (pair.public as ECPublicKey).w
            Pocket(url((pair.private as ECPrivateKey).s.bytes()), url(point.affineX.bytes() + point.affineY.bytes()))
        }

        /** Null if this is not a public key. */
        fun point(public: String): PublicKey? {
            val point = unUrl(public)?.takeIf { it.size == 64 } ?: return null
            val (x, y) = BigInteger(1, point.copyOf(32)) to BigInteger(1, point.copyOfRange(32, 64))
            val p = (curve.curve.field as ECFieldFp).p
            // Not every system refuses a point that is not on the curve, and with such points somebody could find out the number.
            if (x >= p || y >= p || (y * y - (x * x * x + curve.curve.a * x + curve.curve.b)).mod(p).signum() != 0) return null
            return KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(ECPoint(x, y), curve))
        }

        /** The same for both sides, and nobody else can compute it. */
        private fun between(private: String, public: String, list: String, check: String): ByteArray? {
            val number = BigInteger(1, unUrl(private) ?: return null)
            val point = point(public) ?: return null
            val common = KeyAgreement.getInstance("ECDH").run {
                init(KeyFactory.getInstance("EC").generatePrivate(ECPrivateKeySpec(number, curve)))
                doPhase(point, true)
                generateSecret()
            }
            return Keys.derive(common, "share/$list/$check")
        }

        private fun cipher(mode: Int, key: ByteArray, nonce: ByteArray, list: String): Cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(mode, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
            updateAAD("asterleo/1/$list".toByteArray())
        }

        /** The new secret of a list for one member. Null if [public] is not a key. */
        fun seal(private: String, public: String, list: String, keys: Keys): String? = try {
            val nonce = Keys.bytes(12)
            between(private, public, list, keys.check)?.let { Base64.getEncoder().encodeToString(byteArrayOf(1) + nonce + cipher(Cipher.ENCRYPT_MODE, it, nonce, list).doFinal(keys.secret)) }
        } catch (_: GeneralSecurityException) { null }

        /** Null if it is not from the one whose public key this is, or not the secret that the server talks about. */
        fun open(private: String, public: String, list: String, check: String, envelope: String): ByteArray? = try {
            val raw = Base64.getDecoder().decode(envelope)
            if (raw.size < 29 || raw[0] != 1.toByte()) null
            else between(private, public, list, check)?.let { cipher(Cipher.DECRYPT_MODE, it, raw.copyOfRange(1, 13), list).doFinal(raw, 13, raw.size - 13) }?.takeIf { it.size == 16 && Keys(it).check == check }
        } catch (_: GeneralSecurityException) { null } catch (_: IllegalArgumentException) { null }
    }
}
