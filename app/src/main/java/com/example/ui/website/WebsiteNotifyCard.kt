package com.example.ui.website

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.json.JSONObject

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val OkGreen = Color(0xFF16A34A)

/** An offer notification to the customers who follow this shop's offers on the website (1 a day, 3 a week). */
@Composable
fun WebsiteNotifyCard(rpc: WebsiteRpc, onOpenPlan: () -> Unit) {
    var info by remember { mutableStateOf<JSONObject?>(null) }
    var title by remember { mutableStateOf("") }
    var body by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    fun apply(j: String?, e: String?) { if (e != null) message = e; j?.let { info = runCatching { JSONObject(it) }.getOrNull() } }
    LaunchedEffect(Unit) { rpc("vendor_get_offer_notifications", emptyMap(), ::apply) }
    Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("🔔 Customers ko offer ki notification", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text("Jo customer website par \"Offers ki notification\" chalu karte hain, unhe aapka offer Sndmart notification mein milta hai. Din mein 1, hafte mein 3 tak.", fontSize = 13.sp, color = Muted)
            val i = info ?: run { if (message == null) LinearProgressIndicator(Modifier.fillMaxWidth()); message?.let { Text(it, color = MaterialTheme.colorScheme.error) }; return@Column }
            if (!i.optBoolean("allowed")) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("🔒 Ye ${i.optString("plan_name", "Growth")} plan mein hai.", fontSize = 13.sp, color = Muted, modifier = Modifier.weight(1f))
                    TextButton(onClick = onOpenPlan) { Text("Plan dekhein") }
                }
                return@Column
            }
            val followers = i.optInt("followers")
            Text("$followers customer follow karte hain · is hafte ${i.optInt("sent_week")} / 3 bheje", fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            OutlinedTextField(value = title, onValueChange = { title = it.take(50) }, singleLine = true, label = { Text("Heading (${title.length}/50)") },
                placeholder = { Text("Jaise: Aaj biryani par 10% off") }, modifier = Modifier.fillMaxWidth())
            OutlinedTextField(value = body, onValueChange = { body = it.take(150) }, minLines = 2, label = { Text("Message (${body.length}/150)") }, modifier = Modifier.fillMaxWidth())
            val blocked = i.optBoolean("sent_today") || i.optInt("sent_week") >= 3 || followers == 0
            if (i.optBoolean("sent_today")) Text("Aaj bhej chuke hain. Kal phir bhej sakte hain.", fontSize = 12.sp, color = Muted)
            Button(enabled = !busy && !blocked && title.isNotBlank() && body.isNotBlank(), onClick = { confirm = true }) { Text("Bhejne se pehle dekhein") }
            message?.let { Text(it, fontSize = 13.sp, color = if (it.startsWith("Bhej")) OkGreen else MaterialTheme.colorScheme.error) }
        }
    }
    if (confirm) {
        AlertDialog(
            onDismissRequest = { if (!busy) confirm = false },
            title = { Text("${info?.optInt("followers") ?: 0} customers ko bhejein?") },
            text = { Column { Text(title.trim(), fontWeight = FontWeight.Bold); Text(body.trim()); Text("Bhejne ke baad wapas nahi hoga.", fontSize = 12.sp, color = Muted) } },
            confirmButton = { Button(enabled = !busy, onClick = {
                busy = true; message = null
                rpc("vendor_send_offer_notification", mapOf("p_title" to title.trim(), "p_body" to body.trim())) { j, e ->
                    busy = false; confirm = false
                    if (e != null) message = e else { apply(j, null); message = "Bhej diya: ${j?.let { JSONObject(it).optInt("sent_to") } ?: 0} customers"; title = ""; body = "" }
                }
            }) { Text("Bhejein") } },
            dismissButton = { TextButton(enabled = !busy, onClick = { confirm = false }) { Text("Ruko") } }
        )
    }
}
