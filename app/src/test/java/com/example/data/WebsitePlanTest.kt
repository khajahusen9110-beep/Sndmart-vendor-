package com.example.data

import com.example.data.model.CreditPack
import com.example.data.model.WebsitePayOrder
import com.example.data.model.WebsitePayment
import com.example.data.model.WebsitePlan
import com.example.util.WebsiteMath
import org.junit.Assert.*
import org.junit.Test

class WebsitePlanTest {
    @Test fun readsAnActivePlan() {
        val p = WebsitePlan.parse("""{"has_website":true,"on_sale":true,"price":999,"commission_percent":5,"months":[1,3,6,12],"wallet_available":501.5,
            "orders_30d":12,"sales_30d":4200,"commission_would_be_30d":210,"pending_payment_id":null,
            "features":{"plan_active":true,"free_access":false,"plan_ended":false,"plan_ends_on":"2027-01-28","days_left":31,"commission_percent":0},
            "payments":[{"id":"a","kind":"plan","months":3,"credits":null,"amount":2997,"method":"razorpay","status":"paid","paid_on":"2026-12-28"},
                        {"id":"b","kind":"ai_credits","months":null,"credits":50,"amount":99,"method":"wallet","status":"refunded","paid_on":null}]}""")
        assertTrue(p.active); assertFalse(p.ended); assertEquals(31, p.daysLeft); assertEquals(0.0, p.commissionPercent, 0.0)
        assertEquals(listOf(1, 3, 6, 12), p.months); assertNull(p.pendingPaymentId)
        assertEquals(3, p.payments[0].quantity); assertEquals(50, p.payments[1].quantity)
    }

    @Test fun readsAVendorWithoutAWebsite() {
        val p = WebsitePlan.parse("""{"has_website":false,"features":null,"on_sale":false,"price":999,"commission_percent":5,"wallet_available":0,"payments":[]}""")
        assertFalse(p.hasWebsite); assertFalse(p.active); assertNull(p.daysLeft); assertEquals(listOf(1), p.months)
    }

    @Test fun anyAmountBuysAtTheRateOfTheBiggestPackItCouldPayFor() {
        // the same numbers as website_credits_for_amount in supabase/tests/website_plans_credits_test.sql
        val ai = listOf(CreditPack(50, 99), CreditPack(100, 179), CreditPack(250, 399), CreditPack(500, 749), CreditPack(1000, 1399))
        assertEquals(25, CreditPack.creditsFor(ai, 50)); assertEquals(50, CreditPack.creditsFor(ai, 99)); assertEquals(167, CreditPack.creditsFor(ai, 300))
        assertEquals(7147, CreditPack.creditsFor(ai, 10000)); assertEquals(0, CreditPack.creditsFor(ai, 0)); assertEquals(0, CreditPack.creditsFor(emptyList(), 500))
    }

    @Test fun plansWithTheirFeeAndTheCheapestOne() {
        fun plan(sales: Int) = WebsitePlan.parse("""{"has_website":true,"on_sale":true,"price":499,"commission_percent":5,"wallet_available":0,"orders_30d":9,"sales_30d":$sales,"payment_fee_percent":2.36,
            "features":{"plan_active":false,"commission_percent":5,"tier":"free"},"recharge":{"min":50,"max":10000},
            "wa":{"allowed":false,"plan_name":"Growth","ready":true,"credits":7,"packs":[{"n":50,"price":79}]},
            "tiers":[{"tier":"free","name":"Free","features":[],"price":0,"on_sale":true,"current":true,"commission_percent":5,"ai_credits":0,"welcome_credits":5},
                     {"tier":"growth","name":"Growth","features":[],"price":499,"on_sale":true,"current":false,"commission_percent":2,"ai_credits":20,"welcome_credits":0},
                     {"tier":"pro","name":"Pro","features":[],"price":999,"on_sale":true,"current":false,"commission_percent":0,"ai_credits":60,"welcome_credits":0},
                     {"tier":"enterprise","name":"Enterprise","features":[],"price":null,"on_sale":false,"current":false,"commission_percent":0,"ai_credits":60}],"payments":[]}""")
        assertEquals("free", plan(0).cheapest?.tier); assertEquals("free", plan(16600).cheapest?.tier); assertEquals("growth", plan(16700).cheapest?.tier)
        assertEquals("growth", plan(24900).cheapest?.tier); assertEquals("pro", plan(25100).cheapest?.tier)
        val p = plan(20000)
        assertEquals(899.0, p.monthCost(p.tiers[1]), 0.001); assertEquals(5, p.tiers[0].welcomeCredits); assertEquals(20, p.tiers[1].aiCredits)
        assertEquals(2.36, p.paymentFeePercent, 0.0); assertEquals(50, p.rechargeMin); assertEquals(10000, p.rechargeMax)
        assertFalse(p.wa!!.allowed); assertEquals(7, p.wa!!.credits); assertEquals("Growth", p.wa!!.planName)
    }

    @Test fun paymentNames() {
        fun name(kind: String, n: Int, tier: String?) = WebsitePayment("x", kind, n, 1.0, "wallet", "paid", null, tier).label
        assertEquals("Growth plan, 1 month", name("plan", 1, "growth")); assertEquals("Pro plan, 3 months", name("plan", 3, "pro")); assertEquals("Website plan, 6 months", name("plan", 6, null))
        assertEquals("167 AI credits", name("ai_credits", 167, null)); assertEquals("31 WhatsApp messages", name("wa_credits", 31, null))
    }

    @Test fun theAmountIsTheServersAmount() {
        val o = WebsitePayOrder.parse("""{"payment_id":"p1","razorpay_order_id":"order_1","amount":99900,"currency":"INR","key_id":"rzp_test"}""", "Plan")
        assertEquals(99900, o.amountPaise); assertEquals("order_1", o.razorpayOrderId)
    }

    @Test fun moneyAndDates() {
        assertEquals("₹999", WebsiteMath.rupees(999.0)); assertEquals("₹49.50", WebsiteMath.rupees(49.5)); assertEquals("5%", WebsiteMath.percent(5.0)); assertEquals("2.5%", WebsiteMath.percent(2.5))
        assertEquals("28 Jan 2027", WebsiteMath.niceDate("2027-01-28")); assertEquals("", WebsiteMath.niceDate(null)); assertEquals("", WebsiteMath.niceDate("soon"))
    }
}
