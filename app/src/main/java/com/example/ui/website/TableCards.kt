package com.example.ui.website

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.TableCall
import com.example.data.model.TableOrder
import com.example.data.model.WebsiteTable
import com.example.util.OrderAge
import com.example.util.WebsiteMath

// The tables of a hotel as they are now: used by the owner (My Website > Tables) and by the staff.

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val Call = Color(0xFFFFEDD5)
private val CallText = Color(0xFFC2410C)
private val Good = Color(0xFF15803D)

private fun age(at: String): String = OrderAge.label(OrderAge.minutesSince(at, System.currentTimeMillis()))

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

/** The first order of a guest: is somebody there? Nothing is cooked before the answer. */
@Composable
fun GuestCheckCard(table: WebsiteTable, order: TableOrder, busy: Boolean, onHere: () -> Unit, onMissing: () -> Unit) {
    Surface(shape = RoundedCornerShape(14.dp), color = Color(0xFFFFFBEB), border = BorderStroke(2.dp, Color(0xFFF59E0B)), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("👀 ${table.name}: is the guest there?", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp, modifier = Modifier.weight(1f))
                Text(age(order.at), fontSize = 12.sp, color = Muted)
            }
            Text("${order.customer} · ${order.guestLine}", fontSize = 14.sp)
            order.items.forEach { Text(it, fontSize = 14.sp, fontWeight = FontWeight.SemiBold) }
            order.note?.let { Text("Note: $it", fontSize = 13.sp, color = Muted) }
            Text("${WebsiteMath.rupees(order.total)}, ${if (order.payAt == "waiter") "cash to the waiter" else "paid at the counter"}", fontSize = 13.sp, color = Muted)
            if (order.near && order.warnings.isEmpty()) Text("✓ The phone is in the hotel", fontSize = 13.sp, fontWeight = FontWeight.Bold, color = Good)
            order.warnings.forEach { Text("⚠ $it", fontSize = 13.sp, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.error) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 4.dp)) {
                OutlinedButton(enabled = !busy, onClick = onMissing, modifier = Modifier.weight(1f)) { Text("Nobody here", color = MaterialTheme.colorScheme.error, fontWeight = FontWeight.Bold) }
                Button(enabled = !busy, onClick = onHere, modifier = Modifier.weight(1f)) { Text("Guest is here", fontWeight = FontWeight.Bold) }
            }
        }
    }
}

/** What the person who holds this phone may do at the tables. */
data class TableRights(val bill: Boolean, val cancel: Boolean, val kitchen: Boolean)

/**
 * One table: its orders, its bill and the code for the guests.
 * [act] calls a server function that answers with the new tables; [onStep] moves an order on in the kitchen.
 */
@Composable
fun LiveTableCard(table: WebsiteTable, all: List<WebsiteTable>, rights: TableRights, busy: Boolean, act: (String, Map<String, Any?>) -> Unit, onStep: (TableOrder, String) -> Unit, menu: @Composable () -> Unit = {}) {
    var closing by remember { mutableStateOf(false) }
    var moving by remember { mutableStateOf(false) }
    var cancelling by remember { mutableStateOf<TableOrder?>(null) }
    val orders = table.orders.filter { !it.mustCheck }
    val ready = orders.any { it.status == "ready" && !it.served }
    val end = Modifier.padding(end = 8.dp)
    Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(if (table.busy) 1.5.dp else 1.dp, if (table.hasNew) CallText else if (ready) Good else if (table.busy) MaterialTheme.colorScheme.primary else Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(start = 14.dp, end = 6.dp, top = 8.dp, bottom = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(table.name, fontWeight = FontWeight.ExtraBold, fontSize = 17.sp)
                    val who = when { table.mine -> "Your table"; table.waiter != null -> "Waiter: ${table.waiter}"; else -> null }
                    Text(listOfNotNull(if (!table.isOn) "QR code is off" else if (table.orders.isEmpty()) "Free" else if (table.orders.size == 1) "1 order" else "${table.orders.size} orders", who).joinToString(" · "), fontSize = 13.sp, color = Muted)
                }
                if (table.pin.isNotEmpty()) Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(horizontal = 6.dp)) {
                    Text("Table code", fontSize = 11.sp, color = Muted)
                    Text(table.pin, fontSize = 18.sp, fontWeight = FontWeight.ExtraBold, letterSpacing = 2.sp)
                }
                menu()
            }
            if (table.fakes >= 2) Text("⚠ ${table.fakes} orders without a guest today. Somebody has a photo of this QR code: a new QR code helps.", fontSize = 13.sp, color = MaterialTheme.colorScheme.error, modifier = end)
            orders.forEach { o ->
                HorizontalDivider(color = Line, modifier = end)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("${o.customer} · ${o.statusName}", fontWeight = FontWeight.SemiBold, fontSize = 14.sp, color = if (o.status == "pending") CallText else if (o.status == "ready" && !o.served) Good else Color.Unspecified)
                        o.items.forEach { Text(it, fontSize = 14.sp) }
                        o.note?.let { Text("Note: $it", fontSize = 13.sp, color = Muted) }
                        Text("#${o.number} · ${WebsiteMath.rupees(o.total)}${if (o.paid) " · paid by UPI" else ""}", fontSize = 12.sp, color = Muted)
                    }
                    Column(horizontalAlignment = Alignment.End, modifier = end) {
                        if (rights.kitchen && !o.served) o.nextStep?.let { (step, label) -> OutlinedButton(enabled = !busy, onClick = { onStep(o, step) }) { Text(label) } }
                        if (o.canServe && table.pin.isNotEmpty()) TextButton(enabled = !busy, onClick = { act("table_order_served", mapOf("p_order_id" to o.id)) }) { Text("Served", fontWeight = FontWeight.Bold) }
                        if (rights.cancel && o.status in setOf("confirmed", "preparing")) TextButton(enabled = !busy, onClick = { cancelling = o }) { Text("Cancel", color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
                    }
                }
            }
            if (orders.isNotEmpty()) {
                HorizontalDivider(color = Line, modifier = end)
                if (orders.any { it.payAt == "waiter" && !it.paid }) Text("💵 Wants to pay cash to the waiter", fontSize = 14.sp, fontWeight = FontWeight.Bold, color = CallText)
                Row(verticalAlignment = Alignment.CenterVertically, modifier = end) {
                    Column(Modifier.weight(1f)) {
                        if (table.due > 0 || !table.hasNew) Text("To collect: ${WebsiteMath.rupees(table.due)}", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
                        if (table.hasNew) Text(if (orders.any { it.status == "pending" }) "Accept the new order first." else "Check the new guest first.", fontSize = 13.sp, color = CallText)
                        if (table.paid > 0) Text("Paid by UPI: ${WebsiteMath.rupees(table.paid)}", fontSize = 13.sp, color = Muted)
                        if (!rights.bill && table.due > 0) Text("The guest pays at the counter.", fontSize = 13.sp, color = Muted)
                    }
                    if (table.pin.isNotEmpty()) TextButton(enabled = !busy, onClick = { moving = true }) { Text("Move") }
                    if (rights.bill) Button(enabled = !busy && !table.hasNew, onClick = { closing = true }) { Text("Close the bill") }
                }
            }
        }
    }
    if (closing) AlertDialog(
        onDismissRequest = { closing = false },
        title = { Text("Close the bill of ${table.name}?") },
        text = { Text(if (table.due > 0) "Collect ${WebsiteMath.rupees(table.due)} first. Then all orders of this table are finished and the table is free." else "Everything is paid. All orders of this table are finished and the table is free.") },
        confirmButton = { Button(onClick = { closing = false; act(if (table.pin.isEmpty()) "vendor_close_table" else "table_close", mapOf("p_table_id" to table.id, "p_due" to table.due)) }) { Text(if (table.due > 0) "Paid, close" else "Close") } },
        dismissButton = { TextButton(onClick = { closing = false }) { Text("Back") } }
    )
    if (moving) AlertDialog(
        onDismissRequest = { moving = false },
        title = { Text("Move the guests of ${table.name}") },
        text = {
            LazyColumn(Modifier.heightIn(max = 320.dp)) {
                items(all.filter { it.id != table.id && it.isOn }, key = { it.id }) { t ->
                    Row(Modifier.fillMaxWidth().clickable { moving = false; act("table_move", mapOf("p_from" to table.id, "p_to" to t.id)) }.padding(vertical = 12.dp)) {
                        Text(t.name, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f)); Text(if (t.orders.isEmpty()) "Free" else "Has orders", fontSize = 13.sp, color = Muted)
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = { moving = false }) { Text("Back") } }
    )
    cancelling?.let { o ->
        AlertDialog(
            onDismissRequest = { cancelling = null },
            title = { Text("Cancel order #${o.number}?") },
            text = { Text(o.items.joinToString("\n") + if (o.paid) "\n\nIt is paid by UPI: ${WebsiteMath.rupees(o.total)} goes back to the guest." else "") },
            confirmButton = { Button(onClick = { cancelling = null; act("table_order_cancel", mapOf("p_order_id" to o.id)) }) { Text("Cancel the order") } },
            dismissButton = { TextButton(onClick = { cancelling = null }) { Text("Back") } }
        )
    }
}

/** "Nobody here" cannot be taken back with one tap, so it asks once more. */
@Composable
fun NobodyHereDialog(table: WebsiteTable, order: TableOrder, onYes: () -> Unit, onBack: () -> Unit) = AlertDialog(
    onDismissRequest = onBack,
    title = { Text("Nobody at ${table.name}?") },
    text = { Text("The order of ${WebsiteMath.rupees(order.total)} is cancelled and nothing is cooked. This number and this phone cannot order to pay later in your hotel any more. The owner can allow them again.") },
    confirmButton = { Button(onClick = onYes) { Text("Yes, nobody is here") } },
    dismissButton = { TextButton(onClick = onBack) { Text("Back") } }
)
