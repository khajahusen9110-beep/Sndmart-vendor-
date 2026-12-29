package com.example.util

import org.junit.Assert.*
import org.junit.Test

class LiveUpdatesTest {
    private fun p(orders: String, quotes: String = "q") = VendorPulse(true, orders, quotes)

    @Test fun `loads only what changed`() {
        val w = PulseWatch()
        assertFalse(w.started)
        assertEquals(PulseWatch.Reload(orders = true, quotes = true), w.see(p("a"), 1_000_000))
        assertTrue(w.started)
        assertEquals(PulseWatch.Reload(false, false), w.see(p("a"), 1_020_000))
        assertEquals(PulseWatch.Reload(true, false), w.see(p("b"), 1_040_000))
        assertEquals(PulseWatch.Reload(false, true), w.see(p("b", "q2"), 1_060_000))
    }

    @Test fun `everything again after 5 minutes, also when nothing changed`() {
        val w = PulseWatch(); w.see(p("a"), 1_000_000)
        assertFalse(w.see(p("a"), 1_299_000).orders)
        assertEquals(PulseWatch.Reload(true, true), w.see(p("a"), 1_300_000))
        assertFalse(w.see(p("a"), 1_320_000).orders)
    }

    @Test fun `without an answer the screens load every 40 seconds and a change is not lost`() {
        val w = PulseWatch(); w.see(p("a"), 1_000_000)
        assertFalse(w.see(null, 1_020_000).orders)
        assertTrue(w.see(null, 1_040_000).orders)
        assertFalse(w.see(null, 1_060_000).orders)
        assertTrue(w.see(p("b"), 1_061_000).orders)
        w.forget(); assertFalse(w.started); assertTrue(w.see(p("b"), 1_062_000).orders)
    }

    @Test fun `reads the pulse`() {
        assertEquals(VendorPulse(false, "x", "y"), VendorPulse.from("""{"active": false, "orders": "x", "quotes": "y"}"""))
        assertTrue(VendorPulse.from("""{"orders": "x", "quotes": "y"}""").active)
    }

    private class Server(var answer: (Map<String, Any?>) -> Pair<String?, String?>) {
        val asked = mutableListOf<Any?>(); var oldCalls = 0; var now = 1_000_000L; val shown = mutableListOf<Pair<String?, String?>>()
        val screen = LiveScreen("t_live", { _, b, done -> asked += b["p_stamp"]; val (j, e) = answer(b); done(j, e) }, { done -> oldCalls++; done("[old]", null) }, clock = { now })
        fun load(take: Boolean = true) = screen.load { j, e -> shown += j to e; take }
    }
    private fun live(stamp: () -> String): (Map<String, Any?>) -> Pair<String?, String?> =
        { b -> (if (b["p_stamp"] == stamp()) """{"same": true, "stamp": "${stamp()}"}""" else """{"stamp": "${stamp()}", "tables": []}""") to null }

    @Test fun `sends the stamp and shows data only when it is new`() {
        var stamp = "s1"
        val s = Server(live { stamp })
        s.load(); s.load(); stamp = "s2"; s.load(); s.load()
        assertEquals(listOf(null, "s1", "s1", "s2"), s.asked)
        assertEquals(listOf(true, false, true, false), s.shown.map { it.first != null })
        assertTrue(s.shown.all { it.second == null })
        s.now += 60_000; s.load()
        assertNull(s.asked.last()); assertNotNull(s.shown.last().first)
    }

    @Test fun `data that the screen did not take is asked for again`() {
        val s = Server(live { "s1" })
        s.load(take = false); s.load()
        assertEquals(listOf<Any?>(null, null), s.asked)
    }

    @Test fun `errors are shown, an old server gets the old call`() {
        val s = Server { null to "No internet" }
        s.load(); assertEquals(null to "No internet", s.shown.last()); assertEquals(0, s.oldCalls)
        s.answer = { null to "Could not find the function public.t_live(p_stamp) in the schema cache" }
        s.load(); s.load()
        assertEquals(2, s.oldCalls); assertEquals(2, s.asked.size); assertEquals("[old]" to null, s.shown.last())
    }
}
