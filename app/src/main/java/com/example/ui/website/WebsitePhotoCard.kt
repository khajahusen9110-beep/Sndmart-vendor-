package com.example.ui.website

import android.graphics.BitmapFactory
import android.util.Base64
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.AiProduct
import com.example.data.model.WebsiteAiTools

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val OkGreen = Color(0xFF16A34A)

private val STYLES = listOf("white" to "Safed background", "studio" to "Studio grey", "clean" to "Saaf aur chamakdar")

/** The AI puts a product's photo on a new background; the vendor sees it first and keeps it or not. 1 photo = 1 AI use. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun WebsitePhotoCard(t: WebsiteAiTools, ai: WebsiteAiActions, rpc: WebsiteRpc, onUpload: (ByteArray, (String?, String?) -> Unit) -> Unit, onOpenPlan: () -> Unit) {
    var product by remember { mutableStateOf<AiProduct?>(null) }
    var style by remember { mutableStateOf("white") }
    var busy by remember { mutableStateOf(false) }
    var bytes by remember { mutableStateOf<ByteArray?>(null) }
    var message by remember { mutableStateOf<String?>(null) }
    Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("📸 Photo ka background", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text("AI product ki photo ka background badalta hai. Product waisa hi rehta hai. Pehle dekhein, pasand aaye to lagayein. 1 photo = 1 AI use.", fontSize = 13.sp, color = Muted)
            if (!t.photosAllowed) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("🔒 Ye ${t.toolsPlan} plan mein hai.", fontSize = 13.sp, color = Muted, modifier = Modifier.weight(1f))
                    TextButton(onClick = onOpenPlan) { Text("Plan dekhein") }
                }
                return@Column
            }
            val withPhoto = t.products.filter { it.hasPhoto }
            if (withPhoto.isEmpty()) { Text("Kisi product mein photo nahi hai. Pehle Menu mein photo daalein.", fontSize = 13.sp, color = Muted); return@Column }
            var open by remember { mutableStateOf(false) }
            OutlinedButton(onClick = { open = true }, modifier = Modifier.fillMaxWidth()) { Text(product?.name ?: "Photo wala product chunein", maxLines = 1) }
            DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                withPhoto.take(100).forEach { p -> DropdownMenuItem(text = { Text(p.name) }, onClick = { product = p; bytes = null; message = null; open = false }) }
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                STYLES.forEach { (k, label) -> FilterChip(selected = style == k, onClick = { style = k }, label = { Text(label) }) }
            }
            Button(enabled = !busy && product != null, onClick = {
                busy = true; message = null; bytes = null
                ai.onAsk(mapOf("action" to "photo", "product_id" to product!!.id, "style" to style)) { a, err ->
                    busy = false; message = err
                    a?.image?.let { (_, data) -> bytes = runCatching { Base64.decode(data, Base64.DEFAULT) }.getOrNull() }
                    if (a != null && bytes == null && err == null) message = "AI se photo nahi aayi. Dobara koshish karein."
                }
            }) { Text("Background badlein") }
            if (busy) Text("AI photo bana raha hai, 10 se 40 second…", fontSize = 13.sp)
            bytes?.let { b ->
                val bmp = remember(b) { BitmapFactory.decodeByteArray(b, 0, b.size)?.asImageBitmap() }
                if (bmp != null) Image(bmp, contentDescription = "AI photo", contentScale = ContentScale.Fit, modifier = Modifier.fillMaxWidth().heightIn(max = 280.dp).clip(RoundedCornerShape(12.dp)))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(enabled = !busy, onClick = {
                        val p = product ?: return@Button
                        busy = true
                        // the app makes the photo small (like every product photo) and puts it in the shop's own folder
                        onUpload(b) { url, err ->
                            if (url == null) { busy = false; message = err ?: "Photo upload nahi hui." }
                            else rpc("vendor_set_product_image", mapOf("p_product_id" to p.id, "p_url" to url)) { _, e -> busy = false; message = e ?: "Photo lag gayi: ${p.name}"; if (e == null) bytes = null }
                        }
                    }) { Text("Ye photo lagayein") }
                    TextButton(enabled = !busy, onClick = { bytes = null }) { Text("Nahi chahiye") }
                }
            }
            message?.let { Text(it, fontSize = 13.sp, color = if (it.startsWith("Photo lag")) OkGreen else MaterialTheme.colorScheme.error) }
        }
    }
}
