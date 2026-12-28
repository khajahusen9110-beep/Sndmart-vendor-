package com.example.ui.website

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.*
import com.example.ui.LocalVendorLabels
import com.example.util.WebsiteMath

/** Asks the AI (the body of the website-ai function). The callback gets the answer, or a message in plain words. */
data class WebsiteAiActions(val left: WebsiteAiLeft?, val onAsk: (Map<String, Any?>, (WebsiteAiAnswer?, String?) -> Unit) -> Unit, val onOpenPlan: () -> Unit)

private val Muted = Color(0xFF64748B)
private val AiInk = Color(0xFF4338CA)
private val AiSoft = Color(0xFFEEF2FF)

private fun colorOf(hex: String?): Color = if (hex != null && hex.isNotBlank() && WebsiteMath.isValidColor(hex)) Color(("FF" + hex.removePrefix("#")).toLong(16)) else Color.LightGray

@Composable
private fun LeftLine(left: WebsiteAiLeft?, onOpenPlan: () -> Unit) {
    if (left == null) return
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(if (left.credits > 0) "Is mahine ${left.monthLeft} baaki + ${left.credits} credits" else "Is mahine ${left.monthLeft} baaki", fontSize = 12.sp, color = Muted, modifier = Modifier.weight(1f))
        if (left.left == 0) TextButton(onClick = onOpenPlan) { Text("Credits lein") }
    }
}

/**
 * The vendor says in any language how the website should look; the AI makes three complete designs, or changes the current one.
 * onTry puts a design in the draft and opens the preview. beforeEdit saves the draft first (its callback gets the error, if any),
 * so the AI changes what the vendor sees.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun WebsiteAiDesigner(actions: WebsiteAiActions, enabled: Boolean, hasDesign: Boolean, beforeEdit: ((String?) -> Unit) -> Unit, onTry: (WebsiteAiDesign) -> Unit) {
    val shop = LocalVendorLabels.current.isShop
    var words by rememberSaveable { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var designs by remember { mutableStateOf<List<WebsiteAiDesign>>(emptyList()) }
    var error by remember { mutableStateOf<String?>(null) }
    fun ask(mode: String) {
        busy = true; error = null
        actions.onAsk(mapOf("action" to "design", "mode" to mode, "words" to words.trim())) { a, err ->
            busy = false; error = err
            if (a != null) designs = a.designs
        }
    }
    Surface(shape = RoundedCornerShape(16.dp), color = AiSoft, border = BorderStroke(1.dp, Color(0xFFC7D2FE)), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("✨ AI designer", fontWeight = FontWeight.ExtraBold, fontSize = 17.sp, color = AiInk)
            Text("Apni bhasha mein likhein ki website kaisi chahiye: Hindi, Kannada, English ya Hinglish.", fontSize = 13.sp, color = Muted)
            OutlinedTextField(value = words, onValueChange = { words = it.take(400) }, minLines = 2, modifier = Modifier.fillMaxWidth(),
                placeholder = { Text(if (shop) "Jaise: hara aur safed, saaf suthra, offers upar dikhein" else "Jaise: royal look, laal aur sunehra, badi biryani photo", fontSize = 14.sp) })
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                (if (shop) listOf("Taaza aur hara", "Simple aur tez", "Tyohaar wala look") else listOf("Royal, laal aur sunehra", "Street food, bold", "Ghar jaisa, halka rang")).forEach { t ->
                    AssistChip(onClick = { words = t }, label = { Text(t, fontSize = 12.sp) })
                }
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(enabled = enabled && !busy && words.trim().length >= 3, onClick = { ask("new") }) { Text("3 design banayein") }
                if (hasDesign) OutlinedButton(enabled = enabled && !busy && words.trim().length >= 3, onClick = { busy = true; beforeEdit { err -> if (err == null) ask("edit") else { busy = false; error = err } } }) { Text("Abhi wale mein badlein") }
            }
            if (busy) Row(verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                Text("AI design bana raha hai, 10 se 40 second lagte hain…", fontSize = 13.sp, modifier = Modifier.padding(start = 8.dp))
            }
            error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
            if (designs.isNotEmpty()) LazyRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) { items(designs) { d -> DesignCard(d, enabled && !busy) { onTry(d) } } }
            LeftLine(actions.left, actions.onOpenPlan)
        }
    }
}

@Composable
private fun DesignCard(d: WebsiteAiDesign, enabled: Boolean, onTry: () -> Unit) {
    val x = d.design
    Surface(shape = RoundedCornerShape(14.dp), color = Color.White, border = BorderStroke(1.dp, Color(0xFFE2E8F0)), modifier = Modifier.width(230.dp)) {
        Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            // a small drawing of the look: header, banner, cards and button in its colours
            Column(Modifier.fillMaxWidth().height(110.dp).background(colorOf(x.background), RoundedCornerShape(10.dp)).border(1.dp, Color(0xFFE2E8F0), RoundedCornerShape(10.dp)).padding(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Box(Modifier.fillMaxWidth().height(38.dp).background(colorOf(x.primary), RoundedCornerShape(6.dp)), contentAlignment = if (x.look["hero_align"] == "center") Alignment.Center else Alignment.CenterStart) {
                    Text(x.heroTitle ?: d.name, color = if (colorOf(x.primary).let { 0.299 * it.red + 0.587 * it.green + 0.114 * it.blue } > 0.62) Color(0xFF111827) else Color.White,
                        fontSize = 11.sp, fontWeight = FontWeight.Bold, maxLines = 2, modifier = Modifier.padding(horizontal = 6.dp))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    repeat(if (x.menuStyle == "grid") 3 else 1) { Box(Modifier.weight(1f).height(30.dp).background(colorOf(x.text).copy(alpha = 0.12f), RoundedCornerShape(if (x.look["photos"] == "round") 12.dp else 4.dp))) }
                }
                Box(Modifier.width(56.dp).height(12.dp).background(colorOf(x.accent), if (x.buttonStyle == "pill") CircleShape else RoundedCornerShape(if (x.buttonStyle == "square") 0.dp else 4.dp)))
            }
            Text(d.name, fontWeight = FontWeight.Bold)
            d.how?.let { Text("AI ne kaise banaya: $it", fontSize = 12.sp, color = Muted) }
            Button(enabled = enabled, onClick = onTry, modifier = Modifier.fillMaxWidth()) { Text("Lagakar dekhein") }
        }
    }
}

/** "AI se likhwayein" next to a text field; kind = tagline, about, announcement or banner. */
@Composable
fun WebsiteAiWriteButton(kind: String, actions: WebsiteAiActions, onPick: (WebsiteAiText) -> Unit) {
    var open by remember { mutableStateOf(false) }
    TextButton(onClick = { open = true }, contentPadding = PaddingValues(horizontal = 4.dp)) { Text("✨ AI se likhwayein", color = AiInk) }
    if (!open) return
    var words by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var texts by remember { mutableStateOf<List<WebsiteAiText>>(emptyList()) }
    var error by remember { mutableStateOf<String?>(null) }
    AlertDialog(
        onDismissRequest = { if (!busy) open = false },
        title = { Text(when (kind) { "about" -> "About us likhwayein"; "announcement" -> "Offer line likhwayein"; "banner" -> "Banner likhwayein"; else -> "Ek line likhwayein" }) },
        text = {
            Column(Modifier.heightIn(max = 460.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(value = words, onValueChange = { words = it.take(300) }, minLines = 2, modifier = Modifier.fillMaxWidth(),
                    label = { Text("Kya batana hai? (apni bhasha mein)") })
                if (busy) Row(verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp); Text("AI likh raha hai…", modifier = Modifier.padding(start = 8.dp))
                }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
                if (texts.isNotEmpty()) Text("Jo pasand aaye us par tap karein:", fontSize = 13.sp, color = Muted)
                texts.forEach { t ->
                    Surface(shape = RoundedCornerShape(10.dp), color = AiSoft, modifier = Modifier.fillMaxWidth().clickable { onPick(t); open = false }) {
                        Column(Modifier.padding(10.dp)) {
                            Text(t.text, fontWeight = if (t.subtitle != null) FontWeight.Bold else FontWeight.Normal, fontSize = 14.sp)
                            t.subtitle?.let { Text(it, fontSize = 13.sp) }
                            t.button?.let { Text("[ $it ]", fontSize = 12.sp, color = AiInk) }
                        }
                    }
                }
                LeftLine(actions.left) { open = false; actions.onOpenPlan() }
            }
        },
        confirmButton = {
            Button(enabled = !busy, onClick = {
                busy = true; error = null
                actions.onAsk(mapOf("action" to "write", "kind" to kind, "words" to words.trim())) { a, err -> busy = false; error = err; if (a != null) texts = a.texts }
            }) { Text(if (texts.isEmpty()) "Likhwayein" else "Naye likhwayein") }
        },
        dismissButton = { TextButton(enabled = !busy, onClick = { open = false }) { Text("Band karein") } }
    )
}

/** Plan tab: this month's AI uses, bought credits, and buying more. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun WebsiteAiCredits(left: WebsiteAiLeft, walletAvailable: Double, actions: WebsitePlanActions) {
    var pack by rememberSaveable { mutableIntStateOf(0) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var askWallet by remember { mutableStateOf(false) }
    val n = if (pack in left.packs) pack else left.packs.firstOrNull() ?: 0
    val total = left.creditPrice * n
    if (askWallet) AlertDialog(
        onDismissRequest = { askWallet = false },
        title = { Text("Wallet se ${WebsiteMath.rupees(total)} payment?") },
        text = { Text("$n AI credits milenge.") },
        confirmButton = { TextButton(onClick = { askWallet = false; busy = true; message = null; actions.onPayFromWallet("ai_credits", n) { err -> busy = false; message = err ?: "$n credits mil gaye." } }) { Text("Haan, payment karein") } },
        dismissButton = { TextButton(onClick = { askWallet = false }) { Text("Nahi") } }
    )
    Surface(shape = RoundedCornerShape(16.dp), color = Color.White, border = BorderStroke(1.dp, Color(0xFFE2E8F0)), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("✨ AI designer aur writer", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text("Is mahine: ${left.monthLeft} / ${left.monthLimit} baaki. Kharide hue credits: ${left.credits}.", fontSize = 14.sp)
            Text("Pehle mahine wale use hote hain. Credits agle mahine bhi chalte hain.", fontSize = 12.sp, color = Muted)
            if (left.packs.isNotEmpty()) {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) { left.packs.forEach { p -> FilterChip(selected = p == n, onClick = { pack = p }, label = { Text("$p credits") }) } }
                Button(enabled = !busy, modifier = Modifier.fillMaxWidth(), onClick = { busy = true; message = null; actions.onPayOnline("ai_credits", n) { err -> busy = false; message = err } }) {
                    Text(if (busy) "Ruko…" else "UPI se ${WebsiteMath.rupees(total)} payment karein")
                }
                OutlinedButton(enabled = !busy && walletAvailable >= total, modifier = Modifier.fillMaxWidth(), onClick = { askWallet = true }) { Text("Wallet se (${WebsiteMath.rupees(walletAvailable.coerceAtLeast(0.0))} hai)") }
            }
            message?.let { Text(it, fontSize = 13.sp) }
        }
    }
}
