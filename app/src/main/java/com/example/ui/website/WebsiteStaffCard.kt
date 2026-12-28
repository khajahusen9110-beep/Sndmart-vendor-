package com.example.ui.website

import android.content.Intent
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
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
import com.example.data.model.StaffList

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)

/** The owner adds staff, sends the join code, changes the role or removes them. */
@Composable
fun WebsiteStaffCard(rpc: WebsiteRpc, onOpenPlan: () -> Unit) {
    val context = LocalContext.current
    var list by remember { mutableStateOf<StaffList?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var adding by remember { mutableStateOf(false) }
    var code by remember { mutableStateOf<Pair<String, String>?>(null) } // name to code
    fun apply(j: String?, e: String?) {
        error = e
        j?.let { runCatching { StaffList.from(it) }.getOrNull() }?.let { l ->
            list = l
            if (l.newCode != null) code = (l.staff.firstOrNull { it.id == l.codeFor }?.name ?: "Staff") to l.newCode
        }
    }
    LaunchedEffect(Unit) { rpc("vendor_list_staff", emptyMap(), ::apply) }
    Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("👥 Staff and permissions", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text("Staff log in to this app with their own number and see only the work of their role. Waiters see the tables, and their phone rings when a guest needs something. Your wallet, plan and settings stay with you.",
                fontSize = 13.sp, color = Muted)
            val l = list
            if (l == null) { if (error != null) Text(error!!, color = MaterialTheme.colorScheme.error) else LinearProgressIndicator(Modifier.fillMaxWidth()); return@Column }
            if (l.roles.isEmpty()) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("🔒 This is in the ${l.planName} plan.", fontSize = 13.sp, color = Muted, modifier = Modifier.weight(1f))
                    TextButton(onClick = onOpenPlan) { Text("See plans") }
                }
                return@Column
            }
            if (!l.allowed) Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Your plan has up to ${l.waiterLimit} waiters. Staff for orders and stock are in the ${l.planName} plan.", fontSize = 13.sp, color = Muted, modifier = Modifier.weight(1f))
                TextButton(onClick = onOpenPlan) { Text("See plans") }
            }
            l.staff.forEach { s ->
                Column {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("${s.name} · ${StaffList.roleName(s.role)}", fontWeight = FontWeight.SemiBold)
                            Text("${s.phone} · ${if (s.status == "active") (if (s.onDuty) "On duty" else "Joined") else if (s.codeValid) "Code sent, not joined yet" else "Code expired"}", fontSize = 12.sp, color = Muted)
                        }
                        var menu by remember { mutableStateOf(false) }
                        Box {
                            TextButton(onClick = { menu = true }) { Text("Change") }
                            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                l.roles.filter { it != s.role }.forEach { r ->
                                    DropdownMenuItem(text = { Text("Role: ${StaffList.roleName(r)}") }, onClick = { menu = false; rpc("vendor_set_staff_role", mapOf("p_staff_id" to s.id, "p_role" to r), ::apply) })
                                }
                                if (s.status == "invited") DropdownMenuItem(text = { Text("New code") }, onClick = { menu = false; rpc("vendor_staff_code", mapOf("p_staff_id" to s.id), ::apply) })
                                DropdownMenuItem(text = { Text("Remove from staff", color = MaterialTheme.colorScheme.error) }, onClick = { menu = false; rpc("vendor_remove_staff", mapOf("p_staff_id" to s.id), ::apply) })
                            }
                        }
                    }
                }
            }
            error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
            if (l.canAdd) OutlinedButton(onClick = { adding = true }) { Text("+ Add staff") }
        }
    }
    if (adding) {
        var name by remember { mutableStateOf("") }
        var phone by remember { mutableStateOf("") }
        val roles = list?.roles ?: emptyList()
        var role by remember { mutableStateOf(roles.firstOrNull() ?: "orders") }
        var busy by remember { mutableStateOf(false) }
        AlertDialog(
            onDismissRequest = { if (!busy) adding = false },
            title = { Text("Add staff") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(value = name, onValueChange = { name = it.take(60) }, singleLine = true, label = { Text("Name") }, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(value = phone, onValueChange = { phone = it.filter { c -> c.isDigit() || c == '+' || c == ' ' }.take(16) }, singleLine = true, label = { Text("Mobile number") },
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone), modifier = Modifier.fillMaxWidth())
                    roles.forEach { r ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            RadioButton(selected = role == r, onClick = { role = r })
                            Column { Text(StaffList.roleName(r), fontWeight = FontWeight.SemiBold); Text(StaffList.roleLine(r), fontSize = 12.sp, color = Muted) }
                        }
                    }
                }
            },
            confirmButton = { Button(enabled = !busy && name.isNotBlank() && phone.count(Char::isDigit) >= 10, onClick = {
                busy = true
                rpc("vendor_add_staff", mapOf("p_name" to name.trim(), "p_phone" to phone.trim(), "p_role" to role)) { j, e -> busy = false; apply(j, e); if (e == null) adding = false }
            }) { Text("Add") } },
            dismissButton = { TextButton(enabled = !busy, onClick = { adding = false }) { Text("Close") } }
        )
    }
    code?.let { (who, c) ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text("Code for $who: $c") },
            text = { Text("This code works for 48 hours and is shown only once. Send it to $who: open the Sndmart vendor app, tap \"Are you staff? Join with a code\", and enter your number and this code.", fontSize = 14.sp) },
            confirmButton = { Button(onClick = {
                val text = "Code to join as staff in the Sndmart vendor app: $c (valid for 48 hours). Open the app > \"Are you staff? Join with a code\"."
                context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply { type = "text/plain"; putExtra(Intent.EXTRA_TEXT, text) }, "Send the code"))
            }) { Text("Share") } },
            dismissButton = { TextButton(onClick = { code = null }) { Text("Done") } }
        )
    }
}
