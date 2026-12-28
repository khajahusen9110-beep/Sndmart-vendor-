package com.example.ui.website

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.*
import com.example.ui.LocalVendorLabels
import com.example.util.ImageShrink
import com.example.util.DomainCompany
import com.example.util.WebsiteIdeas
import com.example.util.WebsiteMath
import kotlinx.coroutines.launch

/** What the Design tab and the domain card can ask for. Each callback reports an error message, or null when it worked. */
data class WebsiteDesignActions(
    val onLoad: () -> Unit,
    val onSave: (WebsiteDesign, (String?) -> Unit) -> Unit,
    val onApplyTemplate: (String, Boolean, (String?) -> Unit) -> Unit,
    val onPublish: ((String?) -> Unit) -> Unit,
    val onRestore: (Int, (String?) -> Unit) -> Unit,
    val onDiscard: ((String?) -> Unit) -> Unit,
    val onResetPreviewLink: ((String?) -> Unit) -> Unit,
    val onUploadPhoto: (ByteArray, (String?, String?) -> Unit) -> Unit,
    val onLoadDomain: () -> Unit,
    val onSetDomain: (String, (String?) -> Unit) -> Unit,
    val onCheckDomain: ((String?) -> Unit) -> Unit,
    val onRemoveDomain: ((String?) -> Unit) -> Unit
)

private val Muted = Color(0xFF64748B)
private val OkGreen = Color(0xFF16A34A)
private val Palette = listOf("#E23744", "#F97316", "#EAB308", "#16A34A", "#0D9488", "#2563EB", "#7C3AED", "#DB2777", "#111827", "#334155", "#FFFFFF", "#F8FAFC", "#0F172A")
private val Fonts = listOf("system" to "Simple", "poppins" to "Poppins", "montserrat" to "Montserrat", "nunito" to "Nunito", "playfair" to "Playfair", "lora" to "Lora")
private val SectionLabels = mapOf(
    "announcement" to "Offer line", "hero" to "Banner", "categories" to "Category ke tiles", "highlights" to "Khaas baatein",
    "featured" to "Specials", "steps" to "Order kaise karein", "menu" to "Menu / products (always on)",
    "gallery" to "Photo gallery", "about" to "About us", "hours" to "Timings", "contact" to "Contact", "map" to "Map"
)

private fun hexColor(hex: String?, fallback: Color = Color.LightGray): Color =
    if (hex != null && WebsiteMath.isValidColor(hex) && hex.isNotBlank()) Color(("FF" + hex.trim().removePrefix("#")).toLong(16)) else fallback

/** All sections in the design's order (missing ones added hidden), the same way the server fills them. */
private fun fullSections(d: WebsiteDesign): List<WebsiteSection> {
    val list = d.sections.filter { it.type in WebsiteDesign.SECTION_TYPES }.distinctBy { it.type }.toMutableList()
    WebsiteDesign.SECTION_TYPES.forEach { t -> if (list.none { it.type == t }) list += WebsiteSection(t, t == "menu") }
    return list.map { if (it.type == "menu") it.copy(visible = true) else it }
}

@Composable
private fun Card(title: String, content: @Composable ColumnScope.() -> Unit) {
    Surface(shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, Color(0xFFE2E8F0)), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title, fontWeight = FontWeight.Bold)
            content()
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun <T> ChipRow(options: List<Pair<T, String>>, selected: T, onPick: (T) -> Unit) {
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        options.forEach { (v, label) -> FilterChip(selected = v == selected, onClick = { onPick(v) }, label = { Text(label) }) }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ColorPicker(label: String, value: String?, onChange: (String?) -> Unit) {
    var typed by remember(value) { mutableStateOf(value ?: "") }
    Text(label, fontSize = 13.sp, color = Muted)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Palette.forEach { hex ->
            val selected = value.equals(hex, ignoreCase = true)
            Box(Modifier.size(28.dp).background(hexColor(hex), CircleShape)
                .border(if (selected) 3.dp else 1.dp, if (selected) Color.Black else Color(0xFFCBD5E1), CircleShape)
                .clickable { typed = hex; onChange(hex.lowercase()) })
        }
    }
    OutlinedTextField(value = typed, onValueChange = { v -> typed = v.trim().take(7); if (WebsiteMath.isValidColor(typed)) onChange(typed.lowercase().ifBlank { null }) },
        singleLine = true, isError = !WebsiteMath.isValidColor(typed), label = { Text("#RRGGBB") }, modifier = Modifier.fillMaxWidth())
}

/** A small drawing of a template in its own colours, so a vendor sees the kind of page before choosing it. */
@Composable
private fun TemplateDrawing(t: WebsiteTemplate) {
    val main = hexColor(t.primary, Color.Gray); val second = hexColor(t.accent, main); val back = hexColor(t.background, Color.White)
    val dark = 0.299f * back.red + 0.587f * back.green + 0.114f * back.blue < 0.4f
    val soft = (if (dark) Color.White else Color.Black).copy(alpha = 0.12f)
    @Composable fun Block(m: Modifier, c: Color = soft, r: Int = 4) = Box(m.background(c, RoundedCornerShape(r.dp)))
    Column(Modifier.fillMaxWidth().height(104.dp).background(back, RoundedCornerShape(8.dp)).border(1.dp, Color(0xFFE2E8F0), RoundedCornerShape(8.dp)).padding(7.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
        when (t.layout) {
            // many small cards under a short banner
            "market" -> {
                Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) { Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) { Block(Modifier.fillMaxWidth().height(6.dp)); Block(Modifier.width(26.dp).height(8.dp), main) }; Block(Modifier.size(26.dp, 18.dp), second) }
                Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) { repeat(4) { Block(Modifier.weight(1f).height(13.dp), main.copy(alpha = 0.25f), 6) } }
                repeat(2) { Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) { repeat(3) { Box(Modifier.weight(1f).height(20.dp).background(soft, RoundedCornerShape(4.dp))) { Block(Modifier.align(Alignment.BottomEnd).padding(2.dp).size(10.dp, 5.dp), main, 2) } } } }
            }
            // a big picture, few words, tall photos
            "boutique" -> {
                Block(Modifier.fillMaxWidth().height(30.dp), second.copy(alpha = 0.55f), 2)
                Block(Modifier.align(Alignment.CenterHorizontally).width(60.dp).height(5.dp), main)
                Row(horizontalArrangement = Arrangement.spacedBy(7.dp)) { repeat(3) { Block(Modifier.weight(1f).height(42.dp), soft, 1) } }
            }
            // rows with photo and details
            "catalog" -> {
                Block(Modifier.fillMaxWidth().height(20.dp), main)
                repeat(3) { Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) { Block(Modifier.size(18.dp)); Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) { Block(Modifier.fillMaxWidth(0.8f).height(5.dp)); Block(Modifier.fillMaxWidth(0.5f).height(4.dp), second.copy(alpha = 0.6f)) }; Block(Modifier.size(18.dp, 8.dp), main) } }
            }
            // round and playful
            "studio" -> {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) { Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) { Block(Modifier.fillMaxWidth().height(6.dp)); Block(Modifier.width(30.dp).height(9.dp), main, 5) }; Box(Modifier.size(34.dp).background(second, CircleShape)) }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) { repeat(2) { Block(Modifier.weight(1f).height(24.dp), main.copy(alpha = 0.3f), 10) } }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) { repeat(3) { Box(Modifier.size(12.dp).background(main, CircleShape)) } }
            }
            // a photo banner and photo cards
            "modern" -> {
                Block(Modifier.fillMaxWidth().height(34.dp), main)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) { repeat(2) { Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) { Block(Modifier.fillMaxWidth().height(26.dp)); Block(Modifier.fillMaxWidth(0.7f).height(5.dp)); Block(Modifier.size(22.dp, 8.dp), second) } } }
            }
            // only words and space
            "minimal" -> {
                Block(Modifier.width(54.dp).height(8.dp), main)
                repeat(4) { Row(Modifier.fillMaxWidth().padding(vertical = 2.dp), horizontalArrangement = Arrangement.SpaceBetween) { Block(Modifier.width((66 - it * 6).dp).height(5.dp)); Block(Modifier.size(12.dp, 5.dp), second) } }
            }
            // big heading beside a photo
            "bold" -> {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) { Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) { Block(Modifier.fillMaxWidth().height(12.dp), main, 2); Block(Modifier.fillMaxWidth(0.7f).height(12.dp), main, 2) }; Block(Modifier.size(38.dp), second, 2) }
                repeat(2) { Block(Modifier.fillMaxWidth().height(17.dp), soft, 2) }
            }
            else -> {
                Block(Modifier.fillMaxWidth().height(28.dp), main)
                repeat(3) { Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) { Block(Modifier.weight(1f).height(13.dp)); Block(Modifier.size(13.dp), second) } }
            }
        }
    }
}

@Composable
private fun TemplateGrid(templates: List<WebsiteTemplate>, current: String?, enabled: Boolean, onPick: (WebsiteTemplate) -> Unit) {
    templates.chunked(2).forEach { pair ->
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            pair.forEach { t ->
                val on = t.key == current
                Surface(shape = RoundedCornerShape(12.dp), border = BorderStroke(if (on) 2.dp else 1.dp, if (on) Color(0xFF2563EB) else Color(0xFFE2E8F0)),
                    modifier = Modifier.weight(1f).clickable(enabled = enabled && !on && !t.locked) { onPick(t) }) {
                    Column(Modifier.padding(8.dp)) {
                        TemplateDrawing(t)
                        Text(t.name, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 6.dp))
                        Text(if (on) "Chuna hua" else if (t.locked) "Rs 999 plan" else (t.description ?: ""), fontSize = 11.sp, color = if (on) Color(0xFF2563EB) else Muted, minLines = 3, maxLines = 3, overflow = TextOverflow.Ellipsis, lineHeight = 15.sp)
                    }
                }
            }
            if (pair.size == 1) Spacer(Modifier.weight(1f))
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun WebsiteDesignTab(
    state: WebsiteDesignState?,
    prices: WebsitePrices?,
    actions: WebsiteDesignActions,
    ai: WebsiteAiActions,
    onLoadPrices: () -> Unit,
    categoryKey: String? = null
) {
    val ideas = if (LocalVendorLabels.current.isShop) WebsiteIdeas.forShop(categoryKey) else WebsiteIdeas.HOTEL
    val shop = LocalVendorLabels.current.isShop
    val clipboard = LocalClipboardManager.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) { actions.onLoad(); onLoadPrices() }
    if (state == null) {
        Box(Modifier.fillMaxSize()) { CircularProgressIndicator(Modifier.align(Alignment.Center)) }
        return
    }
    // the draft being edited on this phone; saved to the server with "Save draft" (and before Preview / Publish)
    var d by remember(state.draft) { mutableStateOf(state.draft) }
    val dirty = d != state.draft
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var messageOk by remember { mutableStateOf(true) }
    var previewing by remember { mutableStateOf(false) }
    var confirmPublish by remember { mutableStateOf(false) }
    var pendingTemplate by remember { mutableStateOf<WebsiteTemplate?>(null) }
    var pickingSpecials by remember { mutableStateOf(false) }
    var photoTarget by remember { mutableStateOf("hero") } // hero | gallery

    fun done(okText: String): (String?) -> Unit = { err -> busy = false; messageOk = err == null; message = err ?: okText }
    fun fail(text: String) { busy = false; messageOk = false; message = text }
    fun saveThen(next: () -> Unit) {
        busy = true; message = null
        if (!dirty) { next(); return }
        actions.onSave(d) { err -> if (err != null) fail(err) else next() }
    }

    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { picked: Uri? ->
        if (picked == null) return@rememberLauncherForActivityResult
        scope.launch {
            busy = true; message = null
            val bytes = ImageShrink.shrink(context, picked, maxSide = 1600, quality = 85)
            if (bytes == null) { fail("Ye photo khul nahi rahi. Doosri photo chunein."); return@launch }
            actions.onUploadPhoto(bytes) { url, err ->
                busy = false
                if (url == null) fail(err ?: "Photo upload nahi hui.")
                else if (photoTarget == "hero") d = d.copy(heroImageUrl = url)
                else d = d.copy(gallery = (d.gallery + url).distinct().take(12))
            }
        }
    }
    fun pickPhoto(target: String) { photoTarget = target; photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }

    if (previewing) WebsitePreviewDialog(state.previewUrl, canPublish = state.hasUnpublishedChanges || state.designVersion == 0,
        onPublish = { previewing = false; confirmPublish = true }, onClose = { previewing = false })

    val sections = fullSections(d)
    val items = prices?.items.orEmpty()

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        // ---- publish bar
        item {
            Card(if (state.designVersion == 0) "Not published yet" else "Published: version ${state.designVersion}") {
                Text(
                    when {
                        dirty -> "Aapke badlaav abhi save nahi hue."
                        state.hasUnpublishedChanges -> "Draft save hai. Customers ko dikhane ke liye Publish karein."
                        state.designVersion == 0 -> "Customers ko template ka design dikhta hai. Apna design Publish karein."
                        else -> "Customers wahi dekh rahe hain jo publish hua hai."
                    }, fontSize = 13.sp, color = Muted
                )
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(enabled = !busy, onClick = { saveThen { busy = false; previewing = true } }) { Text("Preview") }
                    Button(enabled = !busy && (dirty || state.hasUnpublishedChanges || state.designVersion == 0), onClick = { confirmPublish = true }) { Text("Publish") }
                    if (dirty || state.hasUnpublishedChanges) TextButton(enabled = !busy, onClick = {
                        if (dirty && !state.hasUnpublishedChanges) d = state.draft
                        else { busy = true; actions.onDiscard(done("Badlaav hata diye")) }
                    }) { Text("Undo") }
                }
                message?.let { Text(it, color = if (messageOk) OkGreen else MaterialTheme.colorScheme.error, fontSize = 13.sp) }
            }
        }

        // ---- AI designer
        item {
            WebsiteAiDesigner(ai, enabled = !busy, hasDesign = state.designVersion > 0 || state.hasUnpublishedChanges || dirty, looks = ideas.looks,
                beforeEdit = { next -> if (!dirty) next(null) else actions.onSave(d) { err -> next(err) } },
                onTry = { x ->
                    busy = true; message = null
                    actions.onSave(x.on(d)) { err -> if (err != null) fail(err) else { busy = false; messageOk = true; message = "AI design draft mein lag gaya. Pasand aaye to Publish karein, warna Undo."; previewing = true } }
                })
        }

        // ---- templates
        item {
            Card("Template") {
                Text("Template chunne se layout, rang aur font badalte hain. Aapka text, specials aur photos rahenge.", fontSize = 13.sp, color = Muted)
                val mine = state.templates.filter { it.forMyCategory }
                val rest = state.templates.filter { !it.forMyCategory }
                if (mine.isNotEmpty()) Text("Aapki category ke liye (${mine.size})", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                TemplateGrid(mine, d.template, !busy) { pendingTemplate = it }
                if (mine.isNotEmpty() && rest.isNotEmpty()) Text("Aur designs (${rest.size})", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                TemplateGrid(rest, d.template, !busy) { pendingTemplate = it }
            }
        }

        // ---- colours and style
        item {
            Card("Rang") {
                ColorPicker("Main rang (buttons, offer line)", d.primary) { d = d.copy(primary = it) }
                ColorPicker("Doosra rang", d.accent) { d = d.copy(accent = it) }
                ColorPicker("Background", d.background) { d = d.copy(background = it) }
                ColorPicker("Text ka rang", d.text) { d = d.copy(text = it) }
            }
        }
        item {
            Card(if (shop) "Font, buttons aur products" else "Font, buttons aur menu") {
                Text("Font", fontSize = 13.sp, color = Muted)
                ChipRow(Fonts, d.font) { d = d.copy(font = it) }
                Text("Buttons", fontSize = 13.sp, color = Muted)
                ChipRow(listOf("rounded" to "Gol kone", "pill" to "Pill", "square" to "Seedhe"), d.buttonStyle) { d = d.copy(buttonStyle = it) }
                Text(if (shop) "Products" else "Menu", fontSize = 13.sp, color = Muted)
                ChipRow(listOf("list" to "List", "grid" to "Photo cards", "compact" to "Chhota (photo bina)"), d.menuStyle) { d = d.copy(menuStyle = it) }
                Row(verticalAlignment = Alignment.CenterVertically) { Text("Search box", Modifier.weight(1f)); Switch(d.showSearch, { d = d.copy(showSearch = it) }) }
                if (WebsiteIdeas.showsVegFilter(shop, categoryKey)) Row(verticalAlignment = Alignment.CenterVertically) { Text("\"Veg only\" filter", Modifier.weight(1f)); Switch(d.showVegFilter, { d = d.copy(showVegFilter = it) }) }
            }
        }

        // ---- banner
        item {
            Card("Banner") {
                ChipRow(listOf("banner" to "Badi photo", "split" to "Photo + text", "compact" to "Chhota", "none" to "Banner nahi"), d.heroStyle) { d = d.copy(heroStyle = it) }
                if (d.heroStyle != "none") {
                    WebsiteAiWriteButton("banner", ai) { t -> d = d.copy(heroTitle = t.text, heroSubtitle = t.subtitle, heroButtonText = t.button) }
                    OutlinedTextField(value = d.heroTitle ?: "", onValueChange = { d = d.copy(heroTitle = it.take(60)) }, singleLine = true,
                        label = { Text(if (shop) "Heading (khali = aapki category ka taiyaar text)" else "Heading (khali = hotel ka naam)") }, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(value = d.heroSubtitle ?: "", onValueChange = { d = d.copy(heroSubtitle = it.take(140)) },
                        label = { Text("Ek line, jaise \"${ideas.line}\"") }, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(value = d.heroButtonText ?: "", onValueChange = { d = d.copy(heroButtonText = it.take(24)) }, singleLine = true,
                        label = { Text(if (shop) "Button text (khali = taiyaar text)" else "Button text (khali = See the menu)") }, modifier = Modifier.fillMaxWidth())
                    if (d.heroImageUrl != null) {
                        coil.compose.AsyncImage(model = d.heroImageUrl, contentDescription = "Banner photo", contentScale = ContentScale.Crop,
                            modifier = Modifier.fillMaxWidth().height(140.dp).background(Color(0xFFF1F5F9), RoundedCornerShape(10.dp)))
                    } else Text(if (shop) "Photo nahi daali to app wala banner, ya aapke products ki photos dikhengi." else "Photo nahi daali to app wala banner dikhega.", fontSize = 12.sp, color = Muted)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(enabled = !busy, onClick = { pickPhoto("hero") }) { Text(if (d.heroImageUrl == null) "Photo daalein" else "Photo badlein") }
                        if (d.heroImageUrl != null) TextButton(onClick = { d = d.copy(heroImageUrl = null) }) { Text("Photo hatayein") }
                    }
                }
            }
        }

        // ---- sections
        item {
            Card("Website ke hisse") {
                Text("Arrow se order badlein, switch se chhupayein.", fontSize = 13.sp, color = Muted)
                sections.forEachIndexed { i, s ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("${i + 1}. ${SectionLabels[s.type] ?: s.type}", Modifier.weight(1f))
                        TextButton(enabled = i > 0, onClick = { d = d.copy(sections = WebsiteMath.move(sections, i, i - 1)) }) { Text("↑") }
                        TextButton(enabled = i < sections.size - 1, onClick = { d = d.copy(sections = WebsiteMath.move(sections, i, i + 1)) }) { Text("↓") }
                        Switch(checked = s.visible, enabled = s.type != "menu",
                            onCheckedChange = { on -> d = d.copy(sections = sections.map { x -> if (x.type == s.type) x.copy(visible = on) else x }) })
                    }
                }
            }
        }

        // ---- what the shop promises
        if (state.highlightOptions.isNotEmpty()) item {
            Card("Khaas baatein (${d.highlights.size}/${WebsiteDesign.MAX_HIGHLIGHTS})") {
                Text("Wahi chunein jo aap sach mein dete hain: customer isi par bharosa karta hai. Kuch nahi chuna to ye hissa nahi dikhega.", fontSize = 13.sp, color = Muted)
                var all by remember { mutableStateOf(false) }
                val shown = state.highlightOptions.filter { all || it.suggested || it.key in d.highlights }.ifEmpty { state.highlightOptions }
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    shown.sortedByDescending { it.suggested }.forEach { h ->
                        val on = h.key in d.highlights
                        FilterChip(selected = on, enabled = on || d.highlights.size < WebsiteDesign.MAX_HIGHLIGHTS, label = { Text(h.text) }, onClick = {
                            val next = if (on) d.highlights - h.key else d.highlights + h.key
                            // the first promise switches the section on
                            d = d.copy(highlights = next, sections = if (d.highlights.isEmpty() && !on) sections.map { if (it.type == "highlights") it.copy(visible = true) else it } else d.sections)
                        })
                    }
                }
                if (shown.size < state.highlightOptions.size) TextButton(onClick = { all = true }) { Text("Sab dekhein (${state.highlightOptions.size})") }
            }
        }

        // ---- specials
        item {
            Card(if (shop) "Khaas products (specials)" else "Khaas dishes (specials)") {
                val names = d.featuredProductIds.mapNotNull { id -> items.firstOrNull { it.productId == id }?.name }
                Text(if (names.isEmpty()) (if (shop) "Koi product nahi chuna." else "Koi dish nahi chuni.") else names.joinToString(", "), fontSize = 13.sp)
                OutlinedButton(enabled = items.isNotEmpty(), onClick = { pickingSpecials = true }) { Text(if (shop) "Products chunein (8 tak)" else "Dishes chunein (8 tak)") }
            }
        }

        // ---- gallery
        item {
            Card("Photo gallery (${d.gallery.size}/12)") {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    d.gallery.forEach { url ->
                        Box(Modifier.size(84.dp)) {
                            coil.compose.AsyncImage(model = url, contentDescription = null, contentScale = ContentScale.Crop,
                                modifier = Modifier.fillMaxSize().background(Color(0xFFF1F5F9), RoundedCornerShape(10.dp)))
                            Surface(shape = CircleShape, color = Color.Black.copy(alpha = 0.6f), modifier = Modifier.align(Alignment.TopEnd).padding(2.dp).size(24.dp)
                                .clickable { d = d.copy(gallery = d.gallery - url) }) {
                                Box { Text("×", color = Color.White, modifier = Modifier.align(Alignment.Center)) }
                            }
                        }
                    }
                }
                OutlinedButton(enabled = !busy && d.gallery.size < 12, onClick = { pickPhoto("gallery") }) { Text("Photo jodein") }
            }
        }

        // ---- save
        item {
            Button(enabled = !busy && dirty, modifier = Modifier.fillMaxWidth(), onClick = { busy = true; message = null; actions.onSave(d, done("Saved")) }) {
                Text(if (busy) "Ruko…" else "Save draft")
            }
        }

        // ---- versions and preview link
        if (state.versions.isNotEmpty()) item {
            Card("Purane versions") {
                Text("Kisi version ko wapas draft mein laakar Preview aur Publish kar sakte hain.", fontSize = 13.sp, color = Muted)
                state.versions.forEach { v ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Version ${v.version}" + (v.publishedAt?.take(10)?.let { " • $it" } ?: ""), Modifier.weight(1f))
                        if (v.version != state.designVersion) TextButton(enabled = !busy, onClick = { busy = true; actions.onRestore(v.version, done("Version ${v.version} draft mein aa gaya")) }) { Text("Wapas laayein") }
                        else Text("Abhi live", fontSize = 12.sp, color = OkGreen)
                    }
                }
            }
        }
        item {
            Card("Preview link") {
                Text("Is link se draft website dikhti hai. Sirf unhe bhejein jinhe aap dikhana chahte hain.", fontSize = 13.sp, color = Muted)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(onClick = { clipboard.setText(AnnotatedString(state.previewUrl)); messageOk = true; message = "Preview link copy ho gaya" }) { Text("Link copy karein") }
                    TextButton(enabled = !busy, onClick = { busy = true; actions.onResetPreviewLink(done("Naya preview link bana")) }) { Text("Naya link") }
                }
            }
        }
    }

    if (confirmPublish) AlertDialog(
        onDismissRequest = { confirmPublish = false },
        title = { Text("Design publish karein?") },
        text = { Text("Customers ko turant naya design dikhega. Pichhla design \"Purane versions\" mein rahega.") },
        confirmButton = { Button(onClick = { confirmPublish = false; saveThen { actions.onPublish(done("Publish ho gaya: customers ko naya design dikh raha hai")) } }) { Text("Publish") } },
        dismissButton = { TextButton(onClick = { confirmPublish = false }) { Text("Abhi nahi") } }
    )

    pendingTemplate?.let { t ->
        AlertDialog(
            onDismissRequest = { pendingTemplate = null },
            title = { Text("${t.name} template lagayein?") },
            text = { Text("Layout, rang aur font ${t.name} ke ho jayenge. Banner ka text, photo, specials aur gallery rahenge. Ye sirf draft mein badlega.") },
            confirmButton = { Button(onClick = { pendingTemplate = null; saveThen { actions.onApplyTemplate(t.key, true, done("${t.name} lag gaya")) } }) { Text("Lagayein") } },
            dismissButton = { TextButton(onClick = { pendingTemplate = null }) { Text("Rehne dein") } }
        )
    }

    if (pickingSpecials) {
        var chosen by remember { mutableStateOf(d.featuredProductIds) }
        AlertDialog(
            onDismissRequest = { pickingSpecials = false },
            title = { Text(if (LocalVendorLabels.current.isShop) "Khaas products (${chosen.size}/8)" else "Khaas dishes (${chosen.size}/8)") },
            text = {
                LazyColumn(Modifier.heightIn(max = 380.dp)) {
                    items(items) { it2 ->
                        val on = it2.productId in chosen
                        Row(Modifier.fillMaxWidth().clickable {
                            chosen = if (on) chosen - it2.productId else if (chosen.size < 8) chosen + it2.productId else chosen
                        }, verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(checked = on, onCheckedChange = null)
                            Text(it2.name)
                        }
                    }
                }
            },
            confirmButton = { Button(onClick = { d = d.copy(featuredProductIds = chosen); pickingSpecials = false }) { Text("Theek hai") } },
            dismissButton = { TextButton(onClick = { pickingSpecials = false }) { Text("Rehne dein") } }
        )
    }
}

/** The hotel's own domain (Rs 999 plan): add it, see the two DNS records to set, and its status. Shown in the Settings tab. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun WebsiteDomainCard(domain: WebsiteDomain?, actions: WebsiteDesignActions, onOpenPlan: () -> Unit) {
    val clipboard = LocalClipboardManager.current
    LaunchedEffect(Unit) { actions.onLoadDomain() }
    val waiting = domain?.domain != null && domain.status != "verified"
    // the server looks at waiting domains every few minutes; the card follows while it is open
    LaunchedEffect(waiting) { while (waiting) { kotlinx.coroutines.delay(20_000); actions.onLoadDomain() } }
    var typed by remember { mutableStateOf("") }
    var changing by remember(domain?.domain) { mutableStateOf(domain?.domain == null) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var askRemove by remember { mutableStateOf(false) }
    var company by remember { mutableStateOf(DomainCompany.ALL.first()) }

    if (askRemove) AlertDialog(onDismissRequest = { askRemove = false }, title = { Text("Domain hatayein?") },
        text = { Text("${domain?.host ?: ""} par website band ho jayegi. Aapki sndmart.in wali website chalti rahegi.") },
        confirmButton = { TextButton(onClick = { askRemove = false; busy = true; message = null; actions.onRemoveDomain { err -> busy = false; message = err ?: "Domain hata diya" } }) { Text("Hatayein") } },
        dismissButton = { TextButton(onClick = { askRemove = false }) { Text("Nahi") } })

    Card("Apna domain") {
        when {
            domain == null -> CircularProgressIndicator(Modifier.size(20.dp))
            !domain.allowed -> {
                Text(if (domain.domain == null) "Apna domain (jaise biryanihouse.in) monthly plan ke saath milta hai. Abhi aapki website sndmart.in ke naam se chalti hai."
                     else "${domain.host} saved hai, par plan khatam hone se abhi band hai. Plan lete hi phir chalu ho jayega.", fontSize = 13.sp, color = Muted)
                TextButton(onClick = onOpenPlan, contentPadding = PaddingValues(0.dp)) { Text("Plan dekhein") }
            }
            else -> {
                if (domain.domain != null) {
                    Text(domain.host ?: domain.domain, fontWeight = FontWeight.ExtraBold, fontSize = 17.sp)
                    Text(
                        when (domain.status) {
                            "verified" -> "✓ Chalu hai. Aapki website is naam par khulti hai."
                            "failed" -> "Abhi nahi juda." + (domain.note?.let { " Wajah: $it" } ?: "")
                            else -> if (domain.automatic) "Record ka intezaar hai. Lagate hi hum khud jod denge, aksar 5 se 30 minute mein." else "Sndmart team isse jodegi. Tab tak neeche ka record laga dein."
                        },
                        color = if (domain.status == "verified") OkGreen else if (domain.status == "failed") MaterialTheme.colorScheme.error else Muted, fontSize = 13.sp
                    )
                }
                if (waiting) {
                    HorizontalDivider()
                    Text("Domain kahan se khareeda?", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        DomainCompany.ALL.forEach { c -> FilterChip(selected = c == company, onClick = { company = c }, label = { Text(c.name, fontSize = 12.sp) }) }
                    }
                    company.steps.forEachIndexed { i, step -> Text("${i + 1}. $step", fontSize = 13.sp) }
                    domain?.records?.forEach { r ->
                        Surface(shape = RoundedCornerShape(8.dp), color = Color(0xFFF1F5F9), modifier = Modifier.fillMaxWidth()) {
                            Column(Modifier.padding(10.dp)) {
                                listOf("Type" to r.type, "Name" to r.name, "Value" to r.value).forEach { (label, value) ->
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        Text(label, fontSize = 12.sp, color = Muted, modifier = Modifier.width(48.dp))
                                        Text(value, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, modifier = Modifier.weight(1f))
                                        if (label != "Type") TextButton(onClick = { clipboard.setText(AnnotatedString(value)); message = "$label copy ho gaya" }) { Text("Copy") }
                                    }
                                }
                            }
                        }
                    }
                    Button(enabled = !busy, modifier = Modifier.fillMaxWidth(), onClick = {
                        busy = true; message = null
                        actions.onCheckDomain { err -> busy = false; message = err ?: "Check ho gaya" }
                    }) { Text(if (busy) "Ruko…" else "Record laga diya, check karein") }
                }
                domain?.forwardFrom?.takeIf { domain.domain != null }?.let {
                    Text("Tip: domain company mein \"Forwarding\" se $it ko https://${domain.host} par bhej dein, taaki bina www ke bhi khule.", fontSize = 12.sp, color = Muted)
                }
                if (changing) {
                    OutlinedTextField(value = typed, onValueChange = { typed = it.trim().lowercase().take(253) }, singleLine = true,
                        label = { Text("Aapka domain, jaise biryanihouse.in") }, modifier = Modifier.fillMaxWidth())
                    Button(enabled = !busy && typed.isNotBlank(), modifier = Modifier.fillMaxWidth(), onClick = {
                        busy = true; message = null
                        actions.onSetDomain(typed) { err -> busy = false; message = err; if (err == null) { typed = ""; changing = false } }
                    }) { Text(if (busy) "Ruko…" else "Domain jodein") }
                    if (domain?.domain == null) Text("Domain nahi hai? Hostinger ya GoDaddy se khareed lein, phir yahan likhein.", fontSize = 12.sp, color = Muted)
                } else Row {
                    TextButton(enabled = !busy, onClick = { changing = true; message = null }) { Text("Domain badlein") }
                    TextButton(enabled = !busy, onClick = { askRemove = true }) { Text("Hatayein", color = MaterialTheme.colorScheme.error) }
                }
                message?.let { Text(it, fontSize = 13.sp) }
            }
        }
    }
}
