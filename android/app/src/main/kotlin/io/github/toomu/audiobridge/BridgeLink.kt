package io.github.toomu.audiobridge

import java.io.DataInputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509TrustManager

/** Where the PC is, the fingerprint of its certificate and a token: the scanned code's, or the one to come back with. */
internal class Invite(val addresses: List<String>, val port: Int, val pin: ByteArray, val token: ByteArray)

/**
 * The connection to the PC (modules/audio_bridge/audio_bridge_sender.dart is the other end): TLS, checked by
 * the fingerprint in the code. Once the PC said yes, a dropped connection (Wi-Fi blip) is made again by
 * itself for [patience]. No Android classes here, so a plain JVM test can run it.
 */
internal class BridgeLink(
    private val invite: Invite,
    private val phone: String,
    private val events: Events,
    /** An unconnected socket on the network that reaches [String]. */
    private val socketFor: (String) -> Socket = { Socket() },
    private val patience: Long = TimeUnit.SECONDS.toNanos(30),
    private val silence: Int = 8000,
) {
    interface Events {
        /** The PC asks its user. */
        fun waiting()
        /** The PC said yes (also after a reconnection); its sound follows. */
        fun accepted(pc: String)
        fun sound(data: ByteArray, length: Int)
        fun quiet()
        /** The PC takes this phone's voice: [VOICE_FAILED], [VOICE_READY] or [VOICE_ALONE]. */
        fun voice(state: Int)
        fun reconnecting()
        /** The end, unless [close] ended it: [message] says why. */
        fun ended(message: String)
    }

    companion object {
        private const val VERSION = 2
        private const val ACCEPTED = 1
        private const val REFUSED = 2
        private const val SOUND = 3
        private const val PING = 4
        private const val ENDED = 5
        private const val WAITING = 6
        private const val VOICE = 7
        private const val PHONE_ALIVE = 2
        private const val PHONE_TALKS = 3
        private const val PHONE_SILENT = 4
        private const val PHONE_LEAVES = 9

        const val VOICE_FAILED = 0
        const val VOICE_READY = 1
        /** It comes out of the output whose sound this phone plays, which is left out meanwhile. */
        const val VOICE_ALONE = 2

        private const val APPROVAL_WAIT = 70_000

        const val UNREACHABLE = "Couldn't reach the PC. Connect this phone to the PC's Wi-Fi, and if Windows " +
            "asked, allow Toomu on the network."
        const val OLD_CODE = "That code is no longer valid. Scan the one on the PC now."
        const val LOST = "The connection to the PC was lost."
        const val STOPPED = "The PC stopped sharing."
        const val DECLINED = "The PC declined."
        const val BUSY = "The PC is already playing on another phone."
        const val NO_SOUND = "The PC couldn't record its sound."
    }

    private class Finished(message: String) : Exception(message)
    private class WrongPc : IOException()

    @Volatile private var closed = false
    @Volatile private var socket: Socket? = null
    /** What [socket]'s encryption runs over. */
    @Volatile private var wire: Socket? = null
    /** The connection the PC said yes on. */
    @Volatile private var open: SSLSocket? = null
    /** One message at a time: the voice, "alive" and the goodbye come from three threads. */
    private val writing = ReentrantLock()
    private var token = invite.token
    private var accepted = false

    /** To connect to this PC again without a new code, while it goes on sharing; null if it can't be. */
    @Volatile var again: Invite? = null
        private set

    /** Runs until the connection is over; call it on its own thread. */
    fun run() {
        var lostAt = 0L
        var tries = 0
        while (!closed) {
            var heard = false
            try {
                session { heard = true }
            } catch (e: Finished) {
                return finish(e.message!!)
            } catch (e: IOException) {
                if (closed) return
                if (!accepted) return finish(if (e is WrongPc) OLD_CODE else UNREACHABLE)
            } finally {
                runCatching { socket?.close() }
                socket = null
            }
            val now = System.nanoTime()
            if (heard || lostAt == 0L) {
                lostAt = now
                tries = 0
            }
            if (now - lostAt > patience) return finish(LOST)
            if (!closed) events.reconnecting()
            pause(minOf(2000L, 300L shl minOf(tries++, 3)))
        }
    }

    /** Ends it from this side; the PC is told, so its screen follows at once. */
    fun close() {
        if (closed) return
        closed = true
        val s = socket ?: return
        // Network calls aren't allowed on Android's main thread, where the button is.
        Thread({
            // With the Wi-Fi gone the voice can be stuck in there, and closing the encrypted connection would
            // wait for it too.
            if (writing.tryLock(500, TimeUnit.MILLISECONDS)) {
                try {
                    runCatching { s.getOutputStream().write(PHONE_LEAVES) }
                } finally {
                    writing.unlock()
                }
            } else {
                runCatching { wire?.close() }
            }
            runCatching { s.close() }
        }, "Audio Bridge goodbye").start()
    }

    /** This phone's voice (48 kHz, mono, 16-bit little-endian); dropped while there is no connection. */
    fun talk(samples: ByteArray, length: Int) {
        val message = ByteArray(3 + length)
        message[0] = PHONE_TALKS.toByte()
        message[1] = (length shr 8).toByte()
        message[2] = length.toByte()
        samples.copyInto(message, 3, 0, length)
        tell(message)
    }

    fun silent() = tell(byteArrayOf(PHONE_SILENT.toByte()))

    private fun tell(message: ByteArray) {
        val s = open ?: return
        // A connection that broke is found and made again by the thread that reads it.
        runCatching { writing.withLock { s.outputStream.write(message) } }
    }

    private fun finish(message: String) {
        if (closed) return
        closed = true
        events.ended(message)
    }

    private fun pause(ms: Long) {
        val until = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(ms)
        while (!closed && System.nanoTime() < until) Thread.sleep(50)
    }

    private fun connect(): SSLSocket {
        val tls = SSLContext.getInstance("TLS").apply { init(null, arrayOf(PinnedCertificate(invite.pin)), null) }
        var wrong = false
        for (address in invite.addresses) {
            if (closed) break
            val plain = socketFor(address)
            socket = plain
            wire = plain
            try {
                plain.connect(InetSocketAddress(address, invite.port), 3000)
                plain.soTimeout = 6000
                plain.tcpNoDelay = true
                val secure = tls.socketFactory.createSocket(plain, address, invite.port, true) as SSLSocket
                socket = secure
                if (closed) secure.close()
                secure.startHandshake()
                return secure
            } catch (e: IOException) {
                // Another device has this address on this network: the PC may still be at the next one.
                if (e is SSLHandshakeException) wrong = true
                runCatching { plain.close() }
            }
        }
        throw if (wrong) WrongPc() else IOException("no address answered")
    }

    private fun session(heard: () -> Unit) {
        val s = connect()
        val name = phone.toByteArray().let { if (it.size <= 60) it else phone.take(15).toByteArray() }
        writing.withLock {
            s.outputStream.run {
                write(byteArrayOf(VERSION.toByte()) + token + byteArrayOf(name.size.toByte()) + name)
                flush()
            }
        }
        s.soTimeout = if (accepted) silence else APPROVAL_WAIT
        val input = DataInputStream(s.inputStream.buffered(16 * 1024))
        val data = ByteArray(65536)
        var alive: Thread? = null
        try {
            while (!closed) {
                val type = input.readUnsignedByte()
                val length = input.readUnsignedShort()
                input.readFully(data, 0, length)
                when (type) {
                    WAITING -> events.waiting()
                    ACCEPTED -> {
                        if (length < 16) throw IOException("cut short")
                        token = data.copyOf(16)
                        again = Invite(invite.addresses, invite.port, invite.pin, token)
                        accepted = true
                        heard()
                        s.soTimeout = silence
                        alive = Thread({ sayAlive(s) }, "Audio Bridge alive").apply { start() }
                        events.accepted(String(data, 16, length - 16))
                        open = s
                    }
                    SOUND -> events.sound(data, length)
                    PING -> events.quiet()
                    VOICE -> if (length > 0) events.voice(data[0].toInt())
                    ENDED -> {
                        again = null
                        throw Finished(STOPPED)
                    }
                    REFUSED -> throw Finished(
                        when (if (length > 0) data[0].toInt() else 0) {
                            2 -> OLD_CODE
                            3 -> BUSY
                            4 -> NO_SOUND
                            else -> DECLINED
                        }
                    )
                }
            }
        } finally {
            open = null
            alive?.interrupt()
        }
    }

    /** The PC lets a phone go that it hasn't heard from for a while. */
    private fun sayAlive(s: SSLSocket) {
        try {
            while (!closed && !s.isClosed) {
                writing.withLock { s.outputStream.write(PHONE_ALIVE) }
                Thread.sleep(2000)
            }
        } catch (_: IOException) {
        } catch (_: InterruptedException) {
        }
    }

    /**
     * The code's fingerprint is what makes this the right PC. Its dates are not looked at: they start the
     * moment sharing starts, so a phone whose clock is a little behind the PC's would refuse the right one.
     */
    private class PinnedCertificate(private val pin: ByteArray) : X509TrustManager {
        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) =
            throw CertificateException("no client certificates")

        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
            val certificate = chain?.firstOrNull() ?: throw CertificateException("no certificate")
            val digest = MessageDigest.getInstance("SHA-256").digest(certificate.encoded)
            if (!MessageDigest.isEqual(pin, digest)) throw CertificateException("another PC")
        }
    }
}
