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
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.TableCall
import com.example.data.model.WebsiteTable
import com.example.data.model.WebsiteTables
import com.example.util.OrderAge
import com.example.util.WebsiteMath
import kotlinx.coroutines.delay

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val Call = Color(0xFFFFEDD5)
private val CallText = Color(0xFFC2410C)

/** "Table 1 calls the waiter", with a Done button. Also used in the staff app. */
@Composable
fun TableCallRow(call: TableCall, onDone: () -> Unit) {
    Surface(shape = RoundedCornerShape(12.dp), color = Call, modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(start = 12.dp, end = 6.dp, top = 4.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text("🔔 ${call.label}", fontWeight = FontWeight.Bold, fontSize = 14.sp, color = CallText)
                OrderAge.label(OrderAge.minutesSince(call.at, System.currentTimeMillis())).takeIf { it.isNotEmpty() }?.let { Text(it, fontSize = 12.sp, color = CallText) }
            }
            TextButton(onClick = onDone) { Text("Done", fontWeight = FontWeight.Bold) }
        }
    }
}

/** Tables with their QR codes, who is calling, and the running bill of every table. */
@Composable
fun WebsiteTablesTab(rpc: WebsiteRpc, onOpenPlan: () -> Unit) {
    val uri = LocalUriHandler.current
    val context = LocalContext.current
    var data by remember { mutableStateOf<WebsiteTables?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var closing by remember { mutableStateOf<WebsiteTable?>(null) }
    var naming by remember { mutableStateOf<WebsiteTable?>(null) }
    var newName by remember { mutableStateOf(false) }
    var recode by remember { mutableStateOf<WebsiteTable?>(null) }
    fun apply(j: String?, e: String?) { error = e; j?.let { raw -> runCatching { WebsiteTables.from(raw) }.getOrNull()?.let { data = it } } }
    fun run(name: String, body: Map<String, Any?>, done: (Boolean) -> Unit = {}) { busy = true; rpc(name, body) { j, e -> busy = false; apply(j, e); done(e == null) } }
    fun load() = rpc("vendor_website_tables", emptyMap()) { j, e -> if (!busy) { if (j != null || data == null) apply(j, e) } }
    // orders and calls come in on their own while this screen is open
    LaunchedEffect(Unit) { while (true) { load(); delay(15_000) } }

    val d = data
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        error?.let { item { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 14.sp) } }
        if (d == null) { if (error == null) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }; return@LazyColumn }
        items(d.calls, key = { "call-" + it.id }) { c -> TableCallRow(c) { run("vendor_table_call_done", mapOf("p_call_id" to c.id)) } }
        item {
            Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("🍽️ QR ordering at the tables", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
                    if (d.tables.isEmpty() || !d.allowed) Text("Put a QR code on every table. Guests scan it, see your menu and order from their phone. They need no app, and your menu and prices are the ones of your website.", fontSize = 13.sp, color = Muted)
                    if (!d.allowed) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text("🔒 This is in the ${d.planName} plan.", fontSize = 13.sp, color = Muted, modifier = Modifier.weight(1f))
                            TextButton(onClick = onOpenPlan) { Text("See plans") }
                        }
                    } else if (d.tables.isEmpty()) {
                        var count by remember { mutableStateOf("") }
                        OutlinedTextField(value = count, onValueChange = { count = it.filter(Char::isDigit).take(3) }, singleLine = true, label = { Text("How many tables do you have?") },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.fillMaxWidth())
                        Button(enabled = !busy && (count.toIntOrNull() ?: 0) in 1..100, onClick = {
                            run("vendor_add_tables", mapOf("p_count" to count.toInt())) { ok -> if (ok) run("vendor_save_table_settings", mapOf("p_enabled" to true, "p_counter_pay" to true)) }
                        }) { Text("Make the QR codes") }
                    } else {
                        SwitchRow("Guests can order at the tables", d.enabled, !busy) { on -> run("vendor_save_table_settings", mapOf("p_enabled" to on, "p_counter_pay" to d.counterPay)) }
                        SwitchRow("Guests can pay at the counter", d.counterPay, !busy) { on -> run("vendor_save_table_settings", mapOf("p_enabled" to d.enabled, "p_counter_pay" to on)) }
                        if (!d.live) Text("Your website is paused, so the QR codes do not work now.", fontSize = 13.sp, color = MaterialTheme.colorScheme.error)
                        Text("Website order fee: ${WebsiteMath.percent(d.orderFeePercent)}, the same as your other website orders.", fontSize = 12.sp, color = Muted)
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Button(onClick = { uri.openUri(d.printLink()) }) { Text("Print all QR codes") }
                            OutlinedButton(enabled = !busy && d.tables.size < 100, onClick = { newName = true }) { Text("+ Table") }
                        }
                    }
                }
            }
        }
        items(d.tables.sortedByDescending { it.busy }, key = { it.id }) { t ->
            Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(if (t.busy) 1.5.dp else 1.dp, if (t.hasNew) CallText else if (t.busy) MaterialTheme.colorScheme.primary else Line), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(start = 14.dp, end = 6.dp, top = 6.dp, bottom = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(t.name, fontWeight = FontWeight.ExtraBold, fontSize = 17.sp, modifier = Modifier.weight(1f))
                        Text(if (t.orders.isEmpty()) "Free" else if (t.orders.size == 1) "1 order" else "${t.orders.size} orders", fontSize = 13.sp, color = Muted)
                        var menu by remember { mutableStateOf(false) }
                        Box {
                            TextButton(onClick = { menu = true }) { Text("Change") }
                            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                DropdownMenuItem(text = { Text("Print its QR code") }, onClick = { menu = false; uri.openUri(d.printLink(t)) })
                                DropdownMenuItem(text = { Text("Share its link") }, onClick = {
                                    menu = false
                                    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply { type = "text/plain"; putExtra(Intent.EXTRA_TEXT, "${t.name}: ${d.tableLink(t)}") }, "Share"))
                                })
                                DropdownMenuItem(text = { Text("Rename") }, onClick = { menu = false; naming = t })
                                DropdownMenuItem(text = { Text("New QR code") }, onClick = { menu = false; recode = t })
                                DropdownMenuItem(text = { Text("Remove", color = MaterialTheme.colorScheme.error) }, onClick = { menu = false; run("vendor_remove_table", mapOf("p_id" to t.id)) })
                            }
                        }
                    }
                    t.orders.forEach { o ->
                        HorizontalDivider(color = Line, modifier = Modifier.padding(end = 8.dp))
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Text("${o.customer} · ${o.statusName}", fontWeight = FontWeight.SemiBold, fontSize = 14.sp, color = if (o.status == "pending") CallText else Color.Unspecified)
                                o.items.forEach { Text(it, fontSize = 14.sp) }
                                o.note?.let { Text("Note: $it", fontSize = 13.sp, color = Muted) }
                                Text("#${o.number} · ${WebsiteMath.rupees(o.total)}${if (o.paid) " · paid by UPI" else ""}", fontSize = 12.sp, color = Muted)
                            }
                            o.nextStep?.let { (step, label) ->
                                OutlinedButton(enabled = !busy, onClick = {
                                    busy = true
                                    rpc("transition_order_status", mapOf("p_order_id" to o.id, "p_new_status" to step)) { _, e -> busy = false; error = e; load() }
                                }, modifier = Modifier.padding(end = 8.dp)) { Text(label) }
                            }
                        }
                    }
                    if (t.orders.isNotEmpty()) {
                        HorizontalDivider(color = Line, modifier = Modifier.padding(end = 8.dp))
                        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(end = 8.dp)) {
                            Column(Modifier.weight(1f)) {
                                if (t.due > 0 || !t.hasNew) Text("To collect: ${WebsiteMath.rupees(t.due)}", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
                                if (t.hasNew) Text("Accept the new order first.", fontSize = 13.sp, color = CallText)
                                if (t.paid > 0) Text("Paid by UPI: ${WebsiteMath.rupees(t.paid)}", fontSize = 13.sp, color = Muted)
                            }
                            Button(enabled = !busy && !t.hasNew, onClick = { closing = t }) { Text("Close the bill") }
                        }
                    }
                }
            }
        }
    }

    closing?.let { t ->
        AlertDialog(
            onDismissRequest = { closing = null },
            title = { Text("Close the bill of ${t.name}?") },
            text = { Text(if (t.due > 0) "Collect ${WebsiteMath.rupees(t.due)} at the counter first. Then all orders of this table are finished and the table is free." else "Everything is paid. All orders of this table are finished and the table is free.") },
            confirmButton = { Button(onClick = { closing = null; run("vendor_close_table", mapOf("p_table_id" to t.id, "p_due" to t.due)) { ok -> if (!ok) load() } }) { Text(if (t.due > 0) "Paid, close" else "Close") } },
            dismissButton = { TextButton(onClick = { closing = null }) { Text("Back") } }
        )
    }
    recode?.let { t ->
        AlertDialog(
            onDismissRequest = { recode = null },
            title = { Text("New QR code for ${t.name}?") },
            text = { Text("The printed QR code stops working at once. Print the new one and put it on the table.") },
            confirmButton = { Button(onClick = { recode = null; run("vendor_new_table_code", mapOf("p_id" to t.id)) }) { Text("Make a new code") } },
            dismissButton = { TextButton(onClick = { recode = null }) { Text("Back") } }
        )
    }
    if (naming != null || newName) {
        val t = naming
        var name by remember { mutableStateOf(t?.name ?: "") }
        val close = { naming = null; newName = false }
        AlertDialog(
            onDismissRequest = close,
            title = { Text(if (t == null) "Add a table" else "Rename ${t.name}") },
            text = { OutlinedTextField(value = name, onValueChange = { name = it.take(20) }, singleLine = true, label = { Text("Name, for example Table 9 or Family room") }, modifier = Modifier.fillMaxWidth()) },
            confirmButton = { Button(enabled = name.isNotBlank() && !busy, onClick = { close(); run("vendor_save_table", mapOf("p_id" to t?.id, "p_name" to name.trim())) }) { Text("Save") } },
            dismissButton = { TextButton(onClick = close) { Text("Back") } }
        )
    }
}
