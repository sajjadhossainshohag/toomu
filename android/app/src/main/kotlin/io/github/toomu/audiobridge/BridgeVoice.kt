package io.github.toomu.audiobridge

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Process

/** This phone's microphone, to [link] until [stop]; [onFail] when another app has it or Android refuses it. */
internal class BridgeVoice(private val link: BridgeLink, private val onFail: () -> Unit) {
    @Volatile private var stopped = false

    fun start() = Thread(::record, "Audio Bridge microphone").start()

    fun stop() {
        stopped = true
    }

    @SuppressLint("MissingPermission") // asked for in Dart; refused, it throws and is told
    private fun record() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        var recorder: AudioRecord? = null
        val effects = mutableListOf<android.media.audiofx.AudioEffect>()
        try {
            val step = ByteArray(SoundBuffer.STEP * 2) // 10 ms, one side
            val least = AudioRecord.getMinBufferSize(
                SoundBuffer.RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT,
            )
            // Made for calls: the PC's sound from this phone's speaker is taken out where the phone can.
            val mic = AudioRecord(
                MediaRecorder.AudioSource.VOICE_COMMUNICATION, SoundBuffer.RATE, AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT, maxOf(least, 8 * step.size),
            )
            recorder = mic
            check(mic.state == AudioRecord.STATE_INITIALIZED)
            if (AcousticEchoCanceler.isAvailable()) AcousticEchoCanceler.create(mic.audioSessionId)?.let(effects::add)
            if (NoiseSuppressor.isAvailable()) NoiseSuppressor.create(mic.audioSessionId)?.let(effects::add)
            effects.forEach { it.enabled = true }
            mic.startRecording()
            check(mic.recordingState == AudioRecord.RECORDSTATE_RECORDING)
            while (!stopped) {
                val read = mic.read(step, 0, step.size)
                check(read >= 0)
                if (read > 0 && !stopped) link.talk(step, read)
            }
        } catch (_: RuntimeException) {
            if (!stopped) onFail()
        } finally {
            effects.forEach { it.release() }
            recorder?.release()
            link.silent()
        }
    }
}
