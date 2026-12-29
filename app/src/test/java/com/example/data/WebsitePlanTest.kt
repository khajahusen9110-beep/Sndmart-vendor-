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

    @Test fun aPlanWithAnOfferAndAutoPay() {
        val now = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", java.util.Locale.US).apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }
        fun iso(ms: Long) = now.format(java.util.Date(ms)) + ".123456+00:00"
        val server = System.currentTimeMillis() + 3_600_000 // this phone's clock is one hour slow
        val p = WebsitePlan.parse("""{"has_website":true,"on_sale":true,"price":499,"wallet_available":0,"features":{"plan_active":true,"tier":"growth"},"server_time":"${iso(server)}","autopay_available":true,
            "autopay":{"id":"a1","tier":"growth","tier_name":"Growth","months":3,"amount":1497,"status":"active","next_on":"2027-01-28"},"autopay_failed":null,"autopay_open_id":null,
            "tiers":[{"tier":"growth","name":"Growth","features":[],"price":499,"on_sale":true,"current":true,"strike_price":799,"offer":{"id":"o1","label":"New year offer","price":299,"ends_at":"${iso(server + 60_000)}","months_left":2,"off_percent":62},
                      "quotes":[{"months":1,"amount":299,"regular":499,"renew":499,"offer_months":1,"autopay":true},{"months":3,"amount":1097,"regular":1497,"renew":1497,"offer_months":2,"autopay":true}]},
                     {"tier":"pro","name":"Pro","features":[],"price":999,"on_sale":true,"current":false,"strike_price":null,"offer":null,"quotes":null}],"payments":[]}""")
        val g = p.tiers[0]
        assertEquals(799.0, g.strikePrice!!, 0.0); assertEquals("New year offer", g.offer!!.label); assertEquals(2, g.offer!!.monthsLeft); assertEquals(62, g.offer!!.offPercent)
        assertEquals(29900, g.quote(1).paise); assertEquals(400.0, g.quote(3).saved, 0.0); assertEquals(1497.0, g.quote(3).renew, 0.0)
        // the countdown follows the server, not the phone
        assertEquals(60.0, (g.offer!!.endsAt!! - System.currentTimeMillis() - p.clockSkew) / 1000.0, 3.0)
        assertEquals("every 3 months", p.autopay!!.every); assertEquals("2027-01-28", p.autopay!!.nextOn); assertTrue(p.autopayAvailable); assertNull(p.autopayFailed); assertNull(p.autopayOpenId)
        // a server without offers: the price times the months, no auto pay
        val pro = p.tiers[1]
        assertNull(pro.offer); assertNull(pro.strikePrice); assertEquals(2997.0, pro.quote(3).amount, 0.0); assertFalse(pro.quote(3).autopay); assertEquals(0.0, pro.quote(3).saved, 0.0)
    }

    @Test fun autoPayOpensASubscriptionAndAnOfferIsPaidFirst() {
        val s = WebsitePayOrder.parse("""{"mode":"start","autopay_id":"a1","razorpay_subscription_id":"sub_1","pay_url":"https://rzp.io/i/1","amount":49900,"months":1,"start_at":null,"currency":"INR","key_id":"k"}""", "Plan")
        assertEquals("sub_1", s.subscriptionId); assertEquals("a1", s.autopayId); assertEquals("https://rzp.io/i/1", s.payUrl); assertNull(s.then)
        val step = com.example.data.model.WebsiteAutopayStep("growth", "Growth", 1, 499.0)
        val o = WebsitePayOrder.parse("""{"mode":"pay_first","payment_id":"p1","razorpay_order_id":"order_1","amount":19900,"renew":49900,"currency":"INR","key_id":"k"}""", "Plan", step)
        assertNull(o.subscriptionId); assertEquals("order_1", o.razorpayOrderId); assertEquals(step, o.then)
    }

    @Test fun countdownAndPercentOff() {
        assertEquals("05:12:09", WebsiteMath.countdown(18_729_000)); assertEquals("1 day 00:00:01", WebsiteMath.countdown(86_401_999)); assertEquals("14 days 23:59:59", WebsiteMath.countdown(15 * 86_400_000L - 1)); assertEquals("", WebsiteMath.countdown(0))
        assertEquals(40, WebsiteMath.offPercent(299.0, 499.0)); assertEquals(50, WebsiteMath.offPercent(250.0, 500.0)); assertEquals(0, WebsiteMath.offPercent(500.0, 499.0)); assertEquals(0, WebsiteMath.offPercent(1.0, 0.0))
    }

    @Test fun moneyAndDates() {
        assertEquals("₹999", WebsiteMath.rupees(999.0)); assertEquals("₹49.50", WebsiteMath.rupees(49.5)); assertEquals("5%", WebsiteMath.percent(5.0)); assertEquals("2.5%", WebsiteMath.percent(2.5))
        assertEquals("28 Jan 2027", WebsiteMath.niceDate("2027-01-28")); assertEquals("", WebsiteMath.niceDate(null)); assertEquals("", WebsiteMath.niceDate("soon"))
    }
}
