package com.example.data.model

import org.json.JSONArray
import org.json.JSONObject

// Paid parts of the vendor's own website: the monthly plan and its payments.
// The server decides every price and every date; the app only shows them.

private fun JSONObject.dbl(key: String): Double = if (isNull(key)) 0.0 else optDouble(key, 0.0)
private fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).takeIf { it.isNotBlank() }
private fun JSONArray?.objs(): List<JSONObject> = this?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } } ?: emptyList()

data class WebsitePayment(val id: String, val kind: String, val quantity: Int, val amount: Double, val method: String, val status: String, val paidOn: String?)

data class WebsitePlan(
    val hasWebsite: Boolean,
    val active: Boolean,
    val freeAccess: Boolean,
    val ended: Boolean,
    val endsOn: String?,
    val daysLeft: Int?,
    val commissionPercent: Double,
    val onSale: Boolean,
    val price: Double,
    val normalCommissionPercent: Double,
    val months: List<Int>,
    val walletAvailable: Double,
    val orders30d: Int,
    val sales30d: Double,
    val commissionWouldBe30d: Double,
    val pendingPaymentId: String?,
    val payments: List<WebsitePayment>
) {
    companion object {
        fun parse(raw: String): WebsitePlan {
            val o = JSONObject(raw)
            val f = o.optJSONObject("features") ?: JSONObject()
            return WebsitePlan(
                hasWebsite = o.optBoolean("has_website"),
                active = f.optBoolean("plan_active"), freeAccess = f.optBoolean("free_access"), ended = f.optBoolean("plan_ended"),
                endsOn = f.text("plan_ends_on"), daysLeft = if (f.isNull("days_left")) null else f.optInt("days_left"),
                commissionPercent = f.dbl("commission_percent"),
                onSale = o.optBoolean("on_sale"), price = o.dbl("price"), normalCommissionPercent = o.dbl("commission_percent"),
                months = o.optJSONArray("months")?.let { a -> (0 until a.length()).map { a.optInt(it) } }?.filter { it > 0 } ?: listOf(1),
                walletAvailable = o.dbl("wallet_available"), orders30d = o.optInt("orders_30d"), sales30d = o.dbl("sales_30d"),
                commissionWouldBe30d = o.dbl("commission_would_be_30d"), pendingPaymentId = o.text("pending_payment_id"),
                payments = o.optJSONArray("payments").objs().map { p ->
                    WebsitePayment(p.optString("id"), p.optString("kind"), if (p.isNull("months")) p.optInt("credits") else p.optInt("months"), p.dbl("amount"),
                        p.optString("method"), p.optString("status"), p.text("paid_on"))
                }
            )
        }
    }
}

/** A Razorpay order made by the website-payment function; the amount is in paise. */
data class WebsitePayOrder(val paymentId: String, val razorpayOrderId: String, val amountPaise: Int, val keyId: String, val description: String) {
    companion object {
        fun parse(raw: String, description: String): WebsitePayOrder {
            val o = JSONObject(raw)
            return WebsitePayOrder(o.getString("payment_id"), o.getString("razorpay_order_id"), o.getInt("amount"), o.getString("key_id"), description)
        }
    }
}
