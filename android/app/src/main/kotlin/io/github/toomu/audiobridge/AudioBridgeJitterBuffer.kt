package io.github.toomu.audiobridge

import java.util.TreeMap

internal class AudioBridgeJitterBuffer {
    private val packets = TreeMap<Int, ByteArray>()
    private var next = 0

    @Synchronized
    fun offer(sequence: Int, decode: () -> ByteArray?): Boolean {
        if (sequence < next || packets.containsKey(sequence)) return false
        val pcm = decode() ?: return false
        if (sequence >= next + 32) {
            packets.clear()
            next = sequence
        }
        packets[sequence] = pcm
        return true
    }

    @Synchronized
    fun read(): ByteArray? {
        // Silence during an underrun must not advance beyond the last received packet.
        if (packets.isEmpty()) return null
        return packets.remove(next++)
    }
}
