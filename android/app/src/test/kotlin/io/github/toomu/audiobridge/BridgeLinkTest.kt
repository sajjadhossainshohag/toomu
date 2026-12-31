package io.github.toomu.audiobridge

import java.io.ByteArrayInputStream
import java.io.DataInputStream
import java.net.InetAddress
import java.security.KeyStore
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The phone's connection to a PC (a small TLS server here, whose certificate starts in 2090). */
class BridgeLinkTest {
    private val keys = KeyStore.getInstance("PKCS12").apply {
        load(ByteArrayInputStream(Base64.getMimeDecoder().decode(CERTIFICATE)), "toomu1".toCharArray())
    }
    private val pin = MessageDigest.getInstance("SHA-256").digest(keys.getCertificate("pc").encoded)
    private val token = ByteArray(16) { it.toByte() }
    private val server = SSLContext.getInstance("TLS").run {
        val factory = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm())
        factory.init(keys, "toomu1".toCharArray())
        init(factory.keyManagers, null, null)
        serverSocketFactory.createServerSocket(0, 5, InetAddress.getByName("127.0.0.1")) as SSLServerSocket
    }
    private val heard = LinkedBlockingQueue<String>()
    private var link: BridgeLink? = null

    @After
    fun tearDown() {
        link?.close()
        server.close()
    }

    private fun connect(addresses: List<String> = listOf("127.0.0.1"), pin: ByteArray = this.pin, patience: Long = 5) {
        val events = object : BridgeLink.Events {
            override fun waiting() { heard += "waiting" }
            override fun accepted(pc: String) { heard += "accepted $pc" }
            override fun sound(data: ByteArray, length: Int) { heard += "sound $length" }
            override fun quiet() { heard += "quiet" }
            override fun voice(state: Int) { heard += "voice $state" }
            override fun reconnecting() { heard += "reconnecting" }
            override fun ended(message: String) { heard += message }
        }
        link = BridgeLink(
            Invite(addresses, server.localPort, pin, token), "My phone", events,
            patience = TimeUnit.SECONDS.toNanos(patience), silence = 1500,
        )
        Thread(link!!::run).start()
    }

    private fun next() = heard.poll(10, TimeUnit.SECONDS)

    private val comeBack = ByteArray(16) { (it + 100).toByte() }

    /** The PC says yes. */
    private fun SSLSocket.allow(pc: String = "Desk") {
        say(1, *(comeBack + pc.toByteArray()))
        assertEquals("accepted $pc", next())
    }

    private fun accept(token: ByteArray = this.token): SSLSocket {
        server.soTimeout = 10_000
        val phone = server.accept() as SSLSocket
        val input = DataInputStream(phone.inputStream)
        assertEquals(2, input.readUnsignedByte())
        assertArrayEquals(token, ByteArray(16).also(input::readFully))
        assertEquals("My phone", String(ByteArray(input.readUnsignedByte()).also(input::readFully)))
        return phone
    }

    private fun SSLSocket.say(type: Int, vararg data: Byte) {
        outputStream.write(byteArrayOf(type.toByte(), (data.size shr 8).toByte(), data.size.toByte()) + data)
        outputStream.flush()
    }

    @Test
    fun `a phone whose clock is behind the PC's still connects`() {
        connect()
        val phone = accept()
        phone.say(6)
        assertEquals("waiting", next())
        phone.allow()
        phone.say(3, *ByteArray(960))
        assertEquals("sound 960", next())
        phone.say(5)
        assertEquals(BridgeLink.STOPPED, next())
        assertEquals("a PC that stopped can't be reconnected to", null, link!!.again)
    }

    @Test
    fun `the PC's other address is tried when the first one is another network's`() {
        connect(addresses = listOf("127.0.0.1", "127.0.0.1").let { listOf("127.77.0.1") + it })
        accept().allow()
    }

    @Test
    fun `a Wi-Fi blip reconnects by itself, with the token the PC gave for it`() {
        connect()
        accept().run { allow(); close() }
        assertEquals("reconnecting", next())
        accept(comeBack).allow()
        assertArrayEquals(comeBack, link!!.again!!.token)
    }

    @Test
    fun `a PC that went silent counts as lost`() {
        connect()
        accept().allow()
        assertEquals("reconnecting", next())
    }

    @Test
    fun `a PC that stays away ends it with why`() {
        connect(patience = 1)
        accept().run { allow(); close() }
        server.close()
        while (true) if (next().also { check(it != null) } == BridgeLink.LOST) break
    }

    @Test
    fun `the answers of the PC are told apart`() {
        for ((code, message) in listOf(1 to BridgeLink.DECLINED, 2 to BridgeLink.OLD_CODE, 3 to BridgeLink.BUSY)) {
            connect()
            accept().say(2, code.toByte())
            assertEquals(message, next())
        }
    }

    @Test
    fun `another PC at that address is refused before it gets the token`() {
        connect(pin = ByteArray(32))
        server.soTimeout = 10_000
        val phone = server.accept() as SSLSocket
        val read = runCatching { phone.inputStream.read() }.getOrDefault(-1)
        assertEquals(-1, read)
        assertEquals(BridgeLink.OLD_CODE, next())
    }

    @Test
    fun `disconnecting tells the PC`() {
        connect()
        val phone = accept()
        phone.allow()
        link!!.close()
        val said = generateSequence { phone.inputStream.read().takeIf { it >= 0 } }.toList()
        assertTrue("said $said", 9 in said)
    }

    @Test
    fun `the voice arrives whole between the signs of life, then the PC hears that it is over`() {
        connect()
        val phone = accept()
        phone.allow()
        phone.say(7, 1)
        assertEquals("voice 1", next())
        val said = ByteArray(960) { (it % 7).toByte() } // full of what "alive" and "leaves" look like
        said[5] = 9
        Thread { repeat(300) { link!!.talk(said, 960); Thread.sleep(8) }; link!!.silent() }.start()
        val input = DataInputStream(phone.inputStream)
        var voices = 0
        var alive = 0
        while (true) {
            when (val type = input.readUnsignedByte()) {
                2 -> alive++
                3 -> {
                    assertEquals(960, input.readUnsignedShort())
                    assertArrayEquals(said, ByteArray(960).also(input::readFully))
                    voices++
                }
                4 -> break
                else -> throw AssertionError("byte $type")
            }
            if (voices % 100 == 1) phone.say(4) // the PC is still there
        }
        assertEquals(300, voices)
        assertTrue("said it is there $alive times", alive >= 2)
    }

    @Test
    fun `a voice without a connection goes nowhere, and is back after a Wi-Fi blip`() {
        connect()
        val first = accept()
        link!!.talk(ByteArray(4), 4) // nobody allowed it yet
        first.allow()
        first.close()
        assertEquals("reconnecting", next())
        link!!.talk(ByteArray(4), 4)
        val again = accept(comeBack)
        again.allow()
        again.say(4)
        assertEquals("quiet", next())
        link!!.talk(byteArrayOf(1, 2, 3, 4), 4)
        val input = DataInputStream(again.inputStream)
        while (input.readUnsignedByte() != 3) Unit
        assertEquals(4, input.readUnsignedShort())
        assertArrayEquals(byteArrayOf(1, 2, 3, 4), ByteArray(4).also(input::readFully))
    }

    @Test
    fun `disconnecting ends the connection though the voice is stuck in a dead network`() {
        connect()
        val phone = accept()
        phone.allow()
        phone.say(4)
        assertEquals("quiet", next())
        // Nobody reads at the PC: the network's buffers fill up and the voice waits.
        val stuck = Thread { repeat(20_000) { link!!.talk(ByteArray(960), 960) } }.apply { start() }
        Thread.sleep(700)
        assertTrue("it waits", stuck.isAlive)
        link!!.close()
        stuck.join(5000)
        assertTrue("still waiting", !stuck.isAlive)
    }

    private companion object {
        /** Self-signed, valid from 2090-01-01 only. */
        const val CERTIFICATE = """
            MIID+AIBAzCCA6IGCSqGSIb3DQEHAaCCA5MEggOPMIIDizCCASIGCSqGSIb3DQEHAaCCARMEggEPMIIBCzCCAQcGCyqGSIb3DQEM
            CgECoIG9MIG6MGYGCSqGSIb3DQEFDTBZMDgGCSqGSIb3DQEFDDArBBS91Suyk2xZ6UA4MAYQAoSmHAKV9AICJxACASAwDAYIKoZI
            hvcNAgkFADAdBglghkgBZQMEASoEEIKTjyLX1dAqsNQbaSts4nsEUKtxf+cRRfr4k6WFnw6udqDMPrelh3HIiaP/r/viAh/QIHm5
            wsGAAUzK+K++GOnIQ1ki9A3eED7f1ev/XRhBfQwa0qg64etQOLTs20pY5T47MTgwEwYJKoZIhvcNAQkUMQYeBABwAGMwIQYJKoZI
            hvcNAQkVMRQEElRpbWUgMTc5ODYzMDQ3NDIyNzCCAmEGCSqGSIb3DQEHBqCCAlIwggJOAgEAMIICRwYJKoZIhvcNAQcBMGYGCSqG
            SIb3DQEFDTBZMDgGCSqGSIb3DQEFDDArBBTTyIdJpudvSEoFOApiAfBkdpxSrgICJxACASAwDAYIKoZIhvcNAgkFADAdBglghkgB
            ZQMEASoEEIidkucT5s2pdcQc/gSFyjiAggHQtDWs6MSH0XA5KJgSVHtU3lszoVYlS3JMcYL7J2iz9S5PjzLHzLUG71ggfaDWWBs7
            jrBKV13pGs8YtDFESNmMkmW2j4GKq9W2GRhilXG5g3HO18QvP57Lz0xahLFPp0wiW9rZErn934M7Izjgpc4nnOd0avKgGxN08WVY
            0SLTh1RU8+aiUzD2nLpSNWIFbRnPSl8AsMcoeiXXkIuOdPwIijvx7yVKvUALK3b9CYNgGmE/JOTXNOuhBBmp089FOAJa0di+ZvbQ
            SCkhBy03RQ+3geg4zFYk7+Jz+bIo7SxflowjWOKKi5cdPydwGZJ1AqETjfaSfPTA02DLwvP9MCpBqfSAwu8Gii7GpH9nHoTHFHEt
            DUwbwSM5vlO4vqf+DBLMHrgFzk/zHmLBtv7VmVqj08G58Ic35Q6AzL9dr6PmJJ6PJxQjNJxfrGzUHRJ8ETIGoZlZtJwj0KgIhmbJ
            rquG6iAgBpKDTu0A/oRYUiinyHAHCV6ZFrMEINaNe6w/FmNpUTy0snxHcLg7GowlT/LOuALQ11jNGuyeXww+R0yhGcHDE+O+NhVg
            zgS8BqiM7Rnnb1fuvG51DItDGfNqzt3+o9ML0UopOtuNhDW6UbBRvCIwTTAxMA0GCWCGSAFlAwQCAQUABCCxer608wGIb6zwiOpc
            GIBJNlI8KFkeyVK3mRwsJB9qygQU3YmKNiueP0FOcylwm0GEWcsebcMCAicQ
        """
    }
}
