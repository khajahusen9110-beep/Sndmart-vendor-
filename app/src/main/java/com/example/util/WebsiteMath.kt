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

    // ---- Settings and Look tab checks (same rules as the vendor_storefronts table, so the hotel sees the problem before saving)

    /** "HH:MM", 24-hour, for the website's own order hours. */
    fun isValidTime(t: String): Boolean = Regex("^([01]\\d|2[0-3]):[0-5]\\d$").matches(t)

    /** Empty (hidden) or a 10 to 13 digit number, with an optional + in front; spaces and hyphens are ignored, as the server does. */
    fun isValidPhone(p: String): Boolean {
        val s = p.replace(Regex("[\\s-]"), "")
        return s.isEmpty() || Regex("^\\+?[0-9]{10,13}$").matches(s)
    }

    /** Empty or https://instagram.com/name (www. allowed). */
    fun isValidInstagram(url: String): Boolean =
        url.isBlank() || Regex("^https://(www\\.)?instagram\\.com/[A-Za-z0-9_.]+/?$").matches(url.trim())

    /** Empty or https://facebook.com/page (www. or m. allowed). */
    fun isValidFacebook(url: String): Boolean =
        url.isBlank() || Regex("^https://(www\\.|m\\.)?facebook\\.com/[A-Za-z0-9_.\\-/]+$").matches(url.trim())

    /** Empty (default colour) or #RRGGBB. */
    fun isValidColor(c: String): Boolean = c.isBlank() || Regex("^#[0-9a-fA-F]{6}$").matches(c.trim())

    /** "₹999" or "₹49.50" */
    fun rupees(v: Double): String = if (v < 0) "-" + rupees(-v) else if (v % 1.0 == 0.0) "₹${v.toLong()}" else "₹" + String.format(java.util.Locale.ENGLISH, "%.2f", v)

    /** "5%" or "2.5%" */
    fun percent(v: Double): String = (if (v % 1.0 == 0.0) "${v.toLong()}" else "$v") + "%"

    /** "2027-01-28" -> "28 Jan 2027" */
    fun niceDate(iso: String?): String {
        val p = iso.orEmpty().take(10).split("-")
        val month = p.getOrNull(1)?.toIntOrNull()?.let { listOf("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec").getOrNull(it - 1) }
        val day = p.getOrNull(2)?.toIntOrNull()
        return if (p.size == 3 && month != null && day != null) "$day $month ${p[0]}" else ""
    }

    /** India date some days from now, "2027-01-28" (the last day a coupon works). */
    fun dayFromToday(days: Int, nowMillis: Long = System.currentTimeMillis()): String =
        java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.ENGLISH).apply { timeZone = java.util.TimeZone.getTimeZone("Asia/Kolkata") }
            .format(java.util.Date(nowMillis + days * 86_400_000L))

    /** "2026-12-31" -> "2027-01-01"; null when it is no date */
    fun nextDay(day: String): String? = runCatching {
        val f = java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.ENGLISH).apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }
        f.format(java.util.Date(f.parse(day)!!.time + 86_400_000L))
    }.getOrNull()

    /** Moves one item up or down in the website's category order; out-of-range moves leave the list as it is. */
    fun <T> move(list: List<T>, from: Int, to: Int): List<T> {
        if (from !in list.indices || to !in list.indices || from == to) return list
        return list.toMutableList().also { it.add(to, it.removeAt(from)) }
    }

    /** 299 instead of 499 -> 40 (rounded down, as the server does it) */
    fun offPercent(price: Double, strike: Double): Int = if (strike <= 0 || price >= strike) 0 else Math.floor((1 - price / strike) * 100 + 1e-9).toInt()

    /** "2 days 05:12:09", "05:12:09"; empty when the time is over */
    fun countdown(millis: Long): String {
        if (millis <= 0) return ""
        val s = millis / 1000
        val d = s / 86400
        return (if (d > 0) "$d ${if (d == 1L) "day" else "days"} " else "") + String.format(java.util.Locale.ENGLISH, "%02d:%02d:%02d", s % 86400 / 3600, s % 3600 / 60, s % 60)
    }

    /** "plan:pro" -> ("plan", "pro"); "plan" -> ("plan", "growth"); "ai_credits" -> ("ai_credits", "growth") */
    fun planKind(kind: String): Pair<String, String> {
        val parts = kind.split(':', limit = 2)
        val tier = parts.getOrNull(1)?.takeIf { it in setOf("growth", "pro", "enterprise") } ?: "growth"
        return parts[0] to tier
    }

    /** 2.0 -> "2", 2.5 -> "2.5", 4.25 -> "4.25": a number in a form field or a rating, without trailing zeros */
    fun plain(v: Double): String = if (v % 1.0 == 0.0) v.toLong().toString() else java.math.BigDecimal(v).setScale(2, java.math.RoundingMode.HALF_UP).stripTrailingZeros().toPlainString()
}
