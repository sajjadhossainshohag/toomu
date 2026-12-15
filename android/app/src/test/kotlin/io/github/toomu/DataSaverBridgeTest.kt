package io.github.toomu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DataSaverBridgeTest {
    @Test
    fun `before Android 10 the name tells software decoders apart`() {
        assertTrue(DecoderNames.isHardware("c2.qti.av1.decoder", null))
        assertTrue(DecoderNames.isHardware("OMX.qcom.video.decoder.vp9", null))
        assertTrue(DecoderNames.isHardware("OMX.MTK.VIDEO.DECODER.AVC", null))
        assertFalse(DecoderNames.isHardware("OMX.google.vp9.decoder", null))
        assertFalse(DecoderNames.isHardware("c2.android.av1.decoder", null))
        assertFalse(DecoderNames.isHardware("c2.android.av1-dav1d.decoder", null))
        assertFalse(DecoderNames.isHardware("OMX.SEC.avc.sw.dec", null))
        assertFalse(DecoderNames.isHardware("OMX.ffmpeg.vp9.decoder", null))
    }

    @Test
    fun `Android's own answer counts, but never a software or secure decoder`() {
        assertFalse(DecoderNames.isHardware("c2.mtk.av1.decoder", false))
        assertTrue(DecoderNames.isHardware("c2.mtk.av1.decoder", true))
        assertFalse(DecoderNames.isHardware("c2.android.av1.decoder", true))
        assertFalse(DecoderNames.isHardware("c2.qti.vp9.decoder.secure", true))
    }

    @Test
    fun `the three codecs the saver asks about`() {
        assertEquals("av1", DecoderNames.keyOf("video/av01"))
        assertEquals("vp9", DecoderNames.keyOf("video/x-vnd.on2.vp9"))
        assertEquals("avc", DecoderNames.keyOf("video/avc"))
        assertNull(DecoderNames.keyOf("video/hevc"))
    }

    @Test
    fun `network kinds for the data meter`() {
        assertEquals("mobile", NetworkKinds.of(cellular = true, wifi = false, ethernet = false))
        assertEquals("wifi", NetworkKinds.of(cellular = false, wifi = true, ethernet = false))
        assertEquals("wifi", NetworkKinds.of(cellular = false, wifi = false, ethernet = true))
        assertEquals("other", NetworkKinds.of(cellular = false, wifi = false, ethernet = false))
    }
}
