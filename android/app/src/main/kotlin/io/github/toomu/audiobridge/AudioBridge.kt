package io.github.toomu.audiobridge

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import java.net.InetAddress
import java.net.Socket

/**
 * The phone's side of Audio Bridge: it belongs to the app, not to a screen, and [AudioBridgeService] keeps it
 * going with the screen off. Everything here is on the main thread, except what [BridgeLink] calls.
 */
@SuppressLint("StaticFieldLeak") // the application's context
internal object AudioBridge {
    enum class Phase { OFF, CONNECTING, WAITING, PLAYING, RECONNECTING }

    var phase = Phase.OFF
        private set
    var pc = ""
        private set
    /** Why the last connection ended. */
    var message: String? = null
        private set
    /** Connected, but nothing plays on the PC. */
    var quiet = false
        private set
    /** Milliseconds the sound spends on this phone; null until measured. The PC and the network come on top. */
    var delay: Int? = null
        private set
    /** The sound goes to Bluetooth earphones or a speaker, which add a delay of their own. */
    var bluetooth = false
        private set
    /** The PC that played last: [reconnect] works while it goes on sharing. */
    val canReconnect get() = phase == Phase.OFF && last != null
    var volume = 1f
        set(value) {
            field = value.coerceIn(0f, 1f)
            player?.volume = field
        }

    /** The app's screen, while there is one. */
    var listener: (() -> Unit)? = null

    private val main = Handler(Looper.getMainLooper())
    private var context: Context? = null
    private var link: BridgeLink? = null
    private var last: Invite? = null
    private var player: BridgePlayer? = null
    private val buffer = SoundBuffer()

    fun reconnect(app: Context) {
        val invite = last ?: return
        val name = pc
        connect(app, invite)
        pc = name
        last = invite
    }

    fun connect(app: Context, invite: Invite) {
        stop(null)
        last = null
        context = app
        message = null
        quiet = false
        pc = ""
        buffer.clear()
        val events = Events()
        val link = BridgeLink(invite, phoneName(app), events, { socketFor(app, it) })
        events.link = link
        this.link = link
        show(Phase.CONNECTING)
        AudioBridgeService.start(app)
        Thread(link::run, "Audio Bridge link").start()
    }

    /** Ends it; [why] is shown to the person, null when it was them. */
    fun stop(why: String?) {
        val link = link ?: return
        this.link = null
        link.close()
        // Unreachable just now, or never reached yet: worth another try. Not when the PC said no.
        last = if (why == BridgeLink.OLD_CODE || why == BridgeLink.STOPPED) null else link.again ?: last
        player?.stop()
        player = null
        delay = null
        bluetooth = false
        message = why
        quiet = false
        show(Phase.OFF)
        context?.let(AudioBridgeService::stop)
    }

    private fun show(phase: Phase) {
        this.phase = phase
        listener?.invoke()
        if (phase != Phase.OFF) AudioBridgeService.refresh()
    }

    private class Events : BridgeLink.Events {
        var link: BridgeLink? = null
        private var sounding: Boolean? = null

        /** On the main thread, unless another connection took this one's place meanwhile. */
        private fun post(block: () -> Unit) {
            main.post { if (AudioBridge.link === link) block() }
        }

        override fun waiting() = post { show(Phase.WAITING) }

        override fun accepted(pc: String) {
            buffer.clear()
            sounding = null
            post {
                AudioBridge.pc = pc
                show(Phase.PLAYING)
                val app = context
                if (player == null && app != null) {
                    player = BridgePlayer(
                        app, buffer,
                        onDelay = { ms, wireless -> post { delay = ms; bluetooth = wireless; listener?.invoke() } },
                        onEnd = { why -> post { stop(why) } },
                    ).also { it.volume = volume; it.start() }
                }
            }
        }

        override fun sound(data: ByteArray, length: Int) {
            buffer.write(data, length)
            if (sounding != true) sounds(true)
        }

        override fun quiet() {
            buffer.quiet()
            if (sounding != false) sounds(false)
        }

        private fun sounds(yes: Boolean) {
            sounding = yes
            post { quiet = !yes; listener?.invoke() }
        }

        override fun reconnecting() = post { if (phase != Phase.RECONNECTING) show(Phase.RECONNECTING) }
        override fun ended(message: String) = post { stop(message) }
    }

    private fun phoneName(app: Context): String =
        (if (Build.VERSION.SDK_INT >= 25) Settings.Global.getString(app.contentResolver, Settings.Global.DEVICE_NAME) else null)
            ?.takeIf { it.isNotBlank() } ?: "${Build.MANUFACTURER} ${Build.MODEL}"

    /**
     * A socket on the network the PC is on. Android sends an app's traffic over mobile data when the Wi-Fi
     * has no internet (a PC's own hotspot, a router that is offline), where the PC can't be reached.
     */
    private fun socketFor(app: Context, address: String): Socket {
        val target = InetAddress.getByName(address)
        val networks = app.getSystemService(ConnectivityManager::class.java)!!
        @Suppress("DEPRECATION")
        for (network in networks.allNetworks) {
            val routes = networks.getLinkProperties(network)?.routes ?: continue
            if (routes.none { !it.isDefaultRoute && it.matches(target) }) continue
            runCatching { return network.socketFactory.createSocket() }
        }
        return Socket()
    }
}
