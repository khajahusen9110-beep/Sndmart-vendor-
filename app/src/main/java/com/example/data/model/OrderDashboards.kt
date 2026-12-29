package com.example.data.model

import com.example.util.CurrencyFormatter
import com.example.util.WebsiteMath
import org.json.JSONArray
import org.json.JSONObject

// The three separate order dashboards: orders at the tables (QR), orders of the shop's own website, orders of the Sndmart app.
// Every number comes from the server (vendor_order_dashboards, vendor_order_dashboard, vendor_order_dashboard_list); the app only shows it.

private fun JSONObject.dbl(key: String): Double = if (isNull(key)) 0.0 else optDouble(key, 0.0)
private fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).takeIf { it.isNotBlank() }
private fun JSONArray?.objs(): List<JSONObject> = this?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } } ?: emptyList()

enum class DashboardKind(val key: String, val title: String, val about: String, val empty: String) {
    TABLE("table", "QR table orders", "Orders that guests place with the QR code on your tables", "No table orders in these days."),
    WEBSITE("website", "Website orders", "Orders from your own website: delivery and pickup", "No website orders in these days."),
    APP("app", "App orders", "Orders from the Sndmart customer app", "No app orders in these days.")
}

/** Which days a dashboard shows. The days are always counted in India time, up to today. */
data class DashboardPeriod(val key: String, val label: String, val from: String? = null, val to: String? = null) {
    fun range(nowMillis: Long = System.currentTimeMillis()): Pair<String, String> = when (key) {
        "yesterday" -> WebsiteMath.dayFromToday(-1, nowMillis).let { it to it }
        "week" -> WebsiteMath.dayFromToday(-6, nowMillis) to WebsiteMath.dayFromToday(0, nowMillis)
        "month" -> WebsiteMath.dayFromToday(-29, nowMillis) to WebsiteMath.dayFromToday(0, nowMillis)
        "dates" -> (from ?: WebsiteMath.dayFromToday(0, nowMillis)) to (to ?: WebsiteMath.dayFromToday(0, nowMillis))
        else -> WebsiteMath.dayFromToday(0, nowMillis).let { it to it }
    }

    fun includesToday(nowMillis: Long = System.currentTimeMillis()): Boolean = range(nowMillis).second >= WebsiteMath.dayFromToday(0, nowMillis)

    /** "29 Dec 2026" or "1 Dec 2026 – 29 Dec 2026" */
    fun text(nowMillis: Long = System.currentTimeMillis()): String = range(nowMillis).let { (a, b) -> if (a == b) WebsiteMath.niceDate(a) else "${WebsiteMath.niceDate(a)} – ${WebsiteMath.niceDate(b)}" }

    companion object {
        val TODAY = DashboardPeriod("today", "Today")
        val FIXED = listOf(TODAY, DashboardPeriod("yesterday", "Yesterday"), DashboardPeriod("week", "7 days"), DashboardPeriod("month", "30 days"))
        fun dates(from: String, to: String) = DashboardPeriod("dates", "Choose dates", from, to)

        /** Why these dates cannot be shown; null when they are fine. */
        fun problem(from: String?, to: String?, nowMillis: Long = System.currentTimeMillis()): String? = when {
            from == null -> "Choose a day, or the first and the last day."
            to != null && to < from -> "The last day is before the first day."
            from > WebsiteMath.dayFromToday(0, nowMillis) -> "This day is not here yet."
            (daysBetween(from, to ?: from) ?: 0) > 366 -> "Choose up to 1 year at a time."
            else -> null
        }

        private fun daysBetween(a: String, b: String): Long? = runCatching {
            val f = java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.ENGLISH).apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }
            (f.parse(b)!!.time - f.parse(a)!!.time) / 86_400_000L
        }.getOrNull()
    }
}

data class DashboardToday(val orders: Int, val amount: Double, val pending: Double)

/** The three cards on the Home screen. */
data class OrderDashboards(val hasTables: Boolean, val hasWebsite: Boolean, val today: Map<DashboardKind, DashboardToday>) {
    fun of(kind: DashboardKind): DashboardToday = today[kind] ?: DashboardToday(0, 0.0, 0.0)

    companion object {
        fun parse(raw: String): OrderDashboards {
            val o = JSONObject(raw)
            val t = o.getJSONObject("today")
            return OrderDashboards(o.optBoolean("has_tables"), o.optBoolean("has_website"),
                DashboardKind.entries.associateWith { k -> t.optJSONObject(k.key).let { d -> DashboardToday(d?.optInt("orders") ?: 0, d?.dbl("amount") ?: 0.0, d?.dbl("pending") ?: 0.0) } })
        }
    }
}

data class DashboardDay(val day: String, val orders: Int, val amount: Double, val upi: Double, val cash: Double, val pending: Double)
data class DashboardTable(val name: String, val orders: Int, val amount: Double, val pending: Double)

data class OrderDashboard(
    val orders: Int, val delivered: Int, val open: Int, val cancelled: Int, val amount: Double,
    val upi: Double, val upiOrders: Int, val cash: Double, val cashOrders: Int, val cashWithRider: Double,
    val cashDue: Double, val cashDueOrders: Int, val upiDue: Double, val upiDueOrders: Int,
    val earning: Double, val commission: Double, val discounts: Double, val deliveryFees: Double, val deliveryCharges: Double, val refunds: Double, val wallet: Double,
    val pickupOrders: Int, val customers: Int, val earlierOrders: Int, val earlierAmount: Double,
    val byDay: List<DashboardDay>, val tables: List<DashboardTable>, val topItems: List<TopItem>
) {
    val pending: Double get() = cashDue + upiDue
    val pendingOrders: Int get() = cashDueOrders + upiDueOrders
    val average: Double get() = if (orders == 0) 0.0 else amount / orders
    val isEmpty: Boolean get() = orders == 0 && cancelled == 0

    /** Every day from the first to the last order, also the days without one; more than 31 days are shown month by month ("2026-12"). */
    fun bars(): List<DashboardDay> {
        val first = byDay.firstOrNull() ?: return emptyList()
        val days = generateSequence(first.day) { WebsiteMath.nextDay(it) }.takeWhile { it <= byDay.last().day }.take(32).toList()
        if (days.size <= 31) return byDay.associateBy { it.day }.let { have -> days.map { have[it] ?: DashboardDay(it, 0, 0.0, 0.0, 0.0, 0.0) } }
        return byDay.groupBy { it.day.take(7) }.map { (m, d) -> DashboardDay(m, d.sumOf { it.orders }, d.sumOf { it.amount }, d.sumOf { it.upi }, d.sumOf { it.cash }, d.sumOf { it.pending }) }
    }

    companion object {
        fun parse(raw: String): OrderDashboard {
            val o = JSONObject(raw)
            val e = o.optJSONObject("earlier")
            return OrderDashboard(o.getInt("orders"), o.optInt("delivered"), o.optInt("open"), o.optInt("cancelled"), o.dbl("amount"),
                o.dbl("upi"), o.optInt("upi_orders"), o.dbl("cash"), o.optInt("cash_orders"), o.dbl("cash_rider"),
                o.dbl("cash_due"), o.optInt("cash_due_orders"), o.dbl("upi_due"), o.optInt("upi_due_orders"),
                o.dbl("earning"), o.dbl("commission"), o.dbl("discounts"), o.dbl("delivery_fees"), o.dbl("delivery_charges"), o.dbl("refunds"), o.dbl("wallet"),
                o.optInt("pickup_orders"), o.optInt("customers"), e?.optInt("orders") ?: 0, e?.dbl("amount") ?: 0.0,
                o.optJSONArray("by_day").objs().map { DashboardDay(it.optString("day"), it.optInt("orders"), it.dbl("amount"), it.dbl("upi"), it.dbl("cash"), it.dbl("pending")) },
                o.optJSONArray("tables").objs().map { DashboardTable(it.optString("name"), it.optInt("orders"), it.dbl("amount"), it.dbl("pending")) },
                o.optJSONArray("top_items").objs().map { TopItem(it.optString("name"), it.dbl("qty"), it.dbl("amount")) })
        }

        /** "2026-12-29" -> "29 Dec", "2026-12" -> "Dec 2026" */
        fun barLabel(day: String): String = if (day.length == 7) WebsiteMath.niceDate("$day-01").substringAfter(' ') else WebsiteMath.niceDate(day).substringBeforeLast(' ')

        /** "₹1,250" or "₹1,250.50" */
        fun money(v: Double): String = (if (v < 0) "−" else "") + CurrencyFormatter.format(kotlin.math.abs(v)).removeSuffix(".00")

        fun orders(n: Int): String = if (n == 1) "1 order" else "$n orders"
    }
}

data class DashboardItem(val name: String, val size: String?, val qty: Double, val price: Double, val total: Double, val removed: Boolean)

/** One order in a dashboard, with its full bill. [pay] says where the money is; see [payLabel]. */
data class DashboardOrder(
    val id: String, val number: String, val at: String?, val status: String, val pay: String,
    val upi: Double, val cash: Double, val cashDue: Double, val upiDue: Double, val byRider: Boolean,
    val table: String?, val way: String, val customer: String,
    val subtotal: Double, val discount: Double, val promo: Double, val wallet: Double, val deliveryFee: Double, val fees: Double, val total: Double,
    val commission: Double, val deliveryCharge: Double, val earning: Double,
    val deliveredAt: String?, val cancelledAt: String?, val scheduledFor: String?, val paidAt: String?, val paymentRef: String?,
    val note: String?, val lastStep: String?, val billNo: String?, val refund: Double?, val items: List<DashboardItem>
) {
    val isClosed: Boolean get() = status == "cancelled" || status == "rejected"
    val isOpen: Boolean get() = !isClosed && status != "delivered"
    val payLabel: String get() = when (pay) {
        "upi_paid" -> "UPI paid"
        "cash_paid" -> "Cash received"
        "cash_due" -> "Cash to collect"
        "upi_due" -> "UPI not paid yet"
        "refunded" -> "Refunded"
        "paid_cancelled" -> "Paid, refund due"
        "not_paid" -> "Not paid"
        "nothing" -> "Nothing to pay"
        else -> "Cancelled"
    }
    /** One line that explains the payment. */
    val payNote: String get() = when (pay) {
        "upi_paid" -> if (isOpen) "Paid online. It comes to your Sndmart wallet when the order is done." else "Paid online. Your part is in your Sndmart wallet."
        "cash_paid" -> if (byRider) "The Sndmart rider took the cash." else "The cash is with you."
        "cash_due" -> if (byRider) "The Sndmart rider collects it at the door." else if (table != null) "Collect it at the table or at the counter." else if (way == "pickup") "Collect it when the customer picks up." else "Collect it at the door."
        "upi_due" -> if (isOpen) "The customer did not finish the payment. Do not prepare it yet." else "The UPI payment did not arrive."
        "refunded" -> "The money went back to the customer."
        "paid_cancelled" -> "Sndmart returns the money to the customer."
        else -> ""
    }
    val wayLabel: String get() = when (way) {
        "table" -> table ?: "Table"
        "pickup" -> "Pickup"
        "own" -> "Your delivery"
        else -> "Sndmart rider"
    }

    companion object {
        fun pageFrom(raw: String): Pair<List<DashboardOrder>, Boolean> {
            val o = JSONObject(raw)
            return o.getJSONArray("rows").objs().map { r ->
                DashboardOrder(r.getString("id"), r.text("number") ?: r.getString("id").take(6).uppercase(), r.text("at"), r.optString("status"), r.optString("pay"),
                    r.dbl("upi"), r.dbl("cash"), r.dbl("cash_due"), r.dbl("upi_due"), r.optBoolean("rider"),
                    r.text("table"), r.optString("way"), r.text("customer") ?: "Customer",
                    r.dbl("subtotal"), r.dbl("discount"), r.dbl("promo"), r.dbl("wallet"), r.dbl("delivery_fee"), r.dbl("fees"), r.dbl("total"),
                    r.dbl("commission"), r.dbl("delivery_charge"), r.dbl("earning"),
                    r.text("delivered_at"), r.text("cancelled_at"), r.text("scheduled_for"), r.text("paid_at"), r.text("payment_ref"),
                    r.text("note"), r.text("last_step"), r.text("bill_no"), if (r.isNull("refund")) null else r.dbl("refund"),
                    r.optJSONArray("items").objs().map { DashboardItem(it.optString("name"), it.text("size"), it.dbl("qty"), it.dbl("price"), it.dbl("total"), it.optBoolean("removed")) })
            } to o.optBoolean("more")
        }

        /** The chips above the list; the keys are the server's filter names. */
        val FILTERS = listOf("all" to "All", "pending" to "Pending payment", "cash" to "Cash received", "upi" to "UPI paid", "cancelled" to "Cancelled")
    }
}
