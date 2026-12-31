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
    /** This phone's microphone goes to the PC. */
    val talking get() = voice != null
    /** What the PC does with the voice (BridgeLink.VOICE_…); null: it can't take it (an older Toomu). */
    var voiceState: Int? = null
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
    private var voice: BridgeVoice? = null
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

    /** Turns the microphone on or off; only the person does the first, with Toomu in front of them. */
    fun talk(on: Boolean) {
        if (on == talking) return
        val link = link
        if (on && (link == null || phase != Phase.PLAYING || voiceState == null)) return
        if (on) message = null
        voice?.stop()
        voice = null
        if (on) voice = BridgeVoice(link!!) { main.post { if (AudioBridge.link === link) noVoice(MIC_REFUSED) } }
        // Android lets only a service that says so use the microphone in the background.
        if (!AudioBridgeService.show() && on) return noVoice(MIC_REFUSED)
        voice?.start()
        listener?.invoke()
    }

    private fun noVoice(why: String) {
        if (!talking) return
        talk(false)
        message = why
        listener?.invoke()
    }

    private const val MIC_REFUSED = "The microphone couldn't be used. Another app may have it."
    private const val PC_REFUSED = "The PC couldn't play your voice. Pick another output for it there."

    /** Ends it; [why] is shown to the person, null when it was them. */
    fun stop(why: String?) {
        val link = link ?: return
        voice?.stop()
        voice = null
        voiceState = null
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
                voiceState = null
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

        override fun voice(state: Int) = post {
            voiceState = state
            if (state == BridgeLink.VOICE_FAILED) noVoice(PC_REFUSED)
            listener?.invoke()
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
