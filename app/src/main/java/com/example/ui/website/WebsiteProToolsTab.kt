package com.example.ui.website

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.BulkPrices
import com.example.data.model.BulkProduct
import com.example.data.model.Integrations
import com.example.data.network.SupabaseClient
import com.example.util.WebsiteMath

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val OkGreen = Color(0xFF16A34A)

private fun copy(context: Context, text: String) {
    (context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager)?.setPrimaryClip(ClipData.newPlainText("Sndmart", text))
}

@Composable
private fun ProCard(title: String, subtitle: String, content: @Composable ColumnScope.() -> Unit) {
    Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title, fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text(subtitle, fontSize = 13.sp, color = Muted)
            content()
        }
    }
}

@Composable
private fun LockLine(plan: String, onOpenPlan: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("🔒 Ye $plan plan mein hai.", fontSize = 13.sp, color = Muted, modifier = Modifier.weight(1f))
        TextButton(onClick = onOpenPlan) { Text("Plan dekhein") }
    }
}

/** Wholesale rates, the Google Shopping feed and API keys. */
@Composable
fun WebsiteProToolsTab(rpc: WebsiteRpc, onOpenPlan: () -> Unit) {
    var bulk by remember { mutableStateOf<BulkPrices?>(null) }
    var links by remember { mutableStateOf<Integrations?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) {
        rpc("vendor_get_bulk_prices", emptyMap()) { j, e -> if (e != null) error = e; j?.let { bulk = runCatching { BulkPrices.from(it) }.getOrNull() } }
        rpc("vendor_get_integrations", emptyMap()) { j, e -> if (e != null) error = e; j?.let { links = runCatching { Integrations.from(it) }.getOrNull() } }
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        error?.let { item { Text(it, color = MaterialTheme.colorScheme.error) } }
        item { WebsiteStaffCard(rpc, onOpenPlan) }
        item { WebsiteBranchesCard(rpc, onOpenPlan) }
        item { bulk?.let { b -> WholesaleCard(b, rpc, onOpenPlan) { bulk = it } } ?: if (error == null) LinearProgressIndicator(Modifier.fillMaxWidth()) else Unit }
        links?.let { l ->
            item { FeedCard(l, rpc, onOpenPlan) { links = it } }
            item { ApiCard(l, rpc, onOpenPlan) { links = it } }
        }
    }
}

@Composable
private fun WholesaleCard(b: BulkPrices, rpc: WebsiteRpc, onOpenPlan: () -> Unit, onChanged: (BulkPrices) -> Unit) {
    var editing by remember { mutableStateOf<BulkProduct?>(null) }
    ProCard("📦 Wholesale rate", "Zyada maal lene par kam rate, jaise 10 ya zyada par Rs 55 ek. Website checkout mein apne aap lagta hai.") {
        if (!b.allowed) { LockLine(b.planName, onOpenPlan); return@ProCard }
        if (b.products.isEmpty()) Text("Bina size wale products par hi wholesale rate lagta hai.", fontSize = 13.sp, color = Muted)
        b.products.take(60).forEach { p ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(p.name, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                    Text(if (p.tiers.isEmpty()) "Rs ${WebsiteMath.plain(p.price)} · wholesale nahi"
                         else "Rs ${WebsiteMath.plain(p.price)} · " + p.tiers.joinToString(", ") { "${it.minQty}+ par Rs ${WebsiteMath.plain(it.price)}" },
                        fontSize = 12.sp, color = if (p.tiers.isEmpty()) Muted else OkGreen)
                }
                TextButton(onClick = { editing = p }) { Text(if (p.tiers.isEmpty()) "Rate lagayein" else "Badlein") }
            }
        }
        if (b.products.size > 60) Text("Pehle 60 product dikh rahe hain.", fontSize = 12.sp, color = Muted)
    }
    editing?.let { p -> WholesaleDialog(p, rpc, onClose = { editing = null }) { onChanged(it); editing = null } }
}

@Composable
private fun WholesaleDialog(p: BulkProduct, rpc: WebsiteRpc, onClose: () -> Unit, onSaved: (BulkPrices) -> Unit) {
    val rows = remember { mutableStateListOf<Pair<String, String>>().apply {
        p.tiers.forEach { add(it.minQty.toString() to WebsiteMath.plain(it.price)) }; while (size < 3) add("" to "")
    } }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    fun save(tiers: List<Map<String, Any>>) {
        busy = true; error = null
        rpc("vendor_save_bulk_price", mapOf("p_product_id" to p.id, "p_tiers" to tiers)) { j, e ->
            busy = false; error = e
            j?.let { runCatching { BulkPrices.from(it) }.getOrNull()?.let(onSaved) }
        }
    }
    AlertDialog(
        onDismissRequest = { if (!busy) onClose() },
        title = { Text(p.name) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("Normal rate Rs ${WebsiteMath.plain(p.price)}${p.unit?.let { " ($it)" } ?: ""}. Kitne ya zyada lene par kitna rate?", fontSize = 13.sp, color = Muted)
                rows.forEachIndexed { i, (q, r) ->
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        OutlinedTextField(value = q, onValueChange = { rows[i] = it.filter(Char::isDigit).take(6) to r }, singleLine = true, label = { Text("Kam se kam") },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.weight(1f))
                        OutlinedTextField(value = r, onValueChange = { rows[i] = q to it.take(9) }, singleLine = true, label = { Text("Rate Rs") },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), modifier = Modifier.weight(1f))
                    }
                }
                if (rows.size < 4) TextButton(onClick = { rows.add("" to "") }) { Text("+ Ek aur rate") }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
            }
        },
        confirmButton = {
            Button(enabled = !busy, onClick = {
                val (tiers, problem) = BulkPrices.parse(rows.toList(), p.price)
                if (tiers == null) error = problem else save(tiers.map { mapOf("min_qty" to it.minQty, "price" to it.price) })
            }) { Text(if (busy) "Save ho raha hai…" else "Save karein") }
        },
        dismissButton = {
            Row {
                if (p.tiers.isNotEmpty()) TextButton(enabled = !busy, onClick = { save(emptyList()) }) { Text("Hatayein") }
                TextButton(enabled = !busy, onClick = onClose) { Text("Band karein") }
            }
        }
    )
}

@Composable
private fun FeedCard(l: Integrations, rpc: WebsiteRpc, onOpenPlan: () -> Unit, onChanged: (Integrations) -> Unit) {
    val context = LocalContext.current
    var busy by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf<String?>(null) }
    ProCard("🛍️ Google Shopping feed", "Aapke products ki list Google ke format mein. Google Merchant Center mein ye link daalne se products Google par dikh sakte hain.") {
        if (!l.feedAllowed) { LockLine(l.feedPlan, onOpenPlan); return@ProCard }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(if (l.feedOn) "Chalu hai" else "Band hai", fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            Switch(checked = l.feedOn, enabled = !busy, onCheckedChange = { on ->
                busy = true; note = null
                rpc("vendor_set_feed", mapOf("p_on" to on)) { j, e -> busy = false; note = e; j?.let { runCatching { Integrations.from(it) }.getOrNull()?.let(onChanged) } }
            })
        }
        if (l.feedOn) {
            val url = l.feedUrl(SupabaseClient.resolveBaseUrl())
            Text(url, fontSize = 12.sp, fontFamily = FontFamily.Monospace)
            TextButton(onClick = { copy(context, url); note = "Link copy ho gaya" }) { Text("Link copy karein") }
            Text("Website live honi chahiye. Google mein account aap khud banate hain.", fontSize = 12.sp, color = Muted)
        }
        note?.let { Text(it, fontSize = 13.sp, color = if (it.startsWith("Link")) OkGreen else MaterialTheme.colorScheme.error) }
    }
}

@Composable
private fun ApiCard(l: Integrations, rpc: WebsiteRpc, onOpenPlan: () -> Unit, onChanged: (Integrations) -> Unit) {
    val context = LocalContext.current
    var name by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var shownKey by remember { mutableStateOf<String?>(null) }
    ProCard("🔑 API keys", "Apne billing ya stock software se orders aur products padhne ke liye. Sirf padh sakte hain, badal nahi sakte.") {
        if (!l.apiAllowed) { LockLine(l.apiPlan, onOpenPlan); return@ProCard }
        Text("Address: ${l.apiUrl(SupabaseClient.resolveBaseUrl())}?resource=orders", fontSize = 12.sp, fontFamily = FontFamily.Monospace)
        Text("Header: x-api-key", fontSize = 12.sp, fontFamily = FontFamily.Monospace)
        l.keys.forEach { k ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(k.name, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                    Text("${k.prefix}…  ·  ${k.lastUsedAt?.let { "aakhri use ${it.take(10)}" } ?: "abhi use nahi hui"}", fontSize = 12.sp, color = Muted)
                }
                TextButton(enabled = !busy, onClick = {
                    busy = true; error = null
                    rpc("vendor_revoke_api_key", mapOf("p_id" to k.id)) { j, e -> busy = false; error = e; j?.let { runCatching { Integrations.from(it) }.getOrNull()?.let { n -> onChanged(l.copy(keys = n.keys, newKey = null)) } } }
                }) { Text("Band karein", color = MaterialTheme.colorScheme.error) }
            }
        }
        OutlinedTextField(value = name, onValueChange = { name = it.take(40) }, singleLine = true, label = { Text("Nayi key ka naam, jaise Tally") }, modifier = Modifier.fillMaxWidth())
        Button(enabled = !busy && name.isNotBlank() && l.keys.size < 5, onClick = {
            busy = true; error = null
            rpc("vendor_create_api_key", mapOf("p_name" to name.trim())) { j, e ->
                busy = false; error = e
                j?.let { runCatching { Integrations.from(it) }.getOrNull()?.let { n -> shownKey = n.newKey; name = ""; onChanged(l.copy(keys = n.keys, newKey = null)) } }
            }
        }) { Text("Key banayein") }
        error?.let { Text(it, fontSize = 13.sp, color = MaterialTheme.colorScheme.error) }
    }
    shownKey?.let { key ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text("Nayi API key") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Ye key sirf ek baar dikhegi. Copy karke apne software mein daalein. Kisi aur ko na dein.", fontSize = 13.sp)
                    Text(key, fontFamily = FontFamily.Monospace, fontSize = 13.sp)
                }
            },
            confirmButton = { Button(onClick = { copy(context, key) }) { Text("Copy karein") } },
            dismissButton = { TextButton(onClick = { shownKey = null }) { Text("Ho gaya") } }
        )
    }
}
