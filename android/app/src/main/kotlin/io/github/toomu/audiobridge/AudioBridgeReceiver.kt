package io.github.toomu.audiobridge

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.os.Process
import androidx.core.content.ContextCompat
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.TreeMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509TrustManager

internal class AudioBridgeReceiver(
    private val context: Context,
    private val host: String,
    private val port: Int,
    private val pin: ByteArray,
    private val token: ByteArray,
) {
    companion object {
        private const val FRAMES = 240
        private const val PCM_BYTES = 960
        private const val HEADER = 21
        private const val PACKET = HEADER + PCM_BYTES + 16
        private const val FRAME_NANOS = 5_000_000L
        private const val MAX_PACKETS = 32
    }

    @Volatile var status = "Connecting to PC…"
        private set
    @Volatile private var closed = false
    @Volatile private var muted = false
    @Volatile private var volume = 1f
    @Volatile private var udp: DatagramSocket? = null
    @Volatile private var tcp: SSLSocket? = null
    val active: Boolean get() = !closed
    private val firstPacket = CountDownLatch(1)
    private val packets = TreeMap<Int, ByteArray>()
    private var next = 0

    fun start() {
        Thread(::receive, "Toomu Audio Bridge network").start()
    }

    fun stop(message: String = "Disconnected") {
        synchronized(this) {
            if (closed) return
            closed = true
            status = message
        }
        firstPacket.countDown()
        udp?.close()
        runCatching { tcp?.close() }
    }

    fun setVolume(value: Float) {
        volume = value.coerceIn(0f, 1f)
    }

    private fun receive() {
        try {
            // The Dart channel accepts only validated local IPv4 literals.
            val pc = InetAddress.getByName(host)
            DatagramSocket().use { packetsSocket ->
                udp = packetsSocket
                if (closed) return
                packetsSocket.soTimeout = 250
                val tls = SSLContext.getInstance("TLS").apply {
                    init(null, arrayOf(PinnedCertificate(pin)), null)
                }
                (tls.socketFactory.createSocket() as SSLSocket).use { control ->
                    tcp = control
                    if (closed) return
                    control.soTimeout = 8000
                    control.enabledProtocols = control.supportedProtocols.filter {
                        it == "TLSv1.2" || it == "TLSv1.3"
                    }.toTypedArray()
                    control.connect(InetSocketAddress(pc, port), 6000)
                    control.startHandshake()
                    val out = DataOutputStream(control.outputStream)
                    out.writeByte(1)
                    out.write(token)
                    out.writeShort(packetsSocket.localPort)
                    out.flush()
                    status = "Waiting for approval on the PC…"
                    control.soTimeout = 50000
                    val input = DataInputStream(control.inputStream)
                    if (input.readUnsignedByte() != 1) {
                        stop("The PC declined the connection. Get a new code and try again.")
                        return
                    }
                    val key = SecretKeySpec(ByteArray(32).also(input::readFully), "AES")
                    val session = ByteArray(8).also(input::readFully)
                    status = "Buffering…"
                    val playback = Thread(::play, "Toomu Audio Bridge playback")
                    playback.start()
                    try {
                        receivePackets(pc, packetsSocket, out, key, session)
                    } finally {
                        stop("Connection to the PC ended.")
                        playback.join()
                    }
                }
            }
        } catch (_: IOException) {
            stop("Could not connect. Check that the PC is sharing on the same network and use its latest code.")
        } catch (_: GeneralSecurityException) {
            stop("Could not verify the PC. Get a new pairing code from Toomu on Windows.")
        }
    }

    private fun receivePackets(
        pc: InetAddress,
        socket: DatagramSocket,
        control: DataOutputStream,
        key: SecretKeySpec,
        session: ByteArray,
    ) {
        val packet = DatagramPacket(ByteArray(PACKET + 1), PACKET + 1)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        var lastAudio = System.nanoTime()
        var nextPing = lastAudio
        while (!closed) {
            val now = System.nanoTime()
            if (now - lastAudio > TimeUnit.SECONDS.toNanos(8)) return
            if (now >= nextPing) {
                control.writeByte(2)
                control.flush()
                nextPing = now + TimeUnit.SECONDS.toNanos(2)
            }
            try {
                packet.length = packet.data.size
                socket.receive(packet)
            } catch (_: SocketTimeoutException) {
                continue
            }
            if (packet.length != PACKET || packet.address != pc) continue
            val data = packet.data
            if (data[0].toInt() != 1 || data[1].toInt() != 1 || data[2].toInt() != 0) continue
            if (session.indices.any { data[it + 3] != session[it] }) continue
            val header = ByteBuffer.wrap(data)
            val sequence = header.getInt(11)
            if (sequence !in 0 until 720000 || header.getInt(15) != sequence * FRAMES ||
                header.getShort(19).toInt() != PCM_BYTES) continue
            synchronized(packets) {
                if (sequence < next || packets.containsKey(sequence)) return@synchronized
                val pcm = try {
                    cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data, 3, 12))
                    cipher.updateAAD(data, 0, HEADER)
                    cipher.doFinal(data, HEADER, PCM_BYTES + 16)
                } catch (_: GeneralSecurityException) {
                    return@synchronized
                }
                if (sequence >= next + MAX_PACKETS) {
                    packets.clear()
                    next = sequence
                }
                packets[sequence] = pcm
                lastAudio = System.nanoTime()
                firstPacket.countDown()
            }
        }
    }

    private fun play() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
        if (!firstPacket.await(8, TimeUnit.SECONDS) || closed) return
        Thread.sleep(40)
        if (closed) return
        val manager = context.getSystemService(AudioManager::class.java) ?: run {
            stop("Android audio is unavailable.")
            return
        }
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
        val focus = AudioManager.OnAudioFocusChangeListener { change ->
            if (change == AudioManager.AUDIOFOCUS_LOSS) stop("Audio playback was interrupted.")
            muted = change != AudioManager.AUDIOFOCUS_GAIN
        }
        val request = if (Build.VERSION.SDK_INT >= 26) {
            AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(attributes)
                .setWillPauseWhenDucked(true)
                .setOnAudioFocusChangeListener(focus, android.os.Handler(android.os.Looper.getMainLooper()))
                .build()
        } else null
        @Suppress("DEPRECATION")
        val granted = if (Build.VERSION.SDK_INT >= 26 && request != null) manager.requestAudioFocus(request)
            else manager.requestAudioFocus(focus, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
        if (granted != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
            stop("Android audio is busy. Try connecting again.")
            return
        }
        val noisy = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                stop("The audio output disconnected. Reconnect to resume.")
            }
        }
        var registered = false
        try {
            ContextCompat.registerReceiver(context, noisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
                ContextCompat.RECEIVER_NOT_EXPORTED)
            registered = true
            val format = AudioFormat.Builder()
                .setSampleRate(48000)
                .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .build()
            val minBytes = AudioTrack.getMinBufferSize(48000, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT)
            check(minBytes > 0)
            val track = AudioTrack.Builder().setAudioAttributes(attributes).setAudioFormat(format)
                .setTransferMode(AudioTrack.MODE_STREAM).setBufferSizeInBytes(maxOf(minBytes, PCM_BYTES * 4)).build()
            try {
                check(track.state == AudioTrack.STATE_INITIALIZED)
                track.setVolume(0f)
                track.play()
                if (closed) return
                status = "Playing PC audio"
                val silence = ByteArray(PCM_BYTES)
                var deadline = System.nanoTime()
                var appliedVolume = 0f
                while (!closed) {
                    val pcm = synchronized(packets) { packets.remove(next++) } ?: silence
                    val desired = if (muted) 0f else volume
                    if (desired != appliedVolume) {
                        track.setVolume(desired)
                        appliedVolume = desired
                    }
                    var offset = 0
                    while (offset < pcm.size && !closed) {
                        val count = track.write(pcm, offset, pcm.size - offset, AudioTrack.WRITE_BLOCKING)
                        check(count > 0)
                        offset += count
                    }
                    val now = System.nanoTime()
                    deadline = maxOf(deadline + FRAME_NANOS, now)
                    val delay = deadline - now
                    if (delay > 0) TimeUnit.NANOSECONDS.sleep(delay)
                }
            } finally {
                track.release()
            }
        } catch (_: RuntimeException) {
            stop("Android could not play the audio stream.")
        } finally {
            if (registered) context.unregisterReceiver(noisy)
            @Suppress("DEPRECATION")
            if (Build.VERSION.SDK_INT >= 26 && request != null) manager.abandonAudioFocusRequest(request)
            else manager.abandonAudioFocus(focus)
        }
    }

    private class PinnedCertificate(private val pin: ByteArray) : X509TrustManager {
        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) =
            throw CertificateException("Client certificates are not supported")

        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
            val certificate = chain?.firstOrNull() ?: throw CertificateException("Missing PC certificate")
            certificate.checkValidity()
            val digest = MessageDigest.getInstance("SHA-256").digest(certificate.encoded)
            if (!MessageDigest.isEqual(pin, digest)) throw CertificateException("PC certificate did not match")
        }
    }
}
