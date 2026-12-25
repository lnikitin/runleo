package io.github.lnikitin.runleo.core

import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.UUID

object Identifiers {
    /** Names of the next occurrences and of the built-in views. The same value is in client/lib/store.dart. */
    private const val OWN = "b3c1a7de-52a4-4c0e-8a52-3f7f5a0c9e14"

    fun random() = UUID.randomUUID().toString()

    /** The same name gives the same id on every device (UUID version 5). */
    fun named(name: String, namespace: String = OWN): String {
        val space = UUID.fromString(namespace)
        val sha = MessageDigest.getInstance("SHA-1")
        sha.update(ByteBuffer.allocate(16).putLong(space.mostSignificantBits).putLong(space.leastSignificantBits).array())
        val b = ByteBuffer.wrap(sha.digest(name.toByteArray()))
        val high = b.getLong() and 0xf000L.inv() or 0x5000L
        val low = b.getLong() and (3L shl 62).inv() or (1L shl 63)
        return UUID(high, low).toString()
    }
}
