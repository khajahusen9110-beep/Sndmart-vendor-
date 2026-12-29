package com.example.ui.auth

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.RegistrationForm
import com.example.data.model.SelectedDocument
import com.example.ui.components.GoogleMapLocationPicker
import com.example.ui.theme.*
import com.example.ui.viewmodel.RegistrationUiState

/**
 * The application of a new hotel or shop, in three steps. Every change is saved on the server, so the owner can close the app and go on
 * later, on this or another phone, with the same number. [status] "rejected" = the owner corrects an application that was sent back.
 */
@Composable
fun RegisterShopScreen(
    state: RegistrationUiState,
    form: RegistrationForm,
    step: Int,
    onChange: ((RegistrationForm) -> RegistrationForm) -> Unit,
    onStep: (Int) -> Unit,
    onUpload: (license: Boolean, doc: SelectedDocument) -> Unit,
    onSubmit: () -> Unit,
    onLater: () -> Unit,
    onReloadLists: () -> Unit,
    modifier: Modifier = Modifier
) {
    val context = LocalContext.current
    val focus = LocalFocusManager.current
    var problem by remember { mutableStateOf<String?>(null) }
    var fileProblem by remember { mutableStateOf<String?>(null) }
    val scroll = rememberScrollState()
    LaunchedEffect(step) { scroll.scrollTo(0) }
    // also after a photo arrived: that change does not come from this screen
    LaunchedEffect(step, form) { problem = null }
    fun edit(f: (RegistrationForm) -> RegistrationForm) { problem = null; onChange(f) }
    fun go(to: Int) { focus.clearFocus(); onStep(to) }
    fun next() { focus.clearFocus(); val p = form.problem(step); if (p != null) problem = p else onStep(step + 1) }
    BackHandler { if (step > 1) go(step - 1) else onLater() }

    fun picked(uri: Uri?, license: Boolean) {
        if (uri == null) return
        val doc = readDocument(context, uri, if (license) "license" else "aadhaar")
        when {
            doc == null -> fileProblem = "This file could not be opened. Please choose another photo."
            doc.bytes.size > 15 * 1024 * 1024 -> fileProblem = "This file is too big. Please choose one below 15 MB."
            else -> { fileProblem = null; onUpload(license, doc) }
        }
    }
    val pickLicense = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { picked(it, true) }
    val pickAadhaar = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { picked(it, false) }

    Column(modifier.fillMaxSize().background(PolishBackgroundLight).imePadding()) {
        Row(Modifier.fillMaxWidth().padding(start = 4.dp, end = 12.dp, top = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = { if (step > 1) go(step - 1) else onLater() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back", tint = Slate800) }
            Column(Modifier.weight(1f)) {
                Text(if (state.status == "rejected") "Correct your application" else "Register your hotel or shop", fontWeight = FontWeight.Bold, fontSize = 18.sp, color = Slate900)
                Text(listOfNotNull("Step $step of ${RegistrationForm.STEPS}", state.phone).joinToString(" · "), fontSize = 13.sp, color = Slate500)
            }
            SavedMark(state.save)
        }
        Steps(step, form, ::go)

        Column(Modifier.weight(1f).verticalScroll(scroll).padding(horizontal = 18.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            if (state.status == "rejected") Note("Sent back by Sndmart: ${state.reason ?: "please check your details and documents."}", Color(0xFFFFF3E0), Color(0xFF92400E))
            else if (state.resumed) Note("Welcome back. Your answers are saved, go on from here.", SpruceContainerLight, SprucePrimary)

            when (step) {
                1 -> DetailsStep(state, form, ::edit, onReloadLists)
                2 -> LocationStep(state, form, ::edit)
                else -> {
                    Card {
                        Text("Photos of two documents", fontWeight = FontWeight.Bold, fontSize = 17.sp, color = Slate900)
                        Text("Only the Sndmart team sees them, to check your shop. Take the photo in good light so that every word can be read.", fontSize = 14.sp, color = Slate600)
                        DocumentRow(if (form.isShop) "Shop licence (trade, GST or FSSAI)" else "Food licence (FSSAI)", Icons.Default.Description, form.licensePath != null, state.uploadingLicense, state.licenseError) { pickLicense.launch("image/*") }
                        DocumentRow("Owner's Aadhaar card", Icons.Default.Badge, form.aadhaarPath != null, state.uploadingAadhaar, state.aadhaarError) { pickAadhaar.launch("image/*") }
                        fileProblem?.let { Text(it, color = PolishRose, fontSize = 13.sp) }
                    }
                    Card {
                        Text("Please check once more", fontWeight = FontWeight.Bold, fontSize = 17.sp, color = Slate900)
                        val city = state.cities.firstOrNull { it.id == form.cityId }?.name
                        val kind = if (form.isShop) state.storeCategories.firstOrNull { it.id == form.storeCategoryId }?.name ?: "Shop" else "Hotel / Restaurant"
                        CheckLine("Name", form.shopName) { go(1) }
                        CheckLine("Type", kind) { go(1) }
                        CheckLine("Owner", form.ownerName) { go(1) }
                        CheckLine("WhatsApp", form.whatsapp) { go(1) }
                        CheckLine("Address", listOf(form.address, city.orEmpty()).filter { it.isNotBlank() }.joinToString(", ")) { go(2) }
                        CheckLine("Open", "${form.openingTime} to ${form.closingTime}") { go(2) }
                    }
                }
            }
            (problem ?: state.error)?.let { Note(it, PolishRoseLight, PolishRose) }
            if (step < RegistrationForm.STEPS) BigButton("Next", false) { next() }
            else BigButton(if (state.status == "rejected") "Send again" else "Send application", state.submitting, !state.uploadingLicense && !state.uploadingAadhaar) {
                // an earlier step can be open after a resume: go there and say what is missing
                val open = (1..RegistrationForm.STEPS).firstOrNull { form.problem(it) != null }
                when {
                    open == null -> { problem = null; onSubmit() }
                    open == step -> problem = form.problem(open)
                    else -> { go(open) }
                }
            }
            TextButton(onClick = onLater, enabled = !state.submitting, modifier = Modifier.align(Alignment.CenterHorizontally)) { Text("Save and finish later", color = Slate600) }
            Spacer(Modifier.height(12.dp))
        }
    }
}

@Composable
private fun DetailsStep(state: RegistrationUiState, form: RegistrationForm, edit: ((RegistrationForm) -> RegistrationForm) -> Unit, onReloadLists: () -> Unit) {
    Card {
        Text("What do you want to register?", fontWeight = FontWeight.Bold, fontSize = 17.sp, color = Slate900)
        Row(Modifier.height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            listOf(Triple(false, "Hotel or restaurant", Icons.Default.Restaurant), Triple(true, "Shop", Icons.Default.Storefront)).forEach { (shop, label, icon) ->
                val on = form.isShop == shop
                Surface(shape = RoundedCornerShape(14.dp), color = if (on) SpruceContainerLight else PolishSurfaceLight, border = BorderStroke(if (on) 2.dp else 1.dp, if (on) SprucePrimary else PolishBorderLight),
                    modifier = Modifier.weight(1f).fillMaxHeight().clickable { edit { it.copy(isShop = shop) } }) {
                    Column(Modifier.padding(vertical = 14.dp, horizontal = 8.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically)) {
                        Icon(icon, contentDescription = null, tint = if (on) SprucePrimary else Slate500)
                        Text(label, fontWeight = FontWeight.Bold, fontSize = 14.sp, textAlign = TextAlign.Center, color = if (on) SprucePrimary else Slate700)
                    }
                }
            }
        }
        if (form.isShop) Pick("What does your shop sell?", state.storeCategories.firstOrNull { it.id == form.storeCategoryId }?.name, state.loadingCategories,
            state.storeCategories.map { it.id to if (it.nameKn.isNullOrBlank()) it.name else "${it.name} · ${it.nameKn}" }, onReloadLists) { id -> edit { it.copy(storeCategoryId = id) } }
        Field(if (form.isShop) "Shop name" else "Hotel or restaurant name", form.shopName, KeyboardType.Text) { v -> edit { it.copy(shopName = v.take(120)) } }
        Field("Owner's name", form.ownerName, KeyboardType.Text) { v -> edit { it.copy(ownerName = v.take(80)) } }
        Field("WhatsApp number", form.whatsapp, KeyboardType.Phone, "Order messages and calls from Sndmart come to this number.") { v -> edit { it.copy(whatsapp = cleanMobile(v)) } }
        Pick("City", state.cities.firstOrNull { it.id == form.cityId }?.name, state.loadingCities, state.cities.map { it.id to it.name }, onReloadLists) { id -> edit { it.copy(cityId = id) } }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LocationStep(state: RegistrationUiState, form: RegistrationForm, edit: ((RegistrationForm) -> RegistrationForm) -> Unit) {
    val city = state.cities.firstOrNull { it.id == form.cityId }
    // the address the map found; it follows the pin until the owner writes their own
    var found by remember { mutableStateOf("") }
    Card {
        Text("Where is it?", fontWeight = FontWeight.Bold, fontSize = 17.sp, color = Slate900)
        Text("Riders and customers find you by this pin. If you are there now, tap Detect.", fontSize = 14.sp, color = Slate600)
        // no pin yet: the map opens at the city, but that is not taken as the shop's place
        GoogleMapLocationPicker(
            initialLatitude = form.latitude ?: city?.centerLat ?: 15.7665, initialLongitude = form.longitude ?: city?.centerLng ?: 76.7543,
            initialAddress = form.address, cityName = city?.name,
            onLocationSelected = { lat, lng, address ->
                val before = found
                if (address.isNotBlank()) found = address.take(400)
                edit { it.copy(latitude = lat, longitude = lng, address = if (address.isNotBlank() && (it.address.isBlank() || it.address == before)) address.take(400) else it.address) }
            }
        )
        Text(if (form.latitude != null) "The place is set." else "The place is not set yet.", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = if (form.latitude != null) SprucePrimary else Color(0xFFB45309))
        OutlinedTextField(value = form.address, onValueChange = { v -> edit { it.copy(address = v.take(400)) } }, label = { Text("Full address") }, minLines = 2, maxLines = 4,
            colors = polishTextFieldColors(), shape = RoundedCornerShape(14.dp), keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences), modifier = Modifier.fillMaxWidth())
    }
    Card {
        Text("When are you open?", fontWeight = FontWeight.Bold, fontSize = 17.sp, color = Slate900)
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Field("Opens at", form.openingTime, KeyboardType.Text, modifier = Modifier.weight(1f)) { v -> edit { it.copy(openingTime = v.take(5)) } }
            Field("Closes at", form.closingTime, KeyboardType.Text, modifier = Modifier.weight(1f)) { v -> edit { it.copy(closingTime = v.take(5)) } }
        }
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("08:00" to "22:00", "07:00" to "23:00", "00:00" to "23:59").forEach { (a, b) ->
                FilterChip(selected = form.openingTime == a && form.closingTime == b, onClick = { edit { it.copy(openingTime = a, closingTime = b) } }, label = { Text(if (a == "00:00") "24 hours" else "$a – $b", fontSize = 12.sp) })
            }
        }
    }
}

@Composable
private fun Steps(step: Int, form: RegistrationForm, go: (Int) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf("Details", "Location", "Documents").forEachIndexed { i, label ->
            val n = i + 1
            val done = form.problem(n) == null
            Column(Modifier.weight(1f).clickable(enabled = n < step || (1 until n).all { form.problem(it) == null }) { go(n) }) {
                Box(Modifier.fillMaxWidth().height(5.dp).clip(CircleShape).background(if (n == step) SprucePrimary else if (done) SprucePrimary.copy(alpha = 0.45f) else Slate200))
                Row(Modifier.padding(top = 5.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (done) Icon(Icons.Default.CheckCircle, contentDescription = "Complete", tint = SprucePrimary, modifier = Modifier.size(14.dp).padding(end = 2.dp))
                    Text(label, fontSize = 12.sp, fontWeight = if (n == step) FontWeight.Bold else FontWeight.Medium, color = if (n == step) SprucePrimary else Slate500)
                }
            }
        }
    }
}

@Composable
private fun SavedMark(save: String) {
    val (label, color) = when (save) { "saving" -> "Saving…" to Slate400; "saved" -> "Saved" to SprucePrimary; "failed" -> "Not saved yet" to Color(0xFFB45309); else -> return }
    Row(verticalAlignment = Alignment.CenterVertically) {
        if (save == "saved") Icon(Icons.Default.CloudDone, contentDescription = null, tint = color, modifier = Modifier.size(16.dp).padding(end = 2.dp))
        Text(label, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = color)
    }
}

@Composable
private fun Card(content: @Composable ColumnScope.() -> Unit) {
    Surface(shape = RoundedCornerShape(20.dp), color = PolishSurfaceLight, border = BorderStroke(1.dp, PolishBorderLight), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp), content = content)
    }
}

@Composable
private fun Note(text: String, back: Color, color: Color) {
    Surface(shape = RoundedCornerShape(14.dp), color = back, modifier = Modifier.fillMaxWidth()) { Text(text, color = color, fontSize = 14.sp, fontWeight = FontWeight.Medium, modifier = Modifier.padding(12.dp)) }
}

@Composable
private fun Field(label: String, value: String, type: KeyboardType, hint: String? = null, modifier: Modifier = Modifier, onValue: (String) -> Unit) {
    OutlinedTextField(value = value, onValueChange = onValue, label = { Text(label) }, singleLine = true, colors = polishTextFieldColors(), shape = RoundedCornerShape(14.dp),
        supportingText = hint?.let { { Text(it) } }, keyboardOptions = KeyboardOptions(keyboardType = type, imeAction = ImeAction.Next, capitalization = if (type == KeyboardType.Text) KeyboardCapitalization.Words else KeyboardCapitalization.None),
        modifier = modifier.fillMaxWidth())
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Pick(label: String, value: String?, loading: Boolean, options: List<Pair<String, String>>, onReload: () -> Unit, onPick: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    ExposedDropdownMenuBox(expanded = open, onExpandedChange = { if (options.isEmpty()) { if (!loading) onReload() } else open = !open }) {
        OutlinedTextField(value = value ?: if (loading) "Loading…" else if (options.isEmpty()) "Tap to load the list" else "Choose", onValueChange = {}, readOnly = true, label = { Text(label) },
            colors = polishTextFieldColors(), shape = RoundedCornerShape(14.dp), trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(expanded = open) },
            modifier = Modifier.menuAnchor(MenuAnchorType.PrimaryNotEditable).fillMaxWidth())
        ExposedDropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            options.forEach { (id, name) -> DropdownMenuItem(text = { Text(name, color = Slate900) }, onClick = { onPick(id); open = false }) }
        }
    }
}

@Composable
private fun CheckLine(label: String, value: String, onEdit: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onEdit), verticalAlignment = Alignment.CenterVertically) {
        Text(label, fontSize = 14.sp, color = Slate500, modifier = Modifier.width(86.dp))
        Text(value.ifBlank { "Missing" }, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = if (value.isBlank()) PolishRose else Slate900, modifier = Modifier.weight(1f))
        Icon(Icons.Default.Edit, contentDescription = "Change $label", tint = Slate400, modifier = Modifier.size(16.dp))
    }
}

/** One document: not there yet, on its way, or uploaded (also when it was uploaded days ago). */
@Composable
private fun DocumentRow(title: String, icon: ImageVector, uploaded: Boolean, uploading: Boolean, error: String?, onPick: () -> Unit) {
    val color = if (uploaded) SprucePrimary else if (error != null) PolishRose else Slate500
    Surface(shape = RoundedCornerShape(14.dp), color = if (uploaded) SpruceContainerLight else if (error != null) PolishRoseLight else PolishSurfaceLight,
        border = BorderStroke(1.dp, if (uploaded) SprucePrimary.copy(alpha = 0.4f) else PolishBorderLight), modifier = Modifier.fillMaxWidth().clickable(enabled = !uploading, onClick = onPick)) {
        Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
            if (uploading) CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.5.dp, color = SprucePrimary)
            else Icon(if (uploaded) Icons.Default.CheckCircle else icon, contentDescription = null, tint = color)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(title, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, color = Slate900)
                Text(if (uploading) "Uploading…" else error ?: if (uploaded) "Uploaded" else "Not uploaded yet", fontSize = 13.sp, color = color)
            }
            Text(if (uploading) "" else if (uploaded) "Change" else if (error != null) "Try again" else "Choose photo", fontWeight = FontWeight.Bold, fontSize = 13.sp, color = SprucePrimary)
        }
    }
}

private fun readDocument(context: Context, uri: Uri, fallback: String): SelectedDocument? = try {
    var name = "$fallback.jpg"
    context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c -> if (c.moveToFirst()) name = c.getString(0) ?: name }
    val bytes = context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
    val mime = context.contentResolver.getType(uri) ?: if (name.endsWith(".png", true)) "image/png" else "image/jpeg"
    val ext = when (mime) { "image/png" -> "png"; "image/webp" -> "webp"; "application/pdf" -> "pdf"; else -> "jpg" }
    bytes?.takeIf { it.isNotEmpty() }?.let { SelectedDocument(uri.toString(), name, "${it.size / 1024} KB", it, ext, mime) }
} catch (_: Exception) { null }
