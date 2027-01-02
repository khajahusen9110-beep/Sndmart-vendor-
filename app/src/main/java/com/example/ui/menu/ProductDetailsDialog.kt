package com.example.ui.menu

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import com.example.data.model.ProductDetails
import com.example.util.ImageShrink
import com.example.util.WebsiteIdeas
import kotlinx.coroutines.launch

/** How the product form reaches the extra photos and details of a product (its page on the shop's website). */
data class ProductDetailsActions(
    val onLoad: (productId: String, onDone: (ProductDetails?, String?) -> Unit) -> Unit,
    val onSave: (productId: String, details: ProductDetails, onDone: (String?) -> Unit) -> Unit
)

private val Muted = Color(0xFF66736A)

/** More photos (5) and details (size, material, warranty…) of one product. */
@Composable
fun ProductDetailsDialog(
    productId: String,
    productName: String,
    categoryKey: String?,
    actions: ProductDetailsActions,
    onUploadPhoto: (fileName: String, bytes: ByteArray, mimeType: String, onDone: (Boolean, String?, String?) -> Unit) -> Unit,
    onClose: () -> Unit
) {
    var details by remember { mutableStateOf<ProductDetails?>(null) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(productId) { actions.onLoad(productId) { d, err -> details = d; error = err } }
    AlertDialog(
        onDismissRequest = { if (!busy) onClose() },
        title = { Text("Website: photos and details") },
        text = {
            val d = details
            when {
                d != null -> ProductDetailsForm(d, productName, categoryKey, busy, error, { details = it; error = null }, { busy = it }, { error = it }, onUploadPhoto)
                error != null -> Text(error ?: "", color = MaterialTheme.colorScheme.error)
                else -> CircularProgressIndicator()
            }
        },
        confirmButton = {
            Button(enabled = !busy && details != null, onClick = {
                busy = true; error = null
                actions.onSave(productId, details ?: ProductDetails()) { err -> busy = false; if (err == null) onClose() else error = err }
            }) { Text(if (busy) "Please wait…" else "Save") }
        },
        dismissButton = { TextButton(enabled = !busy, onClick = onClose) { Text("Close") } }
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ProductDetailsForm(
    d: ProductDetails,
    productName: String,
    categoryKey: String?,
    busy: Boolean,
    error: String?,
    onChange: (ProductDetails) -> Unit,
    onBusy: (Boolean) -> Unit,
    onError: (String?) -> Unit,
    onUploadPhoto: (String, ByteArray, String, (Boolean, String?, String?) -> Unit) -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val latest by rememberUpdatedState(d)   // the upload ends later: add to what is there then
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri: Uri? ->
        if (uri != null) scope.launch {
            onBusy(true); onError(null)
            val bytes = ImageShrink.shrink(context, uri, maxSide = 1200, quality = 85)
            if (bytes == null) { onBusy(false); onError("This photo cannot be opened. Please choose another one."); return@launch }
            onUploadPhoto("detail-${System.currentTimeMillis()}.jpg", bytes, "image/jpeg") { ok, url, err ->
                onBusy(false)
                if (ok && url != null) onChange(latest.copy(photos = (latest.photos + url).distinct().take(ProductDetails.MAX_PHOTOS)))
                else onError(err ?: "The photo was not uploaded.")
            }
        }
    }
    fun row(i: Int, value: Pair<String, String>) = onChange(d.copy(specs = d.specs.mapIndexed { n, x -> if (n == i) value else x }))
    Column(Modifier.heightIn(max = 520.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("$productName has its own page on your website. The photos and details here are shown there.", fontSize = 13.sp, color = Muted)
        Text("More photos (${d.photos.size}/${ProductDetails.MAX_PHOTOS})")
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            d.photos.forEach { url ->
                Box(Modifier.size(72.dp)) {
                    AsyncImage(model = url, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize().background(Color(0xFFF4F0E4), RoundedCornerShape(10.dp)))
                    Surface(shape = CircleShape, color = Color.Black.copy(alpha = 0.6f), modifier = Modifier.align(Alignment.TopEnd).padding(2.dp).size(24.dp).clickable { onChange(d.copy(photos = d.photos - url)) }) {
                        Box { Text("×", color = Color.White, modifier = Modifier.align(Alignment.Center)) }
                    }
                }
            }
        }
        if (d.photos.size < ProductDetails.MAX_PHOTOS) OutlinedButton(enabled = !busy, onClick = { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }) { Text("Add a photo") }
        HorizontalDivider()
        Text("Details (${d.specs.size}/${ProductDetails.MAX_SPECS})")
        if (d.specs.size < ProductDetails.MAX_SPECS) {
            Text("Tap to add:", fontSize = 12.sp, color = Muted)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                WebsiteIdeas.forShop(categoryKey).specs.filter { s -> d.specs.none { it.first.equals(s, ignoreCase = true) } }.forEach { s ->
                    AssistChip(onClick = { onChange(d.copy(specs = d.specs + (s to ""))) }, label = { Text(s, fontSize = 12.sp) })
                }
                AssistChip(onClick = { onChange(d.copy(specs = d.specs + ("" to ""))) }, label = { Text("+ Your own", fontSize = 12.sp) })
            }
        }
        d.specs.forEachIndexed { i, (k, v) ->
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                OutlinedTextField(value = k, onValueChange = { row(i, it.take(30) to v) }, singleLine = true, label = { Text("Detail") }, modifier = Modifier.weight(1f))
                OutlinedTextField(value = v, onValueChange = { row(i, k to it.take(80)) }, singleLine = true, label = { Text("Value") }, modifier = Modifier.weight(1.3f))
                Text("×", fontSize = 20.sp, color = Muted, modifier = Modifier.clickable { onChange(d.copy(specs = d.specs.filterIndexed { n, _ -> n != i })) }.padding(8.dp))
            }
        }
        if (busy) Row(verticalAlignment = Alignment.CenterVertically) { CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp); Text("Please wait…", fontSize = 13.sp, modifier = Modifier.padding(start = 8.dp)) }
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
    }
}
