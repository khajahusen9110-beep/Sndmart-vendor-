package com.example.ui.staff

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.StaffMe
import com.example.data.model.StaffTables
import com.example.data.model.TableOrder
import com.example.data.model.WebsiteTable
import com.example.service.OrderAlarmService
import com.example.ui.website.GuestCheckCard
import com.example.ui.website.LiveTableCard
import com.example.ui.website.NobodyHereDialog
import com.example.ui.website.TableCallRow
import com.example.ui.website.TableRights
import com.example.util.LiveScreen
import com.example.util.OrderAlertTracker
import kotlinx.coroutines.delay

/** What makes a waiter's phone ring, for phones that get no push: words to a key that is the same as in the push. */
fun ringsFor(tables: List<WebsiteTable>): List<Pair<String, String>> = tables
    // the table of another waiter rings here only when the guest had to call again
    .flatMap { t ->
        val here = t.mine || t.waiterId == null
        t.checks.filter { here }.map { "check:${it.id}" to "${t.name}: is the guest there?" } +
            t.calls.filter { here || it.times > 1 }.map { it.alertKey to it.label } +
            t.orders.filter { here && it.status == "ready" && !it.served }.map { "ready:${it.id}" to "Food is ready for ${t.name}" }
    }

/** The waiter's screen: who calls, which guest must be checked, what is ready, and the bill of every table. */
@Composable
fun StaffTablesTab(me: StaffMe, rpc: StaffRpc, onDuty: Boolean) {
    val context = LocalContext.current
    var data by remember { mutableStateOf<StaffTables?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var onlyMine by remember { mutableStateOf(false) }
    var missing by remember { mutableStateOf<Pair<WebsiteTable, TableOrder>?>(null) }
    val ringNow by rememberUpdatedState(onDuty)
    fun apply(j: String?, e: String?) {
        error = e
        val was = data
        val now = j?.let { runCatching { StaffTables.from(it) }.getOrNull() } ?: return
        data = now
        val fresh = ringsFor(now.tables).filter { (key, _) -> OrderAlertTracker.markIfNew(key) }
        // what is on the screen when it opens is seen already
        if (was != null && ringNow && fresh.isNotEmpty()) OrderAlarmService.startAlarm(context, fresh[0].first, fresh[0].second, "Open the tables.", target = "tables", ringMs = 20_000)
    }
    val live = remember { LiveScreen("staff_tables_live", rpc, old = { rpc("staff_tables", emptyMap(), it) }) }
    fun load() = live.load { j, e -> if (!busy) apply(j, e); !busy }
    fun act(name: String, body: Map<String, Any?>) {
        OrderAlarmService.stopAlarm(context); busy = true
        rpc(name, body) { j, e -> busy = false; if (e == null) apply(j, null) else { error = e; rpc("staff_tables", emptyMap()) { k, _ -> k?.let { apply(it, e) } } } }
    }
    LaunchedEffect(Unit) { while (true) { load(); delay(6_000) } }

    val d = data
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        error?.let { item { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 14.sp) } }
        if (d == null) { if (error == null) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }; return@LazyColumn }
        if (d.tables.any { it.mine }) item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(selected = !onlyMine, onClick = { onlyMine = false }, label = { Text("All tables") })
                FilterChip(selected = onlyMine, onClick = { onlyMine = true }, label = { Text("My tables") })
            }
        }
        val shown = if (onlyMine) d.tables.filter { it.mine } else d.tables
        shown.forEach { t -> items(t.checks, key = { "check-" + it.id }) { o ->
            GuestCheckCard(t, o, busy, onHere = { act("table_guest_here", mapOf("p_order_id" to o.id)) }, onMissing = { missing = t to o })
        } }
        items(shown.flatMap { it.calls }.sortedBy { it.at }, key = { "call-" + it.id }) { c -> TableCallRow(c) { act("table_call_done", mapOf("p_call_id" to c.id)) } }
        if (shown.isEmpty()) item { Text("The owner has not added tables yet.", color = Color(0xFF66736A)) }
        items(shown.sortedByDescending { t -> if (t.orders.any { it.status == "ready" && !it.served }) 2 else if (t.busy) 1 else 0 }, key = { it.id }) { t ->
            LiveTableCard(t, d.tables, TableRights(bill = d.canBill, cancel = d.canCancel, kitchen = me.canOrders), busy, ::act, onStep = { o, step ->
                busy = true
                rpc(if (step == "confirmed") "table_guest_here" else "staff_set_order_status", if (step == "confirmed") mapOf("p_order_id" to o.id) else mapOf("p_order_id" to o.id, "p_status" to step)) { _, e -> busy = false; error = e; load() }
            })
        }
        if (d.tables.isNotEmpty()) item { Text("Table code: tell it to guests who sit at the table. Then they can order without a check. It changes after every bill.", fontSize = 13.sp, fontWeight = FontWeight.Medium, color = Color(0xFF66736A)) }
    }
    missing?.let { (t, o) -> NobodyHereDialog(t, o, onYes = { missing = null; act("table_guest_missing", mapOf("p_order_id" to o.id)) }) { missing = null } }
}
