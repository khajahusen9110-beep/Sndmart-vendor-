package com.example.data.model

import org.json.JSONArray
import org.json.JSONObject

// The hotel's own website (slug.sndmart.in): what the "My Website" screen shows.
// Parsed with org.json from the vendor_* RPCs in supabase/migrations/20261219100000_vendor_website_phase1.sql.

private fun JSONObject.numOrNull(key: String): Double? = if (!has(key) || isNull(key)) null else optDouble(key).takeIf { !it.isNaN() }
private fun JSONObject.num(key: String, default: Double = 0.0): Double = numOrNull(key) ?: default
private fun JSONObject.strOrNull(key: String): String? = if (!has(key) || isNull(key)) null else optString(key).takeIf { it.isNotBlank() }
private fun JSONArray.objects(): List<JSONObject> = (0 until length()).mapNotNull { optJSONObject(it) }
private fun JSONArray.strings(): List<String> = (0 until length()).mapNotNull { optString(it).takeIf { s -> s.isNotBlank() } }

data class WebsiteRules(
    val baseKm: Double,
    val baseCharge: Double,
    val perKmAfter: Double,
    val walletFloor: Double,
    val walletAlertAt: Double,
    val commissionPercent: Double,
    val appCommissionPercent: Double,
    val subscriptionPlanEnabled: Boolean,
    val subscriptionPrice: Double
) {
    companion object {
        val DEFAULT = WebsiteRules(5.0, 50.0, 10.0, -300.0, -200.0, 5.0, 15.0, false, 999.0)
        fun from(o: JSONObject?): WebsiteRules = if (o == null) DEFAULT else WebsiteRules(
            baseKm = o.num("base_km", 5.0),
            baseCharge = o.num("base_charge", 50.0),
            perKmAfter = o.num("per_km_after", 10.0),
            walletFloor = o.num("wallet_floor", -300.0),
            walletAlertAt = o.num("wallet_alert_at", -200.0),
            commissionPercent = o.num("commission_percent", 5.0),
            appCommissionPercent = o.num("app_commission_percent", 15.0),
            subscriptionPlanEnabled = o.optBoolean("subscription_plan_enabled", false),
            subscriptionPrice = o.num("subscription_price", 999.0)
        )
    }
}

data class Storefront(
    val id: String,
    val slug: String,
    val url: String,
    val status: String,           // draft | live | paused | suspended
    val plan: String,             // commission_5 | subscription_999
    val websiteCommissionPercent: Double,
    val tagline: String?,
    val themeColor: String?,
    val websiteDiscountPercent: Double,
    val deliveryFeeMode: String,  // free | fixed | free_above
    val deliveryFee: Double,
    val freeDeliveryAbove: Double?,
    val suspendedReason: String?,
    // customisation
    val about: String? = null,
    val announcement: String? = null,
    val seoTitle: String? = null,
    val seoDescription: String? = null,
    val contactPhone: String? = null,
    val whatsappPhone: String? = null,
    val instagramUrl: String? = null,
    val facebookUrl: String? = null,
    val categoryOrder: List<String> = emptyList(),
    val hiddenCategoryIds: List<String> = emptyList(),
    // settings
    val minOrderAmount: Double = 0.0,
    val deliveryRadiusKm: Double? = null,
    val acceptCash: Boolean = true,
    val acceptUpi: Boolean = true,
    val openTime: String? = null,   // "HH:MM" India time; null = follow the hotel's open switch
    val closeTime: String? = null
) {
    val isLive: Boolean get() = status == "live"
    val isSuspended: Boolean get() = status == "suspended"

    companion object {
        fun from(o: JSONObject?): Storefront? {
            if (o == null || o.strOrNull("id") == null) return null
            return Storefront(
                id = o.getString("id"),
                slug = o.optString("slug"),
                url = o.optString("url"),
                status = o.optString("status", "draft"),
                plan = o.optString("plan", "commission_5"),
                websiteCommissionPercent = o.num("website_commission_percent", 5.0),
                tagline = o.strOrNull("tagline"),
                themeColor = o.optJSONObject("theme")?.strOrNull("primary_color"),
                websiteDiscountPercent = o.num("website_discount_percent"),
                deliveryFeeMode = o.optString("customer_delivery_fee_mode", "fixed"),
                deliveryFee = o.num("customer_delivery_fee"),
                freeDeliveryAbove = o.numOrNull("free_delivery_above"),
                suspendedReason = o.strOrNull("suspended_reason"),
                about = o.strOrNull("about"),
                announcement = o.strOrNull("announcement"),
                seoTitle = o.strOrNull("seo_title"),
                seoDescription = o.strOrNull("seo_description"),
                contactPhone = o.strOrNull("contact_phone"),
                whatsappPhone = o.strOrNull("whatsapp_phone"),
                instagramUrl = o.strOrNull("instagram_url"),
                facebookUrl = o.strOrNull("facebook_url"),
                categoryOrder = o.optJSONArray("category_order")?.strings() ?: emptyList(),
                hiddenCategoryIds = o.optJSONArray("hidden_category_ids")?.strings() ?: emptyList(),
                minOrderAmount = o.num("min_order_amount"),
                deliveryRadiusKm = o.numOrNull("delivery_radius_km"),
                acceptCash = o.optBoolean("accept_cash", true),
                acceptUpi = o.optBoolean("accept_upi", true),
                openTime = o.strOrNull("website_open_time")?.take(5),
                closeTime = o.strOrNull("website_close_time")?.take(5)
            )
        }
    }
}

data class WebsiteStats(
    val orders30d: Int,
    val sales30d: Double,
    val commission30d: Double,
    val deliveryCharges30d: Double,
    val customers30d: Int,
    val openOrders: Int
) {
    companion object {
        fun from(o: JSONObject?): WebsiteStats = WebsiteStats(
            orders30d = o?.optInt("orders_30d") ?: 0,
            sales30d = o?.num("sales_30d") ?: 0.0,
            commission30d = o?.num("commission_30d") ?: 0.0,
            deliveryCharges30d = o?.num("delivery_charges_30d") ?: 0.0,
            customers30d = o?.optInt("customers_30d") ?: 0,
            openOrders = o?.optInt("open_orders") ?: 0
        )
    }
}

data class MyWebsite(
    val eligible: Boolean,
    val storefront: Storefront?,
    val suggestedSlug: String?,
    val baseDomain: String,
    val walletBalance: Double,
    val acceptingOrders: Boolean,
    val closedReason: String?,
    val rules: WebsiteRules,
    val avgOrderValue: Double,
    val breakEvenOrders: Int?,
    val stats: WebsiteStats
) {
    companion object {
        fun from(raw: String): MyWebsite {
            val o = JSONObject(raw)
            return MyWebsite(
                eligible = o.optBoolean("eligible", false),
                storefront = Storefront.from(o.optJSONObject("storefront")),
                suggestedSlug = o.strOrNull("suggested_slug"),
                baseDomain = o.optString("base_domain", "sndmart.in"),
                walletBalance = o.num("wallet_balance"),
                acceptingOrders = o.optBoolean("accepting_orders", false),
                closedReason = o.strOrNull("closed_reason"),
                rules = WebsiteRules.from(o.optJSONObject("rules")),
                avgOrderValue = o.num("avg_order_value", 272.0),
                breakEvenOrders = o.numOrNull("break_even_orders")?.toInt(),
                stats = WebsiteStats.from(o.optJSONObject("stats"))
            )
        }
    }
}

data class SlugCheck(val slug: String, val available: Boolean, val reason: String?, val url: String?) {
    companion object {
        fun from(raw: String): SlugCheck {
            val o = JSONObject(raw)
            return SlugCheck(o.optString("slug"), o.optBoolean("available", false), o.strOrNull("reason"), o.strOrNull("url"))
        }
    }
}

data class WebsitePriceVariant(
    val variantId: String,
    val label: String,
    val appPrice: Double,
    val websitePrice: Double?,
    val customPrice: Double?,
    val websiteAvailable: Boolean
)

data class WebsitePriceItem(
    val productId: String,
    val name: String,
    val category: String?,
    val appPrice: Double,
    val websitePrice: Double?,
    val customPrice: Double?,
    val websiteAvailable: Boolean,
    val variants: List<WebsitePriceVariant>
)

data class WebsitePrices(val discountPercent: Double, val items: List<WebsitePriceItem>) {
    companion object {
        fun from(raw: String): WebsitePrices {
            val o = JSONObject(raw)
            val items = (o.optJSONArray("items") ?: JSONArray()).objects().map { i ->
                WebsitePriceItem(
                    productId = i.getString("product_id"),
                    name = i.optString("name"),
                    category = i.strOrNull("category"),
                    appPrice = i.num("app_price"),
                    websitePrice = i.numOrNull("website_price"),
                    customPrice = i.numOrNull("custom_price"),
                    websiteAvailable = i.optBoolean("website_available", true),
                    variants = (i.optJSONArray("variants") ?: JSONArray()).objects().map { v ->
                        WebsitePriceVariant(
                            variantId = v.getString("variant_id"),
                            label = v.optString("label"),
                            appPrice = v.num("app_price"),
                            websitePrice = v.numOrNull("website_price"),
                            customPrice = v.numOrNull("custom_price"),
                            websiteAvailable = v.optBoolean("website_available", true)
                        )
                    }
                )
            }
            return WebsitePrices(o.num("discount_percent"), items)
        }
    }
}

/** One change on the "Website rates" screen. price = null and websiteAvailable = true puts the item back to the default rate. */
data class WebsitePriceChange(val productId: String, val variantId: String?, val price: Double?, val websiteAvailable: Boolean) {
    fun toMap(): Map<String, Any?> = mapOf("product_id" to productId, "variant_id" to variantId, "price" to price, "website_available" to websiteAvailable)
}

data class WebsiteCustomer(val customerId: String, val name: String?, val phone: String?, val orders: Int, val spent: Double, val lastOrderAt: String?) {
    companion object {
        fun listFrom(raw: String): List<WebsiteCustomer> = JSONArray(raw).objects().map {
            WebsiteCustomer(it.optString("customer_id"), it.strOrNull("name"), it.strOrNull("phone"), it.optInt("orders"), it.num("spent"), it.strOrNull("last_order_at"))
        }
    }
}

data class WebsiteDeliveryCharge(val id: String, val orderNumber: String?, val amount: Double, val distanceKm: Double?, val createdAt: String?) {
    companion object {
        fun listFrom(raw: String): List<WebsiteDeliveryCharge> = JSONArray(raw).objects().map {
            WebsiteDeliveryCharge(it.optString("id"), it.strOrNull("order_number"), it.num("amount"), it.numOrNull("distance_km"), it.strOrNull("created_at"))
        }
    }
}

data class WebsiteTopItem(val name: String, val qty: Double, val sales: Double)
data class WebsiteDay(val date: String, val orders: Int, val sales: Double)

/** The "Dashboard" tab (vendor_website_dashboard). */
data class WebsiteDashboard(
    val days: Int,
    val orders: Int,
    val sales: Double,
    val deliveryFeesCollected: Double,
    val commission: Double,
    val deliveryCharges: Double,
    val netEarning: Double,
    val avgOrder: Double,
    val cancelled: Int,
    val openOrders: Int,
    val customers: Int,
    val newCustomers: Int,
    val repeatCustomers: Int,
    val topItems: List<WebsiteTopItem>,
    val daily: List<WebsiteDay>,
    val walletBalance: Double,
    val acceptingOrders: Boolean,
    val closedReason: String?
) {
    companion object {
        fun from(raw: String): WebsiteDashboard {
            val o = JSONObject(raw)
            return WebsiteDashboard(
                days = o.optInt("days", 30),
                orders = o.optInt("orders"),
                sales = o.num("sales"),
                deliveryFeesCollected = o.num("delivery_fees_collected"),
                commission = o.num("commission"),
                deliveryCharges = o.num("delivery_charges"),
                netEarning = o.num("net_earning"),
                avgOrder = o.num("avg_order"),
                cancelled = o.optInt("cancelled"),
                openOrders = o.optInt("open_orders"),
                customers = o.optInt("customers"),
                newCustomers = o.optInt("new_customers"),
                repeatCustomers = o.optInt("repeat_customers"),
                topItems = (o.optJSONArray("top_items") ?: JSONArray()).objects().map { WebsiteTopItem(it.optString("name"), it.num("qty"), it.num("sales")) },
                daily = (o.optJSONArray("daily") ?: JSONArray()).objects().map { WebsiteDay(it.optString("date").take(10), it.optInt("orders"), it.num("sales")) },
                walletBalance = o.num("wallet_balance"),
                acceptingOrders = o.optBoolean("accepting_orders", false),
                closedReason = o.strOrNull("closed_reason")
            )
        }
    }
}

/** A menu category as the website shows it (vendor_list_website_categories), in website order. */
data class WebsiteCategory(val id: String, val name: String, val items: Int, val hidden: Boolean) {
    companion object {
        fun listFrom(raw: String): List<WebsiteCategory> = JSONArray(raw).objects().map {
            WebsiteCategory(it.optString("id"), it.optString("name"), it.optInt("items"), it.optBoolean("hidden", false))
        }
    }
}
