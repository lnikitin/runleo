package io.github.lnikitin.asterleo

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.github.lnikitin.asterleo.core.Vault
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** The secret of the account lies in a file that only this phone can open: the key for it never leaves its secure chip. */
class PhoneVault(folder: File) : Vault {
    private val file = File(folder, "key")

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(NAME, null) as SecretKey?)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(NAME, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256).build())
        }.generateKey()
    }

    /** If it cannot be opened any more, the app asks for the recovery code. */
    override fun load(): ByteArray? = runCatching {
        val bytes = file.takeIf { it.exists() }?.readBytes() ?: return null
        Cipher.getInstance(MODE).run {
            init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12))
            doFinal(bytes, 12, bytes.size - 12)
        }
    }.getOrNull()

    override fun save(secret: ByteArray?) {
        if (secret == null) {
            file.delete()
            return
        }
        val cipher = Cipher.getInstance(MODE).apply { init(Cipher.ENCRYPT_MODE, key()) }
        val new = File(file.path + ".tmp")
        new.outputStream().use {
            it.write(cipher.iv + cipher.doFinal(secret))
            it.fd.sync()
        }
        check(new.renameTo(file))
    }

    private companion object {
        const val NAME = "asterleo"
        const val MODE = "AES/GCM/NoPadding"
    }
}
