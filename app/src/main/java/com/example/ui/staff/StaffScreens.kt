package com.example.ui.staff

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
import com.example.data.model.StaffList
import com.example.data.model.StaffMe
import com.example.data.model.StaffOrder
import com.example.data.model.StaffProduct
import com.example.data.model.TableCall
import androidx.lifecycle.repeatOnLifecycle
import com.example.ui.website.TableCallRow
import com.example.util.LiveScreen
import com.example.util.WebsiteMath
import kotlinx.coroutines.delay
import org.json.JSONObject

/** Calls a server function by name; the callback gets the JSON or a message in plain words. */
typealias StaffRpc = (String, Map<String, Any?>, (String?, String?) -> Unit) -> Unit

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)

private fun statusName(s: String) = when (s) {
    "pending" -> "New (the owner accepts it)"; "confirmed" -> "Accepted"; "preparing" -> "Being prepared"; "ready" -> "Ready"
    "out_for_delivery" -> "Out for delivery"; "delivered" -> "Delivered"; "cancelled", "rejected" -> "Cancel"; else -> s
}

/** The staff member's app: only the screens their role allows. */
@Composable
fun StaffHome(me: StaffMe, rpc: StaffRpc, onLogout: () -> Unit, modifier: Modifier = Modifier, openTables: Int = 0) {
    val tabs = buildList { if (me.canTables) add("Tables"); if (me.canOrders) add("Orders"); if (me.canStock) add("Stock"); if (me.canNumbers) add("Today") }
    // the kitchen starts with its orders, a waiter with the tables
    var tab by remember { mutableStateOf(if (me.canOrders) "Orders" else tabs.firstOrNull() ?: "Orders") }
    LaunchedEffect(openTables) { if (openTables > 0 && me.canTables) tab = "Tables" }
    var onDuty by remember { mutableStateOf(me.onDuty) }
    var dutyError by remember { mutableStateOf<String?>(null) }
    Column(modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(me.vendorName, fontWeight = FontWeight.ExtraBold, fontSize = 18.sp)
                Text("${me.name} · ${StaffList.roleName(me.role)} staff", fontSize = 13.sp, color = Muted)
            }
            TextButton(onClick = onLogout) { Text("Logout") }
        }
        if (!me.planOk) {
            Text("The shop's plan has ended, so the staff screens are closed. Please talk to the owner.", modifier = Modifier.padding(16.dp), color = MaterialTheme.colorScheme.error)
            return@Column
        }
        if (me.canTables) {
            Surface(color = if (onDuty) Color(0xFFDCFCE7) else Color(0xFFF1F5F9), modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(horizontal = 16.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(if (onDuty) "On duty" else "Not on duty", fontWeight = FontWeight.Bold)
                        Text(dutyError ?: if (onDuty) "This phone rings when a guest needs something" else "Turn this on when your work starts. Now this phone is silent.", fontSize = 12.sp, color = if (dutyError != null) MaterialTheme.colorScheme.error else Muted)
                    }
                    Switch(checked = onDuty, onCheckedChange = { on ->
                        onDuty = on; dutyError = null
                        rpc("staff_set_duty", mapOf("p_on" to on)) { _, e -> if (e != null) { onDuty = !on; dutyError = e } }
                    })
                }
            }
        }
        if (tabs.size > 1) TabRow(selectedTabIndex = tabs.indexOf(tab).coerceAtLeast(0)) {
            tabs.forEach { t -> Tab(selected = t == tab, onClick = { tab = t }, text = { Text(t, fontWeight = FontWeight.Bold) }) }
        }
        when (tab) {
            "Tables" -> StaffTablesTab(me, rpc, onDuty)
            "Orders" -> StaffOrdersTab(rpc, me.canTables)
            "Stock" -> StaffStockTab(rpc)
            else -> StaffTodayTab(rpc)
        }
    }
}

@Composable
private fun StaffOrdersTab(rpc: StaffRpc, callsElsewhere: Boolean) {
    var orders by remember { mutableStateOf<List<StaffOrder>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf<String?>(null) }
    // somebody at a table asks for the waiter or the bill (hotels with QR ordering)
    var calls by remember { mutableStateOf<List<TableCall>>(emptyList()) }
    fun showCalls(j: String?) { j?.let { runCatching { TableCall.listFrom(it) }.getOrNull() }?.let { calls = it } }
    // "staff_orders_live" sends the orders with the calls, "staff_list_orders" only the orders
    fun showOrders(j: String) {
        val both = if (j.trimStart().startsWith("{")) runCatching { JSONObject(j) }.getOrNull() else null
        orders = runCatching { StaffOrder.listFrom(both?.optString("orders") ?: j) }.getOrNull()
        if (!callsElsewhere) showCalls(both?.optString("calls"))
    }
    // new orders show up on their own while this screen is open
    val live = remember { LiveScreen("staff_orders_live", rpc, old = { done -> rpc("staff_list_orders", emptyMap(), done); if (!callsElsewhere) rpc("staff_table_calls", emptyMap()) { j, _ -> showCalls(j) } }) }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current
    LaunchedEffect(Unit) {
        lifecycle.repeatOnLifecycle(androidx.lifecycle.Lifecycle.State.STARTED) {
            while (true) {
                live.load { j, e ->
                    if (busy == null) { error = e; j?.let(::showOrders) }
                    busy == null
                }
                delay(10_000)
            }
        }
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        error?.let { item { Text(it, color = MaterialTheme.colorScheme.error) } }
        items(calls, key = { "call-" + it.id }) { c -> TableCallRow(c) { rpc("staff_table_call_done", mapOf("p_call_id" to c.id)) { j, e -> error = e; showCalls(j) } } }
        val list = orders
        if (list == null) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
        else if (list.isEmpty()) item { Text("No orders yet today.", color = Muted) }
        else items(list, key = { it.id }) { o ->
            Surface(shape = RoundedCornerShape(12.dp), border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("#${o.number}", fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                        Text(if (o.mustCheck) "Do not cook yet" else statusName(o.status), fontSize = 13.sp, color = if (o.mustCheck) MaterialTheme.colorScheme.error else Muted)
                    }
                    Text("${if (o.channel == "website") "Website" else "App"} · ${o.where} · ${o.createdAt.drop(11).take(5)}", fontSize = 12.sp, color = Muted)
                    o.items.forEach { i -> Text("${WebsiteMath.plain(i.quantity)} × ${i.name}${i.size?.let { " ($it)" } ?: ""}${i.note?.let { " · $it" } ?: ""}", fontSize = 14.sp) }
                    o.note?.let { Text("Note: $it", fontSize = 13.sp) }
                    if (o.mustCheck) Text("A waiter looks first if the guest is at the table.", fontSize = 13.sp, color = Muted)
                    o.nextStep?.let { step ->
                        Button(enabled = busy == null, onClick = {
                            busy = o.id
                            rpc("staff_set_order_status", mapOf("p_order_id" to o.id, "p_status" to step)) { j, e -> busy = null; error = e; j?.let { orders = runCatching { StaffOrder.listFrom(it) }.getOrNull() } }
                        }) { Text(if (step == "preparing") "Start preparing" else "Ready") }
                    }
                }
            }
        }
    }
}

@Composable
private fun StaffStockTab(rpc: StaffRpc) {
    var products by remember { mutableStateOf<List<StaffProduct>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var query by remember { mutableStateOf("") }
    var editing by remember { mutableStateOf<StaffProduct?>(null) }
    fun apply(j: String?, e: String?) { error = e; j?.let { products = runCatching { StaffProduct.listFrom(it) }.getOrNull() } }
    LaunchedEffect(Unit) { rpc("staff_list_products", emptyMap(), ::apply) }
    Column(Modifier.fillMaxSize().padding(12.dp)) {
        OutlinedTextField(value = query, onValueChange = { query = it }, singleLine = true, placeholder = { Text("Search products") }, modifier = Modifier.fillMaxWidth())
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        val list = products
        if (list == null) LinearProgressIndicator(Modifier.fillMaxWidth().padding(top = 8.dp))
        else LazyColumn(Modifier.fillMaxSize()) {
            items(list.filter { query.isBlank() || it.name.contains(query.trim(), ignoreCase = true) }, key = { it.id }) { p ->
                Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(p.name, fontWeight = FontWeight.SemiBold)
                        Text(listOfNotNull(p.unit, p.stock?.let { "Stock ${WebsiteMath.plain(it)}" }, p.category).joinToString(" · "), fontSize = 12.sp, color = Muted)
                    }
                    TextButton(onClick = { editing = p }) { Text("Stock") }
                    Switch(checked = p.available, onCheckedChange = { on -> rpc("staff_set_product", mapOf("p_product_id" to p.id, "p_available" to on, "p_stock" to null), ::apply) })
                }
            }
        }
    }
    editing?.let { p ->
        var count by remember(p.id) { mutableStateOf(p.stock?.let { WebsiteMath.plain(it) } ?: "") }
        AlertDialog(
            onDismissRequest = { editing = null },
            title = { Text(p.name) },
            text = { OutlinedTextField(value = count, onValueChange = { count = it.filter { c -> c.isDigit() || c == '.' }.take(9) }, singleLine = true, label = { Text("Stock available") },
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal)) },
            confirmButton = { Button(enabled = count.toDoubleOrNull() != null, onClick = {
                rpc("staff_set_product", mapOf("p_product_id" to p.id, "p_available" to p.available, "p_stock" to count.toDouble())) { j, e -> apply(j, e); editing = null }
            }) { Text("Save") } },
            dismissButton = { TextButton(onClick = { editing = null }) { Text("Close") } }
        )
    }
}

@Composable
private fun StaffTodayTab(rpc: StaffRpc) {
    var today by remember { mutableStateOf<JSONObject?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { rpc("staff_today", emptyMap()) { j, e -> error = e; j?.let { today = runCatching { JSONObject(it) }.getOrNull() } } }
    Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        today?.let { t ->
            Text("Today", fontWeight = FontWeight.ExtraBold, fontSize = 18.sp)
            Text("Delivered orders: ${t.optInt("orders")}")
            Text("In progress now: ${t.optInt("open")}")
            Text("Cancel: ${t.optInt("cancelled")}")
            Text("Sale (items): Rs ${WebsiteMath.plain(t.optDouble("sales", 0.0))}", fontWeight = FontWeight.Bold)
        } ?: if (error == null) LinearProgressIndicator(Modifier.fillMaxWidth()) else Unit
    }
}
