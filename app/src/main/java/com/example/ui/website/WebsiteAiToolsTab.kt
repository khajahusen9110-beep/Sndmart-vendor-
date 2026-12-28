package com.example.ui.website

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.AiProduct
import com.example.data.model.WebsiteAiText
import com.example.data.model.WebsiteAiTip
import com.example.data.model.WebsiteAiTools

private val Muted = Color(0xFF64748B)
private val AiInk = Color(0xFF4338CA)
private val AiSoft = Color(0xFFEEF2FF)
private val Line = Color(0xFFE2E8F0)

private fun shareText(context: Context, text: String) {
    val send = Intent(Intent.ACTION_SEND).apply { type = "text/plain"; putExtra(Intent.EXTRA_TEXT, text) }
    context.startActivity(Intent.createChooser(send, "Share"))
}

private fun copyText(context: Context, text: String) {
    (context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager)?.setPrimaryClip(ClipData.newPlainText("Sndmart", text))
}

@Composable
private fun ToolCard(title: String, subtitle: String, content: @Composable ColumnScope.() -> Unit) {
    Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title, fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text(subtitle, fontSize = 13.sp, color = Muted)
            content()
        }
    }
}

@Composable
private fun Locked(plan: String, onOpenPlan: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("🔒 Ye $plan plan mein hai.", fontSize = 13.sp, color = Muted, modifier = Modifier.weight(1f))
        TextButton(onClick = onOpenPlan) { Text("Plan dekhein") }
    }
}

@Composable
private fun Busy(line: String) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
        Text(line, fontSize = 13.sp, modifier = Modifier.padding(start = 8.dp))
    }
}

/** Picks one product, or none when [optional]. */
@Composable
private fun ProductChoice(products: List<AiProduct>, picked: AiProduct?, optional: Boolean, onPick: (AiProduct?) -> Unit) {
    var open by remember { mutableStateOf(false) }
    OutlinedButton(onClick = { open = true }, modifier = Modifier.fillMaxWidth()) {
        Text(picked?.name ?: if (optional) "Product chunein (zaroori nahi)" else "Product chunein", maxLines = 1)
    }
    if (!open) return
    var query by remember { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = { open = false },
        title = { Text("Product chunein") },
        text = {
            Column {
                OutlinedTextField(value = query, onValueChange = { query = it }, singleLine = true, placeholder = { Text("Dhoondhein") }, modifier = Modifier.fillMaxWidth())
                LazyColumn(Modifier.heightIn(max = 360.dp)) {
                    if (optional) item { Text("Koi product nahi", modifier = Modifier.fillMaxWidth().clickable { onPick(null); open = false }.padding(vertical = 10.dp), color = Muted) }
                    items(products.filter { query.isBlank() || it.name.contains(query.trim(), ignoreCase = true) }, key = { it.id }) { p ->
                        Row(Modifier.fillMaxWidth().clickable { onPick(p); open = false }.padding(vertical = 10.dp)) {
                            Text(p.name, modifier = Modifier.weight(1f))
                            if (!p.hasDescription) Text("description nahi", fontSize = 11.sp, color = Muted)
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { open = false }) { Text("Band karein") } }
    )
}

@Composable
private fun Option(text: String, content: @Composable RowScope.() -> Unit) {
    Surface(shape = RoundedCornerShape(10.dp), color = AiSoft, modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(10.dp)) {
            Text(text, fontSize = 14.sp)
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp), content = content)
        }
    }
}

/**
 * AI tools for the vendor: product descriptions, posts and WhatsApp messages, tips from the vendor's own numbers,
 * and the helper that answers customers on the website. Every AI answer is one AI use; the vendor decides what to keep.
 */
@Composable
fun WebsiteAiToolsTab(ai: WebsiteAiActions, rpc: WebsiteRpc, onUpload: (ByteArray, (String?, String?) -> Unit) -> Unit, onOpenPlan: () -> Unit) {
    val context = LocalContext.current
    var tools by remember { mutableStateOf<WebsiteAiTools?>(null) }
    var loadError by remember { mutableStateOf<String?>(null) }
    fun load() = rpc("vendor_get_ai_tools", emptyMap()) { json, err -> loadError = err; json?.let { tools = runCatching { WebsiteAiTools.from(it) }.getOrNull() } }
    LaunchedEffect(Unit) { load() }
    val t = tools
    if (t == null) {
        Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
            if (loadError != null) Text(loadError!!, color = MaterialTheme.colorScheme.error) else CircularProgressIndicator()
        }
        return
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            val left = ai.left
            if (left != null) Text(
                (if (left.credits > 0) "AI uses: is mahine ${left.monthLeft} baaki + ${left.credits} credits" else "AI uses: is mahine ${left.monthLeft} baaki") +
                    ". Har jawab 1 use hai.", fontSize = 12.sp, color = Muted)
        }
        item { ProductTextCard(t, ai, rpc, onOpenPlan) { load() } }
        item { WebsitePhotoCard(t, ai, rpc, onUpload, onOpenPlan) }
        item { PostCard(t, ai, context, onOpenPlan) }
        item { TipsCard(t, ai, onOpenPlan) }
        item { HelperCard(t, rpc, onOpenPlan) { tools = it } }
        item { WebsiteKannadaCard(ai, rpc) }
    }
}

@Composable
private fun ProductTextCard(t: WebsiteAiTools, ai: WebsiteAiActions, rpc: WebsiteRpc, onOpenPlan: () -> Unit, onSaved: () -> Unit) {
    val context = LocalContext.current
    var product by remember { mutableStateOf<AiProduct?>(null) }
    var words by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var texts by remember { mutableStateOf<List<WebsiteAiText>>(emptyList()) }
    var message by remember { mutableStateOf<String?>(null) }
    ToolCard("✨ Product ka description", "AI product page ke liye 3 description likhega. Pasand wala save karein.") {
        if (!t.toolsAllowed) { Locked(t.toolsPlan, onOpenPlan); return@ToolCard }
        ProductChoice(t.products, product, optional = false) { product = it; texts = emptyList(); message = null }
        OutlinedTextField(value = words, onValueChange = { words = it.take(300) }, minLines = 1, modifier = Modifier.fillMaxWidth(),
            label = { Text("Kuch khaas? (zaroori nahi)") }, placeholder = { Text("Jaise: ghar jaisa swad, desi ghee") })
        Button(enabled = !busy && product != null, onClick = {
            busy = true; message = null
            ai.onAsk(mapOf("action" to "write", "kind" to "product", "product_id" to product!!.id, "words" to words.trim())) { a, err -> busy = false; message = err; if (a != null) texts = a.texts }
        }) { Text(if (texts.isEmpty()) "3 likhwayein" else "Naye likhwayein") }
        if (busy) Busy("AI likh raha hai…")
        message?.let { Text(it, fontSize = 13.sp, color = if (it.startsWith("Save")) Color(0xFF16A34A) else MaterialTheme.colorScheme.error) }
        texts.forEach { x ->
            Option(x.text) {
                TextButton(onClick = {
                    val p = product ?: return@TextButton
                    rpc("vendor_set_product_description", mapOf("p_product_id" to p.id, "p_text" to x.text)) { _, err -> message = err ?: "Save ho gaya: ${p.name}"; if (err == null) onSaved() }
                }) { Text("Product mein save karein") }
                TextButton(onClick = { copyText(context, x.text); message = "Save nahi, copy ho gaya" }) { Text("Copy") }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun PostCard(t: WebsiteAiTools, ai: WebsiteAiActions, context: Context, onOpenPlan: () -> Unit) {
    var kind by remember { mutableStateOf("social") }
    var product by remember { mutableStateOf<AiProduct?>(null) }
    var words by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var texts by remember { mutableStateOf<List<WebsiteAiText>>(emptyList()) }
    var error by remember { mutableStateOf<String?>(null) }
    ToolCard("📣 Post aur WhatsApp message", "Instagram, Facebook ya WhatsApp ke liye. AI kuch bhejta nahi: aap khud share karte hain.") {
        if (!t.toolsAllowed) { Locked(t.toolsPlan, onOpenPlan); return@ToolCard }
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(selected = kind == "social", onClick = { kind = "social"; texts = emptyList() }, label = { Text("Social post") })
            FilterChip(selected = kind == "whatsapp", onClick = { kind = "whatsapp"; texts = emptyList() }, label = { Text("WhatsApp message") })
        }
        ProductChoice(t.products, product, optional = true) { product = it }
        OutlinedTextField(value = words, onValueChange = { words = it.take(300) }, minLines = 2, modifier = Modifier.fillMaxWidth(),
            label = { Text("Kis baare mein? (apni bhasha mein)") }, placeholder = { Text("Jaise: Sunday ko biryani par 10% off") })
        Button(enabled = !busy && (product != null || words.trim().length >= 3), onClick = {
            busy = true; error = null
            ai.onAsk(mapOf("action" to "write", "kind" to kind, "product_id" to product?.id, "words" to words.trim())) { a, err -> busy = false; error = err; if (a != null) texts = a.texts }
        }) { Text(if (texts.isEmpty()) "3 likhwayein" else "Naye likhwayein") }
        if (busy) Busy("AI likh raha hai…")
        error?.let { Text(it, fontSize = 13.sp, color = MaterialTheme.colorScheme.error) }
        texts.forEach { x ->
            Option(x.text) {
                TextButton(onClick = { shareText(context, x.text) }) { Text("Share") }
                TextButton(onClick = { copyText(context, x.text) }) { Text("Copy") }
            }
        }
    }
}

@Composable
private fun TipsCard(t: WebsiteAiTools, ai: WebsiteAiActions, onOpenPlan: () -> Unit) {
    var busy by remember { mutableStateOf<String?>(null) }
    var tips by remember { mutableStateOf<List<WebsiteAiTip>>(emptyList()) }
    var error by remember { mutableStateOf<String?>(null) }
    fun ask(kind: String) {
        busy = kind; error = null
        ai.onAsk(mapOf("action" to "insights", "kind" to kind, "words" to "")) { a, err -> busy = null; error = err; if (a != null) tips = a.tips }
    }
    ToolCard("📈 Business tips", "AI aapke pichhle 30 din ke orders dekh kar batayega ki aage kya karein. Doosri dukaanon ka data AI ke paas nahi hai.") {
        if (!t.toolsAllowed) { Locked(t.toolsPlan, onOpenPlan); return@ToolCard }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(enabled = busy == null, onClick = { ask("growth") }) { Text("Zyada orders") }
            OutlinedButton(enabled = busy == null, onClick = { ask("pricing") }) { Text("Price aur offer") }
        }
        if (busy != null) Busy("AI aapke numbers dekh raha hai…")
        error?.let { Text(it, fontSize = 13.sp, color = MaterialTheme.colorScheme.error) }
        tips.forEachIndexed { i, tip ->
            Surface(shape = RoundedCornerShape(10.dp), color = AiSoft, modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text("${i + 1}. ${tip.title}", fontWeight = FontWeight.Bold, fontSize = 14.sp, color = AiInk)
                    tip.why?.let { Text(it, fontSize = 13.sp, color = Muted) }
                    tip.step?.let { Text(it, fontSize = 13.sp) }
                }
            }
        }
    }
}

@Composable
private fun HelperCard(t: WebsiteAiTools, rpc: WebsiteRpc, onOpenPlan: () -> Unit, onChanged: (WebsiteAiTools) -> Unit) {
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    ToolCard("💬 Website par AI helper", "Customer website par sawal poochhe (rate, timing, delivery, offer), AI aapki website ki jaankari se jawab dega. Order wo khud karta hai.") {
        if (!t.chatAllowed) { Locked(t.chatPlan, onOpenPlan); return@ToolCard }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(if (t.chatOn) "Chalu hai" else "Band hai", fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            Switch(checked = t.chatOn, enabled = !busy, onCheckedChange = { on ->
                busy = true; error = null
                rpc("vendor_set_ai_chat", mapOf("p_on" to on)) { json, err ->
                    busy = false; error = err
                    json?.let { j -> runCatching { WebsiteAiTools.from(j) }.getOrNull()?.let(onChanged) }
                }
            })
        }
        Text("Aaj ${t.chatUsedToday} / ${t.chatDailyLimit} jawab. Ye aapke AI uses se nahi katte.", fontSize = 12.sp, color = Muted)
        error?.let { Text(it, fontSize = 13.sp, color = MaterialTheme.colorScheme.error) }
    }
}
