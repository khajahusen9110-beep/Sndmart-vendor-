package com.example.util

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class QuickPhotoTest {
    @Test fun aBigFirstTryIsShrunkBySizeToLandNearTheTarget() {
        // 100 KB at 800 px, target 20 KB: 800 * sqrt(0.2) * 0.92 = about 329 px
        val s = ImageCompressor.nextSide(800, 100 * 1024, ImageCompressor.TARGET_BYTES)
        assertTrue("side $s", s in 320..340)
    }

    @Test fun theNextSideNeverGrowsAndNeverGoesBelowTheFloor() {
        assertEquals(800, ImageCompressor.nextSide(800, 5 * 1024, ImageCompressor.TARGET_BYTES)) // already small: no change
        assertEquals(200, ImageCompressor.nextSide(800, 50_000_000, ImageCompressor.TARGET_BYTES)) // absurdly big: the floor
        assertTrue(ImageCompressor.nextSide(600, 40 * 1024, ImageCompressor.TARGET_BYTES) < 600)
    }

    @Test fun anEmptySizeDoesNotDivideByZero() {
        assertTrue(ImageCompressor.nextSide(800, 0, ImageCompressor.TARGET_BYTES) in 200..800)
    }
}
