package com.example.util

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ProductPricingTest {
    @Test fun withOptionsTheListedPriceIsTheLowestOption() {
        assertEquals(40.0, listedPrice(listOf(75.0, 40.0, 120.0), 999.0)!!, 0.001)
    }

    @Test fun theTypedPriceIsIgnoredWhenThereAreOptions() {
        // the Price box is hidden then, so whatever was typed before must not leak into the item price
        assertEquals(30.0, listedPrice(listOf(30.0), 5.0)!!, 0.001)
        assertEquals(30.0, listedPrice(listOf(30.0), null)!!, 0.001)
    }

    @Test fun withoutOptionsItIsTheTypedPrice() {
        assertEquals(249.0, listedPrice(emptyList(), 249.0)!!, 0.001)
        assertNull(listedPrice(emptyList(), null))
    }
}
