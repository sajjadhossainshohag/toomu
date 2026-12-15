package io.github.toomu

import android.content.Context
import android.media.MediaCodecList
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * The data saver's questions to Android (channel "toomu/data_saver"):
 *
 *  - network()          -> {metered, kind: "mobile" | "wifi" | "other"} of the active network
 *  - hardwareDecoders() -> {av1, vp9, avc}: whether the phone decodes each in hardware
 *
 * and "toomu/data_saver/network" (events): the same map each time the active network changes.
 */
class DataSaverBridge(context: Context, messenger: BinaryMessenger) {
    private val connectivity = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var callback: ConnectivityManager.NetworkCallback? = null

    init {
        MethodChannel(messenger, "toomu/data_saver").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "network" -> result.success(network())
                    "hardwareDecoders" -> Thread {
                        val found = try {
                            hardwareDecoders()
                        } catch (e: Exception) {
                            Log.w(TAG, "decoders unknown", e)
                            null
                        }
                        main.post { result.success(found) }
                    }.start()
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                Log.w(TAG, "${call.method} failed", e)
                result.error("DATA_SAVER", e.toString(), null)
            }
        }
        EventChannel(messenger, "toomu/data_saver/network").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                sink = events
                listen()
            }

            override fun onCancel(arguments: Any?) {
                sink = null
                stop()
            }
        })
    }

    private fun network(): Map<String, Any> {
        val caps = connectivity.getNetworkCapabilities(connectivity.activeNetwork)
        return mapOf(
            "metered" to connectivity.isActiveNetworkMetered,
            "kind" to NetworkKinds.of(
                cellular = caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true,
                wifi = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true,
                ethernet = caps?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true,
            ),
        )
    }

    private fun send() {
        main.post {
            try {
                sink?.success(network())
            } catch (e: Exception) {
                Log.w(TAG, "network unknown", e)
            }
        }
    }

    private fun listen() {
        if (callback != null) return
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                send()
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                send()
            }

            override fun onLost(network: Network) {
                send()
            }
        }
        try {
            connectivity.registerDefaultNetworkCallback(cb)
            callback = cb
        } catch (e: Exception) {
            Log.w(TAG, "no network callback", e)
        }
        send()
    }

    private fun stop() {
        val cb = callback ?: return
        callback = null
        try {
            connectivity.unregisterNetworkCallback(cb)
        } catch (e: Exception) {
            Log.w(TAG, "network callback not removed", e)
        }
    }

    fun dispose() = stop()

    private fun hardwareDecoders(): Map<String, Boolean> {
        val found = mutableMapOf("av1" to false, "vp9" to false, "avc" to false)
        for (info in MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos) {
            if (info.isEncoder) continue
            val accelerated = if (Build.VERSION.SDK_INT >= 29) info.isHardwareAccelerated && !info.isSoftwareOnly else null
            if (!DecoderNames.isHardware(info.name, accelerated)) continue
            for (type in info.supportedTypes) {
                DecoderNames.keyOf(type)?.let { found[it] = true }
            }
        }
        Log.i(TAG, "hardware decoders: $found")
        return found
    }

    companion object {
        private const val TAG = "DataSaver"
    }
}

/** Which MediaCodec decoders run in hardware (pure, unit-tested). */
object DecoderNames {
    private val softwarePrefixes = listOf("omx.google.", "c2.android.", "omx.ffmpeg.", "c2.ffmpeg.", "omx.sec.avc.sw", "omx.qti.vp9.sw")

    /**
     * [accelerated]: Android's own answer (API 29+), null before. Names say it too: Google's and FFmpeg's
     * decoders are software, and ".sw." ones; ".secure" ones only play DRM video, never a player's.
     */
    fun isHardware(name: String, accelerated: Boolean?): Boolean {
        val n = name.lowercase()
        if (n.endsWith(".secure") || softwarePrefixes.any { n.startsWith(it) } || n.contains(".sw.")) return false
        return accelerated ?: true
    }

    fun keyOf(mime: String): String? = when (mime.lowercase()) {
        "video/av01" -> "av1"
        "video/x-vnd.on2.vp9" -> "vp9"
        "video/avc" -> "avc"
        else -> null
    }
}

/** The kind of network, as the data meter counts it (pure, unit-tested). */
object NetworkKinds {
    fun of(cellular: Boolean, wifi: Boolean, ethernet: Boolean): String = when {
        wifi || ethernet -> "wifi"
        cellular -> "mobile"
        else -> "other"
    }
}
