package com.example.ui.website

import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.*
import com.example.util.WebsiteMath
import kotlinx.coroutines.delay

private val Blue = Color(0xFF2563EB)
private val Green = Color(0xFF16A34A)
private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val Amber = Color(0xFFFEF3C7)
private val Rose = Color(0xFFFEE2E2)

private fun rs(v: Double): String = if (v % 1.0 == 0.0) "₹${v.toLong()}" else "₹${"%.2f".format(v)}"

/** The hotel's own website (slug.sndmart.in): turn it on, set website rates and delivery fee, see its customers and wallet charges. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MyWebsiteScreen(
    website: MyWebsite?,
    loading: Boolean,
    error: String?,
    prices: WebsitePrices?,
    customers: List<WebsiteCustomer>,
    charges: List<WebsiteDeliveryCharge>,
    logoUrl: String?,
    bannerUrl: String?,
    onRefresh: () -> Unit,
    onCheckSlug: suspend (String) -> SlugCheck?,
    onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit,
    onLoadPrices: () -> Unit,
    onSavePrices: (List<WebsitePriceChange>, (String?) -> Unit) -> Unit,
    onLoadCustomers: () -> Unit,
    onLoadCharges: () -> Unit,
    onOpenProfile: () -> Unit,
    onBack: () -> Unit
) {
    BackHandler(onBack = onBack)
    LaunchedEffect(Unit) { onRefresh() }
    Scaffold(topBar = {
        TopAppBar(title = { Text("My Website", fontWeight = FontWeight.Bold) },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } })
    }) { pad ->
        Box(Modifier.padding(pad).fillMaxSize()) {
            when {
                website == null && loading -> CircularProgressIndicator(Modifier.align(Alignment.Center))
                website == null -> Column(Modifier.align(Alignment.Center).padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(error ?: "Could not load your website", color = MaterialTheme.colorScheme.error)
                    Spacer(Modifier.height(12.dp))
                    Button(onClick = onRefresh) { Text("Try again") }
                }
                !website.eligible -> Text("The website is for approved hotels for now.", color = Muted, modifier = Modifier.padding(24.dp))
                website.storefront == null || website.storefront.status == "draft" ->
                    WebsiteSetup(website, logoUrl, bannerUrl, onCheckSlug, onSave, onOpenProfile)
                else -> website.storefront?.let { store ->
                    WebsiteHome(website, store, error, prices, customers, charges, onCheckSlug, onSave,
                        onLoadPrices, onSavePrices, onLoadCustomers, onLoadCharges)
                }
            }
        }
    }
}

// ---------------------------------------------------------------- set-up (first time)

@Composable
private fun WebsiteSetup(
    website: MyWebsite,
    logoUrl: String?,
    bannerUrl: String?,
    onCheckSlug: suspend (String) -> SlugCheck?,
    onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit,
    onOpenProfile: () -> Unit
) {
    val rules = website.rules
    var step by rememberSaveable { mutableIntStateOf(0) }
    var plan by rememberSaveable { mutableStateOf("commission_5") }
    var slug by rememberSaveable { mutableStateOf(website.storefront?.slug ?: website.suggestedSlug ?: "") }
    var slugOk by remember { mutableStateOf<SlugCheck?>(null) }
    var discount by rememberSaveable { mutableStateOf("0") }
    var feeMode by rememberSaveable { mutableStateOf("free_above") }
    var fee by rememberSaveable { mutableStateOf("30") }
    var freeAbove by rememberSaveable { mutableStateOf("300") }
    var saving by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    val steps = listOf("Plan", "Website name", "Logo & banner", "Website rates", "Delivery fee", "Wallet & go live")

    LaunchedEffect(slug) {
        slugOk = null
        val s = WebsiteMath.cleanSlug(slug)
        if (!WebsiteMath.isValidSlugShape(s)) return@LaunchedEffect
        delay(400)
        slugOk = onCheckSlug(s)
    }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Text("Apni website banayein", fontWeight = FontWeight.ExtraBold, fontSize = 20.sp)
            Text("Step ${step + 1} of ${steps.size}: ${steps[step]}", color = Muted, fontSize = 13.sp)
            LinearProgressIndicator(progress = { (step + 1) / steps.size.toFloat() }, modifier = Modifier.fillMaxWidth().padding(top = 8.dp))
        }
        item {
            InfoCard(steps[step]) {
                when (step) {
                    0 -> {
                        PlanOption("5% per website order", "No monthly fee. Address: name.${website.baseDomain}", plan == "commission_5", true) { plan = "commission_5" }
                        Spacer(Modifier.height(8.dp))
                        PlanOption("${rs(rules.subscriptionPrice)} per month, 0% commission",
                            if (rules.subscriptionPlanEnabled) "Your own domain allowed (coming soon)" else "Coming soon",
                            plan == "subscription_999", rules.subscriptionPlanEnabled) { plan = "subscription_999" }
                        website.breakEvenOrders?.let {
                            Text("Your average order is ${rs(website.avgOrderValue)}. The ${rs(rules.subscriptionPrice)} plan costs less once you get more than $it website orders a month.",
                                fontSize = 13.sp, color = Muted, modifier = Modifier.padding(top = 8.dp))
                        }
                        Text("Sndmart app orders stay at ${rules.appCommissionPercent.toInt()}% commission, whatever plan you pick. A \"Powered by Sndmart\" badge shows on every website.",
                            fontSize = 13.sp, color = Muted, modifier = Modifier.padding(top = 6.dp))
                    }
                    1 -> {
                        OutlinedTextField(value = slug, onValueChange = { slug = it.lowercase().take(30) }, singleLine = true,
                            label = { Text("Website name") }, suffix = { Text(".${website.baseDomain}") }, modifier = Modifier.fillMaxWidth())
                        val clean = WebsiteMath.cleanSlug(slug)
                        val hint = when {
                            !WebsiteMath.isValidSlugShape(clean) -> "3 to 30 letters: a-z, 0-9 and \"-\" in between."
                            slugOk == null -> "Checking…"
                            slugOk?.available == true -> "Available: https://$clean.${website.baseDomain}"
                            else -> slugOk?.reason ?: "Not available"
                        }
                        Text(hint, fontSize = 13.sp, color = if (slugOk?.available == true) Green else Muted, modifier = Modifier.padding(top = 6.dp))
                    }
                    2 -> {
                        Text(if (logoUrl.isNullOrBlank()) "Logo: not added yet" else "Logo: added ✓", fontWeight = FontWeight.SemiBold)
                        Text(if (bannerUrl.isNullOrBlank()) "Banner photo: not added yet" else "Banner photo: added ✓", fontWeight = FontWeight.SemiBold)
                        Text("Your website uses the same logo and banner as the Sndmart app.", fontSize = 13.sp, color = Muted, modifier = Modifier.padding(top = 6.dp))
                        TextButton(onClick = onOpenProfile) { Text("Change logo or banner in Store Profile") }
                    }
                    3 -> {
                        Text("Website rates can be lower than your app rates. Start with one discount on all items; you can set a rate per item later.", fontSize = 13.sp, color = Muted)
                        OutlinedTextField(value = discount, onValueChange = { discount = it.filter(Char::isDigit).take(2) }, singleLine = true,
                            label = { Text("% less than app rate on all items") }, suffix = { Text("%") },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.fillMaxWidth().padding(top = 8.dp))
                        val d = discount.toDoubleOrNull() ?: 0.0
                        Text(if (d > 0) "Example: a ₹200 item shows ${rs(WebsiteMath.discountedPrice(200.0, d))} on your website." else "Website rates will be the same as app rates.",
                            fontSize = 13.sp, color = Muted, modifier = Modifier.padding(top = 6.dp))
                    }
                    4 -> DeliveryFeeEditor(feeMode, fee, freeAbove, { feeMode = it }, { fee = it }, { freeAbove = it })
                    5 -> {
                        Text("Sndmart riders deliver your website orders. For each delivered website order Sndmart takes a delivery charge from your wallet:", fontSize = 14.sp)
                        Text("• ${rs(rules.baseCharge)} up to ${rules.baseKm.toInt()} km, then ${rs(rules.perKmAfter)} for every km (5.5 km counts as 6 km).", fontSize = 14.sp, modifier = Modifier.padding(top = 6.dp))
                        Text("• Your wallet can go down to ${rs(rules.walletFloor)}. At ${rs(rules.walletFloor)} the website stops taking orders until the balance goes up.", fontSize = 14.sp)
                        Text("• A minus balance is recovered automatically from your next order earnings. You get an alert at ${rs(rules.walletAlertAt)}.", fontSize = 14.sp)
                        Text("• The delivery fee your customer pays (your setting) is yours.", fontSize = 14.sp)
                    }
                }
            }
        }
        message?.let { item { Text(it, color = MaterialTheme.colorScheme.error) } }
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                if (step > 0) OutlinedButton(onClick = { step-- }, modifier = Modifier.weight(1f)) { Text("Back") }
                val canNext = when (step) { 1 -> slugOk?.available == true; else -> true }
                Button(
                    enabled = canNext && !saving,
                    modifier = Modifier.weight(1f),
                    onClick = {
                        message = null
                        if (step < steps.size - 1) { step++; return@Button }
                        saving = true
                        onSave(mapOf(
                            "slug" to WebsiteMath.cleanSlug(slug), "plan" to plan, "status" to "live",
                            "website_discount_percent" to (discount.toDoubleOrNull() ?: 0.0),
                            "customer_delivery_fee_mode" to feeMode, "customer_delivery_fee" to (fee.toDoubleOrNull() ?: 0.0),
                            "free_delivery_above" to (if (feeMode == "free_above") freeAbove.toDoubleOrNull() else null)
                        )) { err -> saving = false; message = err }
                    }
                ) { Text(if (step < steps.size - 1) "Next" else if (saving) "Starting…" else "Start my website") }
            }
        }
    }
}

@Composable
private fun PlanOption(title: String, subtitle: String, selected: Boolean, enabled: Boolean, onClick: () -> Unit) {
    Surface(onClick = onClick, enabled = enabled, shape = RoundedCornerShape(12.dp),
        border = BorderStroke(if (selected) 2.dp else 1.dp, if (selected) Blue else Line), modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
            RadioButton(selected = selected, onClick = if (enabled) onClick else null, enabled = enabled)
            Column {
                Text(title, fontWeight = FontWeight.Bold, color = if (enabled) Color.Unspecified else Muted)
                Text(subtitle, fontSize = 12.sp, color = Muted)
            }
        }
    }
}

@Composable
private fun DeliveryFeeEditor(mode: String, fee: String, freeAbove: String, onMode: (String) -> Unit, onFee: (String) -> Unit, onFreeAbove: (String) -> Unit) {
    Text("What your website customers pay for delivery. This money is yours; Sndmart's delivery charge to you is separate.", fontSize = 13.sp, color = Muted)
    listOf("free" to "Free delivery", "fixed" to "Fixed fee", "free_above" to "Free above an order amount").forEach { (key, label) ->
        Row(Modifier.fillMaxWidth().clickable { onMode(key) }, verticalAlignment = Alignment.CenterVertically) {
            RadioButton(selected = mode == key, onClick = { onMode(key) })
            Text(label)
        }
    }
    if (mode != "free") OutlinedTextField(value = fee, onValueChange = { onFee(it.filter(Char::isDigit).take(3)) }, singleLine = true,
        label = { Text("Delivery fee (₹0 to ₹200)") }, prefix = { Text("₹") },
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.fillMaxWidth())
    if (mode == "free_above") OutlinedTextField(value = freeAbove, onValueChange = { onFreeAbove(it.filter(Char::isDigit).take(5)) }, singleLine = true,
        label = { Text("Free delivery on orders from") }, prefix = { Text("₹") },
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.fillMaxWidth().padding(top = 8.dp))
}

@Composable
private fun InfoCard(title: String, content: @Composable ColumnScope.() -> Unit) {
    Surface(shape = RoundedCornerShape(16.dp), color = Color.White, border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, fontWeight = FontWeight.ExtraBold, fontSize = 16.sp, modifier = Modifier.padding(bottom = 6.dp))
            content()
        }
    }
}

// ---------------------------------------------------------------- after the website is on

@Composable
private fun WebsiteHome(
    website: MyWebsite,
    store: Storefront,
    error: String?,
    prices: WebsitePrices?,
    customers: List<WebsiteCustomer>,
    charges: List<WebsiteDeliveryCharge>,
    onCheckSlug: suspend (String) -> SlugCheck?,
    onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit,
    onLoadPrices: () -> Unit,
    onSavePrices: (List<WebsitePriceChange>, (String?) -> Unit) -> Unit,
    onLoadCustomers: () -> Unit,
    onLoadCharges: () -> Unit
) {
    var tab by rememberSaveable { mutableIntStateOf(0) }
    LaunchedEffect(tab) {
        when (tab) { 1 -> onLoadPrices(); 2 -> onLoadCustomers(); 3 -> onLoadCharges() }
    }
    Column(Modifier.fillMaxSize()) {
        TabRow(selectedTabIndex = tab) {
            listOf("Website", "Rates", "Customers", "Wallet").forEachIndexed { i, t ->
                Tab(selected = tab == i, onClick = { tab = i }, text = { Text(t, fontWeight = FontWeight.Bold, fontSize = 13.sp) })
            }
        }
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(12.dp)) }
        when (tab) {
            0 -> OverviewTab(website, store, onCheckSlug, onSave)
            1 -> RatesTab(prices, store, onSavePrices)
            2 -> CustomersTab(customers)
            else -> WalletTab(website, charges)
        }
    }
}

@Composable
private fun OverviewTab(website: MyWebsite, store: Storefront, onCheckSlug: suspend (String) -> SlugCheck?, onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val uri = LocalUriHandler.current
    var saving by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var discount by remember(store) { mutableStateOf(store.websiteDiscountPercent.toInt().toString()) }
    var feeMode by remember(store) { mutableStateOf(store.deliveryFeeMode) }
    var fee by remember(store) { mutableStateOf(store.deliveryFee.toInt().toString()) }
    var freeAbove by remember(store) { mutableStateOf(store.freeDeliveryAbove?.toInt()?.toString() ?: "300") }
    var tagline by remember(store) { mutableStateOf(store.tagline ?: "") }
    var color by remember(store) { mutableStateOf(store.themeColor ?: "") }
    val stats = website.stats

    fun save(changes: Map<String, Any?>) {
        saving = true; message = null
        onSave(changes) { err -> saving = false; message = err ?: "Saved" }
    }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Surface(shape = RoundedCornerShape(16.dp), color = when { store.isSuspended -> Rose; store.isLive && website.acceptingOrders -> Color(0xFFDCFCE7); else -> Amber },
                modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(when { store.isSuspended -> "Stopped by Sndmart"; store.isLive -> "Website is on"; else -> "Website is paused" }, fontWeight = FontWeight.ExtraBold, fontSize = 17.sp)
                            Text(store.url, color = Blue, fontSize = 13.sp, modifier = Modifier.clickable { uri.openUri(store.url) })
                        }
                        if (!store.isSuspended) Switch(checked = store.isLive, enabled = !saving, onCheckedChange = { on -> save(mapOf("status" to if (on) "live" else "paused")) })
                    }
                    if (store.isSuspended) Text("Reason: ${store.suspendedReason ?: "not given"}. Please contact Sndmart support.", fontSize = 13.sp)
                    else if (store.isLive && !website.acceptingOrders) Text(website.closedReason ?: "Not taking orders right now.", fontSize = 13.sp)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(onClick = { clipboard.setText(AnnotatedString(store.url)); message = "Link copied" }) { Text("Copy link") }
                        OutlinedButton(onClick = {
                            val send = Intent(Intent.ACTION_SEND).apply { type = "text/plain"; putExtra(Intent.EXTRA_TEXT, "Order directly from our website: ${store.url}") }
                            context.startActivity(Intent.createChooser(send, "Share website"))
                        }) { Text("Share") }
                        OutlinedButton(onClick = { uri.openUri("${store.url}/poster") }) { Text("QR poster") }
                    }
                }
            }
        }
        item {
            InfoCard("Last 30 days") {
                Text("${stats.orders30d} delivered website orders, ${rs(stats.sales30d)} sales, ${stats.customers30d} customers")
                Text("Commission ${rs(stats.commission30d)} • Delivery charges ${rs(stats.deliveryCharges30d)}", color = Muted, fontSize = 13.sp)
                if (stats.openOrders > 0) Text("${stats.openOrders} website order(s) in progress. They show in your Orders tab with a \"Website\" label.", fontSize = 13.sp)
            }
        }
        item {
            InfoCard("Plan") {
                Text(if (store.plan == "subscription_999") "${rs(website.rules.subscriptionPrice)} per month, 0% on website orders" else "${store.websiteCommissionPercent.toInt()}% per website order")
                website.breakEvenOrders?.let {
                    if (store.plan == "commission_5") Text("The ${rs(website.rules.subscriptionPrice)} plan costs less above $it website orders a month${if (website.rules.subscriptionPlanEnabled) "" else " (coming soon)"}.", fontSize = 13.sp, color = Muted)
                }
                if (website.rules.subscriptionPlanEnabled && store.plan == "commission_5")
                    TextButton(enabled = !saving, onClick = { save(mapOf("plan" to "subscription_999")) }) { Text("Switch to ${rs(website.rules.subscriptionPrice)} plan") }
                if (store.plan == "subscription_999")
                    TextButton(enabled = !saving, onClick = { save(mapOf("plan" to "commission_5")) }) { Text("Switch to 5% plan") }
            }
        }
        item {
            InfoCard("Website rates and delivery fee") {
                OutlinedTextField(value = discount, onValueChange = { discount = it.filter(Char::isDigit).take(2) }, singleLine = true,
                    label = { Text("% less than app rate (items without their own website rate)") }, suffix = { Text("%") },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.fillMaxWidth())
                Spacer(Modifier.height(8.dp))
                DeliveryFeeEditor(feeMode, fee, freeAbove, { feeMode = it }, { fee = it }, { freeAbove = it })
            }
        }
        item {
            InfoCard("Look") {
                OutlinedTextField(value = tagline, onValueChange = { tagline = it.take(120) }, label = { Text("One line about your hotel") }, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = color, onValueChange = { color = it.trim().take(7) }, singleLine = true, label = { Text("Main colour, like #E23744 (optional)") }, modifier = Modifier.fillMaxWidth())
            }
        }
        message?.let { item { Text(it, color = if (it == "Saved" || it == "Link copied") Green else MaterialTheme.colorScheme.error) } }
        item {
            Button(enabled = !saving, modifier = Modifier.fillMaxWidth(), onClick = {
                save(mapOf(
                    "website_discount_percent" to (discount.toDoubleOrNull() ?: 0.0),
                    "customer_delivery_fee_mode" to feeMode, "customer_delivery_fee" to (fee.toDoubleOrNull() ?: 0.0),
                    "free_delivery_above" to (if (feeMode == "free_above") freeAbove.toDoubleOrNull() else null),
                    "tagline" to tagline.trim(), "theme_color" to color.trim()
                ))
            }) { Text(if (saving) "Saving…" else "Save changes") }
        }
    }
}

@Composable
private fun RatesTab(prices: WebsitePrices?, store: Storefront, onSavePrices: (List<WebsitePriceChange>, (String?) -> Unit) -> Unit) {
    if (prices == null) { Box(Modifier.fillMaxSize()) { CircularProgressIndicator(Modifier.align(Alignment.Center)) }; return }
    // key = productId or productId/variantId
    val edits = remember(prices) { mutableStateMapOf<String, Pair<String, Boolean>>() }
    var saving by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }

    @Composable
    fun RateRow(key: String, label: String, appPrice: Double, websitePrice: Double?, customPrice: Double?, available: Boolean) {
        val current = edits[key] ?: ((customPrice?.let { if (it % 1.0 == 0.0) it.toLong().toString() else it.toString() } ?: "") to available)
        Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(label, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                Text("App ${rs(appPrice)} • Website ${websitePrice?.let { rs(it) } ?: "hidden"}", fontSize = 12.sp, color = Muted)
            }
            OutlinedTextField(value = current.first, onValueChange = { v -> edits[key] = v.filter { it.isDigit() || it == '.' }.take(7) to current.second },
                enabled = current.second, singleLine = true, placeholder = { Text("default") }, prefix = { Text("₹") },
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), modifier = Modifier.width(110.dp))
            Switch(checked = current.second, onCheckedChange = { on -> edits[key] = current.first to on }, modifier = Modifier.padding(start = 6.dp))
        }
    }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        item {
            Text(if (store.websiteDiscountPercent > 0) "Items without their own website rate are ${store.websiteDiscountPercent.toInt()}% less than the app rate." else "Items without their own website rate cost the same as in the app.",
                fontSize = 13.sp, color = Muted)
            Text("Type a website rate to set one; leave it empty for the default. Switch off to hide an item on the website only.", fontSize = 13.sp, color = Muted)
        }
        items(prices.items, key = { it.productId }) { item ->
            Surface(shape = RoundedCornerShape(12.dp), color = Color.White, border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(horizontal = 12.dp, vertical = 6.dp)) {
                    if (item.variants.isEmpty()) RateRow(item.productId, item.name, item.appPrice, item.websitePrice, item.customPrice, item.websiteAvailable)
                    else {
                        Text(item.name, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 6.dp))
                        item.variants.forEach { v -> RateRow("${item.productId}/${v.variantId}", v.label, v.appPrice, v.websitePrice, v.customPrice, v.websiteAvailable) }
                    }
                }
            }
        }
        message?.let { item { Text(it, color = if (it == "Saved") Green else MaterialTheme.colorScheme.error) } }
        item {
            Button(enabled = edits.isNotEmpty() && !saving, modifier = Modifier.fillMaxWidth(), onClick = {
                val changes = edits.map { (key, value) ->
                    val parts = key.split("/")
                    WebsitePriceChange(parts[0], parts.getOrNull(1), value.first.toDoubleOrNull(), value.second)
                }
                saving = true; message = null
                onSavePrices(changes) { err -> saving = false; message = err ?: "Saved"; if (err == null) edits.clear() }
            }) { Text(if (saving) "Saving…" else "Save ${edits.size} change(s)") }
        }
    }
}

@Composable
private fun CustomersTab(customers: List<WebsiteCustomer>) {
    val context = LocalContext.current
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item { Text("People who ordered from your website. Customers of the Sndmart app are not shown.", fontSize = 13.sp, color = Muted) }
        if (customers.isEmpty()) item { Text("No website customers yet. Share your website link to get your first order.", color = Muted) }
        items(customers, key = { it.customerId }) { c ->
            Surface(shape = RoundedCornerShape(12.dp), color = Color.White, border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(c.name ?: "Customer", fontWeight = FontWeight.Bold)
                        Text("${c.phone ?: "-"} • ${c.orders} order(s) • ${rs(c.spent)}", fontSize = 12.sp, color = Muted)
                    }
                    c.phone?.let { phone ->
                        TextButton(onClick = { context.startActivity(Intent(Intent.ACTION_DIAL, Uri.parse("tel:$phone"))) }) { Text("Call") }
                    }
                }
            }
        }
    }
}

@Composable
private fun WalletTab(website: MyWebsite, charges: List<WebsiteDeliveryCharge>) {
    val r = website.rules
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item {
            InfoCard("Wallet balance") {
                Text(rs(website.walletBalance), fontWeight = FontWeight.ExtraBold, fontSize = 24.sp,
                    color = if (website.walletBalance < 0) MaterialTheme.colorScheme.error else Color.Unspecified)
                Text("The website keeps taking orders while the balance stays above ${rs(r.walletFloor)}. A minus balance is recovered from your next order earnings (app and website).",
                    fontSize = 13.sp, color = Muted)
                Text("Delivery charge: ${rs(r.baseCharge)} up to ${r.baseKm.toInt()} km, then ${rs(r.perKmAfter)} per km.", fontSize = 13.sp, color = Muted)
            }
        }
        item { Text("Delivery charges for website orders", fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 4.dp)) }
        if (charges.isEmpty()) item { Text("None yet.", color = Muted) }
        items(charges, key = { it.id }) { c ->
            Row(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                Column(Modifier.weight(1f)) {
                    Text("Order ${c.orderNumber ?: ""}", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                    Text("${c.distanceKm?.let { "%.1f km".format(it) } ?: ""}  ${c.createdAt?.take(10) ?: ""}", fontSize = 12.sp, color = Muted)
                }
                Text("-${rs(c.amount)}", fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.error)
            }
            HorizontalDivider(color = Line)
        }
    }
}
