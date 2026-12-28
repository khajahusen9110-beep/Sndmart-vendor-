package com.example.ui.website

import android.content.Intent
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.BranchNumbers
import com.example.data.model.Branches
import com.example.util.WebsiteMath
import org.json.JSONObject

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val OkGreen = Color(0xFF16A34A)

private fun nums(n: BranchNumbers) = "Today ${n.todayOrders} orders, Rs ${WebsiteMath.plain(n.todaySales)} · 7 days ${n.weekOrders} orders, Rs ${WebsiteMath.plain(n.weekSales)}" +
    if (n.open > 0) " · ${n.open} in progress" else ""

/** The main shop sees every branch; another shop joins a main shop with its code. */
@Composable
fun WebsiteBranchesCard(rpc: WebsiteRpc, onOpenPlan: () -> Unit) {
    val context = LocalContext.current
    var b by remember { mutableStateOf<Branches?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var note by remember { mutableStateOf<String?>(null) }
    var joining by remember { mutableStateOf(false) }
    var code by remember { mutableStateOf<String?>(null) }
    val shopName = b?.myName ?: "your shop"
    fun apply(j: String?, e: String?) { error = e; j?.let { runCatching { Branches.from(it) }.getOrNull() }?.let { x -> b = x; if (x.newCode != null) code = x.newCode } }
    LaunchedEffect(Unit) { rpc("vendor_list_branches", emptyMap(), ::apply) }
    Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("🏬 Many branches in one account", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text("The main shop sees the orders and sales of every branch in one place, and can set the same rates for products with the same name. Every branch keeps its own login, orders, wallet and payouts.",
                fontSize = 13.sp, color = Muted)
            val x = b
            if (x == null) { if (error != null) Text(error!!, color = MaterialTheme.colorScheme.error) else LinearProgressIndicator(Modifier.fillMaxWidth()); return@Column }
            if (x.role == "branch") {
                Text("This shop is a branch of \"${x.mainName}\".", fontWeight = FontWeight.SemiBold)
                TextButton(onClick = { rpc("vendor_remove_branch", mapOf("p_branch_vendor_id" to null), ::apply) }) { Text("Leave the group", color = MaterialTheme.colorScheme.error) }
                return@Column
            }
            if (x.allowed) {
                x.main?.let { Text("$shopName (main): ${nums(it)}", fontSize = 13.sp) }
                x.branches.forEach { br ->
                    Column {
                        Text("${br.name}${br.city?.let { " · $it" } ?: ""}${if (br.isOpen) "" else " · closed"}", fontWeight = FontWeight.SemiBold)
                        Text(nums(br.numbers), fontSize = 12.sp, color = Muted)
                        Row {
                            TextButton(onClick = { rpc("vendor_sync_branch_prices", mapOf("p_branch_vendor_id" to br.vendorId)) { j, e ->
                                note = e ?: "${br.name}: rates changed for ${j?.let { JSONObject(it).optInt("changed") } ?: 0} products" } }) { Text("Use the main shop's rates") }
                            TextButton(onClick = { rpc("vendor_remove_branch", mapOf("p_branch_vendor_id" to br.vendorId), ::apply) }) { Text("Remove", color = MaterialTheme.colorScheme.error) }
                        }
                    }
                }
                Button(onClick = { rpc("vendor_branch_code", emptyMap(), ::apply) }) { Text(if (x.codeValid) "New branch code" else "Code to add a branch") }
            } else Row(verticalAlignment = Alignment.CenterVertically) {
                Text("🔒 Adding branches is in the ${x.planName} plan.", fontSize = 13.sp, color = Muted, modifier = Modifier.weight(1f))
                TextButton(onClick = onOpenPlan) { Text("See plans") }
            }
            if (x.branches.isEmpty()) TextButton(onClick = { joining = true }) { Text("Is this shop a branch of a main shop? Enter the code") }
            note?.let { Text(it, fontSize = 13.sp, color = OkGreen) }
            error?.let { Text(it, fontSize = 13.sp, color = MaterialTheme.colorScheme.error) }
        }
    }
    code?.let { c ->
        AlertDialog(onDismissRequest = {}, title = { Text("Branch code: $c") },
            text = { Text("Valid for 48 hours and shown only once. The branch owner opens the Sndmart vendor app, goes to Website > Pro tools > Many branches, and enters \"$shopName\" and this code.", fontSize = 14.sp) },
            confirmButton = { Button(onClick = {
                val text = "Code to join \"$shopName\" as a branch on Sndmart: $c (valid for 48 hours). Vendor app > Website > Pro tools > Many branches."
                context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply { type = "text/plain"; putExtra(Intent.EXTRA_TEXT, text) }, "Send the code"))
            }) { Text("Share") } },
            dismissButton = { TextButton(onClick = { code = null }) { Text("Done") } })
    }
    if (joining) {
        var main by remember { mutableStateOf("") }
        var c by remember { mutableStateOf("") }
        var busy by remember { mutableStateOf(false) }
        var err by remember { mutableStateOf<String?>(null) }
        AlertDialog(onDismissRequest = { if (!busy) joining = false }, title = { Text("Join as a branch") },
            text = { Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("After joining, the main shop can see your orders and sales, and can change the rates of products with the same name.", fontSize = 13.sp, color = Muted)
                OutlinedTextField(value = main, onValueChange = { main = it.take(80) }, singleLine = true, label = { Text("Name of the main shop") }, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = c, onValueChange = { c = it.uppercase().filter(Char::isLetterOrDigit).take(8) }, singleLine = true, label = { Text("Code") }, modifier = Modifier.fillMaxWidth())
                err?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
            } },
            confirmButton = { Button(enabled = !busy && main.isNotBlank() && c.length == 8, onClick = {
                busy = true
                rpc("vendor_join_branch", mapOf("p_main_name" to main.trim(), "p_code" to c)) { j, e ->
                    busy = false
                    val problem = e ?: j?.let { JSONObject(it).optString("error").takeIf { s -> s.isNotBlank() } }
                    if (problem != null) err = problem else { joining = false; rpc("vendor_list_branches", emptyMap(), ::apply) }
                }
            }) { Text("Join") } },
            dismissButton = { TextButton(enabled = !busy, onClick = { joining = false }) { Text("Close") } })
    }
}
