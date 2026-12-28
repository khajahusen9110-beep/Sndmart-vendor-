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

/** A tip from the vendor's own numbers: what to do, the number behind it, the step in the app. */
data class WebsiteAiTip(val title: String, val why: String?, val step: String?)

/** A product, size or group with its Kannada name (empty when there is none). kind = product, variant or category. */
data class KnName(val kind: String, val id: String, val name: String, val kn: String) {
    companion object {
        fun listFrom(a: JSONArray?): List<KnName> = a.objs().map { KnName(it.optString("kind"), it.optString("id"), it.optString("name"), it.optString("kn")) }
    }
}

data class WebsiteAiAnswer(val designs: List<WebsiteAiDesign>, val texts: List<WebsiteAiText>, val left: Int, val tips: List<WebsiteAiTip> = emptyList(), val names: List<KnName> = emptyList(),
    /** an AI photo: its type and the picture as base64 */
    val image: Pair<String, String>? = null) {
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
                left = o.optInt("left"),
                tips = o.optJSONArray("tips").objs().mapNotNull { t -> t.text("title")?.let { WebsiteAiTip(it, t.text("why"), t.text("step")) } },
                names = KnName.listFrom(o.optJSONArray("names")),
                image = o.optJSONObject("image")?.let { i -> i.text("data")?.let { (i.text("mime") ?: "image/png") to it } }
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

/** A product to write about. */
data class AiProduct(val id: String, val name: String, val hasDescription: Boolean, val hasPhoto: Boolean = false)

/** The AI tools tab: which tools the plan has, the products, and the helper that answers customers on the website. */
data class WebsiteAiTools(
    val toolsAllowed: Boolean, val toolsPlan: String, val products: List<AiProduct>, val photosAllowed: Boolean,
    val chatAllowed: Boolean, val chatOn: Boolean, val chatDailyLimit: Int, val chatUsedToday: Int, val chatPlan: String
) {
    companion object {
        fun from(raw: String): WebsiteAiTools {
            val o = JSONObject(raw)
            return WebsiteAiTools(
                toolsAllowed = o.optBoolean("tools_allowed"), toolsPlan = o.text("tools_plan_name") ?: "Growth", photosAllowed = o.optBoolean("photos_allowed"),
                products = o.optJSONArray("products").objs().map { AiProduct(it.optString("id"), it.optString("name"), it.optBoolean("has_description"), it.optBoolean("has_photo")) },
                chatAllowed = o.optBoolean("allowed"), chatOn = o.optBoolean("on"), chatDailyLimit = o.optInt("daily_limit"),
                chatUsedToday = o.optInt("used_today"), chatPlan = o.text("plan_name") ?: "Growth"
            )
        }
    }
}
