package com.example.data.model

import org.json.JSONArray
import org.json.JSONObject

// The hotel's own website (slug.sndmart.in): what the "My Website" screen shows.
// Parsed with org.json from the vendor_* RPCs in supabase/migrations/20261219100000_vendor_website_phase1.sql.

private fun JSONObject.numOrNull(key: String): Double? = if (!has(key) || isNull(key)) null else optDouble(key).takeIf { !it.isNaN() }
private fun JSONObject.num(key: String, default: Double = 0.0): Double = numOrNull(key) ?: default
private fun JSONObject.strOrNull(key: String): String? = if (!has(key) || isNull(key)) null else optString(key).takeIf { it.isNotBlank() }
private fun JSONObject?.texts(): Map<String, String> = this?.let { o -> o.keys().asSequence().associateWith { o.optString(it) } } ?: emptyMap()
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
    val subscriptionPrice: Double,
    /** Sndmart's share of website orders on the Growth plan, and the payment gateway's fee on orders paid online (every plan) */
    val growthCommissionPercent: Double = 0.0,
    val paymentFeePercent: Double = 0.0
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
            subscriptionPrice = o.num("subscription_price", 999.0),
            growthCommissionPercent = o.num("growth_commission_percent", 0.0),
            paymentFeePercent = o.num("payment_fee_percent", 0.0)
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
    val closeTime: String? = null,
    val badgeEnabled: Boolean = true,
    // home delivery and/or collecting at the shop; trackStock = the website and app take sold items out of the stock
    val deliveryEnabled: Boolean = true,
    val pickupEnabled: Boolean = false,
    val pickupNote: String? = null,
    val trackStock: Boolean = false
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
                closeTime = o.strOrNull("website_close_time")?.take(5),
                badgeEnabled = o.optBoolean("badge_enabled", true),
                deliveryEnabled = o.optBoolean("delivery_enabled", true),
                pickupEnabled = o.optBoolean("pickup_enabled", false),
                pickupNote = o.strOrNull("pickup_note"),
                trackStock = o.optBoolean("track_stock", false)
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
    val stats: WebsiteStats,
    val categoryKey: String? = null,   // the shop's store category, e.g. "footwear"
    val categoryName: String? = null,
    val inApp: Boolean = true          // false: the city has not opened this category in the Sndmart app; the website works all the same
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
                stats = WebsiteStats.from(o.optJSONObject("stats")),
                categoryKey = o.optJSONObject("category")?.strOrNull("key"),
                categoryName = o.optJSONObject("category")?.strOrNull("name"),
                inApp = o.optBoolean("in_app", true)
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
    val closedReason: String?,
    val visitors: Int = 0,
    val carts: Int = 0,
    val checkouts: Int = 0,
    val placed: Int = 0,
    val sources: List<WebsiteSource> = emptyList(),
    val discounts: Double = 0.0,
    val pickupOrders: Int = 0,
    val tableOrders: Int = 0,
    val tableSales: Double = 0.0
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
                closedReason = o.strOrNull("closed_reason"),
                visitors = o.optInt("visitors"), carts = o.optInt("carts"), checkouts = o.optInt("checkouts"), placed = o.optInt("placed"),
                sources = (o.optJSONArray("sources") ?: JSONArray()).objects().map { WebsiteSource(it.optString("source"), it.optInt("visitors")) },
                discounts = o.num("discounts"), pickupOrders = o.optInt("pickup_orders"),
                tableOrders = o.optInt("table_orders"), tableSales = o.num("table_sales")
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

// ---------------------------------------------------------------- design, templates, publishing, domain
// From vendor_get_website_design / vendor_get_website_domain (supabase/migrations/20261219110000_vendor_website_design.sql).

data class WebsiteSection(val type: String, val visible: Boolean)

/** A website design (the draft the hotel edits, or what is published). Shape matches website_clean_design on the server. */
data class WebsiteDesign(
    val layout: String = "classic",
    val template: String? = null,
    val primary: String? = null,
    val accent: String? = null,
    val background: String? = null,
    val text: String? = null,
    val font: String = "system",
    val buttonStyle: String = "rounded",
    val menuStyle: String = "list",
    val showSearch: Boolean = true,
    val showVegFilter: Boolean = true,
    val heroStyle: String = "compact",
    val heroTitle: String? = null,
    val heroSubtitle: String? = null,
    val heroButtonText: String? = null,
    val heroImageUrl: String? = null,
    val sections: List<WebsiteSection> = emptyList(),
    val featuredProductIds: List<String> = emptyList(),
    val gallery: List<String> = emptyList(),
    val look: Map<String, String> = emptyMap(),     // finer choices (header, cards, ...), made by the AI designer
    val labels: Map<String, String> = emptyMap(),   // own section headings
    val highlights: List<String> = emptyList()      // what the shop promises (keys of highlight_options), at most 6
) {
    /** What vendor_save_website_design takes (the layout is not sent: the template decides it). */
    fun toMap(): Map<String, Any?> = mapOf(
        "colors" to listOfNotNull(primary?.let { "primary" to it }, accent?.let { "accent" to it },
            background?.let { "background" to it }, text?.let { "text" to it }).toMap(),
        "font" to font, "button_style" to buttonStyle, "menu_style" to menuStyle,
        "show_search" to showSearch, "show_veg_filter" to showVegFilter,
        "hero" to mapOf("style" to heroStyle, "title" to (heroTitle ?: ""), "subtitle" to (heroSubtitle ?: ""),
            "button_text" to (heroButtonText ?: ""), "image_url" to (heroImageUrl ?: "")),
        "sections" to sections.map { mapOf("type" to it.type, "visible" to it.visible) },
        "featured_product_ids" to featuredProductIds,
        "gallery" to gallery,
        "highlights" to highlights
    ) + listOfNotNull(template?.let { "template" to it }, look.takeIf { it.isNotEmpty() }?.let { "look" to it },
        labels.takeIf { it.isNotEmpty() }?.let { l -> "labels" to LABEL_KEYS.associateWith { l[it] ?: "" } })

    companion object {
        val LABEL_KEYS = listOf("featured", "menu", "gallery", "about", "hours", "contact", "map", "categories", "highlights", "steps")
        val SECTION_TYPES = listOf("announcement", "hero", "categories", "highlights", "featured", "steps", "menu", "gallery", "about", "hours", "contact", "map")
        const val MAX_HIGHLIGHTS = 6

        fun from(o: JSONObject?): WebsiteDesign? {
            if (o == null) return null
            val colors = o.optJSONObject("colors")
            val hero = o.optJSONObject("hero")
            return WebsiteDesign(
                layout = o.optString("layout", "classic"),
                template = o.strOrNull("template"),
                primary = colors?.strOrNull("primary"),
                accent = colors?.strOrNull("accent"),
                background = colors?.strOrNull("background"),
                text = colors?.strOrNull("text"),
                font = o.optString("font", "system"),
                buttonStyle = o.optString("button_style", "rounded"),
                menuStyle = o.optString("menu_style", "list"),
                showSearch = o.optBoolean("show_search", true),
                showVegFilter = o.optBoolean("show_veg_filter", true),
                heroStyle = hero?.optString("style", "compact") ?: "compact",
                heroTitle = hero?.strOrNull("title"),
                heroSubtitle = hero?.strOrNull("subtitle"),
                heroButtonText = hero?.strOrNull("button_text"),
                heroImageUrl = hero?.strOrNull("image_url"),
                sections = o.optJSONArray("sections")?.objects()?.map { WebsiteSection(it.optString("type"), it.optBoolean("visible", true)) } ?: emptyList(),
                featuredProductIds = o.optJSONArray("featured_product_ids")?.strings() ?: emptyList(),
                gallery = o.optJSONArray("gallery")?.strings() ?: emptyList(),
                look = o.optJSONObject("look").texts(),
                labels = o.optJSONObject("labels").texts(),
                highlights = o.optJSONArray("highlights")?.strings() ?: emptyList()
            )
        }
    }
}

data class WebsiteTemplate(
    val key: String,
    val name: String,
    val description: String?,
    val layout: String,
    val previewImageUrl: String?,
    val primary: String?,
    val background: String?,
    val locked: Boolean,
    val selected: Boolean,
    val accent: String? = null,
    val forMyCategory: Boolean = false   // made for this shop's category, not for every shop
) {
    companion object {
        fun listFrom(a: JSONArray?): List<WebsiteTemplate> = a?.objects()?.map {
            val colors = it.optJSONObject("defaults")?.optJSONObject("colors")
            WebsiteTemplate(
                key = it.optString("key"), name = it.optString("name"), description = it.strOrNull("description"),
                layout = it.optString("layout", "classic"), previewImageUrl = it.strOrNull("preview_image_url"),
                primary = colors?.strOrNull("primary"), background = colors?.strOrNull("background"),
                locked = it.optBoolean("locked", false), selected = it.optBoolean("selected", false),
                accent = colors?.strOrNull("accent"), forMyCategory = it.optBoolean("recommended", false)
            )
        } ?: emptyList()
    }
}

/** A promise the shop can show ("GST bill", "Same-day delivery"). suggested = usual for this shop's category. */
data class WebsiteHighlight(val key: String, val text: String, val suggested: Boolean)

/** More photos and the details ("RAM" - "6 GB") of one product, shown on its page on the website. */
data class ProductDetails(val photos: List<String> = emptyList(), val specs: List<Pair<String, String>> = emptyList()) {
    /** What vendor_save_product_details takes; rows without a name or value are left out. */
    fun toBody(productId: String): Map<String, Any?> = mapOf(
        "p_product_id" to productId, "p_photos" to photos,
        "p_specs" to specs.map { it.first.trim() to it.second.trim() }.filter { it.first.isNotEmpty() && it.second.isNotEmpty() }.map { mapOf("k" to it.first, "v" to it.second) }
    )

    companion object {
        const val MAX_PHOTOS = 5
        const val MAX_SPECS = 15
        fun parse(raw: String): ProductDetails = JSONObject(raw).let { o ->
            ProductDetails(o.optJSONArray("photos")?.strings() ?: emptyList(), o.optJSONArray("specs")?.objects()?.map { it.optString("k") to it.optString("v") } ?: emptyList())
        }
    }
}

data class WebsiteVersion(val version: Int, val publishedAt: String?)

private fun objectOrNull(raw: String): JSONObject? = raw.trim().let { if (it.isEmpty() || it == "null") null else JSONObject(it) }

data class WebsiteDesignState(
    val draft: WebsiteDesign,
    val published: WebsiteDesign?,
    val hasUnpublishedChanges: Boolean,
    val designVersion: Int,
    val publishedAt: String?,
    val previewUrl: String,
    val templates: List<WebsiteTemplate>,
    val versions: List<WebsiteVersion>,
    val highlightOptions: List<WebsiteHighlight> = emptyList()
) {
    companion object {
        fun parse(raw: String): WebsiteDesignState? = from(objectOrNull(raw))
        fun from(o: JSONObject?): WebsiteDesignState? {
            if (o == null) return null
            return WebsiteDesignState(
                draft = WebsiteDesign.from(o.optJSONObject("draft")) ?: WebsiteDesign(),
                published = WebsiteDesign.from(o.optJSONObject("published")),
                hasUnpublishedChanges = o.optBoolean("has_unpublished_changes", false),
                designVersion = o.optInt("design_version", 0),
                publishedAt = o.strOrNull("published_at"),
                previewUrl = o.optString("preview_url"),
                templates = WebsiteTemplate.listFrom(o.optJSONArray("templates")),
                versions = o.optJSONArray("versions")?.objects()?.map { WebsiteVersion(it.optInt("version"), it.strOrNull("published_at")) } ?: emptyList(),
                highlightOptions = o.optJSONArray("highlight_options")?.objects()?.map { WebsiteHighlight(it.optString("key"), it.optString("text"), it.optBoolean("suggested", false)) } ?: emptyList()
            )
        }
    }
}

data class WebsiteDnsRecord(val type: String, val name: String, val value: String)

data class WebsiteDomain(
    val domain: String?,
    val status: String,        // none | pending | verified | failed
    val verified: Boolean,
    val allowed: Boolean,      // only on the Rs 999 plan
    val note: String?,
    val records: List<WebsiteDnsRecord>,
    val host: String? = null,         // the address that is connected: www.biryanihouse.in
    val automatic: Boolean = false,   // Cloudflare checks it by itself
    val forwardFrom: String? = null   // biryanihouse.in, which can be forwarded to the www address
) {
    companion object {
        fun parse(raw: String): WebsiteDomain? = from(objectOrNull(raw))
        fun from(o: JSONObject?): WebsiteDomain? {
            if (o == null) return null
            return WebsiteDomain(
                domain = o.strOrNull("domain"), status = o.optString("status", "none"), verified = o.optBoolean("verified", false),
                allowed = o.optBoolean("allowed", false), note = o.strOrNull("note"),
                records = o.optJSONArray("records")?.objects()?.map { WebsiteDnsRecord(it.optString("type"), it.optString("name"), it.optString("value")) } ?: emptyList(),
                host = o.strOrNull("host") ?: o.strOrNull("domain"), automatic = o.optBoolean("automatic", false), forwardFrom = o.strOrNull("forward_from")
            )
        }
    }
}

// ---------------------------------------------------------------- own delivery (20261219120000_vendor_own_delivery.sql)

/**
 * [allowed]: the City Admin's approval for own delivery (20261220100000_own_delivery_approval_otp.sql). Off by default;
 * while off the shop stays on Sndmart riders. A server without that migration sends no "allowed" and decides by itself.
 */
data class DeliveryMode(
    val mode: String, val openOwnDeliveries: Int, val openRiderDeliveries: Int, val allowed: Boolean = true,
    /** false: the City Admin switched Sndmart delivery off in this city, so every shop delivers itself and there is nothing to choose. */
    val cityDelivery: Boolean = true,
) {
    val isOwn: Boolean get() = mode == "own"
    /** The "Own delivery" choice can be pressed: approved, or already on it. */
    val canChooseOwn: Boolean get() = allowed || isOwn
    companion object {
        fun parse(raw: String): DeliveryMode {
            val o = JSONObject(raw)
            return DeliveryMode(o.optString("mode", "sndmart"), o.optInt("open_own_deliveries"), o.optInt("open_rider_deliveries"),
                if (o.has("allowed") && !o.isNull("allowed")) o.optBoolean("allowed") else true,
                if (o.has("city_delivery") && !o.isNull("city_delivery")) o.optBoolean("city_delivery") else true)
        }
    }
}

/** Answer of vendor_complete_own_delivery: delivered, a wrong OTP (with tries left), or locked for a while. */
data class OwnDeliveryResult(val ok: Boolean, val reason: String? = null, val triesLeft: Int? = null, val waitMinutes: Int? = null) {
    /** What to tell the shop when the order was not marked delivered; null when it was. */
    val message: String? get() = when {
        ok -> null
        reason == "wrong_otp" && (triesLeft ?: 0) > 0 -> "Wrong OTP. Ask the customer again. $triesLeft ${if (triesLeft == 1) "try" else "tries"} left."
        reason == "wrong_otp" -> "Wrong OTP 5 times. Try again after 15 minutes."
        reason == "locked" -> "Too many wrong OTPs. Try again after ${waitMinutes ?: 15} minute${if ((waitMinutes ?: 15) == 1) "" else "s"}."
        else -> "Could not mark it delivered. Please try again."
    }
    companion object {
        fun parse(raw: String): OwnDeliveryResult {
            val o = JSONObject(raw)
            return OwnDeliveryResult(o.optBoolean("ok"), o.strOrNull("reason"),
                if (o.has("tries_left") && !o.isNull("tries_left")) o.optInt("tries_left") else null,
                if (o.has("wait_minutes") && !o.isNull("wait_minutes")) o.optInt("wait_minutes") else null)
        }
    }
}

/** Answer of vendor_send_own_delivery_otp ("Send OTP to the customer"), in words for the shop. */
data class OwnDeliveryOtpSent(val ok: Boolean, val reason: String? = null, val seconds: Int? = null, val whatsapp: String? = null) {
    val message: String get() = when {
        ok && whatsapp != null -> "OTP sent to the customer's Sndmart app and WhatsApp."
        ok -> "OTP sent to the customer's Sndmart app notifications."
        reason == "wait" -> "Sent just now. You can send again in ${seconds ?: 60} seconds."
        reason == "limit" -> "OTP already sent 5 times. Ask the customer to open this order in the Sndmart app or website."
        reason == "not_ready" -> "Mark the order out for delivery first."
        reason == "no_customer" -> "This order has no customer account to send the OTP to."
        else -> "Could not send the OTP. Please try again."
    }
    companion object {
        fun parse(raw: String): OwnDeliveryOtpSent {
            val o = JSONObject(raw)
            return OwnDeliveryOtpSent(o.optBoolean("ok"), o.strOrNull("reason"),
                if (o.has("seconds") && !o.isNull("seconds")) o.optInt("seconds") else null, o.strOrNull("whatsapp"))
        }
    }
}

/** The customer's contact for one order the shop delivers itself (or a website order). */
data class OrderContact(val name: String?, val phone: String?, val address: String?, val landmark: String?, val lat: Double?, val lng: Double?) {
    companion object {
        fun parse(raw: String): OrderContact {
            val o = JSONObject(raw)
            return OrderContact(o.strOrNull("name"), o.strOrNull("phone"), o.strOrNull("address"), o.strOrNull("landmark"), o.numOrNull("lat"), o.numOrNull("lng"))
        }
    }
}
