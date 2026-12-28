package com.example.ui.website

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.KnName
import org.json.JSONObject

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val OkGreen = Color(0xFF16A34A)

/** Kannada names of products, sizes and the vendor's own groups: the website shows them when a customer picks ಕನ್ನಡ. */
@Composable
fun WebsiteKannadaCard(ai: WebsiteAiActions, rpc: WebsiteRpc) {
    var items by remember { mutableStateOf<List<KnName>?>(null) }
    var editing by remember { mutableStateOf<List<KnName>?>(null) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    fun load() = rpc("vendor_get_translations", emptyMap()) { j, e -> if (e != null) message = e; j?.let { items = KnName.listFrom(JSONObject(it).optJSONArray("items")) } }
    LaunchedEffect(Unit) { load() }
    Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("ಕನ್ನಡ Website Kannada mein", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text("Customer website par ಕನ್ನಡ chune to products ke naam Kannada mein dikhenge. Har plan mein.", fontSize = 13.sp, color = Muted)
            val list = items
            if (list == null) { LinearProgressIndicator(Modifier.fillMaxWidth()); return@Column }
            val missing = list.count { it.kn.isBlank() }
            Text(if (missing == 0) "Sab ${list.size} naam Kannada mein hain." else "$missing / ${list.size} naam abhi Kannada mein nahi hain.", fontSize = 13.sp,
                color = if (missing == 0) OkGreen else Muted)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (missing > 0) Button(enabled = !busy, onClick = {
                    busy = true; message = null
                    ai.onAsk(mapOf("action" to "translate")) { a, err ->
                        busy = false; message = err
                        if (a != null && a.names.isNotEmpty()) {
                            val byId = a.names.associateBy { it.kind + it.id }
                            editing = list.map { byId[it.kind + it.id]?.let { n -> it.copy(kn = n.kn) } ?: it }
                        }
                    }
                }) { Text("AI se likhwayein") }
                OutlinedButton(enabled = !busy, onClick = { editing = list }) { Text("Khud likhein") }
            }
            if (busy) Text("AI Kannada naam likh raha hai…", fontSize = 13.sp)
            message?.let { Text(it, fontSize = 13.sp, color = if (it.startsWith("Save")) OkGreen else MaterialTheme.colorScheme.error) }
        }
    }
    editing?.let { start ->
        val rows = remember(start) { mutableStateListOf<KnName>().apply { addAll(start) } }
        var saving by remember { mutableStateOf(false) }
        AlertDialog(
            onDismissRequest = { if (!saving) editing = null },
            title = { Text("Kannada naam") },
            text = {
                LazyColumn(Modifier.heightIn(max = 460.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    item { Text("AI ke naam ek baar padh lein. Galat ho to badal dein.", fontSize = 12.sp, color = Muted) }
                    itemsIndexed(rows, key = { _, r -> r.kind + r.id }) { i, r ->
                        OutlinedTextField(value = r.kn, onValueChange = { rows[i] = r.copy(kn = it.take(120)) }, singleLine = true,
                            label = { Text(r.name, maxLines = 1) }, modifier = Modifier.fillMaxWidth())
                    }
                }
            },
            confirmButton = {
                Button(enabled = !saving, onClick = {
                    val changed = rows.filter { r -> items?.firstOrNull { it.kind == r.kind && it.id == r.id }?.kn != r.kn }
                    if (changed.isEmpty()) { editing = null; return@Button }
                    saving = true
                    rpc("vendor_save_translations", mapOf("p" to changed.map { mapOf("kind" to it.kind, "id" to it.id, "kn" to it.kn.trim()) })) { j, e ->
                        saving = false; message = e ?: "Save ho gaya: ${changed.size} naam"
                        if (e == null) { editing = null; j?.let { items = KnName.listFrom(JSONObject(it).optJSONArray("items")) } }
                    }
                }) { Text(if (saving) "Save ho raha hai…" else "Save karein") }
            },
            dismissButton = { TextButton(enabled = !saving, onClick = { editing = null }) { Text("Band karein") } }
        )
    }
}
