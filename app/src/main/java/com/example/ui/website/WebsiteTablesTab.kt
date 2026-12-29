package com.example.ui.website

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import com.example.data.model.TableLogLine
import com.example.data.model.TableOrder
import com.example.data.model.TableWaiter
import com.example.data.model.WebsiteTable
import com.example.data.model.WebsiteTables
import com.example.service.OrderAlarmService
import androidx.lifecycle.repeatOnLifecycle
import com.example.util.LiveScreen
import com.example.util.LocationHelper
import com.example.util.OrderAge
import com.example.util.OrderAlertTracker
import com.example.util.WebsiteMath
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val Good = Color(0xFF15803D)

@Composable
private fun Box1(content: @Composable ColumnScope.() -> Unit) = Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
    Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp), content = content)
}

/** A switch with a line that says what it does. */
@Composable
private fun Rule(title: String, line: String, on: Boolean, enabled: Boolean, onChange: (Boolean) -> Unit) = Row(verticalAlignment = Alignment.CenterVertically) {
    Column(Modifier.weight(1f).padding(end = 10.dp)) { Text(title, fontWeight = FontWeight.Bold, fontSize = 15.sp); Text(line, fontSize = 12.sp, color = Muted) }
    Switch(checked = on, enabled = enabled, onCheckedChange = onChange)
}

/** Tables with their QR codes, guests who wait, the running bill of every table, the waiters, and the rules against fake orders. */
@Composable
fun WebsiteTablesTab(rpc: WebsiteRpc, onOpenPlan: () -> Unit) {
    val uri = LocalUriHandler.current
    val context = LocalContext.current
    var data by remember { mutableStateOf<WebsiteTables?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var part by rememberSaveable { mutableStateOf("Tables") }
    var naming by remember { mutableStateOf<WebsiteTable?>(null) }
    var newName by remember { mutableStateOf(false) }
    var recode by remember { mutableStateOf<WebsiteTable?>(null) }
    var missing by remember { mutableStateOf<Pair<WebsiteTable, TableOrder>?>(null) }
    fun apply(j: String?, e: String?) { error = e; j?.let { raw -> runCatching { WebsiteTables.from(raw) }.getOrNull()?.let { data = it } } }
    fun run(name: String, body: Map<String, Any?>, done: (Boolean) -> Unit = {}) { busy = true; rpc(name, body) { j, e -> busy = false; apply(j, e); done(e == null) } }
    val live = remember { LiveScreen("vendor_tables_live", rpc, old = { rpc("vendor_website_tables", emptyMap(), it) }) }
    fun load() = live.load { j, e -> if (!busy && (j != null || data == null)) apply(j, e); !busy }
    fun act(name: String, body: Map<String, Any?>) { OrderAlarmService.stopAlarm(context); run(name, body) { ok -> if (!ok) load() } }
    // orders and calls come in on their own while this screen is open
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current
    LaunchedEffect(Unit) { lifecycle.repeatOnLifecycle(androidx.lifecycle.Lifecycle.State.STARTED) { while (true) { load(); delay(6_000) } } }

    val d = data
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        error?.let { item { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 14.sp) } }
        if (d == null) { if (error == null) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }; return@LazyColumn }
        // what cannot wait is on top of every part
        d.tables.forEach { t -> items(t.checks, key = { "check-" + it.id }) { o ->
            GuestCheckCard(t, o, busy, onHere = { OrderAlertTracker.markIfNew(o.id); act("table_guest_here", mapOf("p_order_id" to o.id)) }, onMissing = { missing = t to o })
        } }
        items(d.calls, key = { "call-" + it.id }) { c -> TableCallRow(c) { act("vendor_table_call_done", mapOf("p_call_id" to c.id)) } }
        val ready = d.allowed && d.tables.isNotEmpty()
        if (ready && d.hasRules) item {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                listOf("Tables", "Waiters", "Rules", "Security").forEach { p -> FilterChip(selected = part == p, onClick = { part = p }, label = { Text(p, fontWeight = FontWeight.Bold, fontSize = 13.sp) }) }
            }
        }
        if (ready && d.hasRules && part == "Waiters") { waiters(d, rpc, busy, ::run, onOpenPlan); return@LazyColumn }
        if (ready && d.hasRules && part == "Rules") { rules(d, busy) { name, body, done -> run(name, body, done) }; return@LazyColumn }
        if (ready && d.hasRules && part == "Security") { security(d, rpc, busy) { name, body, done -> run(name, body, done) }; return@LazyColumn }
        item {
            Box1 {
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
                    if (!d.hasRules) SwitchRow("Guests can pay at the counter", d.counterPay, !busy) { on -> run("vendor_save_table_settings", mapOf("p_enabled" to d.enabled, "p_counter_pay" to on)) }
                    if (!d.live) Text("Your website is paused, so the QR codes do not work now.", fontSize = 13.sp, color = MaterialTheme.colorScheme.error)
                    if (d.hasRules && d.locationCheck && d.place != "saved") {
                        Text("Save the place of your tables once, so that nobody can order from home.", fontSize = 13.sp, color = MaterialTheme.colorScheme.error)
                        OutlinedButton(onClick = { part = "Rules" }) { Text("Save the place") }
                    }
                    Text("Website order fee: ${WebsiteMath.percent(d.orderFeePercent)}, the same as your other website orders.", fontSize = 12.sp, color = Muted)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = { uri.openUri(d.printLink()) }) { Text("Print all QR codes") }
                        OutlinedButton(enabled = !busy && d.tables.size < 100, onClick = { newName = true }) { Text("+ Table") }
                    }
                }
            }
        }
        items(d.tables.sortedByDescending { it.busy }, key = { it.id }) { t ->
            LiveTableCard(t, d.tables, TableRights(bill = true, cancel = d.hasRules, kitchen = true), busy, ::act, onStep = { o, step ->
                busy = true
                if (step == "confirmed") OrderAlertTracker.markIfNew(o.id)
                rpc("transition_order_status", mapOf("p_order_id" to o.id, "p_new_status" to step)) { _, e -> busy = false; error = e; load() }
            }) {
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
                        if (d.hasRules) DropdownMenuItem(text = { Text(if (t.isOn) "Switch this QR code off" else "Switch this QR code on") }, onClick = { menu = false; run("vendor_switch_table", mapOf("p_id" to t.id, "p_on" to !t.isOn)) })
                        DropdownMenuItem(text = { Text("Remove", color = MaterialTheme.colorScheme.error) }, onClick = { menu = false; run("vendor_remove_table", mapOf("p_id" to t.id)) })
                    }
                }
            }
        }
    }

    missing?.let { (t, o) -> NobodyHereDialog(t, o, onYes = { missing = null; act("table_guest_missing", mapOf("p_order_id" to o.id)) }) { missing = null } }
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

private typealias Save = (String, Map<String, Any?>, (Boolean) -> Unit) -> Unit

// ---------------------------------------------------------------- waiters
private fun androidx.compose.foundation.lazy.LazyListScope.waiters(d: WebsiteTables, rpc: WebsiteRpc, busy: Boolean, run: Save, onOpenPlan: () -> Unit) {
    item {
        Box1 {
            Text("🧑‍🍳 Waiters", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text("A waiter uses this app with an own number. The phone rings when a guest calls, when a new guest must be checked, and when food is ready. Nobody on duty: your phone rings.", fontSize = 13.sp, color = Muted)
        }
    }
    items(d.waiters, key = { "w-" + it.id }) { w -> WaiterTables(w, d.tables, busy) { ids -> run("vendor_set_waiter_tables", mapOf("p_staff_id" to w.id, "p_table_ids" to ids)) {} } }
    item { WebsiteStaffCard(rpc, onOpenPlan) }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun WaiterTables(w: TableWaiter, tables: List<WebsiteTable>, busy: Boolean, onSave: (List<String>) -> Unit) = Box1 {
    val own = tables.filter { it.waiterId == w.id }.map { it.id }
    var open by remember(w.id) { mutableStateOf(false) }
    var picked by remember(w.id, own) { mutableStateOf(own.toSet()) }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(w.name, fontWeight = FontWeight.Bold, fontSize = 15.sp)
            Text(if (w.rings) "On duty, the phone rings" else if (w.onDuty) "On duty, but this phone gets no alerts. Open the app on it and allow notifications." else "Not on duty", fontSize = 13.sp, color = if (w.rings) Good else if (w.onDuty) MaterialTheme.colorScheme.error else Muted)
            Text(if (own.isEmpty()) "All tables that have no own waiter" else tables.filter { it.id in own }.joinToString(", ") { it.name }, fontSize = 13.sp, color = Muted)
        }
        TextButton(onClick = { open = !open }) { Text(if (open) "Close" else "Choose tables") }
    }
    if (open) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            tables.forEach { t -> FilterChip(selected = t.id in picked, onClick = { picked = if (t.id in picked) picked - t.id else picked + t.id }, label = { Text(t.name, fontSize = 13.sp) }) }
        }
        Button(enabled = !busy && picked != own.toSet(), onClick = { onSave(tables.filter { it.id in picked }.map { it.id }); open = false }) { Text("Save") }
    }
}

// ---------------------------------------------------------------- rules
@OptIn(ExperimentalLayoutApi::class)
private fun androidx.compose.foundation.lazy.LazyListScope.rules(d: WebsiteTables, busy: Boolean, run: Save) {
    fun set(key: String, v: Any) = run("vendor_save_table_rules", mapOf("p" to mapOf(key to v))) {}
    item {
        Box1 {
            Text("Ordering", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Rule("QR ordering", "Guests can order at the tables", d.enabled, !busy) { set("enabled", it) }
            Rule("Manual approval", "Your staff look at the table before the first order of every guest is cooked. Later orders of the same guest go on by themselves.", d.guestCheck, !busy) { set("guest_check", it) }
            Rule("Accept by itself", "Orders of checked guests and paid orders go straight to the kitchen", d.autoAccept, !busy) { set("auto_accept", it) }
        }
    }
    item { PlaceCard(d, busy, run) }
    item {
        Box1 {
            Text("Ways to pay", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Rule("Cash at the table (COD)", "The waiter takes the money and closes the bill", d.waiterCash, !busy) { set("waiter_bill", it) }
            Rule("Pay at the counter", "The guest pays when leaving, you close the bill", d.counterPay, !busy) { set("counter_pay", it) }
            Rule("Online payment (UPI)", if (d.websiteUpi) "Paid orders need no check: the money is there" else "First turn on UPI in the Settings tab of your website", d.upi, !busy && d.websiteUpi) { set("upi_pay", it) }
        }
    }
    item {
        Box1 {
            Text("Table session", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text("A checked guest can order again without a new check. The session ends by itself: when the bill is closed, when the phone leaves the hotel, or after this time without an order.", fontSize = 13.sp, color = Muted)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                (listOf(60, 120, 180, 360) + d.sessionMinutes).distinct().sorted().forEach { m -> FilterChip(selected = d.sessionMinutes == m, enabled = !busy, onClick = { set("session_minutes", m) }, label = { Text(WebsiteTables.sessionName(m), fontSize = 13.sp) }) }
            }
        }
    }
}

/** Where the tables are, and how far away a phone may be. */
@Composable
private fun PlaceCard(d: WebsiteTables, busy: Boolean, run: Save) = Box1 {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var searching by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf<Pair<String, Boolean>?>(null) } // text to good
    var radius by remember(d.radius) { mutableStateOf(d.radius.toString()) }
    fun save() {
        searching = true; note = null
        scope.launch {
            val f = LocationHelper.freshFix(context); searching = false
            if (f == null) note = "The phone found no position. Turn on location (GPS) and try again near a window." to false
            else if (f.isMock) note = "This phone uses an app with a fake position. Turn it off and try again." to false
            else run("vendor_save_table_place", mapOf("p_lat" to f.lat, "p_lng" to f.lng, "p_accuracy" to f.accuracy)) { ok -> if (ok) note = "Saved. The phone knows its place to about ${f.accuracy.toInt()} m." to true }
        }
    }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { r -> if (r[Manifest.permission.ACCESS_FINE_LOCATION] == true) save() else note = "Allow the exact location, then the place can be saved." to false }
    Text("Is the guest in the hotel?", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
    Rule("Location check", "Before every order that is paid later, the website asks the phone where it is. Outside the hotel, or without the permission, only UPI or the table code works. Without GPS your staff check the guest.", d.locationCheck, !busy) { on ->
        run("vendor_save_table_rules", mapOf("p" to mapOf("location_check" to on))) {}
    }
    if (d.locationCheck) {
        HorizontalDivider(color = Line)
        when (d.place) {
            "saved" -> Text("✓ The place of your tables is saved", fontSize = 14.sp, fontWeight = FontWeight.Bold, color = Good)
            "map" -> Text("Now the place of your shop on the map is used. It is often some houses off, so 500 m or more are allowed. Save the real place: stand between your tables and tap the button.", fontSize = 13.sp, color = MaterialTheme.colorScheme.error)
            else -> Text("The place of your hotel is not known, so every guest is checked by your staff. Stand between your tables and tap the button.", fontSize = 13.sp, color = MaterialTheme.colorScheme.error)
        }
        if (d.placeWrong) Text("⚠ Guests who were in your hotel measured outside the radius. The saved place or the radius is wrong. The location check pauses until you save the place again.", fontSize = 13.sp, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.error)
        OutlinedButton(enabled = !busy && !searching, onClick = {
            if (ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED) save()
            else ask.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
        }) { Text(if (searching) "Looking for the position…" else if (d.place == "saved") "I am in the hotel: save the place again" else "I am in the hotel: save this place") }
        note?.let { (t, good) -> Text(t, fontSize = 13.sp, color = if (good) Good else MaterialTheme.colorScheme.error) }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(value = radius, onValueChange = { radius = it.filter(Char::isDigit).take(4) }, singleLine = true, label = { Text("Allowed radius in metres") },
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.weight(1f))
            Button(enabled = !busy && radius.toIntOrNull() != d.radius && (radius.toIntOrNull() ?: 0) in 30..5000, onClick = { run("vendor_save_table_rules", mapOf("p" to mapOf("radius_m" to radius.toInt()))) {} }) { Text("Save") }
        }
        Text("30 to 5000 m. 200 m fits most hotels: a phone inside a building is often 20 to 100 m wrong. The location is checked again at every order. Only the distance is kept, never the place of the guest.", fontSize = 12.sp, color = Muted)
    }
}

// ---------------------------------------------------------------- security
private fun androidx.compose.foundation.lazy.LazyListScope.security(d: WebsiteTables, rpc: WebsiteRpc, busy: Boolean, run: Save) {
    item {
        Box1 {
            Text("🛡️ Protection against fake orders", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text(if (d.stopped == 0) "No fake order in the last 7 days." else "${d.stopped} fake or unsafe ${if (d.stopped == 1) "order" else "orders"} stopped in the last 7 days.", fontWeight = FontWeight.Bold, fontSize = 14.sp, color = if (d.stopped == 0) Good else Color(0xFFC2410C))
            Text("A phone can fake its position. The sure protection is your staff: they look at the table, or tell the guest the 4-digit table code. The code changes after every bill.", fontSize = 13.sp, color = Muted)
        }
    }
    if (d.blocked.isNotEmpty()) item {
        Box1 {
            Text("Blocked guests", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text("They ordered while nobody was at the table. They can still pay by UPI, or use the table code.", fontSize = 13.sp, color = Muted)
            d.blocked.forEach { b ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(b.name + (b.phoneEnd?.let { " · number ends with $it" } ?: ""), fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                        Text(listOfNotNull(b.by?.let { "by $it" }, OrderAge.label(OrderAge.minutesSince(b.at, System.currentTimeMillis())).takeIf { it.isNotEmpty() }).joinToString(" · "), fontSize = 12.sp, color = Muted)
                    }
                    TextButton(enabled = !busy, onClick = { run("vendor_unblock_guest", mapOf("p_id" to b.id)) {} }) { Text("Allow again") }
                }
            }
        }
    }
    item { LogCard(rpc, d.stopped) }
}

@Composable
private fun LogCard(rpc: WebsiteRpc, changed: Int) = Box1 {
    var lines by remember { mutableStateOf<List<TableLogLine>?>(null) }
    LaunchedEffect(changed) { rpc("vendor_table_log", emptyMap()) { j, _ -> j?.let { raw -> runCatching { TableLogLine.listFrom(raw) }.getOrNull()?.let { lines = it } } } }
    Text("Who did what", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
    val l = lines
    if (l == null) LinearProgressIndicator(Modifier.fillMaxWidth()) else if (l.isEmpty()) Text("Nothing yet.", fontSize = 13.sp, color = Muted)
    else l.take(40).forEach { x ->
        Column {
            Text((x.table?.let { "$it: " } ?: "") + x.text, fontSize = 14.sp, color = if (x.bad) MaterialTheme.colorScheme.error else Color.Unspecified)
            Text(listOfNotNull(OrderAge.label(OrderAge.minutesSince(x.at, System.currentTimeMillis())).takeIf { it.isNotEmpty() }, x.who).joinToString(" · "), fontSize = 12.sp, color = Muted)
        }
    }
}
