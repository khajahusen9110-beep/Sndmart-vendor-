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

private val Muted = Color(0xFF66736A)
private val Line = Color(0xFFECE5D5)
private val OkGreen = Color(0xFF177A48)

private val STYLES = listOf("white" to "White background", "studio" to "Studio grey", "clean" to "Clean and bright")

/** The AI puts a product's photo on a new background; the vendor sees it first and keeps it or not. A photo costs AI credits. */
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
            Text("📸 Photo background", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            Text("AI changes the background of a product photo. The product stays the same. See it first and use it if you like it. 1 photo = ${ai.left?.costLabel("photo") ?: "5 credits"}.", fontSize = 13.sp, color = Muted)
            if (!t.photosAllowed) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("🔒 This is in the ${t.toolsPlan} plan.", fontSize = 13.sp, color = Muted, modifier = Modifier.weight(1f))
                    TextButton(onClick = onOpenPlan) { Text("See plans") }
                }
                return@Column
            }
            val withPhoto = t.products.filter { it.hasPhoto }
            if (withPhoto.isEmpty()) { Text("No product has a photo. Add a photo in the Menu first.", fontSize = 13.sp, color = Muted); return@Column }
            var open by remember { mutableStateOf(false) }
            OutlinedButton(onClick = { open = true }, modifier = Modifier.fillMaxWidth()) { Text(product?.name ?: "Choose a product with a photo", maxLines = 1) }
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
                    if (a != null && bytes == null && err == null) message = "AI did not return a photo. Please try again."
                }
            }) { Text("Change the background") }
            if (busy) Text("AI is making the photo. It takes 10 to 40 seconds…", fontSize = 13.sp)
            bytes?.let { b ->
                val bmp = remember(b) { BitmapFactory.decodeByteArray(b, 0, b.size)?.asImageBitmap() }
                if (bmp != null) Image(bmp, contentDescription = "AI photo", contentScale = ContentScale.Fit, modifier = Modifier.fillMaxWidth().heightIn(max = 280.dp).clip(RoundedCornerShape(12.dp)))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(enabled = !busy, onClick = {
                        val p = product ?: return@Button
                        busy = true
                        // the app makes the photo small (like every product photo) and puts it in the shop's own folder
                        onUpload(b) { url, err ->
                            if (url == null) { busy = false; message = err ?: "The photo was not uploaded." }
                            else rpc("vendor_set_product_image", mapOf("p_product_id" to p.id, "p_url" to url)) { _, e -> busy = false; message = e ?: "Photo saved: ${p.name}"; if (e == null) bytes = null }
                        }
                    }) { Text("Use this photo") }
                    TextButton(enabled = !busy, onClick = { bytes = null }) { Text("No, thanks") }
                }
            }
            message?.let { Text(it, fontSize = 13.sp, color = if (it.startsWith("Photo saved")) OkGreen else MaterialTheme.colorScheme.error) }
        }
    }
}
