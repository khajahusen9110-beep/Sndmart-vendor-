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

/** A WhatsApp offer to the shop's own customers who said yes to WhatsApp offers; paid from the wallet per message. */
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
            Text("Aapke purane customers jinhone WhatsApp offers ke liye haan kaha hai, unhe Sndmart ke WhatsApp se aapka offer aur website ka link jaata hai. Har message ka paisa wallet se katta hai. 3 din mein ek baar.", fontSize = 13.sp, color = Muted)
            val i = info ?: run { if (message == null) LinearProgressIndicator(Modifier.fillMaxWidth()); message?.let { Text(it, color = MaterialTheme.colorScheme.error) }; return@Column }
            if (!i.optBoolean("allowed")) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("🔒 Ye ${i.optString("plan_name", "Growth")} plan mein hai.", fontSize = 13.sp, color = Muted, modifier = Modifier.weight(1f))
                    TextButton(onClick = onOpenPlan) { Text("Plan dekhein") }
                }
                return@Column
            }
            if (!i.optBoolean("ready")) { Text("Ye suvidha aapke sheher mein jald chalu hogi.", fontSize = 13.sp, color = Muted); return@Column }
            val n = i.optInt("audience").coerceAtMost(1000)
            val price = i.optDouble("price", 0.0)
            Text("$n customer · Rs ${WebsiteMath.plain(price)} har message · wallet Rs ${WebsiteMath.plain(i.optDouble("wallet", 0.0))}", fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            OutlinedTextField(value = offer, onValueChange = { offer = it.take(120) }, minLines = 2, label = { Text("Offer (${offer.length}/120)") },
                placeholder = { Text("Jaise: Is Sunday sabhi biryani par 10% off") }, modifier = Modifier.fillMaxWidth())
            val wait = if (i.isNull("next_at")) null else i.optString("next_at").take(10)
            wait?.let { Text("Agla campaign $it ke baad.", fontSize = 12.sp, color = Muted) }
            Button(enabled = !busy && wait == null && n > 0 && offer.isNotBlank(), onClick = { confirm = true }) { Text("Bhejne se pehle dekhein") }
            message?.let { Text(it, fontSize = 13.sp, color = if (it.startsWith("Bhej")) OkGreen else MaterialTheme.colorScheme.error) }
        }
    }
    if (confirm) {
        val n = info?.optInt("audience")?.coerceAtMost(1000) ?: 0
        val cost = n * (info?.optDouble("price", 0.0) ?: 0.0)
        AlertDialog(
            onDismissRequest = { if (!busy) confirm = false },
            title = { Text("$n customers ko WhatsApp bhejein?") },
            text = { Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(offer.trim())
                Text("Wallet se Rs ${WebsiteMath.plain(cost)} katenge. Bhejne ke baad wapas nahi hoga.", fontWeight = FontWeight.SemiBold)
            } },
            confirmButton = { Button(enabled = !busy, onClick = {
                busy = true; message = null
                rpc("vendor_send_whatsapp_campaign", mapOf("p_offer" to offer.trim(), "p_expected" to n)) { j, e ->
                    busy = false; confirm = false
                    if (e != null) message = e else { apply(j, null); message = "Bhej diya: $n customers, Rs ${WebsiteMath.plain(cost)}"; offer = "" }
                }
            }) { Text("Rs ${WebsiteMath.plain(cost)} dekar bhejein") } },
            dismissButton = { TextButton(enabled = !busy, onClick = { confirm = false }) { Text("Ruko") } }
        )
    }
}
