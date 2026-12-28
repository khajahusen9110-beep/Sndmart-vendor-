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
import com.example.util.WebsiteMath
import org.json.JSONObject

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val OkGreen = Color(0xFF16A34A)

/** A WhatsApp offer to the shop's own customers who said yes to WhatsApp offers; one message per customer from the shop's recharge. */
@Composable
fun WebsiteWhatsappCard(rpc: WebsiteRpc, onOpenPlan: () -> Unit) {
    var info by remember { mutableStateOf<JSONObject?>(null) }
    var offer by remember { mutableStateOf("") }
    var confirm by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    fun apply(j: String?, e: String?) { if (e != null) message = e; j?.let { info = runCatching { JSONObject(it) }.getOrNull() } }
    LaunchedEffect(Unit) { rpc("vendor_get_whatsapp_campaigns", emptyMap(), ::apply) }
    Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("💬 WhatsApp offer campaign", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text("Your past customers who said yes to WhatsApp offers get your offer and the website link from Sndmart's WhatsApp. 1 customer = 1 message from your recharge. Once every 3 days.", fontSize = 13.sp, color = Muted)
            val i = info ?: run { if (message == null) LinearProgressIndicator(Modifier.fillMaxWidth()); message?.let { Text(it, color = MaterialTheme.colorScheme.error) }; return@Column }
            if (!i.optBoolean("allowed")) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("🔒 This is in the ${i.optString("plan_name", "Growth")} plan.", fontSize = 13.sp, color = Muted, modifier = Modifier.weight(1f))
                    TextButton(onClick = onOpenPlan) { Text("See plans") }
                }
                return@Column
            }
            if (!i.optBoolean("ready")) { Text("This starts soon in your city.", fontSize = 13.sp, color = Muted); return@Column }
            val n = i.optInt("audience").coerceAtMost(1000)
            val credits = i.optInt("credits")
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("$n customers • $credits messages left", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                TextButton(onClick = onOpenPlan) { Text("Recharge") }
            }
            OutlinedTextField(value = offer, onValueChange = { offer = it.take(120) }, minLines = 2, label = { Text("Offer (${offer.length}/120)") },
                placeholder = { Text("For example: 10% off on all biryani this Sunday") }, modifier = Modifier.fillMaxWidth())
            val wait = if (i.isNull("next_at")) null else i.optString("next_at").take(10)
            wait?.let { Text("Next campaign after $it.", fontSize = 12.sp, color = Muted) }
            if (n > credits) Text("You need ${n - credits} more messages. Recharge, then send.", fontSize = 12.sp, color = MaterialTheme.colorScheme.error)
            Button(enabled = !busy && wait == null && n > 0 && credits >= n && offer.isNotBlank(), onClick = { confirm = true }) { Text("Check before sending") }
            message?.let { Text(it, fontSize = 13.sp, color = if (it.startsWith("Sent")) OkGreen else MaterialTheme.colorScheme.error) }
            val past = i.optJSONArray("history")
            if (past != null && past.length() > 0) {
                HorizontalDivider(color = Line)
                for (k in 0 until minOf(past.length(), 5)) past.optJSONObject(k)?.let { c ->
                    Text("${WebsiteMath.niceDate(c.optString("at").take(10))}: ${c.optString("offer")}", fontSize = 13.sp, maxLines = 1)
                    Text("Sent to ${c.optInt("recipients")}" + (if (c.optInt("returned") > 0) ", ${c.optInt("returned")} not delivered (messages returned)" else ""), fontSize = 12.sp, color = Muted)
                }
            }
        }
    }
    if (confirm) {
        val n = info?.optInt("audience")?.coerceAtMost(1000) ?: 0
        AlertDialog(
            onDismissRequest = { if (!busy) confirm = false },
            title = { Text("Send a WhatsApp to $n customers?") },
            text = { Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(offer.trim())
                Text("This uses $n messages. Messages that are not delivered come back to you. A sent offer cannot be stopped.", fontWeight = FontWeight.SemiBold)
            } },
            confirmButton = { Button(enabled = !busy, onClick = {
                busy = true; message = null
                rpc("vendor_send_whatsapp_campaign", mapOf("p_offer" to offer.trim(), "p_expected" to n)) { j, e ->
                    busy = false; confirm = false
                    if (e != null) message = e else { apply(j, null); message = "Sent: $n customers"; offer = "" }
                }
            }) { Text("Send with $n messages") } },
            dismissButton = { TextButton(enabled = !busy, onClick = { confirm = false }) { Text("Wait") } }
        )
    }
}
