@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package com.example.ui.website

import android.content.Intent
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.Bill
import com.example.data.model.Csv
import com.example.data.model.LowStockItem
import com.example.data.model.ReturnRequest
import com.example.data.model.SalesReport
import com.example.data.model.TaxProfile
import com.example.util.WebsiteMath

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val OkGreen = Color(0xFF16A34A)

@Composable
private fun Card16(title: String, content: @Composable ColumnScope.() -> Unit) {
    Surface(shape = RoundedCornerShape(16.dp), color = Color.White, border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(title, fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            content()
        }
    }
}

@Composable
private fun Row2(label: String, value: String, bold: Boolean = false) {
    Row(Modifier.fillMaxWidth()) {
        Text(label, fontSize = 14.sp, modifier = Modifier.weight(1f))
        Text(value, fontSize = 14.sp, fontWeight = if (bold) FontWeight.ExtraBold else FontWeight.Normal)
    }
}

/** Opens the phone's share sheet with text (a CSV file, a bill). */
private fun share(context: android.content.Context, title: String, text: String, csv: Boolean) {
    val send = Intent(Intent.ACTION_SEND).apply {
        type = if (csv) "text/csv" else "text/plain"
        putExtra(Intent.EXTRA_SUBJECT, title)
        putExtra(Intent.EXTRA_TEXT, text)
    }
    context.startActivity(Intent.createChooser(send, title))
}

/** Sales of a period (app and website), profit with the vendor's cost prices, low stock, and export. */
@Composable
fun WebsiteReportsTab(rpc: WebsiteRpc, onOpenPlan: () -> Unit) {
    val context = LocalContext.current
    var days by remember { mutableIntStateOf(7) }
    var channel by remember { mutableStateOf("all") }
    var report by remember { mutableStateOf<SalesReport?>(null) }
    var low by remember { mutableStateOf<List<LowStockItem>?>(null) }
    var message by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    LaunchedEffect(days, channel) {
        report = null; message = null
        rpc("vendor_sales_report", mapOf("p_from" to WebsiteMath.dayFromToday(-(days - 1)), "p_to" to WebsiteMath.dayFromToday(0), "p_channel" to channel)) { raw, err ->
            if (err != null) message = err else raw?.let { r -> runCatching { SalesReport.parse(r) }.onSuccess { report = it } }
        }
    }
    LaunchedEffect(Unit) { rpc("vendor_low_stock", emptyMap()) { raw, _ -> raw?.let { r -> runCatching { LowStockItem.listFrom(r) }.onSuccess { low = it } } } }

    fun export(kind: String, title: String) {
        busy = true; message = null
        rpc("vendor_export", mapOf("p_kind" to kind, "p_from" to WebsiteMath.dayFromToday(-(days - 1)), "p_to" to WebsiteMath.dayFromToday(0))) { raw, err ->
            busy = false
            if (err != null) message = err
            else raw?.let { r -> val csv = Csv.fromRows(r, Csv.COLUMNS[kind].orEmpty()); if (csv.isBlank()) message = "Is samay mein kuch nahi mila." else share(context, title, csv, csv = true) }
        }
    }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                listOf(1 to "Aaj", 7 to "7 din", 30 to "30 din", 90 to "90 din").forEach { (d, l) -> FilterChip(selected = days == d, onClick = { days = d }, label = { Text(l) }) }
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                listOf("all" to "Sab orders", "website" to "Website", "app" to "Sndmart app").forEach { (c, l) -> FilterChip(selected = channel == c, onClick = { channel = c }, label = { Text(l, fontSize = 12.sp) }) }
            }
        }
        message?.let { item { Text(it, color = MaterialTheme.colorScheme.error) } }
        val r = report
        if (r == null && message == null) item { Box(Modifier.fillMaxWidth().padding(24.dp)) { CircularProgressIndicator(Modifier.align(Alignment.Center)) } }
        if (r != null) {
            item {
                Card16("Bikri") {
                    Row2("Delivered orders", "${r.orders}")
                    Row2("Items ki bikri", WebsiteMath.rupees(r.itemsSales))
                    if (r.discounts > 0) Row2("Chhoot", "− ${WebsiteMath.rupees(r.discounts)}")
                    if (r.commission > 0) Row2("Sndmart commission", "− ${WebsiteMath.rupees(r.commission)}")
                    if (r.deliveryFees > 0) Row2("Customer ki delivery fee", WebsiteMath.rupees(r.deliveryFees))
                    Row2("Aapki kamai", WebsiteMath.rupees(r.earning), bold = true)
                    Text("Ek order ka average ${WebsiteMath.rupees(r.averageOrder)} • UPI ${r.upi}, cash ${r.cash}" + (if (r.cancelled > 0) " • ${r.cancelled} cancel" else "") + (if (r.open > 0) " • ${r.open} abhi chal rahe" else ""), fontSize = 12.sp, color = Muted)
                }
            }
            item {
                Card16("Profit aur loss") {
                    val p = r.profit
                    if (p == null) {
                        Text("Har item ki apni keemat (cost) daal kar profit dekhein. Ye Pro plan mein hai.", fontSize = 13.sp)
                        OutlinedButton(onClick = onOpenPlan) { Text("Plan dekhein") }
                    } else {
                        Row2("Kamai", WebsiteMath.rupees(r.earning))
                        Row2("Saamaan ki keemat", "− ${WebsiteMath.rupees(p.cost)}")
                        if (p.ownDeliveryCharges > 0) Text("Website orders ki delivery par Sndmart ka charge: ${WebsiteMath.rupees(p.ownDeliveryCharges)} (wallet se kata).", fontSize = 12.sp, color = Muted)
                        Row2("Profit", WebsiteMath.rupees(p.grossProfit), bold = true)
                        if (p.itemsWithoutCost > 0) Text("${p.itemsWithoutCost} bike hue item ki keemat nahi daali hai; unka profit poora gina gaya. Bills tab mein keemat daalein.", fontSize = 12.sp, color = MaterialTheme.colorScheme.error)
                    }
                }
            }
            if (r.byDay.size > 1) item {
                Card16("Din ke hisaab se") {
                    val max = r.byDay.maxOf { it.sales }.coerceAtLeast(1.0)
                    r.byDay.takeLast(31).forEach { d ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(WebsiteMath.niceDate(d.day), fontSize = 12.sp, modifier = Modifier.width(72.dp))
                            Box(Modifier.weight(1f).height(10.dp)) {
                                Surface(color = Color(0xFF0EA5E9), shape = RoundedCornerShape(4.dp), modifier = Modifier.fillMaxHeight().fillMaxWidth((d.sales / max).toFloat().coerceIn(0.02f, 1f))) {}
                            }
                            Text(" ${WebsiteMath.rupees(d.sales)}", fontSize = 12.sp)
                        }
                    }
                }
            }
            if (r.topItems.isNotEmpty()) item {
                Card16("Sabse zyada bike") { r.topItems.forEach { t -> Row2("${t.name} × ${WebsiteMath.plain(t.qty)}", WebsiteMath.rupees(t.revenue)) } }
            }
        }
        low?.let { list ->
            item {
                Card16("Stock kam (shop)") {
                    if (list.isEmpty()) Text("Koi item kam nahi. Stock gine jaane wale item par alert aata hai jab stock alert ki ginti tak aa jaye.", fontSize = 13.sp, color = Muted)
                    else list.forEach { i -> Row2(i.name, "${WebsiteMath.plain(i.stock)} bache (alert ${WebsiteMath.plain(i.alertAt)})") }
                }
            }
        }
        item {
            Card16("Data download (Excel/CSV)") {
                Text("Chune hue din ke orders, aapke customers aur products ki file. Ye Pro plan mein hai.", fontSize = 13.sp, color = Muted)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(enabled = !busy, onClick = { export("orders", "Orders") }) { Text("Orders") }
                    OutlinedButton(enabled = !busy, onClick = { export("customers", "Customers") }) { Text("Customers") }
                    OutlinedButton(enabled = !busy, onClick = { export("products", "Products") }) { Text("Products") }
                }
            }
        }
    }
}

/** GST number and bill details, HSN, GST % and cost price per item, and the bills of delivered website orders. */
@Composable
fun WebsiteBillsTab(rpc: WebsiteRpc, onOpenPlan: () -> Unit) {
    val context = LocalContext.current
    var data by remember { mutableStateOf<TaxProfile?>(null) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    fun call(name: String, body: Map<String, Any?>) {
        busy = true; message = null
        rpc(name, body) { raw, err -> busy = false; if (err != null) message = err else raw?.let { r -> runCatching { TaxProfile.parse(r) }.onSuccess { data = it; message = "Saved" } } }
    }
    LaunchedEffect(Unit) { rpc("vendor_get_tax_profile", emptyMap()) { raw, err -> if (err != null) message = err else raw?.let { r -> runCatching { TaxProfile.parse(r) }.onSuccess { data = it } } } }
    val d = data ?: run { Box(Modifier.fillMaxSize()) { if (message != null) Text(message!!, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(24.dp)) else CircularProgressIndicator(Modifier.align(Alignment.Center)) }; return }

    var gstin by remember(d) { mutableStateOf(d.gstin ?: "") }
    var legal by remember(d) { mutableStateOf(d.legalName ?: "") }
    var address by remember(d) { mutableStateOf(d.billAddress ?: "") }
    var inclusive by remember(d) { mutableStateOf(d.pricesIncludeTax) }
    var rate by remember(d) { mutableStateOf(d.defaultGstRate) }
    var prefix by remember(d) { mutableStateOf(d.invoicePrefix) }
    val edits = remember(d) { mutableStateMapOf<String, Triple<String, Double?, String>>() }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Card16("Bill ki details") {
                Text("Har delivered website order ka bill apne aap banta hai, number ke saath. Customer use website par dekh sakta hai.", fontSize = 13.sp, color = Muted)
                OutlinedTextField(value = legal, onValueChange = { legal = it.take(120) }, label = { Text("Bill par naam (registered naam)") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = address, onValueChange = { address = it.take(300) }, label = { Text("Bill ka pata") }, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = prefix, onValueChange = { prefix = it.uppercase().filter { c -> c.isLetterOrDigit() }.take(6) }, label = { Text("Bill number ka shuru, jaise INV") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                HorizontalDivider(color = Line)
                if (!d.gstAllowed) {
                    Text("GST tax invoice (GSTIN, HSN, CGST/SGST) ${d.needsPlan} plan mein hai. Abhi bill bina GST ke banta hai.", fontSize = 13.sp)
                    OutlinedButton(onClick = onOpenPlan) { Text("Plan dekhein") }
                } else {
                    OutlinedTextField(value = gstin, onValueChange = { gstin = it.uppercase().filter { c -> c.isLetterOrDigit() }.take(15) }, label = { Text("GSTIN (khali = bina GST ka bill)") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    TaxProfile.gstinProblem(gstin)?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
                    SwitchRow("Website ke daam mein GST shamil hai", inclusive) { inclusive = it }
                    Text("Baaki items aur delivery par GST", fontSize = 13.sp, color = Muted)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) { d.rates.forEach { x -> FilterChip(selected = rate == x, onClick = { rate = x }, label = { Text("${WebsiteMath.plain(x)}%") }) } }
                }
                Button(enabled = !busy && TaxProfile.gstinProblem(gstin) == null, modifier = Modifier.fillMaxWidth(), onClick = {
                    call("vendor_save_tax_profile", mapOf("p" to buildMap {
                        put("legal_name", legal); put("bill_address", address); put("invoice_prefix", prefix)
                        if (d.gstAllowed) { put("gstin", gstin); put("prices_include_tax", inclusive); put("default_gst_rate", rate) }
                    }))
                }) { Text(if (busy) "Ruko…" else "Save karein") }
            }
        }
        message?.let { m -> item { Text(m, color = if (m == "Saved") OkGreen else MaterialTheme.colorScheme.error, fontSize = 14.sp) } }
        item {
            Card16("Item ki keemat${if (d.gstAllowed) ", HSN aur GST" else ""}") {
                Text("Cost price se Reports tab mein profit dikhta hai.", fontSize = 13.sp, color = Muted)
                d.products.take(200).forEach { p ->
                    val e = edits[p.id] ?: Triple(p.hsn ?: "", p.gstRate, p.costPrice?.let { WebsiteMath.plain(it) } ?: "")
                    HorizontalDivider(color = Line)
                    Text("${p.name} • ${WebsiteMath.rupees(p.price)}", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        OutlinedTextField(value = e.third, onValueChange = { v -> edits[p.id] = e.copy(third = v.filter { it.isDigit() || it == '.' }.take(8)) }, label = { Text("Cost ₹") }, singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), modifier = Modifier.weight(1f))
                        if (d.gstAllowed) {
                            OutlinedTextField(value = e.first, onValueChange = { v -> edits[p.id] = e.copy(first = v.filter(Char::isDigit).take(8)) }, label = { Text("HSN") }, singleLine = true,
                                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.weight(1f))
                            var open by remember { mutableStateOf(false) }
                            Box {
                                OutlinedButton(onClick = { open = true }) { Text(e.second?.let { "${WebsiteMath.plain(it)}%" } ?: "GST") }
                                DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                                    DropdownMenuItem(text = { Text("Default") }, onClick = { edits[p.id] = e.copy(second = null); open = false })
                                    d.rates.forEach { x -> DropdownMenuItem(text = { Text("${WebsiteMath.plain(x)}%") }, onClick = { edits[p.id] = e.copy(second = x); open = false }) }
                                }
                            }
                        }
                    }
                    TaxProfile.hsnProblem(e.first)?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 12.sp) }
                }
                Button(enabled = !busy && edits.isNotEmpty() && edits.values.all { TaxProfile.hsnProblem(it.first) == null }, modifier = Modifier.fillMaxWidth(), onClick = {
                    call("vendor_save_tax_profile", mapOf("p" to mapOf("products" to edits.map { (id, e) -> mapOf("id" to id, "hsn" to e.first, "gst_rate" to e.second?.toString().orEmpty(), "cost_price" to e.third) })))
                }) { Text("Items save karein (${edits.size})") }
            }
        }
        if (d.bills.isNotEmpty()) {
            item { Text("Bills", fontWeight = FontWeight.Bold) }
            items(d.bills, key = { it.orderId }) { b ->
                Row(Modifier.fillMaxWidth().padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(b.invoiceNo, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                        Text(listOfNotNull(b.on?.let { WebsiteMath.niceDate(it) }, if (b.gst) "GST" else null, WebsiteMath.rupees(b.total)).joinToString(" • "), fontSize = 12.sp, color = Muted)
                    }
                    TextButton(enabled = !busy, onClick = {
                        rpc("vendor_get_bill", mapOf("p_order_id" to b.orderId)) { raw, err ->
                            if (err != null) message = err else raw?.let { r -> runCatching { Bill.parse(r) }.onSuccess { bill -> share(context, bill.invoiceNo, bill.asText(WebsiteMath::rupees), csv = false) } }
                        }
                    }) { Text("Share") }
                }
            }
        }
    }
}

/** Customers' return, refund and replacement requests for website orders. The vendor gives the money back itself and records how. */
@Composable
fun WebsiteReturnsTab(rpc: WebsiteRpc) {
    var list by remember { mutableStateOf<List<ReturnRequest>?>(null) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var acting by remember { mutableStateOf<Pair<ReturnRequest, String>?>(null) }
    fun call(name: String, body: Map<String, Any?>) {
        busy = true; message = null
        rpc(name, body) { raw, err -> busy = false; if (err != null) message = err else raw?.let { r -> runCatching { ReturnRequest.listFrom(r) }.onSuccess { list = it; acting = null } } }
    }
    LaunchedEffect(Unit) { call("vendor_list_returns", emptyMap()) }

    acting?.let { (r, action) ->
        var note by remember { mutableStateOf("") }
        var amount by remember { mutableStateOf(WebsiteMath.plain(r.orderTotal)) }
        var method by remember { mutableStateOf("upi") }
        AlertDialog(onDismissRequest = { acting = null },
            title = { Text(when (action) { "approve" -> "Request maanein"; "reject" -> "Request mana karein"; else -> "Refund ho gaya" }) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (action == "refunded") {
                        Text("Paisa aapko khud wapas dena hai (UPI ya cash). Yahan sirf likhte hain kaise diya.", fontSize = 13.sp, color = Muted)
                        OutlinedTextField(value = amount, onValueChange = { amount = it.filter { c -> c.isDigit() || c == '.' }.take(8) }, label = { Text("Kitna wapas diya (₹)") }, singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal))
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            listOf("upi" to "UPI", "cash" to "Cash", "replaced" to "Naya saamaan", "points" to "Points").forEach { (k, l) -> FilterChip(selected = method == k, onClick = { method = k }, label = { Text(l) }) }
                        }
                    }
                    OutlinedTextField(value = note, onValueChange = { note = it.take(300) }, label = { Text(if (action == "reject") "Customer ko wajah" else "Customer ko sandesh (optional)") })
                }
            },
            confirmButton = {
                TextButton(enabled = !busy, onClick = {
                    call("vendor_decide_return", mapOf("p_id" to r.id, "p_action" to action, "p_note" to note) + if (action == "refunded") mapOf("p_amount" to (amount.toDoubleOrNull() ?: 0.0), "p_method" to method) else emptyMap())
                }) { Text("Haan") }
            },
            dismissButton = { TextButton(onClick = { acting = null }) { Text("Nahi") } })
    }

    val l = list ?: run { Box(Modifier.fillMaxSize()) { CircularProgressIndicator(Modifier.align(Alignment.Center)) }; return }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        item { Text("Website ke customer delivery ke 48 ghante tak return, refund ya badalne ko keh sakte hain.", fontSize = 13.sp, color = Muted) }
        message?.let { item { Text(it, color = MaterialTheme.colorScheme.error) } }
        if (l.isEmpty()) item { Text("Koi request nahi.", color = Muted) }
        items(l, key = { it.id }) { r ->
            Surface(shape = RoundedCornerShape(14.dp), color = Color.White, border = BorderStroke(1.dp, if (r.status == "requested") Color(0xFFF59E0B) else Line), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("#${r.orderNumber ?: ""} • ${when (r.kind) { "return" -> "Return"; "refund" -> "Refund"; else -> "Badalna" }} • ${r.customer ?: ""}", fontWeight = FontWeight.Bold)
                    Text(r.reason, fontSize = 14.sp)
                    Text(listOfNotNull(r.on, "Order ${WebsiteMath.rupees(r.orderTotal)}", r.payment?.uppercase(), if (r.hasPhoto) "photo hai" else null).joinToString(" • "), fontSize = 12.sp, color = Muted)
                    Text(when (r.status) {
                        "requested" -> "Naya"; "approved" -> "Maan liya, refund baaki"; "rejected" -> "Mana kiya"
                        else -> "Refund: ${WebsiteMath.rupees(r.refundAmount ?: 0.0)} (${r.refundMethod})"
                    }, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = if (r.status == "refunded") OkGreen else Color.Unspecified)
                    r.vendorNote?.let { Text("Aapne likha: $it", fontSize = 12.sp, color = Muted) }
                    if (r.open) FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (r.status == "requested") {
                            OutlinedButton(enabled = !busy, onClick = { acting = r to "approve" }) { Text("Maanein") }
                            OutlinedButton(enabled = !busy, onClick = { acting = r to "reject" }) { Text("Mana karein") }
                        }
                        Button(enabled = !busy, onClick = { acting = r to "refunded" }) { Text("Refund ho gaya") }
                    }
                }
            }
        }
    }
}
