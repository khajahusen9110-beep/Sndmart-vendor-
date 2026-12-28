package com.example.data.model

import org.json.JSONArray
import org.json.JSONObject

private fun JSONArray?.objs(): List<JSONObject> = this?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } } ?: emptyList()
private fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).takeIf { it.isNotBlank() }

data class BranchNumbers(val todayOrders: Int, val todaySales: Double, val weekOrders: Int, val weekSales: Double, val open: Int) {
    companion object {
        fun from(o: JSONObject?) = BranchNumbers(o?.optInt("today_orders") ?: 0, o?.optDouble("today_sales", 0.0) ?: 0.0,
            o?.optInt("week_orders") ?: 0, o?.optDouble("week_sales", 0.0) ?: 0.0, o?.optInt("open_orders") ?: 0)
    }
}

data class Branch(val vendorId: String, val name: String, val city: String?, val isOpen: Boolean, val website: String?, val numbers: BranchNumbers)

/** role main: this shop and its branches; role branch: the main shop it belongs to. [newCode] only right after a code is made. */
data class Branches(
    val role: String, val myName: String?, val allowed: Boolean, val planName: String, val mainName: String?, val codeValid: Boolean,
    val branches: List<Branch>, val main: BranchNumbers?, val newCode: String?
) {
    companion object {
        fun from(raw: String): Branches {
            val o = JSONObject(raw)
            return Branches(o.optString("role", "main"), o.text("my_name"), o.optBoolean("allowed"), o.text("plan_name") ?: "Enterprise", o.text("main_name"), o.optBoolean("code_valid"),
                o.optJSONArray("branches").objs().map { b ->
                    Branch(b.optString("vendor_id"), b.optString("name"), b.text("city"), b.optBoolean("is_open"), b.text("website"), BranchNumbers.from(b.optJSONObject("numbers")))
                },
                o.optJSONObject("main_numbers")?.let { BranchNumbers.from(it) }, o.text("code"))
        }
    }
}
