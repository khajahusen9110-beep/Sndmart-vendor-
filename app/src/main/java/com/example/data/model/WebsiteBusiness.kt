package com.example.data.model

import org.json.JSONArray
import org.json.JSONObject

// Business tools of the vendor app: sales report and profit, low stock, GST bills, returns, customer notes and export.
// Every number comes from the server; the app only shows it, and turns an export into a CSV file.

private fun JSONObject.dbl(key: String): Double = if (isNull(key)) 0.0 else optDouble(key, 0.0)
private fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).takeIf { it.isNotBlank() }
private fun JSONArray?.objs(): List<JSONObject> = this?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } } ?: emptyList()

data class SalesDay(val day: String, val orders: Int, val sales: Double)
data class TopItem(val name: String, val qty: Double, val revenue: Double)
data class Profit(val cost: Double, val itemsWithoutCost: Int, val grossProfit: Double, val ownDeliveryCharges: Double)

data class SalesReport(
    val orders: Int, val cancelled: Int, val open: Int, val itemsSales: Double, val discounts: Double, val commission: Double,
    val deliveryFees: Double, val earning: Double, val averageOrder: Double, val upi: Int, val cash: Int,
    val byDay: List<SalesDay>, val topItems: List<TopItem>, val profit: Profit?, val profitAllowed: Boolean
) {
    companion object {
        fun parse(raw: String): SalesReport {
            val o = JSONObject(raw)
            val pay = o.optJSONObject("payments") ?: JSONObject()
            val p = o.optJSONObject("profit")
            return SalesReport(o.optInt("orders"), o.optInt("cancelled"), o.optInt("open"), o.dbl("items_sales"), o.dbl("discounts"), o.dbl("commission"),
                o.dbl("delivery_fees"), o.dbl("earning"), o.dbl("average_order"), pay.optInt("upi"), pay.optInt("cash"),
                o.optJSONArray("by_day").objs().map { SalesDay(it.optString("day"), it.optInt("orders"), it.dbl("sales")) },
                o.optJSONArray("top_items").objs().map { TopItem(it.optString("name"), it.dbl("qty"), it.dbl("revenue")) },
                p?.let { Profit(it.dbl("cost"), it.optInt("items_without_cost"), it.dbl("gross_profit"), it.dbl("own_delivery_charges")) },
                o.optBoolean("profit_allowed"))
        }
    }
}

data class LowStockItem(val id: String, val name: String, val stock: Double, val alertAt: Double) {
    companion object {
        fun listFrom(raw: String): List<LowStockItem> = JSONArray(raw).objs().map { LowStockItem(it.optString("id"), it.optString("name"), it.dbl("stock"), it.dbl("alert_at")) }
    }
}

data class TaxProduct(val id: String, val name: String, val price: Double, val hsn: String?, val gstRate: Double?, val costPrice: Double?)
data class BillRow(val orderId: String, val invoiceNo: String, val gst: Boolean, val total: Double, val on: String?)
data class TaxProfile(
    val gstin: String?, val legalName: String?, val billAddress: String?, val pricesIncludeTax: Boolean, val defaultGstRate: Double, val invoicePrefix: String,
    val gstAllowed: Boolean, val reportsAllowed: Boolean, val needsPlan: String, val rates: List<Double>, val products: List<TaxProduct>, val bills: List<BillRow>
) {
    companion object {
        val GSTIN = Regex("^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$")
        fun gstinProblem(v: String): String? = if (v.isBlank() || GSTIN.matches(v.trim().uppercase())) null else "A GSTIN has 15 characters, for example 29ABCDE1234F1Z5."
        fun hsnProblem(v: String): String? = if (v.isBlank() || Regex("^[0-9]{4,8}$").matches(v.trim())) null else "HSN has 4 to 8 digits."
        fun parse(raw: String): TaxProfile {
            val o = JSONObject(raw)
            val p = o.optJSONObject("profile") ?: JSONObject()
            return TaxProfile(p.text("gstin"), p.text("legal_name"), p.text("bill_address"), if (p.has("prices_include_tax")) p.optBoolean("prices_include_tax") else true,
                if (p.has("default_gst_rate")) p.dbl("default_gst_rate") else 5.0, p.text("invoice_prefix") ?: "INV",
                o.optBoolean("gst_allowed"), o.optBoolean("reports_allowed"), o.text("needs_plan") ?: "Pro",
                o.optJSONArray("rates")?.let { a -> (0 until a.length()).map { a.optDouble(it) } } ?: listOf(0.0, 5.0, 12.0, 18.0, 28.0),
                o.optJSONArray("products").objs().map { TaxProduct(it.optString("id"), it.optString("name"), it.dbl("price"), it.text("hsn"),
                    if (it.isNull("gst_rate")) null else it.optDouble("gst_rate"), if (it.isNull("cost_price")) null else it.optDouble("cost_price")) },
                o.optJSONArray("bills").objs().map { BillRow(it.optString("order_id"), it.optString("invoice_no"), it.optBoolean("gst"), it.dbl("total"), it.text("on")) })
        }
    }
}

data class BillLine(val name: String, val qty: Double, val amount: Double, val discount: Double, val gstRate: Double, val tax: Double)
data class Bill(val invoiceNo: String, val gst: Boolean, val issuedOn: String?, val orderNumber: String?, val seller: String, val gstin: String?, val buyer: String,
                val lines: List<BillLine>, val taxable: Double, val cgst: Double, val sgst: Double, val total: Double) {
    /** The bill as plain text, for WhatsApp. */
    fun asText(rupees: (Double) -> String): String = buildString {
        appendLine(if (gst) "TAX INVOICE" else "BILL")
        appendLine(seller); gstin?.let { appendLine("GSTIN: $it") }
        appendLine("Bill no: $invoiceNo  Date: ${issuedOn ?: ""}  Order: #${orderNumber ?: ""}")
        appendLine("To: $buyer")
        lines.forEach { l -> appendLine("${l.name} x ${trim(l.qty)}: ${rupees(l.amount - l.discount)}" + if (gst) " (GST ${trim(l.gstRate)}%)" else "") }
        if (gst) appendLine("Taxable ${rupees(taxable)}, CGST ${rupees(cgst)}, SGST ${rupees(sgst)}")
        append("Total: ${rupees(total)}")
    }
    companion object {
        private fun trim(v: Double) = if (v % 1.0 == 0.0) v.toLong().toString() else v.toString()
        fun parse(raw: String): Bill {
            val o = JSONObject(raw)
            val s = o.optJSONObject("seller") ?: JSONObject()
            val b = o.optJSONObject("buyer") ?: JSONObject()
            return Bill(o.optString("invoice_no"), o.optBoolean("gst"), o.text("issued_on"), o.text("order_number"), s.optString("name"), s.text("gstin"), b.optString("name"),
                o.optJSONArray("lines").objs().map { BillLine(it.optString("name"), it.dbl("qty"), it.dbl("amount"), it.dbl("discount"), it.dbl("gst_rate"), it.dbl("cgst") + it.dbl("sgst")) },
                o.dbl("taxable"), o.dbl("cgst"), o.dbl("sgst"), o.dbl("total"))
        }
    }
}

data class ReturnRequest(val id: String, val orderId: String, val orderNumber: String?, val kind: String, val reason: String, val status: String, val vendorNote: String?,
                         val refundAmount: Double?, val refundMethod: String?, val orderTotal: Double, val payment: String?, val customer: String?, val on: String?, val hasPhoto: Boolean) {
    val open: Boolean get() = status == "requested" || status == "approved"
    companion object {
        fun listFrom(raw: String): List<ReturnRequest> = JSONArray(raw).objs().map {
            ReturnRequest(it.optString("id"), it.optString("order_id"), it.text("order_number"), it.optString("kind"), it.optString("reason"), it.optString("status"),
                it.text("vendor_note"), if (it.isNull("refund_amount")) null else it.optDouble("refund_amount"), it.text("refund_method"), it.dbl("order_total"),
                it.text("payment"), it.text("customer"), it.text("on"), it.optBoolean("has_photo"))
        }
    }
}

data class CustomerNote(val tags: List<String>, val note: String?) {
    companion object {
        fun mapFrom(raw: String): Map<String, CustomerNote> {
            val o = JSONObject(raw)
            return o.keys().asSequence().associateWith { k ->
                val n = o.optJSONObject(k) ?: JSONObject()
                CustomerNote(n.optJSONArray("tags")?.let { a -> (0 until a.length()).map { a.optString(it) } } ?: emptyList(), n.text("note"))
            }
        }
        /** "VIP, pays UPI , ," -> ["VIP", "pays UPI"] */
        fun tagsFrom(text: String): List<String> = text.split(',').map { it.trim().take(20) }.filter { it.isNotEmpty() }.distinct().take(10)
    }
}

object Csv {
    private fun cell(v: Any?): String {
        val s = when (v) { null, JSONObject.NULL -> ""; is Double -> if (v % 1.0 == 0.0) v.toLong().toString() else v.toString(); else -> v.toString() }
        // a cell that starts with = + - @ would run as a formula in Excel: it gets a ' in front
        val safe = if (s.isNotEmpty() && s[0] in "=+-@" && s.toDoubleOrNull() == null) "'$s" else s
        return if (safe.any { it == ',' || it == '"' || it == '\n' || it == '\r' }) "\"" + safe.replace("\"", "\"\"") + "\"" else safe
    }
    /** Column order of each export (org.json keeps no key order); other keys follow, sorted. */
    val COLUMNS = mapOf(
        "orders" to listOf("order", "date", "channel", "status", "payment", "items", "discount", "delivery_fee", "total", "commission", "your_amount", "bill"),
        "customers" to listOf("name", "phone", "orders", "spent", "last_order_at", "tags", "note"),
        "products" to listOf("name", "price", "mrp", "unit", "stock", "active", "hsn", "gst_rate", "cost_price"))

    /** An export (a JSON list of rows) as CSV, with the given columns first. */
    fun fromRows(raw: String, columns: List<String> = emptyList()): String {
        val rows = JSONArray(raw).objs()
        if (rows.isEmpty()) return ""
        val all = rows.flatMap { r -> r.keys().asSequence().toList() }.toSet()
        val cols = columns.filter { it in all } + (all - columns.toSet()).sorted()
        return buildString {
            appendLine(cols.joinToString(",") { cell(it) })
            rows.forEach { r ->
                appendLine(cols.joinToString(",") { k -> val v = r.opt(k); cell(if (v is JSONArray) (0 until v.length()).joinToString("; ") { v.optString(it) } else v) })
            }
        }
    }
}
