package com.example.data

import com.example.data.model.SavedCarts
import com.example.data.model.WebsiteMarketing
import com.example.data.model.WebsitePlan
import com.example.data.model.WebsiteReviews
import com.example.data.model.WebsiteTier
import com.example.util.WebsiteMath
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WebsiteMarketingTest {
    @Test fun readsMarketing() {
        val m = WebsiteMarketing.parse("""{"tier":"growth","allowed":{"flash_sale":true,"bundle_offers":true,"loyalty":true,"referral":false,"saved_carts":true},"needs_plan":"Growth",
            "settings":{"loyalty_enabled":true,"earn_per_100":2,"point_value":1,"max_redeem_percent":20,"min_redeem_points":50,"referral_enabled":false,"referral_discount":40,"referral_min_order":0,"referral_reward_points":30},
            "flash_sales":[{"id":"f1","title":"Jamun sale","percent":10,"product_ids":["p1"],"ends_at":"2026-12-30T12:00:00+00:00","is_active":true,"live":true,"ended":false}],
            "bundles":[{"id":"b1","title":"Buy 2 get 1 free","buy":2,"get":1,"product_ids":[],"ends_at":null,"is_active":true,"ended":false}],
            "products":[{"id":"p1","name":"Gulab Jamun"},{"id":"p2","name":"Naan"},{"id":"p3","name":"Raita"}],
            "stats":{"points_out":120,"members":3,"referred":1,"discounts_30d":{"offers":50,"coupons":0,"referral":40,"points":80,"orders":2}}}""")
        assertTrue(m.can("flash_sale"))
        assertFalse(m.can("referral"))
        assertEquals(10.0, m.flashSales[0].percent, 0.0)
        assertTrue(m.flashSales[0].live)
        assertEquals("Gulab Jamun", m.productNames(m.flashSales[0].productIds))
        assertEquals("Saare items", m.productNames(m.bundles[0].productIds))
        assertEquals("Gulab Jamun, Naan +1", m.productNames(listOf("p1", "p2", "p3")))
        assertEquals(30, m.settings.referralRewardPoints)
        assertEquals(2, m.discountOrders30d)
        assertEquals(80.0, m.pointsDiscount30d, 0.0)
    }

    @Test fun formRulesMatchTheServer() {
        assertNull(WebsiteMarketing.flashProblem("Diwali", 10.0, 24))
        assertNotNull(WebsiteMarketing.flashProblem("D", 10.0, 24))
        assertNotNull(WebsiteMarketing.flashProblem("Diwali", 95.0, 24))
        assertNotNull(WebsiteMarketing.flashProblem("Diwali", 10.0, 800))
        assertNull(WebsiteMarketing.bundleProblem(2, 1))
        assertNotNull(WebsiteMarketing.bundleProblem(0, 1))
        assertNull(WebsiteMarketing.pointsProblem(2.0, 1.0, 20, 50))
        assertNotNull(WebsiteMarketing.pointsProblem(2.0, 50.0, 20, 50))
        assertEquals(2.0, WebsiteMarketing.cashbackPercent(2.0, 1.0), 0.0)
    }

    @Test fun readsReviewsAndCarts() {
        val r = WebsiteReviews.parse("""{"summary":{"avg":4.3,"count":3,"stars":[2,0,1,0,0]},"reviews":[{"id":"r1","name":"Asha","rating":5,"comment":"Badhiya","product":"Naan","reply":null,"hidden":false,"order_no":"W12","on":"2026-12-30"}]}""")
        assertEquals(3, r.count)
        assertEquals(listOf(2, 0, 1, 0, 0), r.stars)
        assertNull(r.reviews[0].reply)
        val empty = WebsiteReviews.parse("""{"reviews":[]}""")
        assertEquals(0, empty.count)
        val c = SavedCarts.parse("""{"count":1,"value":260,"top_items":[{"name":"Naan","carts":1}],"carts":[{"name":"Ravi","items":2,"value":260,"on":"2026-12-30 10:00"}]}""")
        assertEquals("Naan" to 1, c.topItems[0])
        assertEquals(260.0, c.carts[0].value, 0.0)
    }

    @Test fun readsFourPlans() {
        val p = WebsitePlan.parse("""{"has_website":true,"features":{"plan_active":true,"tier":"pro","tier_name":"Pro"},"on_sale":true,"price":999,"months":[1,3],
            "feature_labels":{"flash_sale":"Flash sale","gst_invoice":"GST bill"},
            "tiers":[{"tier":"free","name":"Free","features":["website","orders"],"price":0,"on_sale":true,"current":false},
                     {"tier":"growth","name":"Growth","features":["website","orders","flash_sale"],"price":999,"on_sale":true,"current":false},
                     {"tier":"pro","name":"Pro","features":["website","orders","flash_sale","gst_invoice"],"price":1998,"on_sale":true,"current":true},
                     {"tier":"enterprise","name":"Enterprise","features":["website","orders","flash_sale","gst_invoice","api_access"],"price":null,"on_sale":false,"current":false}],
            "payments":[{"id":"x","kind":"plan","months":1,"amount":1998,"method":"wallet","status":"paid","paid_on":"2026-12-30","tier":"pro"}]}""")
        assertEquals("pro", p.tier)
        assertEquals(4, p.tiers.size)
        assertNull(p.tiers[3].price)
        assertEquals(listOf("gst_invoice"), WebsiteTier.added(p.tiers, 2))
        assertEquals(listOf("website", "orders"), WebsiteTier.added(p.tiers, 0))
        assertEquals("Pro", p.payments[0].tierName)
        // an older server: no tiers, Growth only
        val old = WebsitePlan.parse("""{"has_website":true,"features":{"plan_active":false},"on_sale":true,"price":999,"months":[1],"payments":[]}""")
        assertTrue(old.tiers.isEmpty())
        assertEquals("free", old.tier)
    }

    @Test fun planKinds() {
        assertEquals("plan" to "pro", WebsiteMath.planKind("plan:pro"))
        assertEquals("plan" to "growth", WebsiteMath.planKind("plan"))
        assertEquals("ai_credits" to "growth", WebsiteMath.planKind("ai_credits"))
        assertEquals("plan" to "growth", WebsiteMath.planKind("plan:gold"))
        assertEquals("2.5", WebsiteMath.plain(2.5))
        assertEquals("2", WebsiteMath.plain(2.0))
        assertEquals("4.3", WebsiteMath.plain(4.3))
    }
}
