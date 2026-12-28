package com.example.data.model

import org.json.JSONArray
import org.json.JSONObject

// QR ordering at the tables of a hotel (vendor_website_tables).

private fun JSONArray?.objs(): List<JSONObject> = this?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } } ?: emptyList()
private fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).takeIf { it.isNotBlank() }

/** Somebody at a table needs something. [times] goes up when the guest calls again because nobody came. */
data class TableCall(val id: String, val table: String, val kind: String, val at: String, val times: Int = 1) {
    val label: String get() = when (kind) {
        "bill" -> "$table asks for the bill"; "water" -> "$table asks for water"; "clean" -> "$table asks to clean the table"; else -> "$table calls the waiter"
    } + if (times > 1) " (again)" else ""
    /** The same words as the push for this call, so that one call rings once. */
    val alertKey: String get() = "call:$id:$times"

    companion object {
        /** staff_table_calls */
        fun listFrom(raw: String): List<TableCall> = JSONArray(raw).objs().map { TableCall(it.optString("id"), it.optString("table"), it.optString("kind"), it.optString("at")) }
    }
}

/** A push about a table: [key] rings once per phone, [ringMs] long. */
data class TableAlert(val key: String, val ringMs: Long) {
    companion object {
        fun from(data: Map<String, String>): TableAlert? {
            val order = data["order_id"] ?: data["orderId"]
            return when (data["type"]) {
                "table_call" -> data["event"]?.let { TableAlert(it, 30_000) }
                "table_check" -> order?.let { TableAlert("check:$it", 60_000) }
                "table_ready" -> order?.let { TableAlert("ready:$it", 10_000) }
                else -> null
            }
        }
    }
}

data class TableOrder(
    val id: String, val number: String, val status: String, val total: Double, val paid: Boolean, val at: String, val customer: String, val note: String?, val items: List<String>,
    /** The first order of a guest whom nobody in the hotel saw yet. */
    val mustCheck: Boolean = false,
    val served: Boolean = false,
    /** The phone is inside the radius of the hotel; [warnings] say what is unusual. */
    val near: Boolean = false, val warnings: List<String> = emptyList(),
    /** Finished orders of this guest here before. */
    val earlier: Int = 0,
    /** "waiter" = the guest wants to pay cash at the table, "counter" = at the counter. */
    val payAt: String? = null
) {
    /** The next step the hotel takes with this order, and the word on its button; null = only the bill is left. */
    val nextStep: Pair<String, String>? get() = when {
        mustCheck -> null
        status == "pending" -> "confirmed" to "Accept"; status == "confirmed" -> "preparing" to "Start preparing"; status == "preparing" -> "ready" to "Ready"; else -> null
    }
    val canServe: Boolean get() = !served && status in setOf("confirmed", "preparing", "ready")
    val statusName: String get() = when {
        mustCheck -> "Check the guest"; served -> "Served"
        status == "pending" -> "New"; status == "confirmed" -> "Accepted"; status == "preparing" -> "Being prepared"; status == "ready" -> "Ready to serve"; else -> status
    }
    val guestLine: String get() = if (earlier > 0) "Regular guest: $earlier ${if (earlier == 1) "order" else "orders"} before" else "First order here"
}

data class WebsiteTable(
    val id: String, val name: String, val code: String, val due: Double, val paid: Double, val calls: List<TableCall>, val orders: List<TableOrder>,
    /** The 4-digit table code: a guest who types it needs no other check. New after every bill. */
    val pin: String = "", val waiterId: String? = null, val waiter: String? = null, val mine: Boolean = false, val isOn: Boolean = true,
    /** Orders without a guest in the last 24 hours. */
    val fakes: Int = 0
) {
    val busy: Boolean get() = orders.isNotEmpty() || calls.isNotEmpty()
    val hasNew: Boolean get() = orders.any { it.status == "pending" }
    val checks: List<TableOrder> get() = orders.filter { it.mustCheck }

    companion object {
        fun listFrom(a: JSONArray?): List<WebsiteTable> = a.objs().map { t ->
            val name = t.optString("name")
            WebsiteTable(t.optString("id"), name, t.optString("code"), t.optDouble("due", 0.0), t.optDouble("paid", 0.0),
                t.optJSONArray("calls").objs().map { TableCall(it.optString("id"), name, it.optString("kind"), it.optString("at"), it.optInt("times", 1)) },
                t.optJSONArray("orders").objs().map { x ->
                    val signs = x.optJSONObject("signs")
                    TableOrder(x.optString("id"), x.optString("number"), x.optString("status"), x.optDouble("total", 0.0), x.optBoolean("paid"), x.optString("at"),
                        x.text("customer") ?: "Customer", x.text("note"),
                        x.optJSONArray("items").objs().map { i ->
                            com.example.util.WebsiteMath.plain(i.optDouble("quantity", 1.0)) + " × " + i.optString("name") + (i.text("size")?.let { " ($it)" } ?: "") + (i.text("note")?.let { " · $it" } ?: "")
                        },
                        x.optString("status") == "pending" && x.text("check") == "waiting", x.optBoolean("served"), signs?.optBoolean("near") ?: false,
                        signs?.optJSONArray("warn")?.let { w -> (0 until w.length()).map { w.optString(it) } } ?: emptyList(), x.optInt("earlier", 0), x.text("pay_at"))
                },
                t.optString("pin"), t.text("waiter_id"), t.text("waiter"), t.optBoolean("mine"), t.optBoolean("is_on", true), t.optInt("fakes", 0))
        }
    }
}

/** What a staff member sees and may do at the tables (staff_tables). */
data class StaffTables(val onDuty: Boolean, val canBill: Boolean, val canCancel: Boolean, val tables: List<WebsiteTable>) {
    companion object {
        fun from(raw: String): StaffTables { val o = JSONObject(raw); return StaffTables(o.optBoolean("on_duty"), o.optBoolean("can_bill"), o.optBoolean("can_cancel"), WebsiteTable.listFrom(o.optJSONArray("tables"))) }
    }
}

/** [rings] = on duty, and the phone is known to the server, so alerts arrive. */
data class TableWaiter(val id: String, val name: String, val onDuty: Boolean, val rings: Boolean = onDuty)
data class BlockedGuest(val id: String, val name: String, val phoneEnd: String?, val by: String?, val at: String)
data class TableLogLine(val at: String, val table: String?, val what: String, val who: String?, val text: String) {
    val bad: Boolean get() = what == "fake" || what.startsWith("stopped")
    companion object {
        /** vendor_table_log */
        fun listFrom(raw: String): List<TableLogLine> = JSONArray(raw).objs().map { TableLogLine(it.optString("at"), it.text("table"), it.optString("what"), it.text("who"), it.optString("text")) }
    }
}

data class WebsiteTables(
    val fits: Boolean, val live: Boolean, val allowed: Boolean, val planName: String, val enabled: Boolean, val counterPay: Boolean, val upi: Boolean,
    val orderFeePercent: Double, val homeUrl: String, val tables: List<WebsiteTable>,
    /** The website's own UPI switch; without it guests cannot pay online anywhere. */
    val websiteUpi: Boolean = upi,
    val waiterCash: Boolean = false, val guestCheck: Boolean = true, val locationCheck: Boolean = true, val radius: Int = 200, val autoAccept: Boolean = true, val sessionMinutes: Int = 180,
    /** "saved" by the owner in the hotel, only the "map" of the shop, or "none". */
    val place: String = "none", val placeWrong: Boolean = false,
    val waiters: List<TableWaiter> = emptyList(), val blocked: List<BlockedGuest> = emptyList(),
    /** Orders that were stopped or cancelled as fake in the last 7 days. */
    val stopped: Int = 0,
    /** false = the server does not know guest checks and waiters yet. */
    val hasRules: Boolean = true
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

        fun sessionName(minutes: Int): String = when { minutes < 60 -> "$minutes minutes"; minutes == 60 -> "1 hour"; minutes % 60 == 0 -> "${minutes / 60} hours"; else -> "${minutes / 60} h ${minutes % 60} min" }

        fun from(raw: String): WebsiteTables {
            val o = JSONObject(raw)
            return WebsiteTables(o.optBoolean("fits"), o.optBoolean("live"), o.optBoolean("allowed"), o.text("plan_name") ?: "Growth", o.optBoolean("enabled"), o.optBoolean("counter_pay", true),
                o.optBoolean("upi"), o.optDouble("order_fee_percent", 0.0), o.optString("home_url"), WebsiteTable.listFrom(o.optJSONArray("tables")),
                o.optBoolean("website_upi", o.optBoolean("upi")), o.optBoolean("waiter_bill"), o.optBoolean("guest_check", true), o.optBoolean("location_check", true), o.optInt("radius_m", 200),
                o.optBoolean("auto_accept", true), o.optInt("session_minutes", 180), o.text("place") ?: "none", o.optBoolean("place_wrong"),
                o.optJSONArray("waiters").objs().map { TableWaiter(it.optString("id"), it.optString("name"), it.optBoolean("on_duty"), it.optBoolean("rings", it.optBoolean("on_duty"))) },
                o.optJSONArray("blocked").objs().map { BlockedGuest(it.optString("id"), it.text("name") ?: "Customer", it.text("phone_end"), it.text("by"), it.optString("at")) },
                o.optInt("stopped", 0), o.has("guest_check"))
        }
    }
}
