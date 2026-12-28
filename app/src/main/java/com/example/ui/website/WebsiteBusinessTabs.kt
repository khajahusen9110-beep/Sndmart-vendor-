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
            else raw?.let { r -> val csv = Csv.fromRows(r, Csv.COLUMNS[kind].orEmpty()); if (csv.isBlank()) message = "Nothing found for this period." else share(context, title, csv, csv = true) }
        }
    }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                listOf(1 to "Today", 7 to "7 days", 30 to "30 days", 90 to "90 days").forEach { (d, l) -> FilterChip(selected = days == d, onClick = { days = d }, label = { Text(l) }) }
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                listOf("all" to "All orders", "website" to "Website", "app" to "Sndmart app").forEach { (c, l) -> FilterChip(selected = channel == c, onClick = { channel = c }, label = { Text(l, fontSize = 12.sp) }) }
            }
        }
        message?.let { item { Text(it, color = MaterialTheme.colorScheme.error) } }
        val r = report
        if (r == null && message == null) item { Box(Modifier.fillMaxWidth().padding(24.dp)) { CircularProgressIndicator(Modifier.align(Alignment.Center)) } }
        if (r != null) {
            item {
                Card16("Sales") {
                    Row2("Delivered orders", "${r.orders}")
                    Row2("Item sales", WebsiteMath.rupees(r.itemsSales))
                    if (r.discounts > 0) Row2("Discount", "− ${WebsiteMath.rupees(r.discounts)}")
                    if (r.commission > 0) Row2("Sndmart commission", "− ${WebsiteMath.rupees(r.commission)}")
                    if (r.deliveryFees > 0) Row2("Delivery fee from customers", WebsiteMath.rupees(r.deliveryFees))
                    Row2("Your earnings", WebsiteMath.rupees(r.earning), bold = true)
                    Text("Average order ${WebsiteMath.rupees(r.averageOrder)} • UPI ${r.upi}, cash ${r.cash}" + (if (r.cancelled > 0) " • ${r.cancelled} cancel" else "") + (if (r.open > 0) " • ${r.open} in progress" else ""), fontSize = 12.sp, color = Muted)
                }
            }
            item {
                Card16("Profit and loss") {
                    val p = r.profit
                    if (p == null) {
                        Text("Enter what each item costs you to see your profit. This is in the Pro plan.", fontSize = 13.sp)
                        OutlinedButton(onClick = onOpenPlan) { Text("See plans") }
                    } else {
                        Row2("Earnings", WebsiteMath.rupees(r.earning))
                        Row2("Cost of goods", "− ${WebsiteMath.rupees(p.cost)}")
                        if (p.ownDeliveryCharges > 0) Text("Sndmart's delivery charge for website orders: ${WebsiteMath.rupees(p.ownDeliveryCharges)} (taken from the wallet).", fontSize = 12.sp, color = Muted)
                        Row2("Profit", WebsiteMath.rupees(p.grossProfit), bold = true)
                        if (p.itemsWithoutCost > 0) Text("${p.itemsWithoutCost} sold items have no cost price, so all of their sales count as profit. Enter the cost in the Bills tab.", fontSize = 12.sp, color = MaterialTheme.colorScheme.error)
                    }
                }
            }
            if (r.byDay.size > 1) item {
                Card16("Day by day") {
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
                Card16("Best sellers") { r.topItems.forEach { t -> Row2("${t.name} × ${WebsiteMath.plain(t.qty)}", WebsiteMath.rupees(t.revenue)) } }
            }
        }
        low?.let { list ->
            item {
                Card16("Low stock (shop)") {
                    if (list.isEmpty()) Text("No item is low. You get an alert when the stock of a counted item falls to its alert number.", fontSize = 13.sp, color = Muted)
                    else list.forEach { i -> Row2(i.name, "${WebsiteMath.plain(i.stock)} left (alert at ${WebsiteMath.plain(i.alertAt)})") }
                }
            }
        }
        item {
            Card16("Data download (Excel/CSV)") {
                Text("A file of the orders, customers and products for the days you chose. This is in the Pro plan.", fontSize = 13.sp, color = Muted)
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
            Card16("Bill details") {
                Text("Every delivered website order gets a numbered bill by itself. The customer can see it on the website.", fontSize = 13.sp, color = Muted)
                OutlinedTextField(value = legal, onValueChange = { legal = it.take(120) }, label = { Text("Name on the bill (registered name)") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = address, onValueChange = { address = it.take(300) }, label = { Text("Address on the bill") }, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = prefix, onValueChange = { prefix = it.uppercase().filter { c -> c.isLetterOrDigit() }.take(6) }, label = { Text("Bill number prefix, for example INV") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                HorizontalDivider(color = Line)
                if (!d.gstAllowed) {
                    Text("A GST tax invoice (GSTIN, HSN, CGST/SGST) is in the ${d.needsPlan} plan. Bills are made without GST for now.", fontSize = 13.sp)
                    OutlinedButton(onClick = onOpenPlan) { Text("See plans") }
                } else {
                    OutlinedTextField(value = gstin, onValueChange = { gstin = it.uppercase().filter { c -> c.isLetterOrDigit() }.take(15) }, label = { Text("GSTIN (empty = bill without GST)") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    TaxProfile.gstinProblem(gstin)?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
                    SwitchRow("Website prices include GST", inclusive) { inclusive = it }
                    Text("GST on other items and delivery", fontSize = 13.sp, color = Muted)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) { d.rates.forEach { x -> FilterChip(selected = rate == x, onClick = { rate = x }, label = { Text("${WebsiteMath.plain(x)}%") }) } }
                }
                Button(enabled = !busy && TaxProfile.gstinProblem(gstin) == null, modifier = Modifier.fillMaxWidth(), onClick = {
                    call("vendor_save_tax_profile", mapOf("p" to buildMap {
                        put("legal_name", legal); put("bill_address", address); put("invoice_prefix", prefix)
                        if (d.gstAllowed) { put("gstin", gstin); put("prices_include_tax", inclusive); put("default_gst_rate", rate) }
                    }))
                }) { Text(if (busy) "Please wait…" else "Save") }
            }
        }
        message?.let { m -> item { Text(m, color = if (m == "Saved") OkGreen else MaterialTheme.colorScheme.error, fontSize = 14.sp) } }
        item {
            Card16("Item cost${if (d.gstAllowed) ", HSN and GST" else ""}") {
                Text("With a cost price, the Reports tab shows your profit.", fontSize = 13.sp, color = Muted)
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
                }) { Text("Save items (${edits.size})") }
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
            title = { Text(when (action) { "approve" -> "Accept the request"; "reject" -> "Decline the request"; else -> "Refund given" }) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (action == "refunded") {
                        Text("You return the money yourself (UPI or cash). Here you only note how you gave it.", fontSize = 13.sp, color = Muted)
                        OutlinedTextField(value = amount, onValueChange = { amount = it.filter { c -> c.isDigit() || c == '.' }.take(8) }, label = { Text("Amount returned (₹)") }, singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal))
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            listOf("upi" to "UPI", "cash" to "Cash", "replaced" to "New item", "points" to "Points").forEach { (k, l) -> FilterChip(selected = method == k, onClick = { method = k }, label = { Text(l) }) }
                        }
                    }
                    OutlinedTextField(value = note, onValueChange = { note = it.take(300) }, label = { Text(if (action == "reject") "Reason for the customer" else "Message to the customer (optional)") })
                }
            },
            confirmButton = {
                TextButton(enabled = !busy, onClick = {
                    call("vendor_decide_return", mapOf("p_id" to r.id, "p_action" to action, "p_note" to note) + if (action == "refunded") mapOf("p_amount" to (amount.toDoubleOrNull() ?: 0.0), "p_method" to method) else emptyMap())
                }) { Text("Yes") }
            },
            dismissButton = { TextButton(onClick = { acting = null }) { Text("No") } })
    }

    val l = list ?: run { Box(Modifier.fillMaxSize()) { CircularProgressIndicator(Modifier.align(Alignment.Center)) }; return }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        item { Text("Website customers can ask for a return, refund or exchange up to 48 hours after delivery.", fontSize = 13.sp, color = Muted) }
        message?.let { item { Text(it, color = MaterialTheme.colorScheme.error) } }
        if (l.isEmpty()) item { Text("No requests.", color = Muted) }
        items(l, key = { it.id }) { r ->
            Surface(shape = RoundedCornerShape(14.dp), color = Color.White, border = BorderStroke(1.dp, if (r.status == "requested") Color(0xFFF59E0B) else Line), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("#${r.orderNumber ?: ""} • ${when (r.kind) { "return" -> "Return"; "refund" -> "Refund"; else -> "Exchange" }} • ${r.customer ?: ""}", fontWeight = FontWeight.Bold)
                    Text(r.reason, fontSize = 14.sp)
                    Text(listOfNotNull(r.on, "Order ${WebsiteMath.rupees(r.orderTotal)}", r.payment?.uppercase(), if (r.hasPhoto) "has a photo" else null).joinToString(" • "), fontSize = 12.sp, color = Muted)
                    Text(when (r.status) {
                        "requested" -> "New"; "approved" -> "Accepted, refund pending"; "rejected" -> "Declined"
                        else -> "Refund: ${WebsiteMath.rupees(r.refundAmount ?: 0.0)} (${r.refundMethod})"
                    }, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = if (r.status == "refunded") OkGreen else Color.Unspecified)
                    r.vendorNote?.let { Text("You wrote: $it", fontSize = 12.sp, color = Muted) }
                    if (r.open) FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (r.status == "requested") {
                            OutlinedButton(enabled = !busy, onClick = { acting = r to "approve" }) { Text("Accept") }
                            OutlinedButton(enabled = !busy, onClick = { acting = r to "reject" }) { Text("Decline") }
                        }
                        Button(enabled = !busy, onClick = { acting = r to "refunded" }) { Text("Refund given") }
                    }
                }
            }
        }
    }
}
