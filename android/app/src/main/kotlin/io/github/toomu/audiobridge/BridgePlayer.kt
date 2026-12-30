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
import android.os.Handler
import android.os.Looper
import android.os.Process
import androidx.core.content.ContextCompat

/** Plays [buffer] on the phone until [stop]; [onEnd] when Android takes the sound away (another app, earbuds out). */
internal class BridgePlayer(
    private val context: Context,
    private val buffer: SoundBuffer,
    private val onEnd: (String) -> Unit,
) {
    @Volatile var volume = 1f
    @Volatile private var duck = 1f
    @Volatile private var stopped = false

    private val manager = context.getSystemService(AudioManager::class.java)!!
    private val attributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
        .build()

    private val focus = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> duck = 1f
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> duck = 0.25f
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> duck = 0f // a call: the PC's sound is back after it
            AudioManager.AUDIOFOCUS_LOSS -> end("Another app is playing on this phone now.")
        }
    }
    private val request = if (Build.VERSION.SDK_INT >= 26) {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(attributes)
            .setWillPauseWhenDucked(true)
            .setOnAudioFocusChangeListener(focus, Handler(Looper.getMainLooper()))
            .build()
    } else null

    private val unplugged = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = end("The earphones were disconnected.")
    }

    fun start() {
        @Suppress("DEPRECATION")
        val granted = if (Build.VERSION.SDK_INT >= 26) manager.requestAudioFocus(request!!)
        else manager.requestAudioFocus(focus, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
        if (granted != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
            return end("The phone's sound is in use (a call?). Try again after it.")
        }
        ContextCompat.registerReceiver(
            context, unplugged, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        Thread(::play, "Audio Bridge player").start()
    }

    fun stop() {
        if (stopped) return
        stopped = true
        runCatching { context.unregisterReceiver(unplugged) }
        @Suppress("DEPRECATION")
        if (Build.VERSION.SDK_INT >= 26) manager.abandonAudioFocusRequest(request!!) else manager.abandonAudioFocus(focus)
    }

    private fun end(message: String) {
        if (!stopped) onEnd(message)
    }

    private fun track(): AudioTrack {
        val format = AudioFormat.Builder()
            .setSampleRate(SoundBuffer.RATE)
            .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .build()
        val least = AudioTrack.getMinBufferSize(SoundBuffer.RATE, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT)
        return AudioTrack.Builder()
            .setAudioAttributes(attributes)
            .setAudioFormat(format)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setBufferSizeInBytes(maxOf(least, 4 * SoundBuffer.STEP * SoundBuffer.FRAME))
            // A video on the PC stays in step with its sound.
            .apply { if (Build.VERSION.SDK_INT >= 26) setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY) }
            .build()
    }

    /** The phone's own audio clock sets the pace: each write waits until there is room for it. */
    private fun play() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        var playing: AudioTrack? = null
        try {
            var track = track()
            playing = track
            check(track.state == AudioTrack.STATE_INITIALIZED)
            val step = ShortArray(SoundBuffer.STEP * 2)
            var applied = 1f
            track.play()
            while (!stopped) {
                val wanted = volume * duck
                if (wanted != applied) {
                    track.setVolume(wanted)
                    applied = wanted
                }
                buffer.read(step)
                var at = 0
                while (at < step.size && !stopped) {
                    val n = track.write(step, at, step.size - at, AudioTrack.WRITE_BLOCKING)
                    if (n == AudioTrack.ERROR_DEAD_OBJECT) { // Android's sound server restarted
                        track.release()
                        track = track()
                        playing = track
                        track.play()
                        applied = 1f
                        break
                    }
                    check(n >= 0)
                    at += n
                }
            }
        } catch (_: RuntimeException) {
            end("This phone couldn't play the sound.")
        } finally {
            playing?.release()
        }
    }
}
