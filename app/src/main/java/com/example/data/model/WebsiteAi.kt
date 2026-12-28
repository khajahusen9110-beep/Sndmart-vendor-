package com.example.data.model

import org.json.JSONArray
import org.json.JSONObject

// The AI helpers of the vendor's website (edge function website-ai). Nothing is saved by the AI: the vendor sees it first.

private fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).takeIf { it.isNotBlank() }
private fun JSONArray?.objs(): List<JSONObject> = this?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } } ?: emptyList()

/** One look made by the AI, and in the vendor's language how it was built. */
data class WebsiteAiDesign(val name: String, val how: String?, val design: WebsiteDesign) {
    /** The look on top of what the vendor already has: own photos, specials, promises and switches stay. */
    fun on(current: WebsiteDesign): WebsiteDesign = design.copy(
        heroImageUrl = current.heroImageUrl, featuredProductIds = current.featuredProductIds, gallery = current.gallery,
        showSearch = current.showSearch, showVegFilter = current.showVegFilter, highlights = current.highlights
    )
}

/** A text to choose; for a banner also the line under the heading and the button. */
data class WebsiteAiText(val text: String, val subtitle: String? = null, val button: String? = null)

data class WebsiteAiAnswer(val designs: List<WebsiteAiDesign>, val texts: List<WebsiteAiText>, val left: Int) {
    companion object {
        fun parse(raw: String): WebsiteAiAnswer {
            val o = JSONObject(raw)
            val options = o.optJSONArray("options")
            return WebsiteAiAnswer(
                designs = o.optJSONArray("designs").objs().mapNotNull { d ->
                    WebsiteDesign.from(d)?.let { WebsiteAiDesign(d.optString("name"), d.text("how"), it) }
                },
                texts = if (options == null) emptyList() else (0 until options.length()).mapNotNull { i ->
                    val b = options.optJSONObject(i)
                    if (b != null) b.text("title")?.let { WebsiteAiText(it, b.text("subtitle"), b.text("button_text")) }
                    else options.optString(i).takeIf { it.isNotBlank() }?.let { WebsiteAiText(it) }
                },
                left = o.optInt("left")
            )
        }
    }
}

/** AI uses of this month and bought credits. */
data class WebsiteAiLeft(val monthLimit: Int, val monthLeft: Int, val credits: Int, val creditPrice: Double, val packs: List<Int>) {
    val left: Int get() = monthLeft + credits

    companion object {
        fun from(o: JSONObject?): WebsiteAiLeft? = o?.let {
            WebsiteAiLeft(it.optInt("month_limit"), it.optInt("month_left"), it.optInt("credits"), if (it.isNull("credit_price")) 0.0 else it.optDouble("credit_price", 0.0),
                it.optJSONArray("packs")?.let { a -> (0 until a.length()).map { i -> a.optInt(i) } }?.filter { n -> n > 0 } ?: emptyList())
        }
    }
}
