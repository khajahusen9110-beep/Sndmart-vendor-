package com.example.data

import com.example.data.model.WebsitePayOrder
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

    @Test fun theAmountIsTheServersAmount() {
        val o = WebsitePayOrder.parse("""{"payment_id":"p1","razorpay_order_id":"order_1","amount":99900,"currency":"INR","key_id":"rzp_test"}""", "Plan")
        assertEquals(99900, o.amountPaise); assertEquals("order_1", o.razorpayOrderId)
    }

    @Test fun moneyAndDates() {
        assertEquals("₹999", WebsiteMath.rupees(999.0)); assertEquals("₹49.50", WebsiteMath.rupees(49.5)); assertEquals("5%", WebsiteMath.percent(5.0)); assertEquals("2.5%", WebsiteMath.percent(2.5))
        assertEquals("28 Jan 2027", WebsiteMath.niceDate("2027-01-28")); assertEquals("", WebsiteMath.niceDate(null)); assertEquals("", WebsiteMath.niceDate("soon"))
    }
}
