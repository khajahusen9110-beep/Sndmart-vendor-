package com.example.data.model

import org.json.JSONArray
import org.json.JSONObject

// Wholesale rates, the Google Shopping feed and API keys of the vendor's website.

private fun JSONArray?.objs(): List<JSONObject> = this?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } } ?: emptyList()
private fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).takeIf { it.isNotBlank() }

/** Buy [minQty] or more, pay [price] per piece. */
data class BulkTier(val minQty: Int, val price: Double)

data class BulkProduct(val id: String, val name: String, val price: Double, val unit: String?, val tiers: List<BulkTier>)

data class BulkPrices(val allowed: Boolean, val planName: String, val products: List<BulkProduct>) {
    companion object {
        fun from(raw: String): BulkPrices {
            val o = JSONObject(raw)
            return BulkPrices(o.optBoolean("allowed"), o.text("plan_name") ?: "Enterprise",
                o.optJSONArray("products").objs().map { p ->
                    BulkProduct(p.optString("id"), p.optString("name"), p.optDouble("price", 0.0), p.text("unit"),
                        p.optJSONArray("tiers").objs().map { BulkTier(it.optInt("min_qty"), it.optDouble("price")) })
                })
        }

        /**
         * The rows the vendor typed ("10" and "55") as tiers, or a message in plain words.
         * Empty rows are skipped; the server checks the same rules again.
         */
        fun parse(rows: List<Pair<String, String>>, normalPrice: Double): Pair<List<BulkTier>?, String?> {
            val tiers = mutableListOf<BulkTier>()
            for ((q, p) in rows) {
                if (q.isBlank() && p.isBlank()) continue
                val qty = q.trim().toIntOrNull() ?: return null to "Enter the quantity as a whole number."
                val price = p.trim().toDoubleOrNull() ?: return null to "Enter the rate as a number."
                if (qty < 2) return null to "The quantity must be 2 or more."
                tiers += BulkTier(qty, price)
            }
            val sorted = tiers.sortedBy { it.minQty }
            if (sorted.map { it.minQty }.toSet().size != sorted.size) return null to "Every quantity must be different."
            var last = normalPrice
            for (t in sorted) {
                if (t.price <= 0 || t.price >= last) return null to "A larger quantity needs a lower rate."
                last = t.price
            }
            if (sorted.size > 4) return null to "Up to 4 rates for one product."
            return sorted to null
        }
    }
}

data class ApiKeyInfo(val id: String, val name: String, val prefix: String, val createdAt: String?, val lastUsedAt: String?)

data class Integrations(
    val feedAllowed: Boolean, val feedPlan: String, val feedOn: Boolean, val slug: String,
    val apiAllowed: Boolean, val apiPlan: String, val keys: List<ApiKeyInfo>,
    /** only right after a key is made: shown once */
    val newKey: String?
) {
    fun feedUrl(baseUrl: String): String = baseUrl.trimEnd('/') + "/functions/v1/website-feed?site=" + slug
    fun apiUrl(baseUrl: String): String = baseUrl.trimEnd('/') + "/functions/v1/vendor-api"

    companion object {
        fun from(raw: String): Integrations {
            val o = JSONObject(raw)
            return Integrations(
                feedAllowed = o.optBoolean("feed_allowed"), feedPlan = o.text("feed_plan_name") ?: "Pro", feedOn = o.optBoolean("feed_on"), slug = o.optString("slug"),
                apiAllowed = o.optBoolean("allowed"), apiPlan = o.text("plan_name") ?: "Enterprise",
                keys = o.optJSONArray("keys").objs().map { ApiKeyInfo(it.optString("id"), it.optString("name"), it.optString("prefix"), it.text("created_at"), it.text("last_used_at")) },
                newKey = o.text("key")
            )
        }
    }
}
