package com.example.data.model

import org.json.JSONArray
import org.json.JSONObject

// QR ordering at the tables of a hotel (vendor_website_tables).

private fun JSONArray?.objs(): List<JSONObject> = this?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } } ?: emptyList()
private fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).takeIf { it.isNotBlank() }

/** Somebody at a table asks for the waiter or the bill. */
data class TableCall(val id: String, val table: String, val kind: String, val at: String) {
    val label: String get() = if (kind == "bill") "$table asks for the bill" else "$table calls the waiter"

    companion object {
        /** staff_table_calls */
        fun listFrom(raw: String): List<TableCall> = JSONArray(raw).objs().map { TableCall(it.optString("id"), it.optString("table"), it.optString("kind"), it.optString("at")) }
    }
}

data class TableOrder(val id: String, val number: String, val status: String, val total: Double, val paid: Boolean, val at: String, val customer: String, val note: String?, val items: List<String>) {
    /** The next step the hotel takes with this order, and the word on its button; null = only the bill is left. */
    val nextStep: Pair<String, String>? get() = when (status) {
        "pending" -> "confirmed" to "Accept"; "confirmed" -> "preparing" to "Start preparing"; "preparing" -> "ready" to "Ready"; else -> null
    }
    val statusName: String get() = when (status) { "pending" -> "New"; "confirmed" -> "Accepted"; "preparing" -> "Being prepared"; "ready" -> "Ready to serve"; else -> status }
}

data class WebsiteTable(val id: String, val name: String, val code: String, val due: Double, val paid: Double, val calls: List<TableCall>, val orders: List<TableOrder>) {
    val busy: Boolean get() = orders.isNotEmpty() || calls.isNotEmpty()
    val hasNew: Boolean get() = orders.any { it.status == "pending" }
}

data class WebsiteTables(
    val fits: Boolean, val live: Boolean, val allowed: Boolean, val planName: String, val enabled: Boolean, val counterPay: Boolean, val upi: Boolean,
    val orderFeePercent: Double, val homeUrl: String, val tables: List<WebsiteTable>
) {
    val calls: List<TableCall> get() = tables.flatMap { it.calls }.sortedBy { it.at }

    /** The page with the QR cards. The tables travel after "#", so they are not sent to any server. */
    fun printLink(only: WebsiteTable? = null): String {
        val list = JSONArray()
        (only?.let { listOf(it) } ?: tables).forEach { list.put(JSONArray().put(it.name).put(it.code)) }
        return homeUrl.trimEnd('/') + "/poster#tables=" + java.net.URLEncoder.encode(list.toString(), "UTF-8").replace("+", "%20")
    }
    fun tableLink(t: WebsiteTable): String = homeUrl.trimEnd('/') + "/?table=" + t.code + "&s=qr"

    companion object {
        /** Kinds of shop where people sit down; the server has the same list. */
        fun fitsShop(isShop: Boolean, categoryKey: String?): Boolean = !isShop || categoryKey == "bakery_sweets" || categoryKey == "ice_cream"

        fun from(raw: String): WebsiteTables {
            val o = JSONObject(raw)
            return WebsiteTables(o.optBoolean("fits"), o.optBoolean("live"), o.optBoolean("allowed"), o.text("plan_name") ?: "Growth", o.optBoolean("enabled"), o.optBoolean("counter_pay", true),
                o.optBoolean("upi"), o.optDouble("order_fee_percent", 0.0), o.optString("home_url"),
                o.optJSONArray("tables").objs().map { t ->
                    val name = t.optString("name")
                    WebsiteTable(t.optString("id"), name, t.optString("code"), t.optDouble("due", 0.0), t.optDouble("paid", 0.0),
                        t.optJSONArray("calls").objs().map { TableCall(it.optString("id"), name, it.optString("kind"), it.optString("at")) },
                        t.optJSONArray("orders").objs().map { x ->
                            TableOrder(x.optString("id"), x.optString("number"), x.optString("status"), x.optDouble("total", 0.0), x.optBoolean("paid"), x.optString("at"),
                                x.text("customer") ?: "Customer", x.text("note"),
                                x.optJSONArray("items").objs().map { i ->
                                    com.example.util.WebsiteMath.plain(i.optDouble("quantity", 1.0)) + " × " + i.optString("name") + (i.text("size")?.let { " ($it)" } ?: "") + (i.text("note")?.let { " · $it" } ?: "")
                                })
                        })
                })
        }
    }
}
