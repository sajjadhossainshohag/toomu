package io.github.toomu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.ByteArrayOutputStream

/** A native crash (a long video stopping with "native crash (signal 0)") says where it happened. */
class TombstoneTest {

    // A minimal protobuf writer, enough to build a tombstone like Android's.
    private class Pb {
        val out = ByteArrayOutputStream()
        private fun varint(v: Long) {
            var x = v
            while (x and 0x7fL.inv() != 0L) {
                out.write(((x and 0x7f) or 0x80).toInt())
                x = x ushr 7
            }
            out.write(x.toInt())
        }
        fun int(n: Int, v: Long) = apply { varint((n.toLong() shl 3) or 0); varint(v) }
        fun bytes(n: Int, b: ByteArray) = apply { varint((n.toLong() shl 3) or 2); varint(b.size.toLong()); out.write(b) }
        fun str(n: Int, s: String) = bytes(n, s.toByteArray())
        fun msg(n: Int, m: Pb) = bytes(n, m.out.toByteArray())
        fun fixed64(n: Int) = apply { varint((n.toLong() shl 3) or 1); out.write(ByteArray(8)) }
    }

    private fun frame(file: String, function: String, offset: Long) =
        Pb().int(1, 0x1234).fixed64(2).str(4, function).int(5, offset).str(6, file)

    private fun thread(id: Int, name: String, vararg frames: Pb) =
        Pb().int(1, id.toLong()).str(2, name).also { t -> frames.forEach { t.msg(4, it) } }

    @Test
    fun `the crashing thread's frames, signal and abort message are read`() {
        val tombstone = Pb()
            .str(2, "HONOR/ELI-AN00/…:16/user/release-keys")
            .int(5, 4242)
            .int(6, 4300)
            .msg(10, Pb().int(1, 11).str(2, "SIGSEGV"))
            .str(14, "")
            // Another thread first: the crashing one is found by its id.
            .msg(16, Pb().int(1, 4242).msg(2, thread(4242, "main", frame("/system/lib64/libc.so", "epoll_wait", 8))))
            .msg(
                16,
                Pb().int(1, 4300).msg(
                    2,
                    thread(
                        4300,
                        "mpv/vo",
                        frame("/data/app/~~x/io.github.toomu/lib/arm64/libmpv.so", "mp_image_unref", 20),
                        frame("/data/app/~~x/io.github.toomu/lib/arm64/libmpv.so", "", 0),
                        frame("/system/lib64/libc.so", "__pthread_start", 64),
                    ),
                ),
            )
        val s = Tombstone.summarize(tombstone.out.toByteArray())!!
        assertEquals("SIGSEGV", s.signal)
        assertEquals("mpv/vo", s.thread)
        assertNull("an empty abort message is none", s.abort)
        assertEquals(listOf("libmpv.so mp_image_unref+20", "libmpv.so pc 1234", "libc.so __pthread_start+64"), s.frames)
        assertEquals(
            "SIGSEGV in thread mpv/vo: libmpv.so mp_image_unref+20 ← libmpv.so pc 1234 ← libc.so __pthread_start+64",
            s.text(),
        )
        assertEquals("#00 libmpv.so mp_image_unref+20\n#01 libmpv.so pc 1234\n#02 libc.so __pthread_start+64", s.stack())
    }

    @Test
    fun `an abort says why`() {
        val tombstone = Pb().int(6, 1).msg(10, Pb().int(1, 6).str(2, "SIGABRT")).str(14, "Out of file descriptors")
        assertEquals("SIGABRT — abort: Out of file descriptors", Tombstone.summarize(tombstone.out.toByteArray())!!.text())
    }

    @Test
    fun `something that is not a tombstone reads as nothing`() {
        assertNull(Tombstone.summarize("not a tombstone at all".toByteArray()))
        assertNull(Tombstone.summarize(ByteArray(0)))
    }
}
