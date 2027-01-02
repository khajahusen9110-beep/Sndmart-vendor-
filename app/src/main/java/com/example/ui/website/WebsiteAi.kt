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
import com.example.util.WebsiteMath

/** Asks the AI (the body of the website-ai function). The callback gets the answer, or a message in plain words. */
data class WebsiteAiActions(val left: WebsiteAiLeft?, val onAsk: (Map<String, Any?>, (WebsiteAiAnswer?, String?) -> Unit) -> Unit, val onOpenPlan: () -> Unit)

private val Muted = Color(0xFF66736A)
private val AiInk = Color(0xFF1B6670)
private val AiSoft = Color(0xFFE1EFF0)

private fun colorOf(hex: String?): Color = if (hex != null && hex.isNotBlank() && WebsiteMath.isValidColor(hex)) Color(("FF" + hex.removePrefix("#")).toLong(16)) else Color.LightGray

@Composable
internal fun WebsiteAiLeftLine(left: WebsiteAiLeft?, need: Int, onOpenPlan: () -> Unit) {
    if (left == null) return
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("${left.left} AI ${if (left.left == 1) "credit" else "credits"} left", fontSize = 12.sp, color = Muted, modifier = Modifier.weight(1f))
        if (left.left < need) TextButton(onClick = onOpenPlan) { Text("Recharge") }
    }
}

/** " (5 credits)" behind a button's words; nothing while the prices are not loaded */
internal fun WebsiteAiLeft?.costNote(kind: String): String = if (this == null || costs.isEmpty()) "" else " (${costLabel(kind)})"

/**
 * The vendor says in any language how the website should look; the AI makes three complete designs, or changes the current one.
 * onTry puts a design in the draft and opens the preview. beforeEdit saves the draft first (its callback gets the error, if any),
 * so the AI changes what the vendor sees.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun WebsiteAiDesigner(actions: WebsiteAiActions, enabled: Boolean, hasDesign: Boolean, looks: List<String>, beforeEdit: ((String?) -> Unit) -> Unit, onTry: (WebsiteAiDesign) -> Unit) {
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
    Surface(shape = RoundedCornerShape(16.dp), color = AiSoft, border = BorderStroke(1.dp, Color(0xFFBFDFE2)), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("✨ AI designer", fontWeight = FontWeight.ExtraBold, fontSize = 17.sp, color = AiInk)
            Text("Describe the website you want in your own words, in English or ಕನ್ನಡ.", fontSize = 13.sp, color = Muted)
            OutlinedTextField(value = words, onValueChange = { words = it.take(400) }, minLines = 2, modifier = Modifier.fillMaxWidth(),
                placeholder = { Text("For example: ${looks.first()}", fontSize = 14.sp) })
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                looks.forEach { t ->
                    AssistChip(onClick = { words = t }, label = { Text(t, fontSize = 12.sp) })
                }
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(enabled = enabled && !busy && words.trim().length >= 3, onClick = { ask("new") }) { Text("Create 3 designs" + actions.left.costNote("design")) }
                if (hasDesign) OutlinedButton(enabled = enabled && !busy && words.trim().length >= 3, onClick = { busy = true; beforeEdit { err -> if (err == null) ask("edit") else { busy = false; error = err } } }) { Text("Change the current one" + actions.left.costNote("edit")) }
            }
            if (busy) Row(verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                Text("AI is making the designs. It takes 10 to 40 seconds…", fontSize = 13.sp, modifier = Modifier.padding(start = 8.dp))
            }
            error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
            if (designs.isNotEmpty()) LazyRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) { items(designs) { d -> DesignCard(d, enabled && !busy) { onTry(d) } } }
            WebsiteAiLeftLine(actions.left, actions.left?.cost("design") ?: 0, actions.onOpenPlan)
        }
    }
}

@Composable
private fun DesignCard(d: WebsiteAiDesign, enabled: Boolean, onTry: () -> Unit) {
    val x = d.design
    Surface(shape = RoundedCornerShape(14.dp), color = Color.White, border = BorderStroke(1.dp, Color(0xFFECE5D5)), modifier = Modifier.width(230.dp)) {
        Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            // a small drawing of the look: header, banner, cards and button in its colours
            Column(Modifier.fillMaxWidth().height(110.dp).background(colorOf(x.background), RoundedCornerShape(10.dp)).border(1.dp, Color(0xFFECE5D5), RoundedCornerShape(10.dp)).padding(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Box(Modifier.fillMaxWidth().height(38.dp).background(colorOf(x.primary), RoundedCornerShape(6.dp)), contentAlignment = if (x.look["hero_align"] == "center") Alignment.Center else Alignment.CenterStart) {
                    Text(x.heroTitle ?: d.name, color = if (colorOf(x.primary).let { 0.299 * it.red + 0.587 * it.green + 0.114 * it.blue } > 0.62) Color(0xFF17241C) else Color.White,
                        fontSize = 11.sp, fontWeight = FontWeight.Bold, maxLines = 2, modifier = Modifier.padding(horizontal = 6.dp))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    repeat(if (x.menuStyle == "grid") 3 else 1) { Box(Modifier.weight(1f).height(30.dp).background(colorOf(x.text).copy(alpha = 0.12f), RoundedCornerShape(if (x.look["photos"] == "round") 12.dp else 4.dp))) }
                }
                Box(Modifier.width(56.dp).height(12.dp).background(colorOf(x.accent), if (x.buttonStyle == "pill") CircleShape else RoundedCornerShape(if (x.buttonStyle == "square") 0.dp else 4.dp)))
            }
            Text(d.name, fontWeight = FontWeight.Bold)
            d.how?.let { Text("How AI made it: $it", fontSize = 12.sp, color = Muted) }
            Button(enabled = enabled, onClick = onTry, modifier = Modifier.fillMaxWidth()) { Text("Try it") }
        }
    }
}

/** "AI se likhwayein" next to a text field; kind = tagline, about, announcement or banner. */
@Composable
fun WebsiteAiWriteButton(kind: String, actions: WebsiteAiActions, onPick: (WebsiteAiText) -> Unit) {
    var open by remember { mutableStateOf(false) }
    TextButton(onClick = { open = true }, contentPadding = PaddingValues(horizontal = 4.dp)) { Text("✨ Write with AI", color = AiInk) }
    if (!open) return
    var words by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var texts by remember { mutableStateOf<List<WebsiteAiText>>(emptyList()) }
    var error by remember { mutableStateOf<String?>(null) }
    AlertDialog(
        onDismissRequest = { if (!busy) open = false },
        title = { Text(when (kind) { "about" -> "Write About us"; "announcement" -> "Write an offer line"; "banner" -> "Write the banner"; "seo" -> "Write the Google search text"; else -> "Write one line" }) },
        text = {
            Column(Modifier.heightIn(max = 460.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(value = words, onValueChange = { words = it.take(300) }, minLines = 2, modifier = Modifier.fillMaxWidth(),
                    label = { Text("What should it say? (English or ಕನ್ನಡ)") })
                if (busy) Row(verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp); Text("AI is writing…", modifier = Modifier.padding(start = 8.dp))
                }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
                if (texts.isNotEmpty()) Text("Tap the one you like:", fontSize = 13.sp, color = Muted)
                texts.forEach { t ->
                    Surface(shape = RoundedCornerShape(10.dp), color = AiSoft, modifier = Modifier.fillMaxWidth().clickable { onPick(t); open = false }) {
                        Column(Modifier.padding(10.dp)) {
                            Text(t.text, fontWeight = if (t.subtitle != null) FontWeight.Bold else FontWeight.Normal, fontSize = 14.sp)
                            t.subtitle?.let { Text(it, fontSize = 13.sp) }
                            t.button?.let { Text("[ $it ]", fontSize = 12.sp, color = AiInk) }
                        }
                    }
                }
                WebsiteAiLeftLine(actions.left, actions.left?.cost("write") ?: 0) { open = false; actions.onOpenPlan() }
            }
        },
        confirmButton = {
            Button(enabled = !busy, onClick = {
                busy = true; error = null
                actions.onAsk(mapOf("action" to "write", "kind" to kind, "words" to words.trim())) { a, err -> busy = false; error = err; if (a != null) texts = a.texts }
            }) { Text((if (texts.isEmpty()) "Write" else "Write new ones") + actions.left.costNote("write")) }
        },
        dismissButton = { TextButton(enabled = !busy, onClick = { open = false }) { Text("Close") } }
    )
}
