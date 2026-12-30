package io.github.toomu.audiobridge

import android.content.Context
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class AudioBridgeChannel(context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "toomu/audio_bridge")
    private var receiver: AudioBridgeReceiver? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "connectReceiver" -> {
                    val host = call.argument<String>("address").orEmpty()
                    val port = call.argument<Int>("port") ?: 0
                    val pin = decode(call.argument<String>("pin"), 32)
                    val token = decode(call.argument<String>("token"), 16)
                    if (!localAddress(host) || port !in 1..65535 || pin == null || token == null) {
                        result.error("invite", "Use a valid local pairing code from the PC.", null)
                    } else {
                        receiver?.stop()
                        receiver = AudioBridgeReceiver(context.applicationContext, host, port, pin, token).also { it.start() }
                        result.success(null)
                    }
                }
                "receiverStatus" -> result.success(mapOf(
                    "active" to (receiver?.active == true),
                    "message" to (receiver?.status ?: "Disconnected"),
                ))
                "receiverVolume" -> {
                    val volume = call.arguments as? Number
                    if (volume != null && volume.toDouble().isFinite()) receiver?.setVolume(volume.toFloat())
                    result.success(null)
                }
                "disconnectReceiver" -> {
                    receiver?.stop()
                    receiver = null
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() {
        receiver?.stop()
        receiver = null
        channel.setMethodCallHandler(null)
    }

    private fun decode(value: String?, size: Int): ByteArray? {
        if (value == null || value.length > 44) return null
        return runCatching { Base64.decode(value, Base64.URL_SAFE) }.getOrNull()?.takeIf { it.size == size }
    }

    private fun localAddress(host: String): Boolean {
        if (host.length !in 7..15) return false
        val fields = host.split('.')
        if (fields.size != 4) return false
        val values = fields.map { it.toIntOrNull() ?: return false }
        if (values.withIndex().any { (i, n) -> n !in 0..255 || fields[i] != n.toString() }) return false
        val (first, second) = values
        return first == 10 || (first == 172 && second in 16..31) || (first == 192 && second == 168)
    }
}
