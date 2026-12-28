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
    val rpc: WebsiteRpc = { _, _, done -> done(null, "App update karein.") }
)

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)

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
        AlertDialog(onDismissRequest = { toDelete = null }, title = { Text("${c.code} hatayein?") },
            text = { Text(if (c.used > 0) "Ye coupon band ho jayega. Purane orders ka hisaab waisa hi rahega." else "Ye coupon hat jayega.") },
            confirmButton = { TextButton(onClick = { toDelete = null; run({ done -> actions.onDelete(c.id, done) }) }) { Text("Hatayein") } },
            dismissButton = { TextButton(onClick = { toDelete = null }) { Text("Nahi") } })
    }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Text("Coupon sirf aapki website par chalte hain. Discount aapki taraf se jata hai; commission sirf discount ke baad ki rakam par lagta hai.", fontSize = 13.sp, color = Muted)
        }
        if (adding) item {
            CouponForm(busy, onCancel = { adding = false; message = null }) { values -> run({ done -> actions.onSave(values, done) }) { adding = false } }
        } else item {
            Button(enabled = !busy, modifier = Modifier.fillMaxWidth(), onClick = { adding = true; message = null }) { Text("+ Naya coupon") }
        }
        message?.let { item { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 14.sp) } }
        if (coupons.isEmpty() && !adding) item { Text("Abhi koi coupon nahi. Pehle order par chhoot dene se naye customer aate hain.", color = Muted) }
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
                    Text(listOfNotNull(if (c.ended) "Khatam" else c.endsOn?.let { "${WebsiteMath.niceDate(it)} tak" }, "${c.used} baar use hua",
                        if (c.given > 0) "${WebsiteMath.rupees(c.given)} chhoot di" else null, if (!c.showOnSite) "website par nahi dikhta" else null).joinToString(" • "), fontSize = 12.sp, color = Muted)
                    TextButton(enabled = !busy, onClick = { toDelete = c }, contentPadding = PaddingValues(0.dp)) { Text("Hatayein", color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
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
            Text("Naya coupon", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            OutlinedTextField(value = code, onValueChange = { code = WebsiteCoupon.cleanCode(it) }, singleLine = true, label = { Text("Code, jaise SAVE10") }, modifier = Modifier.fillMaxWidth())
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(selected = percent, onClick = { percent = true }, label = { Text("% chhoot") })
                FilterChip(selected = !percent, onClick = { percent = false }, label = { Text("₹ chhoot") })
            }
            if (percent) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Num(value, "Kitna %", suffix = "%", digits = 2, modifier = Modifier.weight(1f)) { value = it }
                Num(max, "Zyada se zyada", prefix = "₹", digits = 4, modifier = Modifier.weight(1f)) { max = it }
            } else Num(value, "Kitne rupaye", prefix = "₹", digits = 4) { value = it }
            Num(minOrder, "Kam se kam itne ka order", prefix = "₹") { minOrder = it }
            Num(limit, "Kitne order tak (khali = koi limit nahi)") { limit = it }
            Text("Kab tak", fontSize = 13.sp, color = Muted)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                listOf(0 to "Hamesha", 7 to "7 din", 15 to "15 din", 30 to "30 din").forEach { (d, label) -> FilterChip(selected = days == d, onClick = { days = d }, label = { Text(label, fontSize = 12.sp) }) }
            }
            SwitchRow("Sirf pehle order par", firstOnly) { firstOnly = it }
            SwitchRow("Ek customer ek hi baar", once) { once = it }
            SwitchRow("Website par sabko dikhayein", show) { show = it }
            if (code.isNotEmpty() && value.isNotEmpty()) problem?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = onCancel, enabled = !busy, modifier = Modifier.weight(1f)) { Text("Cancel") }
                Button(enabled = !busy && problem == null, modifier = Modifier.weight(1f), onClick = {
                    onSave(mapOf("code" to code, "kind" to (if (percent) "percent" else "flat"), "value" to value.toDouble(),
                        "max_discount" to (if (percent) max.toDoubleOrNull() ?: 0.0 else 0.0), "min_order" to (minOrder.toDoubleOrNull() ?: 0.0),
                        "first_order_only" to firstOnly, "per_customer_limit" to (if (once) 1 else 0), "usage_limit" to (limit.toIntOrNull() ?: 0),
                        "show_on_site" to show, "ends_on" to (if (days > 0) WebsiteMath.dayFromToday(days) else "")))
                }) { Text(if (busy) "Ruko…" else "Banayein") }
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
