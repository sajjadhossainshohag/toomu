package io.github.toomu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class CompiledYtDlpTest {

    @get:Rule val tmp = TemporaryFolder()

    private lateinit var source: File
    private lateinit var python: File
    private lateinit var dir: File
    private val copy get() = CompiledYtDlp(dir, source, python)
    private val whole = ByteArray(YtDlpBinaryFiles.MIN_BYTES.toInt() + 10) { 7 }

    @Before
    fun setUp() {
        source = tmp.newFile("yt-dlp").apply { writeBytes(whole) }
        python = tmp.newFile("libpython.zip.so").apply { writeBytes(ByteArray(100)) }
        dir = File(tmp.root, "compiled")
    }

    @Test
    fun `made once, then used`() {
        assertFalse(copy.usable)
        assertTrue(copy.wanted)
        assertTrue(copy.build { it.writeBytes(whole); true })
        assertTrue(copy.usable)
        assertFalse(copy.wanted)
    }

    @Test
    fun `a yt-dlp update or an app update with another Python never runs the old copy`() {
        copy.build { it.writeBytes(whole); true }
        source.writeBytes(whole + 1)
        assertFalse(copy.usable)
        assertTrue(copy.wanted)
        copy.build { it.writeBytes(whole); true }
        python.writeBytes(ByteArray(101))
        assertFalse(copy.usable)
        copy.clean()
        assertEquals("old copies deleted", 0, dir.listFiles()!!.size)
    }

    @Test
    fun `a copy that does not run or is cut short is not used, nor made again and again`() {
        assertFalse(copy.build { it.writeBytes(whole); false })
        assertFalse(copy.usable)
        assertFalse(copy.wanted)
        copy.clean()
        assertFalse("still refused after a restart", copy.wanted)
        source.writeBytes(whole + 1)
        assertTrue("another yt-dlp: tried again", copy.wanted)
        assertFalse(copy.build { it.writeBytes(ByteArray(10)); true })
        assertFalse(copy.usable)
    }

    @Test
    fun `yt-dlp replaced while its copy was being made`() {
        assertFalse(copy.build { it.writeBytes(whole); source.writeBytes(whole + 1); true })
        assertFalse(copy.usable)
        assertTrue(copy.wanted)
    }

    @Test
    fun `only a yt-dlp that Python cannot load counts as broken, not a site's error`() {
        val load = "Traceback (most recent call last):\n  File \"<frozen runpy>\"\nModuleNotFoundError: No module named 'yt_dlp'"
        assertTrue(CompiledYtDlp.failedToLoad(load))
        assertTrue(CompiledYtDlp.failedToLoad("libpython.so: can't find '__main__' module in '/x/yt-dlp.zip'"))
        // Damaged on the phone's storage: what Android's Python prints, with no traceback.
        assertTrue(CompiledYtDlp.failedToLoad("  File \"/x/yt-dlp.zip\", line 1\n    PK\nSyntaxError: source code cannot contain null bytes"))
        assertTrue(CompiledYtDlp.failedToLoad("Traceback (most recent call last):\nzlib.error: Error -3 while decompressing data"))
        assertFalse(CompiledYtDlp.failedToLoad("ERROR: [youtube] abc: Video unavailable"))
        assertFalse(CompiledYtDlp.failedToLoad("ERROR: unable to download video data: HTTP Error 403: Forbidden"))
        assertFalse(CompiledYtDlp.failedToLoad(""))
    }
}
