package io.github.toomu

/**
 * What a native crash's tombstone says (Android 12+ keeps it in ApplicationExitInfo as protobuf,
 * AOSP's `tombstone.proto`): the signal, the abort message and the crashing thread's frames. Read without
 * a protobuf library: only the few fields used here.
 */
object Tombstone {
    private const val MAX_FRAMES = 16

    data class Summary(val signal: String?, val abort: String?, val thread: String?, val frames: List<String>) {
        /** One line for the diagnostics log: "SIGSEGV in thread mpv/vo: libmpv.so mp_image_unref+20 ← …". */
        fun text(): String {
            val where = listOfNotNull(signal ?: "crash", thread?.let { "in thread $it" }).joinToString(" ")
            val top = frames.take(4).joinToString(" ← ")
            return listOfNotNull(where + if (top.isEmpty()) "" else ": $top", abort?.let { "abort: $it" })
                .joinToString(" — ")
        }

        /** The frames one per line, as a crash report's stack. */
        fun stack(): String = frames.withIndex().joinToString("\n") { (i, f) -> "#%02d %s".format(i, f) }
    }

    private class Field(val number: Int, val wire: Int, val varint: Long, val bytes: ByteArray?) {
        fun string(): String? = bytes?.let { String(it, Charsets.UTF_8) }
        fun message(): List<Field>? = bytes?.let { fields(it) }
    }

    /** The fields of one message, or null when [b] isn't one. */
    private fun fields(b: ByteArray): List<Field>? {
        val out = mutableListOf<Field>()
        var i = 0
        fun varint(): Long? {
            var shift = 0
            var result = 0L
            while (i < b.size && shift < 64) {
                val byte = b[i++].toInt()
                result = result or ((byte and 0x7f).toLong() shl shift)
                if (byte and 0x80 == 0) return result
                shift += 7
            }
            return null
        }
        while (i < b.size) {
            val key = varint() ?: return null
            val number = (key ushr 3).toInt()
            if (number <= 0) return null
            when (val wire = (key and 7).toInt()) {
                0 -> out += Field(number, wire, varint() ?: return null, null)
                1 -> { if (i + 8 > b.size) return null; i += 8 }
                2 -> {
                    val len = varint() ?: return null
                    if (len < 0 || i + len > b.size) return null
                    out += Field(number, wire, 0, b.copyOfRange(i, i + len.toInt()))
                    i += len.toInt()
                }
                5 -> { if (i + 4 > b.size) return null; i += 4 }
                else -> return null
            }
        }
        return out
    }

    fun summarize(bytes: ByteArray): Summary? {
        val top = fields(bytes) ?: return null
        val tid = top.firstOrNull { it.number == 6 && it.wire == 0 }?.varint?.toInt()
        val signal = top.firstOrNull { it.number == 10 && it.wire == 2 }?.message()?.let { s ->
            s.firstOrNull { it.number == 2 && it.wire == 2 }?.string()
                ?: s.firstOrNull { it.number == 1 && it.wire == 0 }?.let { "signal ${it.varint}" }
        }
        val abort = top.firstOrNull { it.number == 14 && it.wire == 2 }?.string()?.takeIf { it.isNotBlank() }
        // threads: map<uint32 tid, Thread>; the crashing thread is the tombstone's own tid.
        var crashing: List<Field>? = null
        for (entry in top.filter { it.number == 16 && it.wire == 2 }) {
            val e = entry.message() ?: continue
            val key = e.firstOrNull { it.number == 1 && it.wire == 0 }?.varint?.toInt()
            val thread = e.firstOrNull { it.number == 2 && it.wire == 2 }?.message() ?: continue
            if (key == tid) {
                crashing = thread
                break
            }
            if (crashing == null) crashing = thread
        }
        val name = crashing?.firstOrNull { it.number == 2 && it.wire == 2 }?.string()?.takeIf { it.isNotBlank() }
        val frames = crashing.orEmpty()
            .filter { it.number == 4 && it.wire == 2 }
            .take(MAX_FRAMES)
            .mapNotNull { f -> f.message()?.let(::frame) }
        if (signal == null && abort == null && frames.isEmpty()) return null
        return Summary(signal, abort, name, frames)
    }

    // BacktraceFrame: rel_pc 1, function_name 4, function_offset 5, file_name 6.
    private fun frame(f: List<Field>): String {
        val file = f.firstOrNull { it.number == 6 && it.wire == 2 }?.string().orEmpty().substringAfterLast('/')
        val function = f.firstOrNull { it.number == 4 && it.wire == 2 }?.string().orEmpty()
        val offset = f.firstOrNull { it.number == 5 && it.wire == 0 }?.varint ?: 0
        val pc = f.firstOrNull { it.number == 1 && it.wire == 0 }?.varint ?: 0
        val at = if (function.isEmpty()) "pc %x".format(pc) else "$function+$offset"
        return "${file.ifEmpty { "?" }} $at"
    }
}
