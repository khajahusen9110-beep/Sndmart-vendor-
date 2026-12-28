package com.example.data

import com.example.data.model.Order
import com.example.data.model.WebsiteCoupon
import com.example.data.model.WebsiteDashboard
import com.example.util.WebsiteMath
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WebsiteOffersTest {
    @Test fun readsCoupons() {
        val c = WebsiteCoupon.listFrom("""[{"id":"1","code":"SAVE10","kind":"percent","value":10,"max_discount":50,"min_order":200,"first_order_only":false,"show_on_site":true,
            "is_active":true,"ended":false,"ends_on":null,"used":3,"given":120.5},{"id":"2","code":"NEW40","kind":"flat","value":40,"max_discount":null,"min_order":0,"first_order_only":true}]""")
        assertEquals("10% off up to ₹50 above ₹200", c[0].summary)
        assertEquals(3, c[0].used)
        assertNull(c[0].endsOn)
        assertEquals("₹40 off, first order", c[1].summary)
        assertNull(c[1].maxDiscount)
    }

    @Test fun couponRulesMatchTheServer() {
        assertEquals("SAVE10", WebsiteCoupon.cleanCode("save-10 "))
        assertNull(WebsiteCoupon.problem("SAVE10", true, 10.0))
        assertNotNull(WebsiteCoupon.problem("AB", true, 10.0))
        assertNotNull(WebsiteCoupon.problem("SAVE95", true, 95.0))
        assertNull(WebsiteCoupon.problem("FLAT95", false, 95.0))
        assertNotNull(WebsiteCoupon.problem("FLAT", false, 5001.0))
        assertNotNull(WebsiteCoupon.problem("SAVE", true, null))
    }

    @Test fun lastDayUsesIndiaTime() {
        // 28 Dec 2026 19:00 UTC is already 29 Dec in India
        assertEquals("2026-12-29", WebsiteMath.dayFromToday(0, 1798484400000L))
        assertEquals("2027-01-05", WebsiteMath.dayFromToday(7, 1798484400000L))
    }

    @Test fun pickupOrders() {
        assertTrue(Order(id = "1", fulfilment = "pickup").isPickup)
        assertFalse("orders from before pickup existed", Order(id = "1").isPickup)
    }

    @Test fun dashboardShowsVisitors() {
        val d = WebsiteDashboard.from("""{"days":7,"visitors":40,"carts":12,"checkouts":8,"placed":5,"discounts":60,"pickup_orders":2,"sources":[{"source":"qr","visitors":30},{"source":"whatsapp","visitors":10}]}""")
        assertEquals(40, d.visitors)
        assertEquals("QR poster", d.sources[0].label)
        assertEquals(0, WebsiteDashboard.from("""{"days":7}""").visitors)
    }
}
