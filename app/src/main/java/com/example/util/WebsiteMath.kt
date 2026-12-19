package com.example.util

import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.roundToLong

/** Website maths shown in the vendor app. The server (checkout_website_order) is the source of truth; these only preview it. */
object WebsiteMath {

    /** Sndmart's delivery charge for one website order: base charge up to baseKm, then perKm for every started km (5.5 km = 6 km). */
    fun deliveryCharge(distanceKm: Double, baseKm: Double = 5.0, baseCharge: Double = 50.0, perKm: Double = 10.0): Double =
        baseCharge + ceil(max(distanceKm - baseKm, 0.0)) * perKm

    /** Website orders per month above which the monthly plan costs less than the commission plan. */
    fun breakEvenOrders(monthlyPrice: Double, avgOrderValue: Double, commissionPercent: Double): Int? {
        if (avgOrderValue <= 0 || commissionPercent <= 0) return null
        return ceil(monthlyPrice / (avgOrderValue * commissionPercent / 100.0)).toInt()
    }

    /** Website price from "X% off the app price" (whole rupees, at least Rs 1), as the server does it. */
    fun discountedPrice(appPrice: Double, discountPercent: Double): Double {
        if (discountPercent <= 0) return appPrice
        return max((appPrice * (100 - discountPercent) / 100.0).roundToLong().toDouble(), 1.0)
    }

    /** What the hotel's website customer pays for delivery under each setting. */
    fun customerDeliveryFee(mode: String, fee: Double, freeAbove: Double?, subtotal: Double): Double = when (mode) {
        "free" -> 0.0
        "free_above" -> if (freeAbove != null && subtotal >= freeAbove) 0.0 else fee
        else -> fee
    }

    /** Turns a typed name into a website address part: lower case, a-z 0-9 and single hyphens, at most 30 letters. */
    fun cleanSlug(input: String): String =
        input.lowercase().replace(Regex("[^a-z0-9]+"), "-").replace(Regex("-+"), "-").trim('-').take(30).trim('-')

    /** Same shape rule as the server (3 to 30 letters, a-z, 0-9, hyphen not at the ends or doubled). */
    fun isValidSlugShape(slug: String): Boolean = Regex("^[a-z0-9]([a-z0-9-]{1,28}[a-z0-9])$").matches(slug) && !slug.contains("--")
}
