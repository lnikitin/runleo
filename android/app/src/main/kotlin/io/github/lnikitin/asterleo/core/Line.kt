package io.github.lnikitin.asterleo.core

import java.io.Closeable
import java.io.DataInputStream
import java.io.EOFException
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.net.URI
import java.security.SecureRandom
import java.util.Base64
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

/**
 * An open connection to the server, a WebSocket. The server sends the revisions of the last changes over it, of the account and
 * of the shared lists, right away and after every change. All calls block; [close] from another thread breaks them off.
 */
internal class Line(server: String, private val keys: Keys, private val token: String) : Closeable {
    private val address = URI(server)
    @Volatile
    private var closed = false
    private var socket = Socket()
    private lateinit var input: DataInputStream

    /** Fails like a call of [Api]. */
    fun open() = guarded {
        val tls = address.scheme == "https"
        val host = address.host.removeSurrounding("[", "]")
        val port = if (address.port > 0) address.port else if (tls) 443 else 80
        socket.connect(InetSocketAddress(host, port), PATIENCE)
        socket.soTimeout = PATIENCE
        if (tls) {
            val secure = (SSLSocketFactory.getDefault() as SSLSocketFactory).createSocket(socket, host, port, true) as SSLSocket
            secure.sslParameters = secure.sslParameters.apply { endpointIdentificationAlgorithm = "HTTPS" } // checks the name in the certificate
            secure.startHandshake()
            socket = secure
        }
        if (closed) throw EOFException()
        input = DataInputStream(socket.getInputStream().buffered())
        val name = address.host + if (address.port > 0) ":${address.port}" else ""
        socket.getOutputStream().write((
            "GET ${address.rawPath.orEmpty()}/api/live?key=${keys.check} HTTP/1.1\r\nHost: $name\r\nAuthorization: Bearer $token\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
                "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: ${Base64.getEncoder().encodeToString(random(16))}\r\n\r\n"
            ).toByteArray())
        when (val status = text().split(" ").getOrNull(1)?.toIntOrNull()) {
            101 -> while (text().isNotEmpty()) Unit
            401 -> throw ApiException.Unauthorized()
            409 -> throw ApiException.NeedsKey()
            null -> throw ApiException.NotAsterleo()
            else -> throw ApiException.Server(status)
        }
    }

    /** The next message about changes. In between it makes sure that the connection is still alive. */
    fun next(): Row = guarded {
        while (true) {
            socket.soTimeout = QUIET
            val message = try { frame(input.readUnsignedByte()) } catch (_: SocketTimeoutException) {
                send(TEXT, "ping".toByteArray())
                socket.soTimeout = PATIENCE
                frame(input.readUnsignedByte())
            }
            message?.let(::parseObject)?.let { return@guarded it }
        }
        @Suppress("UNREACHABLE_CODE") emptyMap()
    }

    /** The text of a message, or null if it is one of the service messages. */
    private fun frame(first: Int): String? {
        socket.soTimeout = PATIENCE
        val size = when (val n = input.readUnsignedByte() and 127) {
            126 -> input.readUnsignedShort()
            127 -> throw EOFException() // nothing so long comes here
            else -> n
        }
        val data = ByteArray(size).also(input::readFully)
        when (first and 15) {
            TEXT -> return data.decodeToString()
            PING -> send(PONG, data)
            CLOSE -> throw EOFException()
        }
        return null
    }

    private fun send(kind: Int, data: ByteArray) {
        val mask = random(4) // required of every client
        socket.getOutputStream().write(byteArrayOf((128 or kind).toByte(), (128 or data.size.coerceAtMost(125)).toByte()) + mask + ByteArray(data.size.coerceAtMost(125)) { (data[it].toInt() xor mask[it % 4].toInt()).toByte() })
    }

    private fun text(): String {
        val line = StringBuilder()
        while (true) {
            val c = input.readUnsignedByte().toChar()
            if (c == '\n') return line.toString().trim()
            if (line.length > 8192) throw EOFException()
            line.append(c)
        }
    }

    private fun random(n: Int) = ByteArray(n).also(SecureRandom()::nextBytes)

    private fun <T> guarded(body: () -> T): T = try { body() } catch (_: IOException) { throw ApiException.Offline() } catch (_: RuntimeException) { throw ApiException.Offline() }

    override fun close() {
        closed = true
        runCatching { socket.close() }
    }

    private companion object {
        const val TEXT = 1
        const val CLOSE = 8
        const val PING = 9
        const val PONG = 10
        const val PATIENCE = 10_000
        /** Phone networks forget a silent connection, some of them after half a minute. */
        const val QUIET = 25_000
    }
}
