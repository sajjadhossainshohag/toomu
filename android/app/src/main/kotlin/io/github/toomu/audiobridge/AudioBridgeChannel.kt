package io.github.toomu.audiobridge

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** `toomu/audio_bridge` on the phone: connect, disconnect, volume, and the state on every change. */
internal class AudioBridgeChannel(context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "toomu/audio_bridge")
    private val changed: () -> Unit = { channel.invokeMethod("state", state()) }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "connect" -> {
                    // Checked in Dart (AudioBridgeInvite.parse).
                    AudioBridge.connect(
                        context.applicationContext,
                        Invite(
                            call.argument<List<String>>("addresses")!!,
                            call.argument<Int>("port")!!,
                            call.argument<ByteArray>("pin")!!,
                            call.argument<ByteArray>("token")!!,
                        ),
                    )
                    result.success(null)
                }
                "reconnect" -> {
                    AudioBridge.reconnect(context.applicationContext)
                    result.success(null)
                }
                "disconnect" -> {
                    AudioBridge.stop(null)
                    result.success(null)
                }
                "talk" -> {
                    AudioBridge.talk(call.arguments as Boolean)
                    result.success(null)
                }
                "volume" -> {
                    AudioBridge.volume = (call.arguments as Number).toFloat()
                    result.success(null)
                }
                "state" -> result.success(state())
                else -> result.notImplemented()
            }
        }
        AudioBridge.listener = changed
    }

    private fun state() = mapOf(
        "phase" to AudioBridge.phase.name.lowercase(),
        "pc" to AudioBridge.pc,
        "message" to AudioBridge.message,
        "canReconnect" to AudioBridge.canReconnect,
        "quiet" to AudioBridge.quiet,
        "volume" to AudioBridge.volume.toDouble(),
        "delay" to AudioBridge.delay,
        "bluetooth" to AudioBridge.bluetooth,
        "talking" to AudioBridge.talking,
        "voice" to AudioBridge.voiceState,
    )

    /** The screen is gone; the sound isn't (its notification ends it). */
    fun dispose() {
        if (AudioBridge.listener === changed) AudioBridge.listener = null
        channel.setMethodCallHandler(null)
    }
}
