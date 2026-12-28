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
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.StaffList
import com.example.data.model.StaffMe
import com.example.data.model.StaffOrder
import com.example.data.model.StaffProduct
import com.example.util.WebsiteMath
import kotlinx.coroutines.delay
import org.json.JSONObject

/** Calls a server function by name; the callback gets the JSON or a message in plain words. */
typealias StaffRpc = (String, Map<String, Any?>, (String?, String?) -> Unit) -> Unit

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)

private fun statusName(s: String) = when (s) {
    "pending" -> "Naya (owner accept karega)"; "confirmed" -> "Accept ho gaya"; "preparing" -> "Ban raha hai"; "ready" -> "Ready"
    "out_for_delivery" -> "Delivery par"; "delivered" -> "Delivered"; "cancelled", "rejected" -> "Cancel"; else -> s
}

/** A new staff member: number, the shop's code and a new password. Or an existing account: sign in first. */
@Composable
fun StaffJoinScreen(onJoin: (String, String, String, (String?) -> Unit) -> Unit, onBack: () -> Unit, modifier: Modifier = Modifier) {
    var phone by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    Column(modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("Staff ke roop mein judein", fontWeight = FontWeight.ExtraBold, fontSize = 22.sp)
        Text("Dukaan ke owner ne aapka number daal kar jo 6 ank ka code diya hai, wo yahan daalein. Apna naya password chunein.", fontSize = 14.sp, color = Muted)
        OutlinedTextField(value = phone, onValueChange = { phone = it.filter { c -> c.isDigit() || c == '+' || c == ' ' }.take(16) }, singleLine = true,
            label = { Text("Mobile number") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone), modifier = Modifier.fillMaxWidth())
        OutlinedTextField(value = code, onValueChange = { code = it.filter(Char::isDigit).take(6) }, singleLine = true,
            label = { Text("Dukaan ka code") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword), modifier = Modifier.fillMaxWidth())
        OutlinedTextField(value = password, onValueChange = { password = it.take(72) }, singleLine = true, label = { Text("Naya password (8 akshar ya zyada)") },
            visualTransformation = PasswordVisualTransformation(), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password), modifier = Modifier.fillMaxWidth())
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 14.sp) }
        Button(enabled = !busy && phone.count(Char::isDigit) >= 10 && code.length == 6 && password.length >= 8, modifier = Modifier.fillMaxWidth(), onClick = {
            busy = true; error = null
            onJoin(phone.trim(), code, password) { e -> busy = false; error = e }
        }) { Text(if (busy) "Jud rahe hain…" else "Judein") }
        Text("Is number par pehle se account hai? Wapas jaa kar usi password se login karein, phir code daalein.", fontSize = 13.sp, color = Muted)
        TextButton(onClick = onBack) { Text("Wapas login par") }
    }
}

/** Signed in, but not linked to a shop: the code from the owner links this account. */
@Composable
fun NoShopScreen(onAccept: (String, (String?) -> Unit) -> Unit, onLogout: () -> Unit, modifier: Modifier = Modifier) {
    var code by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    Column(modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("Is account ki koi dukaan nahi hai", fontWeight = FontWeight.ExtraBold, fontSize = 20.sp)
        Text("Aap kisi dukaan ke staff hain to owner se mila 6 ank ka code daalein. Apni dukaan banani hai to logout karke Register karein.", fontSize = 14.sp, color = Muted)
        OutlinedTextField(value = code, onValueChange = { code = it.filter(Char::isDigit).take(6) }, singleLine = true, label = { Text("Dukaan ka code") },
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword), modifier = Modifier.fillMaxWidth())
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 14.sp) }
        Button(enabled = !busy && code.length == 6, modifier = Modifier.fillMaxWidth(), onClick = { busy = true; error = null; onAccept(code) { e -> busy = false; error = e } }) { Text("Dukaan se judein") }
        TextButton(onClick = onLogout) { Text("Logout") }
    }
}

/** The staff member's app: only the screens their role allows. */
@Composable
fun StaffHome(me: StaffMe, rpc: StaffRpc, onLogout: () -> Unit, modifier: Modifier = Modifier) {
    val tabs = buildList { if (me.canOrders) add("Orders"); if (me.canStock) add("Stock"); if (me.canNumbers) add("Aaj") }
    var tab by remember { mutableStateOf(tabs.firstOrNull() ?: "Orders") }
    Column(modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(me.vendorName, fontWeight = FontWeight.ExtraBold, fontSize = 18.sp)
                Text("${me.name} · ${StaffList.roleName(me.role)} staff", fontSize = 13.sp, color = Muted)
            }
            TextButton(onClick = onLogout) { Text("Logout") }
        }
        if (!me.planOk) {
            Text("Dukaan ka plan khatam ho gaya hai, isliye staff screens band hain. Owner se baat karein.", modifier = Modifier.padding(16.dp), color = MaterialTheme.colorScheme.error)
            return@Column
        }
        if (tabs.size > 1) TabRow(selectedTabIndex = tabs.indexOf(tab).coerceAtLeast(0)) {
            tabs.forEach { t -> Tab(selected = t == tab, onClick = { tab = t }, text = { Text(t, fontWeight = FontWeight.Bold) }) }
        }
        when (tab) {
            "Orders" -> StaffOrdersTab(rpc)
            "Stock" -> StaffStockTab(rpc)
            else -> StaffTodayTab(rpc)
        }
    }
}

@Composable
private fun StaffOrdersTab(rpc: StaffRpc) {
    var orders by remember { mutableStateOf<List<StaffOrder>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf<String?>(null) }
    fun load() = rpc("staff_list_orders", emptyMap()) { j, e -> error = e; j?.let { orders = runCatching { StaffOrder.listFrom(it) }.getOrNull() } }
    // new orders show up on their own while this screen is open
    LaunchedEffect(Unit) { while (true) { load(); delay(20_000) } }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        error?.let { item { Text(it, color = MaterialTheme.colorScheme.error) } }
        val list = orders
        if (list == null) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
        else if (list.isEmpty()) item { Text("Aaj abhi koi order nahi.", color = Muted) }
        else items(list, key = { it.id }) { o ->
            Surface(shape = RoundedCornerShape(12.dp), border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("#${o.number}", fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                        Text(statusName(o.status), fontSize = 13.sp, color = Muted)
                    }
                    Text("${if (o.channel == "website") "Website" else "App"} · ${if (o.pickup) "Pickup" else "Delivery"} · ${o.createdAt.drop(11).take(5)}", fontSize = 12.sp, color = Muted)
                    o.items.forEach { i -> Text("${WebsiteMath.plain(i.quantity)} × ${i.name}${i.size?.let { " ($it)" } ?: ""}${i.note?.let { " · $it" } ?: ""}", fontSize = 14.sp) }
                    o.note?.let { Text("Note: $it", fontSize = 13.sp) }
                    o.nextStep?.let { step ->
                        Button(enabled = busy == null, onClick = {
                            busy = o.id
                            rpc("staff_set_order_status", mapOf("p_order_id" to o.id, "p_status" to step)) { j, e -> busy = null; error = e; j?.let { orders = runCatching { StaffOrder.listFrom(it) }.getOrNull() } }
                        }) { Text(if (step == "preparing") "Banana shuru" else "Ready hai") }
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
        OutlinedTextField(value = query, onValueChange = { query = it }, singleLine = true, placeholder = { Text("Product dhoondhein") }, modifier = Modifier.fillMaxWidth())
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
            text = { OutlinedTextField(value = count, onValueChange = { count = it.filter { c -> c.isDigit() || c == '.' }.take(9) }, singleLine = true, label = { Text("Kitna stock hai") },
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal)) },
            confirmButton = { Button(enabled = count.toDoubleOrNull() != null, onClick = {
                rpc("staff_set_product", mapOf("p_product_id" to p.id, "p_available" to p.available, "p_stock" to count.toDouble())) { j, e -> apply(j, e); editing = null }
            }) { Text("Save") } },
            dismissButton = { TextButton(onClick = { editing = null }) { Text("Band karein") } }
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
            Text("Aaj", fontWeight = FontWeight.ExtraBold, fontSize = 18.sp)
            Text("Delivered orders: ${t.optInt("orders")}")
            Text("Abhi chal rahe: ${t.optInt("open")}")
            Text("Cancel: ${t.optInt("cancelled")}")
            Text("Sale (items): Rs ${WebsiteMath.plain(t.optDouble("sales", 0.0))}", fontWeight = FontWeight.Bold)
        } ?: if (error == null) LinearProgressIndicator(Modifier.fillMaxWidth()) else Unit
    }
}
