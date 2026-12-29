package com.example.data.model

import org.json.JSONArray
import org.json.JSONObject

// The vendor's own ways to bring website orders: flash sales, buy-X-get-Y offers, loyalty points, referral codes,
// reviews and carts that customers left. The server checks every number and every plan; the app only shows them.

private fun JSONObject.dbl(key: String): Double = if (isNull(key)) 0.0 else optDouble(key, 0.0)
private fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).takeIf { it.isNotBlank() }
private fun JSONArray?.objs(): List<JSONObject> = this?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } } ?: emptyList()
private fun JSONArray?.strings(): List<String> = this?.let { a -> (0 until a.length()).map { a.optString(it) }.filter { it.isNotBlank() } } ?: emptyList()

data class FlashSale(val id: String, val title: String, val percent: Double, val productIds: List<String>, val endsAt: String?, val isActive: Boolean, val live: Boolean, val ended: Boolean)
data class BundleOffer(val id: String, val title: String, val buy: Int, val get: Int, val productIds: List<String>, val endsAt: String?, val isActive: Boolean, val ended: Boolean)
data class NamedProduct(val id: String, val name: String)

data class MarketingSettings(
    val loyaltyEnabled: Boolean, val earnPer100: Double, val pointValue: Double, val maxRedeemPercent: Int, val minRedeemPoints: Int,
    val referralEnabled: Boolean, val referralDiscount: Double, val referralMinOrder: Double, val referralRewardPoints: Int
)

data class WebsiteMarketing(
    val tier: String,
    /** what the website's plan allows: flash_sale, bundle_offers, loyalty, referral, saved_carts, marketing_analytics */
    val allowed: Set<String>,
    /** the plan that holds them, e.g. "Growth" */
    val needsPlan: String,
    val settings: MarketingSettings,
    val flashSales: List<FlashSale>,
    val bundles: List<BundleOffer>,
    val products: List<NamedProduct>,
    val pointsOut: Int,
    val members: Int,
    val referred: Int,
    /** delivered orders of the last 30 days that had a discount, and what each kind gave */
    val discountOrders30d: Int,
    val offerDiscount30d: Double,
    val couponDiscount30d: Double,
    val referralDiscount30d: Double,
    val pointsDiscount30d: Double
) {
    fun can(key: String) = key in allowed
    fun productNames(ids: List<String>): String =
        if (ids.isEmpty()) "All items" else ids.mapNotNull { id -> products.firstOrNull { it.id == id }?.name }.let { n -> if (n.size <= 2) n.joinToString(", ") else "${n.take(2).joinToString(", ")} +${n.size - 2}" }

    companion object {
        fun parse(raw: String): WebsiteMarketing {
            val o = JSONObject(raw)
            val a = o.optJSONObject("allowed") ?: JSONObject()
            val s = o.optJSONObject("settings") ?: JSONObject()
            val st = o.optJSONObject("stats") ?: JSONObject()
            val d = st.optJSONObject("discounts_30d") ?: JSONObject()
            return WebsiteMarketing(
                tier = o.optString("tier", "free"),
                allowed = a.keys().asSequence().filter { a.optBoolean(it) }.toSet(),
                needsPlan = o.text("needs_plan") ?: "Growth",
                settings = MarketingSettings(
                    s.optBoolean("loyalty_enabled"), s.dbl("earn_per_100").takeIf { it > 0 } ?: 2.0, s.dbl("point_value").takeIf { it > 0 } ?: 1.0,
                    s.optInt("max_redeem_percent", 20), s.optInt("min_redeem_points", 50),
                    s.optBoolean("referral_enabled"), s.dbl("referral_discount").takeIf { it > 0 } ?: 50.0, s.dbl("referral_min_order"), s.optInt("referral_reward_points", 50)
                ),
                flashSales = o.optJSONArray("flash_sales").objs().map { f ->
                    FlashSale(f.optString("id"), f.optString("title"), f.dbl("percent"), f.optJSONArray("product_ids").strings(), f.text("ends_at"),
                        f.optBoolean("is_active"), f.optBoolean("live"), f.optBoolean("ended"))
                },
                bundles = o.optJSONArray("bundles").objs().map { b ->
                    BundleOffer(b.optString("id"), b.optString("title"), b.optInt("buy"), b.optInt("get"), b.optJSONArray("product_ids").strings(), b.text("ends_at"),
                        b.optBoolean("is_active"), b.optBoolean("ended"))
                },
                products = o.optJSONArray("products").objs().map { NamedProduct(it.optString("id"), it.optString("name")) },
                pointsOut = st.optInt("points_out"), members = st.optInt("members"), referred = st.optInt("referred"),
                discountOrders30d = d.optInt("orders"), offerDiscount30d = d.dbl("offers"), couponDiscount30d = d.dbl("coupons"),
                referralDiscount30d = d.dbl("referral"), pointsDiscount30d = d.dbl("points")
            )
        }

        /** The same limits as the server, so the form says what is wrong before it is sent. */
        fun flashProblem(title: String, percent: Double?, hours: Int?): String? = when {
            title.trim().length !in 2..40 -> "The name must have 2 to 40 characters."
            percent == null || percent < 1 || percent > 90 -> "Discount from 1 to 90%."
            hours == null || hours < 1 || hours > 31 * 24 -> "Sale from 1 hour to 31 days."
            else -> null
        }
        fun bundleProblem(buy: Int?, get: Int?): String? = when {
            buy == null || buy !in 1..10 -> "Buy: 1 to 10."
            get == null || get !in 1..10 -> "Free: 1 to 10."
            else -> null
        }
        fun pointsProblem(earnPer100: Double?, pointValue: Double?, maxPercent: Int?, minPoints: Int?): String? = when {
            earnPer100 == null || earnPer100 < 0.5 || earnPer100 > 50 -> "0.5 to 50 points for every Rs 100."
            pointValue == null || pointValue < 0.1 || pointValue > 10 -> "1 point is worth Rs 0.1 to Rs 10."
            maxPercent == null || maxPercent !in 5..50 -> "Points can pay 5 to 50% of an order."
            minPoints == null || minPoints !in 1..5000 -> "Minimum points: 1 to 5000."
            else -> null
        }
        /** What a customer gets back for Rs 100 spent, e.g. 2 points of Rs 1 = 2%. */
        fun cashbackPercent(earnPer100: Double, pointValue: Double): Double = Math.round(earnPer100 * pointValue * 10) / 10.0
    }
}

data class WebsiteReview(val id: String, val name: String, val rating: Int, val comment: String?, val product: String?, val reply: String?, val hidden: Boolean, val orderNo: String?, val on: String?)
data class WebsiteReviews(val average: Double, val count: Int, val stars: List<Int>, val reviews: List<WebsiteReview>) {
    companion object {
        fun parse(raw: String): WebsiteReviews {
            val o = JSONObject(raw)
            val s = o.optJSONObject("summary") ?: JSONObject()
            val stars = s.optJSONArray("stars")?.let { a -> (0 until a.length()).map { a.optInt(it) } } ?: List(5) { 0 }
            return WebsiteReviews(s.dbl("avg"), s.optInt("count"), stars, o.optJSONArray("reviews").objs().map { r ->
                WebsiteReview(r.optString("id"), r.optString("name", "Customer"), r.optInt("rating"), r.text("comment"), r.text("product"), r.text("reply"),
                    r.optBoolean("hidden"), r.text("order_no"), r.text("on"))
            })
        }
    }
}

data class SavedCart(val name: String, val items: Int, val value: Double, val on: String?)
data class SavedCarts(val count: Int, val value: Double, val topItems: List<Pair<String, Int>>, val carts: List<SavedCart>) {
    companion object {
        fun parse(raw: String): SavedCarts {
            val o = JSONObject(raw)
            return SavedCarts(o.optInt("count"), o.dbl("value"),
                o.optJSONArray("top_items").objs().map { it.optString("name") to it.optInt("carts") },
                o.optJSONArray("carts").objs().map { SavedCart(it.optString("name"), it.optInt("items"), it.dbl("value"), it.text("on")) })
        }
    }
}

/** One of the four plans (Free, Growth, Pro, Enterprise), as the Plan page shows it. */
data class WebsiteTier(val tier: String, val name: String, val blurb: String?, val features: List<String>, val price: Double?, val onSale: Boolean, val current: Boolean,
                       /** Sndmart's share of website orders on this plan; AI credits every month, and once for a new website */
                       val commissionPercent: Double = 0.0, val aiCredits: Int = 0, val welcomeCredits: Int = 0,
                       /** crossed out next to the price: the normal price during an offer, or the strike price Sndmart set */
                       val strikePrice: Double? = null, val offer: WebsitePlanOffer? = null,
                       /** what 1, 3, 6 and 12 months cost this shop today (empty from an older server) */
                       val quotes: List<WebsitePlanQuote> = emptyList()) {
    /** The price of so many months, as the server will take it. */
    fun quote(months: Int): WebsitePlanQuote = quotes.find { it.months == months } ?: ((price ?: 0.0) * months).let { WebsitePlanQuote(months, it, it, it, 0, false) }

    companion object {
        fun listFrom(a: JSONArray?): List<WebsiteTier> = a.objs().map { t ->
            WebsiteTier(t.optString("tier"), t.optString("name"), t.text("blurb"), t.optJSONArray("features").strings(),
                if (t.isNull("price")) null else t.optDouble("price"), t.optBoolean("on_sale"), t.optBoolean("current"),
                if (t.isNull("commission_percent")) 0.0 else t.optDouble("commission_percent", 0.0), t.optInt("ai_credits"), t.optInt("welcome_credits"),
                strikePrice = if (t.isNull("strike_price")) null else t.optDouble("strike_price"), offer = WebsitePlanOffer.from(t.optJSONObject("offer")),
                quotes = t.optJSONArray("quotes").objs().map { q -> WebsitePlanQuote(q.optInt("months"), q.dbl("amount"), q.dbl("regular"), q.dbl("renew"), q.optInt("offer_months"), q.optBoolean("autopay")) })
        }
        /** What a plan adds over the plan below it (the Plan page lists only these). */
        fun added(tiers: List<WebsiteTier>, index: Int): List<String> =
            if (index <= 0) tiers.getOrNull(0)?.features ?: emptyList() else tiers[index].features.filter { it !in tiers[index - 1].features }
    }
}
