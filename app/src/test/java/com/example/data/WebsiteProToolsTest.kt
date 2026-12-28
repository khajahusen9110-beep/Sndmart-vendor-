package com.example.data

import com.example.data.model.BulkPrices
import com.example.data.model.Integrations
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WebsiteProToolsTest {
    @Test fun wholesaleRowsAreChecked() {
        val (ok, none) = BulkPrices.parse(listOf("25" to "50", "10" to "55", "" to ""), 60.0)
        assertNull(none)
        assertEquals(listOf(10, 25), ok!!.map { it.minQty })
        assertEquals("Zyada quantity par rate kam hona chahiye.", BulkPrices.parse(listOf("10" to "60"), 60.0).second)
        assertEquals("Zyada quantity par rate kam hona chahiye.", BulkPrices.parse(listOf("10" to "50", "25" to "55"), 60.0).second)
        assertEquals("Quantity 2 ya zyada honi chahiye.", BulkPrices.parse(listOf("1" to "50"), 60.0).second)
        assertEquals("Har quantity alag honi chahiye.", BulkPrices.parse(listOf("10" to "55", "10" to "50"), 60.0).second)
        assertEquals("Rate number mein likhein.", BulkPrices.parse(listOf("10" to "abc"), 60.0).second)
        assertTrue(BulkPrices.parse(emptyList(), 60.0).first!!.isEmpty())
    }

    @Test fun wholesaleIsRead() {
        val b = BulkPrices.from("""{"allowed":true,"plan_name":"Enterprise","products":[{"id":"r","name":"Rice","price":60,"unit":"1 kg","tiers":[{"min_qty":10,"price":55}]}]}""")
        assertEquals(55.0, b.products[0].tiers[0].price, 0.001)
        assertEquals("1 kg", b.products[0].unit)
    }

    @Test fun linksAreBuilt() {
        val l = Integrations.from("""{"feed_allowed":true,"feed_plan_name":"Pro","feed_on":true,"slug":"sri-ram","allowed":true,"plan_name":"Enterprise",
            "keys":[{"id":"k","name":"Tally","prefix":"snd_live_abcd","created_at":"2026-12-28T10:00:00Z","last_used_at":null}],"key":"snd_live_x"}""")
        assertEquals("https://x.supabase.co/functions/v1/website-feed?site=sri-ram", l.feedUrl("https://x.supabase.co/"))
        assertEquals("https://x.supabase.co/functions/v1/vendor-api", l.apiUrl("https://x.supabase.co"))
        assertEquals("snd_live_x", l.newKey)
        assertNull(l.keys[0].lastUsedAt)
    }
}
