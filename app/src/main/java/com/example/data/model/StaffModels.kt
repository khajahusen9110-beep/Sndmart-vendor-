package com.example.data.model

import org.json.JSONArray
import org.json.JSONObject

// Staff of a shop: what the owner sees, and what a staff member sees and may do.

private fun JSONArray?.objs(): List<JSONObject> = this?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } } ?: emptyList()
private fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).takeIf { it.isNotBlank() }

/** The signed-in staff member: their shop and what their role allows. */
data class StaffMe(
    val name: String, val role: String, val vendorName: String, val kind: String,
    val canOrders: Boolean, val canStock: Boolean, val canNumbers: Boolean, val planOk: Boolean,
    val canTables: Boolean = false, val onDuty: Boolean = false
) {
    companion object {
        /** null when the server says this person is not staff ("null"). */
        fun from(raw: String): StaffMe? {
            val t = raw.trim()
            if (t.isEmpty() || t == "null") return null
            val o = JSONObject(t)
            if (o.has("error")) return null
            return StaffMe(o.optString("name"), o.optString("role"), o.optString("vendor_name"), o.optString("kind", "hotel"),
                o.optBoolean("can_orders"), o.optBoolean("can_stock"), o.optBoolean("can_numbers"), o.optBoolean("plan_ok", true),
                o.optBoolean("can_tables"), o.optBoolean("on_duty"))
        }
    }
}

data class StaffMember(val id: String, val name: String, val phone: String, val role: String, val status: String, val codeValid: Boolean, val onDuty: Boolean = false)

/** The owner's staff list; [newCode] only right after adding or a new code, for [codeFor]. */
data class StaffList(val allowed: Boolean, val planName: String, val staff: List<StaffMember>, val newCode: String?, val codeFor: String?,
    /** Waiters come with table ordering, also in a plan without the other roles. */
    val waitersAllowed: Boolean = false, val waiterLimit: Int = 0, val limit: Int = 10
) {
    val roles: List<String> get() = (if (allowed) listOf("orders", "stock", "manager") else emptyList()) + if (waitersAllowed) listOf("waiter") else emptyList()
    val canAdd: Boolean get() = if (allowed) staff.size < limit else waitersAllowed && staff.count { it.role == "waiter" } < waiterLimit

    companion object {
        fun from(raw: String): StaffList {
            val o = JSONObject(raw)
            return StaffList(o.optBoolean("allowed"), o.text("plan_name") ?: "Pro",
                o.optJSONArray("staff").objs().map { StaffMember(it.optString("id"), it.optString("name"), it.optString("phone"), it.optString("role"), it.optString("status"), it.optBoolean("code_valid"), it.optBoolean("on_duty")) },
                o.text("code"), o.text("code_for"), o.optBoolean("waiters_allowed"), o.optInt("waiter_limit", 0), o.optInt("limit", 10))
        }

        fun roleName(role: String): String = when (role) { "orders" -> "Orders"; "stock" -> "Stock"; "manager" -> "Manager"; "waiter" -> "Waiter"; else -> role }
        fun roleLine(role: String): String = when (role) {
            "orders" -> "Sees today's orders, starts preparing them and marks them ready"
            "stock" -> "Product stock and in-stock / out-of-stock"
            "manager" -> "Orders, stock, tables and today's sales"
            "waiter" -> "Tables: calls, guest checks, food that is ready. The phone rings when a guest needs something"
            else -> ""
        }
    }
}

data class StaffOrderItem(val name: String, val size: String?, val quantity: Double, val note: String?)
data class StaffOrder(
    val id: String, val number: String, val status: String, val channel: String, val pickup: Boolean, val createdAt: String,
    val total: Double, val payment: String?, val note: String?, val items: List<StaffOrderItem>, val table: String? = null,
    /** Nobody saw this guest at the table yet: do not cook. */
    val mustCheck: Boolean = false
) {
    /** "Table 5", "Pickup" or "Delivery" */
    val where: String get() = table ?: if (pickup) "Pickup" else "Delivery"

    /** The one step a staff member may take now, or null. */
    val nextStep: String? get() = when (status) { "confirmed" -> "preparing"; "preparing" -> "ready"; else -> null }

    companion object {
        fun listFrom(raw: String): List<StaffOrder> = JSONArray(raw).objs().map { o ->
            StaffOrder(o.optString("id"), o.optString("order_number"), o.optString("status"), o.optString("channel", "app"), o.optString("fulfilment") == "pickup",
                o.optString("created_at"), o.optDouble("total", 0.0), o.text("payment_method"), o.text("note"),
                o.optJSONArray("items").objs().map { StaffOrderItem(it.optString("name"), it.text("size"), it.optDouble("quantity", 1.0), it.text("note")) }, o.text("table"),
                o.optString("status") == "pending" && o.text("check") == "waiting")
        }
    }
}

data class StaffProduct(val id: String, val name: String, val unit: String?, val available: Boolean, val stock: Double?, val category: String?) {
    companion object {
        fun listFrom(raw: String): List<StaffProduct> = JSONArray(raw).objs().map { o ->
            StaffProduct(o.optString("id"), o.optString("name"), o.text("unit"), o.optBoolean("available"), if (o.isNull("stock")) null else o.optDouble("stock"), o.text("category"))
        }
    }
}
