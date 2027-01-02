@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package com.example.ui.website

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.WebsiteCoupon
import com.example.util.WebsiteMath

/** Each callback reports an error message, or null when it worked. */
data class WebsiteOfferActions(
    val onLoad: () -> Unit,
    val onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit,
    val onDelete: (String, (String?) -> Unit) -> Unit,
    /** any website function by name, for the Marketing and Reviews tabs */
    val rpc: WebsiteRpc = { _, _, done -> done(null, "Please update the app.") }
)

private val Muted = Color(0xFF66736A)
private val Line = Color(0xFFECE5D5)

/** The vendor's own coupons for the website: they are paid by the vendor and work only on this website. */
@Composable
fun WebsiteOffersTab(coupons: List<WebsiteCoupon>?, actions: WebsiteOfferActions) {
    LaunchedEffect(Unit) { actions.onLoad() }
    var adding by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var toDelete by remember { mutableStateOf<WebsiteCoupon?>(null) }
    if (coupons == null) { Box(Modifier.fillMaxSize()) { CircularProgressIndicator(Modifier.align(Alignment.Center)) }; return }

    fun run(call: ((String?) -> Unit) -> Unit, then: () -> Unit = {}) {
        busy = true; message = null
        call { err -> busy = false; message = err; if (err == null) then() }
    }

    toDelete?.let { c ->
        AlertDialog(onDismissRequest = { toDelete = null }, title = { Text("Remove ${c.code}?") },
            text = { Text(if (c.used > 0) "This coupon stops working. Older orders do not change." else "This coupon will be removed.") },
            confirmButton = { TextButton(onClick = { toDelete = null; run({ done -> actions.onDelete(c.id, done) }) }) { Text("Remove") } },
            dismissButton = { TextButton(onClick = { toDelete = null }) { Text("No") } })
    }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Text("Coupons work only on your website. You pay for the discount; the fee is charged only on the amount after the discount.", fontSize = 13.sp, color = Muted)
        }
        if (adding) item {
            CouponForm(busy, onCancel = { adding = false; message = null }) { values -> run({ done -> actions.onSave(values, done) }) { adding = false } }
        } else item {
            Button(enabled = !busy, modifier = Modifier.fillMaxWidth(), onClick = { adding = true; message = null }) { Text("+ New coupon") }
        }
        message?.let { item { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 14.sp) } }
        if (coupons.isEmpty() && !adding) item { Text("No coupons yet. A discount on the first order brings new customers.", color = Muted) }
        items(coupons, key = { it.id }) { c ->
            Surface(shape = RoundedCornerShape(16.dp), color = Color.White, border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(c.code, fontWeight = FontWeight.ExtraBold, fontSize = 17.sp, color = if (c.isActive && !c.ended) Color.Unspecified else Muted)
                            Text(c.summary, fontSize = 14.sp)
                        }
                        Switch(checked = c.isActive && !c.ended, enabled = !busy && !c.ended, onCheckedChange = { on -> run({ done -> actions.onSave(mapOf("id" to c.id, "is_active" to on), done) }) })
                    }
                    Text(listOfNotNull(if (c.ended) "Ended" else c.endsOn?.let { "until ${WebsiteMath.niceDate(it)}" }, "used ${c.used} times",
                        if (c.given > 0) "${WebsiteMath.rupees(c.given)} discount given" else null, if (!c.showOnSite) "not shown on the website" else null).joinToString(" • "), fontSize = 12.sp, color = Muted)
                    TextButton(enabled = !busy, onClick = { toDelete = c }, contentPadding = PaddingValues(0.dp)) { Text("Remove", color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
                }
            }
        }
    }
}

@Composable
private fun CouponForm(busy: Boolean, onCancel: () -> Unit, onSave: (Map<String, Any?>) -> Unit) {
    var code by remember { mutableStateOf("") }
    var percent by remember { mutableStateOf(true) }
    var value by remember { mutableStateOf("") }
    var max by remember { mutableStateOf("") }
    var minOrder by remember { mutableStateOf("") }
    var firstOnly by remember { mutableStateOf(false) }
    var once by remember { mutableStateOf(true) }
    var show by remember { mutableStateOf(true) }
    var limit by remember { mutableStateOf("") }
    var days by remember { mutableIntStateOf(0) }
    val problem = WebsiteCoupon.problem(code, percent, value.toDoubleOrNull())

    @Composable
    fun Num(v: String, label: String, prefix: String? = null, suffix: String? = null, digits: Int = 5, modifier: Modifier = Modifier.fillMaxWidth(), set: (String) -> Unit) =
        OutlinedTextField(value = v, onValueChange = { set(it.filter(Char::isDigit).take(digits)) }, singleLine = true, label = { Text(label) },
            prefix = prefix?.let { { Text(it) } }, suffix = suffix?.let { { Text(it) } },
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = modifier)

    Surface(shape = RoundedCornerShape(16.dp), color = Color.White, border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("New coupon", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            OutlinedTextField(value = code, onValueChange = { code = WebsiteCoupon.cleanCode(it) }, singleLine = true, label = { Text("Code, for example SAVE10") }, modifier = Modifier.fillMaxWidth())
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(selected = percent, onClick = { percent = true }, label = { Text("% off") })
                FilterChip(selected = !percent, onClick = { percent = false }, label = { Text("₹ off") })
            }
            if (percent) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Num(value, "How many %", suffix = "%", digits = 2, modifier = Modifier.weight(1f)) { value = it }
                Num(max, "At most", prefix = "₹", digits = 4, modifier = Modifier.weight(1f)) { max = it }
            } else Num(value, "How many rupees", prefix = "₹", digits = 4) { value = it }
            Num(minOrder, "Minimum order value", prefix = "₹") { minOrder = it }
            Num(limit, "For how many orders (empty = no limit)") { limit = it }
            Text("Until when", fontSize = 13.sp, color = Muted)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                listOf(0 to "Always", 7 to "7 days", 15 to "15 days", 30 to "30 days").forEach { (d, label) -> FilterChip(selected = days == d, onClick = { days = d }, label = { Text(label, fontSize = 12.sp) }) }
            }
            SwitchRow("Only on the first order", firstOnly) { firstOnly = it }
            SwitchRow("Once per customer", once) { once = it }
            SwitchRow("Show it to everyone on the website", show) { show = it }
            if (code.isNotEmpty() && value.isNotEmpty()) problem?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = onCancel, enabled = !busy, modifier = Modifier.weight(1f)) { Text("Cancel") }
                Button(enabled = !busy && problem == null, modifier = Modifier.weight(1f), onClick = {
                    onSave(mapOf("code" to code, "kind" to (if (percent) "percent" else "flat"), "value" to value.toDouble(),
                        "max_discount" to (if (percent) max.toDoubleOrNull() ?: 0.0 else 0.0), "min_order" to (minOrder.toDoubleOrNull() ?: 0.0),
                        "first_order_only" to firstOnly, "per_customer_limit" to (if (once) 1 else 0), "usage_limit" to (limit.toIntOrNull() ?: 0),
                        "show_on_site" to show, "ends_on" to (if (days > 0) WebsiteMath.dayFromToday(days) else "")))
                }) { Text(if (busy) "Please wait…" else "Create") }
            }
        }
    }
}

@Composable
internal fun SwitchRow(label: String, checked: Boolean, enabled: Boolean = true, onChange: (Boolean) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(label, modifier = Modifier.weight(1f))
        Switch(checked = checked, enabled = enabled, onCheckedChange = onChange)
    }
}
