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
import com.example.data.model.NamedProduct
import com.example.data.model.SavedCarts
import com.example.data.model.WebsiteMarketing
import com.example.data.model.WebsiteReviews
import com.example.util.WebsiteMath

/** Calls a website function by name; the answer is the raw JSON, or an error message. */
typealias WebsiteRpc = (String, Map<String, Any?>, (String?, String?) -> Unit) -> Unit

private val Muted = Color(0xFF66736A)
private val Line = Color(0xFFECE5D5)
private val OkGreen = Color(0xFF177A48)

@Composable
private fun Box16(title: String, content: @Composable ColumnScope.() -> Unit) {
    Surface(shape = RoundedCornerShape(16.dp), color = Color.White, border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(title, fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            content()
        }
    }
}

@Composable
private fun NumField(v: String, label: String, prefix: String? = null, suffix: String? = null, decimals: Boolean = false, digits: Int = 5, modifier: Modifier = Modifier.fillMaxWidth(), set: (String) -> Unit) =
    OutlinedTextField(value = v, onValueChange = { t -> set(t.filter { it.isDigit() || (decimals && it == '.') }.take(digits)) }, singleLine = true, label = { Text(label) },
        prefix = prefix?.let { { Text(it) } }, suffix = suffix?.let { { Text(it) } },
        keyboardOptions = KeyboardOptions(keyboardType = if (decimals) KeyboardType.Decimal else KeyboardType.Number), modifier = modifier)

/** Items to pick for an offer; none picked = every item. */
@Composable
private fun ProductPicker(products: List<NamedProduct>, picked: Set<String>, onChange: (Set<String>) -> Unit) {
    var open by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    TextButton(onClick = { open = true }, contentPadding = PaddingValues(0.dp)) {
        Text(if (picked.isEmpty()) "On which items: all items (change)" else "On which items: ${picked.size} (change)")
    }
    if (open) AlertDialog(onDismissRequest = { open = false }, title = { Text("Choose items") },
        text = {
            Column {
                OutlinedTextField(value = query, onValueChange = { query = it }, singleLine = true, label = { Text("Search") }, modifier = Modifier.fillMaxWidth())
                Text("If you choose nothing, the offer is for all items.", fontSize = 12.sp, color = Muted)
                LazyColumn(Modifier.heightIn(max = 360.dp)) {
                    items(products.filter { query.isBlank() || it.name.contains(query.trim(), ignoreCase = true) }, key = { it.id }) { p ->
                        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                            Checkbox(checked = p.id in picked, onCheckedChange = { on -> onChange(if (on) picked + p.id else picked - p.id) })
                            Text(p.name, fontSize = 14.sp)
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { open = false }) { Text("Done") } },
        dismissButton = { TextButton(onClick = { onChange(emptySet()) }) { Text("All items") } })
}

/** Flash sales, buy-X-get-Y offers, loyalty points, referral codes and left carts, for the vendor's own website. */
@Composable
fun WebsiteMarketingTab(rpc: WebsiteRpc, onOpenPlan: () -> Unit) {
    var data by remember { mutableStateOf<WebsiteMarketing?>(null) }
    var carts by remember { mutableStateOf<SavedCarts?>(null) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var addingSale by remember { mutableStateOf(false) }
    var addingBundle by remember { mutableStateOf(false) }

    fun call(name: String, body: Map<String, Any?> = emptyMap(), then: () -> Unit = {}) {
        busy = true; message = null
        rpc(name, body) { raw, err ->
            busy = false
            if (err != null) message = err
            else raw?.let { r -> runCatching { WebsiteMarketing.parse(r) }.onSuccess { data = it; then() }.onFailure { message = "The answer could not be read. Please update the app." } }
        }
    }
    LaunchedEffect(Unit) { call("vendor_get_marketing") }
    LaunchedEffect(data?.can("saved_carts")) {
        if (data?.can("saved_carts") == true) rpc("vendor_list_saved_carts", emptyMap()) { raw, _ -> raw?.let { r -> runCatching { SavedCarts.parse(r) }.onSuccess { carts = it } } }
    }
    val d = data
    if (d == null) {
        Box(Modifier.fillMaxSize()) {
            if (message != null) Text(message!!, color = MaterialTheme.colorScheme.error, modifier = Modifier.align(Alignment.Center).padding(24.dp))
            else CircularProgressIndicator(Modifier.align(Alignment.Center))
        }
        return
    }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (!d.can("flash_sale")) item {
            Surface(shape = RoundedCornerShape(16.dp), color = Color(0xFFFFF5EA), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text("All of this is in the ${d.needsPlan} plan", fontWeight = FontWeight.ExtraBold)
                    Text("Flash sales, buy X get Y, loyalty points, referrals and carts left behind start with the ${d.needsPlan} plan. Coupons also work on the Free plan (Offers tab).", fontSize = 13.sp)
                    Button(onClick = onOpenPlan) { Text("See plans") }
                }
            }
        }
        message?.let { item { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 14.sp) } }
        item { WebsiteNotifyCard(rpc, onOpenPlan) }
        item { WebsiteWhatsappCard(rpc, onOpenPlan) }

        // ---------------- report
        if (d.can("marketing_analytics") && d.discountOrders30d > 0) item {
            Box16("Discounts in the last 30 days") {
                Text("Discounts were given on ${d.discountOrders30d} delivered orders.", fontSize = 14.sp)
                listOf("Sales and offers" to d.offerDiscount30d, "Coupons" to d.couponDiscount30d, "Referral" to d.referralDiscount30d, "Points" to d.pointsDiscount30d)
                    .filter { it.second > 0 }.forEach { (k, v) -> Text("$k: ${WebsiteMath.rupees(v)}", fontSize = 14.sp) }
            }
        }

        // ---------------- flash sales
        item {
            Box16("Flash sale") {
                Text("A % discount on chosen items for some hours or days. The website shows it with a timer.", fontSize = 13.sp, color = Muted)
                if (addingSale) FlashSaleForm(d.products, busy, onCancel = { addingSale = false }) { body -> call("vendor_save_flash_sale", mapOf("p" to body)) { addingSale = false } }
                else Button(enabled = !busy && d.can("flash_sale"), onClick = { addingSale = true }) { Text("+ New sale") }
                d.flashSales.forEach { f ->
                    HorizontalDivider(color = Line)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("${f.title}: ${WebsiteMath.percent(f.percent)} off", fontWeight = FontWeight.Bold)
                            Text(listOf(d.productNames(f.productIds), when { f.ended -> "ended"; f.live -> "running"; !f.isActive -> "off"; else -> "starts later" }).joinToString(" • "), fontSize = 12.sp, color = Muted)
                        }
                        if (!f.ended) Switch(checked = f.isActive, enabled = !busy, onCheckedChange = { on -> call("vendor_save_flash_sale", mapOf("p" to mapOf("id" to f.id, "is_active" to on))) })
                        TextButton(enabled = !busy, onClick = { call("vendor_delete_offer", mapOf("p_kind" to "flash", "p_id" to f.id)) }) { Text("Remove", color = MaterialTheme.colorScheme.error) }
                    }
                }
            }
        }

        // ---------------- buy X get Y
        item {
            Box16("Buy X get Y") {
                Text("For example buy 2, get 1 free. The customer gets the cheapest one free. A sale and this offer never add up on one item: the bigger one counts.", fontSize = 13.sp, color = Muted)
                if (addingBundle) BundleForm(d.products, busy, onCancel = { addingBundle = false }) { body -> call("vendor_save_bundle_offer", mapOf("p" to body)) { addingBundle = false } }
                else Button(enabled = !busy && d.can("bundle_offers"), onClick = { addingBundle = true }) { Text("+ New offer") }
                d.bundles.forEach { b ->
                    HorizontalDivider(color = Line)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(b.title, fontWeight = FontWeight.Bold)
                            Text(listOfNotNull(d.productNames(b.productIds), if (b.ended) "ended" else b.endsAt?.let { "until ${WebsiteMath.niceDate(it.take(10))}" }).joinToString(" • "), fontSize = 12.sp, color = Muted)
                        }
                        if (!b.ended) Switch(checked = b.isActive, enabled = !busy, onCheckedChange = { on -> call("vendor_save_bundle_offer", mapOf("p" to mapOf("id" to b.id, "is_active" to on))) })
                        TextButton(enabled = !busy, onClick = { call("vendor_delete_offer", mapOf("p_kind" to "bundle", "p_id" to b.id)) }) { Text("Remove", color = MaterialTheme.colorScheme.error) }
                    }
                }
            }
        }

        // ---------------- points and referral
        item { PointsAndReferral(d, busy) { body -> call("vendor_save_marketing_settings", mapOf("p" to body)) { message = null } } }

        // ---------------- left carts
        if (d.can("saved_carts")) item {
            Box16("Carts left behind (14 days)") {
                val c = carts
                if (c == null) Text("…", color = Muted)
                else if (c.count == 0) Text("No customer has left a cart behind.", fontSize = 14.sp, color = Muted)
                else {
                    Text("${c.count} customers left items worth ${WebsiteMath.rupees(c.value)} in the cart.", fontSize = 14.sp)
                    if (c.topItems.isNotEmpty()) Text("Left most often: " + c.topItems.take(5).joinToString(", ") { "${it.first} (${it.second})" }, fontSize = 13.sp)
                    Text("A flash sale or coupon on these brings customers back. Customer numbers are not shown here.", fontSize = 12.sp, color = Muted)
                    c.carts.take(10).forEach { x -> Text("${x.name}: ${x.items} item, ${WebsiteMath.rupees(x.value)} • ${x.on ?: ""}", fontSize = 13.sp) }
                }
            }
        }
    }
}

@Composable
private fun FlashSaleForm(products: List<NamedProduct>, busy: Boolean, onCancel: () -> Unit, onSave: (Map<String, Any?>) -> Unit) {
    var title by remember { mutableStateOf("Flash sale") }
    var percent by remember { mutableStateOf("10") }
    var hours by remember { mutableIntStateOf(24) }
    var picked by remember { mutableStateOf(emptySet<String>()) }
    val problem = WebsiteMarketing.flashProblem(title, percent.toDoubleOrNull(), hours)
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        OutlinedTextField(value = title, onValueChange = { title = it.take(40) }, singleLine = true, label = { Text("Name, for example Weekend sale") }, modifier = Modifier.fillMaxWidth())
        NumField(percent, "How much discount", suffix = "%", digits = 2) { percent = it }
        Text("For how long", fontSize = 13.sp, color = Muted)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf(3 to "3 hours", 6 to "6 hours", 24 to "1 day", 72 to "3 days", 168 to "7 days").forEach { (h, l) -> FilterChip(selected = hours == h, onClick = { hours = h }, label = { Text(l, fontSize = 12.sp) }) }
        }
        ProductPicker(products, picked) { picked = it }
        problem?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = onCancel, enabled = !busy, modifier = Modifier.weight(1f)) { Text("Cancel") }
            Button(enabled = !busy && problem == null, modifier = Modifier.weight(1f), onClick = {
                onSave(mapOf("title" to title.trim(), "percent" to percent.toDouble(), "hours" to hours, "product_ids" to picked.toList()))
            }) { Text(if (busy) "Please wait…" else "Start the sale") }
        }
    }
}

@Composable
private fun BundleForm(products: List<NamedProduct>, busy: Boolean, onCancel: () -> Unit, onSave: (Map<String, Any?>) -> Unit) {
    var buy by remember { mutableStateOf("2") }
    var get by remember { mutableStateOf("1") }
    var days by remember { mutableIntStateOf(0) }
    var picked by remember { mutableStateOf(emptySet<String>()) }
    val problem = WebsiteMarketing.bundleProblem(buy.toIntOrNull(), get.toIntOrNull())
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            NumField(buy, "Buy", digits = 2, modifier = Modifier.weight(1f)) { buy = it }
            NumField(get, "Free", digits = 2, modifier = Modifier.weight(1f)) { get = it }
        }
        Text("Until when", fontSize = 13.sp, color = Muted)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf(0 to "Always", 7 to "7 days", 30 to "30 days").forEach { (x, l) -> FilterChip(selected = days == x, onClick = { days = x }, label = { Text(l, fontSize = 12.sp) }) }
        }
        ProductPicker(products, picked) { picked = it }
        problem?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = onCancel, enabled = !busy, modifier = Modifier.weight(1f)) { Text("Cancel") }
            Button(enabled = !busy && problem == null, modifier = Modifier.weight(1f), onClick = {
                onSave(mapOf("buy" to buy.toInt(), "get" to get.toInt(), "product_ids" to picked.toList(), "ends_on" to (if (days > 0) WebsiteMath.dayFromToday(days) else "")))
            }) { Text(if (busy) "Please wait…" else "Start the offer") }
        }
    }
}

@Composable
private fun PointsAndReferral(d: WebsiteMarketing, busy: Boolean, onSave: (Map<String, Any?>) -> Unit) {
    val s = d.settings
    var loyalty by remember(s) { mutableStateOf(s.loyaltyEnabled) }
    var earn by remember(s) { mutableStateOf(WebsiteMath.plain(s.earnPer100)) }
    var value by remember(s) { mutableStateOf(WebsiteMath.plain(s.pointValue)) }
    var maxPct by remember(s) { mutableStateOf(s.maxRedeemPercent.toString()) }
    var minPts by remember(s) { mutableStateOf(s.minRedeemPoints.toString()) }
    var referral by remember(s) { mutableStateOf(s.referralEnabled) }
    var refOff by remember(s) { mutableStateOf(WebsiteMath.plain(s.referralDiscount)) }
    var refMin by remember(s) { mutableStateOf(WebsiteMath.plain(s.referralMinOrder)) }
    var refPts by remember(s) { mutableStateOf(s.referralRewardPoints.toString()) }
    val problem = if (loyalty) WebsiteMarketing.pointsProblem(earn.toDoubleOrNull(), value.toDoubleOrNull(), maxPct.toIntOrNull(), minPts.toIntOrNull()) else null
    val refProblem = if (referral && (refOff.toDoubleOrNull() ?: 0.0) !in 1.0..1000.0) "The discount for a new customer can be Rs 1 to Rs 1000." else null
    Box16("Loyalty points and referrals") {
        SwitchRow("Loyalty points", loyalty, enabled = !busy && (d.can("loyalty") || s.loyaltyEnabled)) { loyalty = it }
        if (loyalty) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                NumField(earn, "Points per Rs 100", decimals = true, digits = 4, modifier = Modifier.weight(1f)) { earn = it }
                NumField(value, "1 point =", prefix = "₹", decimals = true, digits = 4, modifier = Modifier.weight(1f)) { value = it }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                NumField(maxPct, "Max. share of an order", suffix = "%", digits = 2, modifier = Modifier.weight(1f)) { maxPct = it }
                NumField(minPts, "Minimum points", digits = 4, modifier = Modifier.weight(1f)) { minPts = it }
            }
            val e = earn.toDoubleOrNull(); val v = value.toDoubleOrNull()
            if (e != null && v != null) Text("Customers get about ${WebsiteMath.percent(WebsiteMarketing.cashbackPercent(e, v))} back on every order (after delivery). You pay for this discount.", fontSize = 12.sp, color = Muted)
            if (d.members > 0) Text("${d.members} customers have ${d.pointsOut} points now.", fontSize = 12.sp, color = Muted)
        }
        HorizontalDivider(color = Line)
        SwitchRow("Referral (a customer brings a friend)", referral, enabled = !busy && (d.can("referral") || s.referralEnabled)) { referral = it }
        if (referral) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                NumField(refOff, "Discount for the new customer", prefix = "₹", digits = 4, modifier = Modifier.weight(1f)) { refOff = it }
                NumField(refPts, "Points for the customer who referred", digits = 4, modifier = Modifier.weight(1f)) { refPts = it }
            }
            NumField(refMin, "Minimum order", prefix = "₹") { refMin = it }
            Text("Every customer gets a code of their own after the first delivered order. A code works only on a new customer's first order.", fontSize = 12.sp, color = Muted)
            if (d.referred > 0) Text("${d.referred} new customers came through referrals.", fontSize = 12.sp, color = OkGreen)
        }
        (problem ?: refProblem)?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
        Button(enabled = !busy && problem == null && refProblem == null, modifier = Modifier.fillMaxWidth(), onClick = {
            onSave(buildMap {
                put("loyalty_enabled", loyalty); put("referral_enabled", referral)
                if (loyalty) { put("earn_per_100", earn.toDouble()); put("point_value", value.toDouble()); put("max_redeem_percent", maxPct.toInt()); put("min_redeem_points", minPts.toInt()) }
                if (referral) { put("referral_discount", refOff.toDouble()); put("referral_min_order", refMin.toDoubleOrNull() ?: 0.0); put("referral_reward_points", refPts.toIntOrNull() ?: 0) }
            })
        }) { Text(if (busy) "Please wait…" else "Save") }
    }
}

/** Customers' stars and words about the website's items, with the vendor's reply. */
@Composable
fun WebsiteReviewsTab(rpc: WebsiteRpc) {
    var data by remember { mutableStateOf<WebsiteReviews?>(null) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var replying by remember { mutableStateOf<String?>(null) }
    var reply by remember { mutableStateOf("") }
    fun call(name: String, body: Map<String, Any?>) {
        busy = true; message = null
        rpc(name, body) { raw, err ->
            busy = false
            if (err != null) message = err else raw?.let { r -> runCatching { WebsiteReviews.parse(r) }.onSuccess { data = it; replying = null } }
        }
    }
    LaunchedEffect(Unit) { call("vendor_list_website_reviews", emptyMap()) }
    val d = data ?: run { Box(Modifier.fillMaxSize()) { CircularProgressIndicator(Modifier.align(Alignment.Center)) }; return }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        item {
            if (d.count == 0) Text("No reviews yet. Customers can give stars on the website after delivery.", color = Muted)
            else Column {
                Text("★ ${WebsiteMath.plain(d.average)}  (${d.count} review)", fontWeight = FontWeight.ExtraBold, fontSize = 20.sp)
                d.stars.forEachIndexed { i, n -> Text("${5 - i} ★  $n", fontSize = 13.sp, color = Muted) }
            }
        }
        message?.let { item { Text(it, color = MaterialTheme.colorScheme.error) } }
        items(d.reviews, key = { it.id }) { r ->
            Surface(shape = RoundedCornerShape(14.dp), color = Color.White, border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("${"★".repeat(r.rating)}  ${r.name}", fontWeight = FontWeight.Bold)
                    Text(listOfNotNull(r.product ?: "Shop", r.orderNo?.let { "#$it" }, r.on?.let { WebsiteMath.niceDate(it) }, if (r.hidden) "hidden" else null).joinToString(" • "), fontSize = 12.sp, color = Muted)
                    r.comment?.let { Text(it, fontSize = 14.sp) }
                    if (replying == r.id) {
                        OutlinedTextField(value = reply, onValueChange = { reply = it.take(500) }, label = { Text("Your reply") }, modifier = Modifier.fillMaxWidth())
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedButton(enabled = !busy, onClick = { replying = null }) { Text("Cancel") }
                            Button(enabled = !busy, onClick = { call("vendor_reply_website_review", mapOf("p_id" to r.id, "p_reply" to reply)) }) { Text("Send") }
                        }
                    } else {
                        r.reply?.let { Text("Your reply: $it", fontSize = 13.sp, color = Muted) }
                        TextButton(enabled = !busy, contentPadding = PaddingValues(0.dp), onClick = { replying = r.id; reply = r.reply ?: "" }) { Text(if (r.reply == null) "Reply" else "Change the reply") }
                    }
                }
            }
        }
    }
}
