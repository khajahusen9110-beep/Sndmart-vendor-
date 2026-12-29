package com.example.data.model

import org.json.JSONArray
import org.json.JSONObject

// Paid parts of the vendor's own website: the monthly plan and its payments.
// The server decides every price and every date; the app only shows them.

private fun JSONObject.dbl(key: String): Double = if (isNull(key)) 0.0 else optDouble(key, 0.0)
private fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).takeIf { it.isNotBlank() }
private fun JSONArray?.objs(): List<JSONObject> = this?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } } ?: emptyList()

data class WebsitePayment(val id: String, val kind: String, val quantity: Int, val amount: Double, val method: String, val status: String, val paidOn: String?, val tier: String? = null) {
    /** "Growth" or "Pro" for a plan payment; null for credits and messages */
    val tierName: String? get() = tier?.takeIf { kind == "plan" }?.replaceFirstChar { it.uppercase() }
    /** "Growth plan, 3 months", "100 AI credits", "250 WhatsApp messages" */
    val label: String get() = when (kind) {
        "plan" -> "${tierName ?: "Website"} plan, $quantity ${if (quantity == 1) "month" else "months"}"
        "wa_credits" -> "$quantity WhatsApp messages"
        else -> "$quantity AI credits"
    }
}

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
    val payments: List<WebsitePayment>,
    val ai: WebsiteAiLeft? = null,
    /** Free, Growth, Pro, Enterprise (empty from an older server: only the Growth plan is sold) */
    val tiers: List<WebsiteTier> = emptyList(),
    /** the plan the website is on now: free, growth, pro or enterprise */
    val tier: String = "free",
    val tierName: String? = null,
    /** feature key -> words for the app, e.g. flash_sale -> "Flash sale" */
    val featureLabels: Map<String, String> = emptyMap(),
    val wa: WebsiteWaLeft? = null,
    /** the smallest and biggest recharge of any amount, in rupees (0 = an older server without it) */
    val rechargeMin: Int = 0,
    val rechargeMax: Int = 0,
    /** the payment gateway's fee on website orders paid online; the shop pays it on every plan */
    val paymentFeePercent: Double = 0.0,
    /** auto pay can be turned on (Sndmart switched it on, and this shop pays for its plan) */
    val autopayAvailable: Boolean = false,
    val autopay: WebsiteAutopay? = null,
    /** the last auto pay the bank could not pay, until the shop pays again */
    val autopayFailed: WebsiteAutopay? = null,
    /** an auto pay that was opened but never answered: the app asks the server about it once */
    val autopayOpenId: String? = null,
    /** the server's clock minus this phone's clock, for the countdown of an offer */
    val clockSkew: Long = 0
) {
    /** What a plan costs in a month with the sales of the last 30 days: its price and its commission. */
    fun monthCost(t: WebsiteTier): Double = (t.price ?: 0.0) + sales30d * t.commissionPercent / 100.0
    /** The plan that costs the least with the sales of the last 30 days (the cheaper price wins a tie). */
    val cheapest: WebsiteTier? get() = tiers.filter { it.onSale && it.price != null }.minByOrNull { Math.round(monthCost(it) * 100) }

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
                        p.optString("method"), p.optString("status"), p.text("paid_on"), p.text("tier"))
                },
                ai = WebsiteAiLeft.from(o.optJSONObject("ai")),
                tiers = WebsiteTier.listFrom(o.optJSONArray("tiers")),
                tier = f.optString("tier", if (f.optBoolean("plan_active")) "growth" else "free"),
                tierName = f.text("tier_name"),
                featureLabels = o.optJSONObject("feature_labels")?.let { l -> l.keys().asSequence().associateWith { l.optString(it) } } ?: emptyMap(),
                wa = WebsiteWaLeft.from(o.optJSONObject("wa")),
                rechargeMin = o.optJSONObject("recharge")?.optInt("min") ?: 0, rechargeMax = o.optJSONObject("recharge")?.optInt("max") ?: 0,
                paymentFeePercent = o.dbl("payment_fee_percent"),
                autopayAvailable = o.optBoolean("autopay_available"), autopay = WebsiteAutopay.from(o.optJSONObject("autopay")),
                autopayFailed = WebsiteAutopay.from(o.optJSONObject("autopay_failed")), autopayOpenId = o.text("autopay_open_id"),
                clockSkew = parseIsoMillis(o.text("server_time"))?.let { it - System.currentTimeMillis() } ?: 0
            )
        }
    }
}

/** A lower price for a plan until a time. monthsLeft = how many months this shop still gets it for (null = every month). */
data class WebsitePlanOffer(val id: String, val label: String, val price: Double, val endsAt: Long?, val monthsLeft: Int?, val offPercent: Int) {
    companion object {
        fun from(o: JSONObject?): WebsitePlanOffer? = o?.let {
            WebsitePlanOffer(it.optString("id"), it.optString("label"), it.dbl("price"), parseIsoMillis(it.text("ends_at")), if (it.isNull("months_left")) null else it.optInt("months_left"), it.optInt("off_percent"))
        }
    }
}

/** So many months of a plan: today's price, the normal price, and what auto pay takes after that. */
data class WebsitePlanQuote(val months: Int, val amount: Double, val regular: Double, val renew: Double, val offerMonths: Int, val autopay: Boolean) {
    val saved: Double get() = regular - amount
    val paise: Int get() = Math.round(amount * 100).toInt()
}

/** The bank pays the plan by itself. status: authenticated (approved), active, pending (the bank tries again) or paused. */
data class WebsiteAutopay(val id: String, val tier: String, val tierName: String, val months: Int, val amount: Double, val status: String, val nextOn: String?) {
    val every: String get() = every(months)
    companion object {
        fun every(months: Int): String = if (months == 1) "every month" else "every $months months"
        fun from(o: JSONObject?): WebsiteAutopay? = o?.let {
            WebsiteAutopay(it.optString("id"), it.optString("tier"), it.text("tier_name") ?: it.optString("tier").replaceFirstChar { c -> c.uppercase() }, it.optInt("months", 1), it.dbl("amount"), it.optString("status"), it.text("next_on"))
        }
    }
}

/** The second step after an offer price is paid: approve auto pay at the normal price. */
data class WebsiteAutopayStep(val tier: String, val tierName: String, val months: Int, val amount: Double)

/**
 * What Razorpay opens: an order (one payment) or a subscription (auto pay), made by the website-payment function; the amount is in paise.
 * [then] = after this payment, auto pay is still to be approved.
 */
data class WebsitePayOrder(val paymentId: String, val razorpayOrderId: String, val amountPaise: Int, val keyId: String, val description: String,
                           val subscriptionId: String? = null, val autopayId: String? = null, val payUrl: String? = null, val then: WebsiteAutopayStep? = null) {
    companion object {
        fun parse(raw: String, description: String, then: WebsiteAutopayStep? = null): WebsitePayOrder {
            val o = JSONObject(raw)
            val sub = o.text("razorpay_subscription_id")
            if (sub != null) return WebsitePayOrder("", "", o.getInt("amount"), o.getString("key_id"), description, sub, o.getString("autopay_id"), o.text("pay_url"))
            return WebsitePayOrder(o.getString("payment_id"), o.getString("razorpay_order_id"), o.getInt("amount"), o.getString("key_id"), description, then = then)
        }
    }
}

/** One of the vendor's own coupons for the website. */
data class WebsiteCoupon(
    val id: String, val code: String, val kind: String, val value: Double, val maxDiscount: Double?, val minOrder: Double,
    val firstOrderOnly: Boolean, val showOnSite: Boolean, val isActive: Boolean, val ended: Boolean, val endsOn: String?, val used: Int, val given: Double
) {
    /** "10% off up to ₹50 above ₹200, first order" */
    val summary: String
        get() = (if (kind == "percent") com.example.util.WebsiteMath.percent(value) else com.example.util.WebsiteMath.rupees(value)) + " off" +
            (maxDiscount?.let { " up to ${com.example.util.WebsiteMath.rupees(it)}" } ?: "") +
            (if (minOrder > 0) " above ${com.example.util.WebsiteMath.rupees(minOrder)}" else "") + (if (firstOrderOnly) ", first order" else "")

    companion object {
        fun listFrom(raw: String): List<WebsiteCoupon> = JSONArray(raw).objs().map { o ->
            WebsiteCoupon(o.optString("id"), o.optString("code"), o.optString("kind"), o.dbl("value"), o.dbl("max_discount").takeIf { it > 0 }, o.dbl("min_order"),
                o.optBoolean("first_order_only"), o.optBoolean("show_on_site"), o.optBoolean("is_active"), o.optBoolean("ended"), o.text("ends_on"), o.optInt("used"), o.dbl("given"))
        }
        /** Same rule as the server: A-Z and 0-9, at most 15. */
        fun cleanCode(v: String): String = v.uppercase().filter { it in 'A'..'Z' || it in '0'..'9' }.take(15)
        fun problem(code: String, percent: Boolean, value: Double?): String? = when {
            code.length < 3 -> "The code needs at least 3 characters."
            value == null || value <= 0 -> "Enter the discount."
            percent && value > 90 -> "The discount cannot be more than 90%."
            !percent && value > 5000 -> "The discount cannot be more than ₹5000."
            else -> null
        }
    }
}

/** How many people came to the website from one place (poster QR, WhatsApp...). */
data class WebsiteSource(val source: String, val visitors: Int) {
    val label: String get() = when (source) { "qr" -> "QR poster"; "whatsapp" -> "WhatsApp"; "instagram" -> "Instagram"; "facebook" -> "Facebook"; "google" -> "Google"; "direct" -> "Direct link"; else -> "Somewhere else" }
}
