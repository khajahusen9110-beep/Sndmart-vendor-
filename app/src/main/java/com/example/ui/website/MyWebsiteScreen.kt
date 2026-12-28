@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package com.example.ui.website

import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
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
import com.example.ui.LocalVendorLabels
import com.example.ui.delivery.DeliveryModeCard
import kotlinx.coroutines.delay

private val Blue = Color(0xFF2563EB)
private val Green = Color(0xFF16A34A)
private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val Amber = Color(0xFFFEF3C7)
private val Rose = Color(0xFFFEE2E2)

private fun rs(v: Double): String = WebsiteMath.rupees(v)

/** The hotel's own website (slug.sndmart.in): turn it on, set website rates and delivery fee, see its customers and wallet charges. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MyWebsiteScreen(
    website: MyWebsite?,
    loading: Boolean,
    error: String?,
    dashboard: WebsiteDashboard?,
    categories: List<WebsiteCategory>,
    prices: WebsitePrices?,
    customers: List<WebsiteCustomer>,
    charges: List<WebsiteDeliveryCharge>,
    logoUrl: String?,
    bannerUrl: String?,
    onRefresh: () -> Unit,
    onLoadDashboard: (Int) -> Unit,
    onLoadCategories: () -> Unit,
    onCheckSlug: suspend (String) -> SlugCheck?,
    onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit,
    onLoadPrices: () -> Unit,
    onSavePrices: (List<WebsitePriceChange>, (String?) -> Unit) -> Unit,
    onLoadCustomers: () -> Unit,
    onLoadCharges: () -> Unit,
    onOpenProfile: () -> Unit,
    design: WebsiteDesignState?,
    domain: WebsiteDomain?,
    designActions: WebsiteDesignActions,
    deliveryMode: DeliveryMode? = null,
    onSetDeliveryMode: (String, (String?) -> Unit) -> Unit = { _, cb -> cb(null) },
    plan: WebsitePlan? = null,
    payMessage: String? = null,
    planActions: WebsitePlanActions,
    coupons: List<WebsiteCoupon>? = null,
    offerActions: WebsiteOfferActions,
    onAskAi: (Map<String, Any?>, (WebsiteAiAnswer?, String?) -> Unit) -> Unit,
    /** Goes up when an alert about a table was tapped: show the Tables tab. */
    openTables: Int = 0,
    onBack: () -> Unit
) {
    // picked "monthly plan" while setting up: open the Plan page once the website is on
    var openPlanFirst by rememberSaveable { mutableStateOf(false) }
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
                !website.eligible -> Text("Your website opens once your account is approved and your shop category is set. Medical stores cannot have a website yet.", color = Muted, modifier = Modifier.padding(24.dp))
                website.storefront == null || website.storefront.status == "draft" ->
                    WebsiteSetup(website, logoUrl, bannerUrl, onCheckSlug, onSave, onOpenProfile, deliveryMode, onSetDeliveryMode) { openPlanFirst = it }
                else -> website.storefront?.let { store ->
                    WebsiteHome(website, store, error, dashboard, categories, prices, customers, charges, logoUrl, bannerUrl, onSave,
                        onLoadDashboard, onLoadCategories, onLoadPrices, onSavePrices, onLoadCustomers, onLoadCharges, onOpenProfile,
                        design, domain, designActions, deliveryMode, onSetDeliveryMode, plan, payMessage, planActions, coupons, offerActions, onAskAi, if (openPlanFirst) "Plan" else "Dashboard", openTables)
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
    onOpenProfile: () -> Unit,
    deliveryMode: DeliveryMode?,
    onSetDeliveryMode: (String, (String?) -> Unit) -> Unit,
    onMonthlyPlan: (Boolean) -> Unit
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
            Text("Create your own website", fontWeight = FontWeight.ExtraBold, fontSize = 20.sp)
            Text("Step ${step + 1} of ${steps.size}: ${steps[step]}", color = Muted, fontSize = 13.sp)
            LinearProgressIndicator(progress = { (step + 1) / steps.size.toFloat() }, modifier = Modifier.fillMaxWidth().padding(top = 8.dp))
        }
        if (step == 0) website.categoryName?.let { name -> item { CategoryNote(website, name) } }
        item {
            InfoCard(steps[step]) {
                when (step) {
                    0 -> {
                        PlanOption("Free: ${WebsiteMath.percent(rules.commissionPercent)} per website order", "No monthly fee. Address: name.${website.baseDomain}", plan == "commission_5", true) { plan = "commission_5" }
                        Spacer(Modifier.height(8.dp))
                        PlanOption("Growth: ${rs(rules.subscriptionPrice)} per month, ${WebsiteMath.percent(rules.growthCommissionPercent)} per website order",
                            if (rules.subscriptionPlanEnabled) "Your own domain, no Sndmart badge, WhatsApp offers. You pay after your website is on. Pro is in the Plan tab." else "Coming soon",
                            plan == "subscription_999", rules.subscriptionPlanEnabled) { plan = "subscription_999" }
                        website.breakEvenOrders?.let {
                            Text("Your average order is ${rs(website.avgOrderValue)}. Growth costs less once you get more than $it website orders a month.",
                                fontSize = 13.sp, color = Muted, modifier = Modifier.padding(top = 8.dp))
                        }
                        if (rules.paymentFeePercent > 0) Text("Website orders paid online: ${WebsiteMath.percent(rules.paymentFeePercent)} payment gateway fee on every plan. Cash orders have none.",
                            fontSize = 13.sp, color = Muted, modifier = Modifier.padding(top = 6.dp))
                        Text("Sndmart app orders stay at ${rules.appCommissionPercent.toInt()}% commission, whatever plan you pick.",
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
                    5 -> if (deliveryMode?.isOwn == true) {
                        DeliveryModeCard(deliveryMode, onSetDeliveryMode)
                        Text("You deliver your website orders yourself, so Sndmart takes no delivery charge for them.", fontSize = 14.sp, modifier = Modifier.padding(top = 8.dp))
                        Text("• The delivery fee your customer pays (your setting) is yours.", fontSize = 14.sp)
                        Text("• Your wallet can go down to ${rs(rules.walletFloor)}. At ${rs(rules.walletFloor)} the website stops taking orders until the balance goes up.", fontSize = 14.sp)
                    } else {
                        DeliveryModeCard(deliveryMode, onSetDeliveryMode)
                        Text("Sndmart riders deliver your website orders. For each delivered website order Sndmart takes a delivery charge from your wallet:", fontSize = 14.sp, modifier = Modifier.padding(top = 8.dp))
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
                        onMonthlyPlan(plan == "subscription_999")
                        onSave(mapOf(
                            "slug" to WebsiteMath.cleanSlug(slug), "status" to "live",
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

/** The shop starts with a design made for its category, also where the city has not opened that category in the Sndmart app. */
@Composable
private fun CategoryNote(website: MyWebsite, name: String) {
    Surface(shape = RoundedCornerShape(12.dp), color = Color(0xFFEFF6FF), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("A design for $name is ready", fontWeight = FontWeight.Bold)
            Text("Your website opens with this design. You can change colours, photos and sections later in the Design tab.", fontSize = 13.sp, color = Muted)
            if (!website.inApp) Text("This category is closed in the Sndmart app in your city right now. Your own website still works and takes orders.", fontSize = 13.sp)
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
    dashboard: WebsiteDashboard?,
    categories: List<WebsiteCategory>,
    prices: WebsitePrices?,
    customers: List<WebsiteCustomer>,
    charges: List<WebsiteDeliveryCharge>,
    logoUrl: String?,
    bannerUrl: String?,
    onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit,
    onLoadDashboard: (Int) -> Unit,
    onLoadCategories: () -> Unit,
    onLoadPrices: () -> Unit,
    onSavePrices: (List<WebsitePriceChange>, (String?) -> Unit) -> Unit,
    onLoadCustomers: () -> Unit,
    onLoadCharges: () -> Unit,
    onOpenProfile: () -> Unit,
    design: WebsiteDesignState?,
    domain: WebsiteDomain?,
    designActions: WebsiteDesignActions,
    deliveryMode: DeliveryMode?,
    onSetDeliveryMode: (String, (String?) -> Unit) -> Unit,
    plan: WebsitePlan?,
    payMessage: String?,
    planActions: WebsitePlanActions,
    coupons: List<WebsiteCoupon>?,
    offerActions: WebsiteOfferActions,
    onAskAi: (Map<String, Any?>, (WebsiteAiAnswer?, String?) -> Unit) -> Unit,
    firstTab: String,
    openTables: Int
) {
    var tab by rememberSaveable { mutableStateOf(firstTab) }
    val hasTables = WebsiteTables.fitsShop(LocalVendorLabels.current.isShop, website.categoryKey)
    LaunchedEffect(openTables) { if (openTables > 0 && hasTables) tab = "Tables" }
    val tabs = listOfNotNull("Dashboard", if (hasTables) "Tables" else null, "Design", "AI", "Rates", "Offers", "Marketing", "Reviews", "Reports", "Bills", "Returns", "Pro tools", "Look", "Settings", "Plan", "Customers", "Wallet")
    val ai = WebsiteAiActions(plan?.ai, onAskAi) { tab = "Plan" }
    LaunchedEffect(tab) {
        if ((tab == "Design" || tab == "Look" || tab == "AI") && plan == null) planActions.onLoad()
        when (tab) { "Look" -> onLoadCategories(); "Rates" -> onLoadPrices(); "Customers" -> onLoadCustomers(); "Wallet" -> onLoadCharges() }
    }
    Column(Modifier.fillMaxSize()) {
        ScrollableTabRow(selectedTabIndex = tabs.indexOf(tab).coerceAtLeast(0), edgePadding = 8.dp) {
            tabs.forEach { t -> Tab(selected = tab == t, onClick = { tab = t }, text = { Text(t, fontWeight = FontWeight.Bold, fontSize = 13.sp) }) }
        }
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(12.dp)) }
        when (tab) {
            "Dashboard" -> DashboardTab(website, store, dashboard, onSave, onLoadDashboard)
            "Tables" -> WebsiteTablesTab(offerActions.rpc) { tab = "Plan" }
            "Design" -> WebsiteDesignTab(design, prices, designActions, ai, onLoadPrices, website.categoryKey)
            "AI" -> WebsiteAiToolsTab(ai, offerActions.rpc, designActions.onUploadPhoto) { tab = "Plan" }
            "Settings" -> SettingsTab(website, store, onSave, domain, designActions, deliveryMode, onSetDeliveryMode) { tab = "Plan" }
            "Offers" -> WebsiteOffersTab(coupons, offerActions)
            "Marketing" -> WebsiteMarketingTab(offerActions.rpc) { tab = "Plan" }
            "Reviews" -> WebsiteReviewsTab(offerActions.rpc)
            "Reports" -> WebsiteReportsTab(offerActions.rpc) { tab = "Plan" }
            "Bills" -> WebsiteBillsTab(offerActions.rpc) { tab = "Plan" }
            "Returns" -> WebsiteReturnsTab(offerActions.rpc)
            "Pro tools" -> WebsiteProToolsTab(offerActions.rpc) { tab = "Plan" }
            "Plan" -> WebsitePlanTab(store, plan, payMessage, planActions, onSave)
            "Look" -> LookTab(store, categories, logoUrl, bannerUrl, ai, onSave, onLoadCategories, onOpenProfile)
            "Rates" -> RatesTab(prices, store, onSavePrices)
            "Customers" -> CustomersTab(customers, offerActions.rpc)
            else -> WalletTab(website, charges)
        }
    }
}

/** On/off switch, link, share and QR poster: shown at the top of the dashboard. */
@Composable
private fun WebsiteStatusCard(website: MyWebsite, store: Storefront, saving: Boolean, onToggle: (Boolean) -> Unit, onMessage: (String) -> Unit) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val uri = LocalUriHandler.current
    Surface(shape = RoundedCornerShape(16.dp), color = when { store.isSuspended -> Rose; store.isLive && website.acceptingOrders -> Color(0xFFDCFCE7); else -> Amber },
        modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(when { store.isSuspended -> "Stopped by Sndmart"; store.isLive -> "Website is on"; else -> "Website is paused" }, fontWeight = FontWeight.ExtraBold, fontSize = 17.sp)
                    Text(store.url, color = Blue, fontSize = 13.sp, modifier = Modifier.clickable { uri.openUri(store.url) })
                }
                if (!store.isSuspended) Switch(checked = store.isLive, enabled = !saving, onCheckedChange = onToggle)
            }
            if (store.isSuspended) Text("Reason: ${store.suspendedReason ?: "not given"}. Please contact Sndmart support.", fontSize = 13.sp)
            else if (store.isLive && !website.acceptingOrders) Text(website.closedReason ?: "Not taking orders right now.", fontSize = 13.sp)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = { clipboard.setText(AnnotatedString(store.url)); onMessage("Link copied") }) { Text("Copy link") }
                OutlinedButton(onClick = {
                    val send = Intent(Intent.ACTION_SEND).apply { type = "text/plain"; putExtra(Intent.EXTRA_TEXT, "Order directly from our website: ${store.url}") }
                    context.startActivity(Intent.createChooser(send, "Share website"))
                }) { Text("Share") }
                OutlinedButton(onClick = { uri.openUri("${store.url}/poster") }) { Text("QR poster") }
            }
        }
    }
}

@Composable
private fun StatBox(label: String, value: String, modifier: Modifier = Modifier) {
    Surface(shape = RoundedCornerShape(12.dp), color = Color.White, border = BorderStroke(1.dp, Line), modifier = modifier) {
        Column(Modifier.padding(12.dp)) {
            Text(label, fontSize = 12.sp, color = Muted)
            Text(value, fontWeight = FontWeight.ExtraBold, fontSize = 18.sp)
        }
    }
}

@Composable
private fun DashboardTab(website: MyWebsite, store: Storefront, dashboard: WebsiteDashboard?, onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit, onLoadDashboard: (Int) -> Unit) {
    var days by rememberSaveable { mutableIntStateOf(7) }
    var saving by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(days) { onLoadDashboard(days) }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            WebsiteStatusCard(website, store, saving, onToggle = { on ->
                saving = true; message = null
                onSave(mapOf("status" to if (on) "live" else "paused")) { err -> saving = false; message = err }
            }, onMessage = { message = it })
        }
        message?.let { item { Text(it, color = if (it == "Link copied") Green else MaterialTheme.colorScheme.error) } }
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf(1 to "Today", 7 to "7 days", 30 to "30 days").forEach { (d, label) ->
                    FilterChip(selected = days == d, onClick = { days = d }, label = { Text(label) })
                }
            }
        }
        val d = dashboard
        if (d == null || d.days != days) item { Box(Modifier.fillMaxWidth().padding(24.dp)) { CircularProgressIndicator(Modifier.align(Alignment.Center)) } }
        else {
            item {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        StatBox("Delivered orders", "${d.orders}", Modifier.weight(1f))
                        StatBox("Sales", rs(d.sales), Modifier.weight(1f))
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        StatBox("Your earning", rs(d.netEarning), Modifier.weight(1f))
                        StatBox("Average order", rs(d.avgOrder), Modifier.weight(1f))
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        StatBox("Customers", "${d.customers} (${d.newCustomers} new)", Modifier.weight(1f))
                        StatBox("Wallet", rs(d.walletBalance), Modifier.weight(1f))
                    }
                }
            }
            item {
                InfoCard("Visitors") {
                    if (d.visitors == 0) Text("Nobody visited the website in this period. Share the link on WhatsApp or put the QR poster on your counter.", fontSize = 13.sp, color = Muted)
                    else {
                        Text("${d.visitors} people visited the website", fontWeight = FontWeight.Bold, fontSize = 16.sp)
                        listOf("Added an item to the cart" to d.carts, "Reached the checkout" to d.checkouts, "Placed an order" to d.placed).forEach { (label, n) ->
                            Row(Modifier.fillMaxWidth()) {
                                Text(label, fontSize = 13.sp, modifier = Modifier.weight(1f))
                                Text("$n", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                            }
                        }
                        Text(d.sources.joinToString(" • ") { "${it.label} ${it.visitors}" }, fontSize = 12.sp, color = Muted, modifier = Modifier.padding(top = 4.dp))
                    }
                }
            }
            item {
                InfoCard("Money") {
                    Text("Sales ${rs(d.sales)} + delivery fees from customers ${rs(d.deliveryFeesCollected)}", fontSize = 13.sp)
                    if (d.discounts > 0) Text("− coupon discounts ${rs(d.discounts)}", fontSize = 13.sp)
                    Text("− commission ${rs(d.commission)} − Sndmart delivery charges ${rs(d.deliveryCharges)}", fontSize = 13.sp)
                    Text("= ${rs(d.netEarning)} to your wallet", fontWeight = FontWeight.Bold)
                    if (d.tableOrders > 0) Text("${d.tableOrders} ordered at your tables: ${rs(d.tableSales)}.", fontSize = 13.sp, color = Muted)
                    if (d.pickupOrders > 0) Text("${d.pickupOrders} collected at your counter (pickup).", fontSize = 13.sp, color = Muted)
                    if (d.openOrders > 0) Text("${d.openOrders} website order(s) in progress (Orders tab, \"Website\" label).", fontSize = 13.sp, color = Muted)
                    if (d.cancelled > 0) Text("${d.cancelled} cancelled or rejected.", fontSize = 13.sp, color = Muted)
                    if (d.repeatCustomers > 0) Text("${d.repeatCustomers} customer(s) ordered more than once.", fontSize = 13.sp, color = Muted)
                }
            }
            if (d.daily.size > 1) item {
                InfoCard("Orders per day") {
                    val max = (d.daily.maxOfOrNull { it.orders } ?: 0).coerceAtLeast(1)
                    Row(Modifier.fillMaxWidth().height(110.dp), horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.Bottom) {
                        d.daily.forEach { day ->
                            Box(Modifier.weight(1f).fillMaxHeight(fraction = (day.orders.toFloat() / max).coerceAtLeast(0.02f))
                                .background(if (day.orders > 0) Blue else Line, RoundedCornerShape(topStart = 3.dp, topEnd = 3.dp)))
                        }
                    }
                    Row(Modifier.fillMaxWidth()) {
                        Text(d.daily.first().date.drop(5), fontSize = 11.sp, color = Muted, modifier = Modifier.weight(1f))
                        Text(d.daily.last().date.drop(5), fontSize = 11.sp, color = Muted)
                    }
                }
            }
            item {
                InfoCard("Top items") {
                    if (d.topItems.isEmpty()) Text("No delivered website orders in this period yet.", color = Muted, fontSize = 13.sp)
                    d.topItems.forEachIndexed { i, t ->
                        Row(Modifier.fillMaxWidth()) {
                            Text("${i + 1}. ${t.name}", modifier = Modifier.weight(1f))
                            Text("${t.qty.toInt()} sold • ${rs(t.sales)}", color = Muted, fontSize = 13.sp)
                        }
                    }
                }
            }
        }
    }
}

/** HH:MM check for the website hours fields. */
private fun validTime(t: String): Boolean = WebsiteMath.isValidTime(t)

@Composable
private fun SettingsTab(website: MyWebsite, store: Storefront, onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit, domain: WebsiteDomain?, designActions: WebsiteDesignActions, deliveryMode: DeliveryMode?, onSetDeliveryMode: (String, (String?) -> Unit) -> Unit, onOpenPlan: () -> Unit) {
    var saving by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var ownHours by remember(store) { mutableStateOf(store.openTime != null) }
    var openTime by remember(store) { mutableStateOf(store.openTime ?: "11:00") }
    var closeTime by remember(store) { mutableStateOf(store.closeTime ?: "23:00") }
    var minOrder by remember(store) { mutableStateOf(store.minOrderAmount.toInt().toString()) }
    var radius by remember(store) { mutableStateOf(store.deliveryRadiusKm?.toInt()?.toString() ?: "") }
    var cash by remember(store) { mutableStateOf(store.acceptCash) }
    var upi by remember(store) { mutableStateOf(store.acceptUpi) }
    var discount by remember(store) { mutableStateOf(store.websiteDiscountPercent.toInt().toString()) }
    var feeMode by remember(store) { mutableStateOf(store.deliveryFeeMode) }
    var fee by remember(store) { mutableStateOf(store.deliveryFee.toInt().toString()) }
    var freeAbove by remember(store) { mutableStateOf(store.freeDeliveryAbove?.toInt()?.toString() ?: "300") }
    var delivers by remember(store) { mutableStateOf(store.deliveryEnabled) }
    var pickup by remember(store) { mutableStateOf(store.pickupEnabled) }
    var pickupNote by remember(store) { mutableStateOf(store.pickupNote ?: "") }
    var trackStock by remember(store) { mutableStateOf(store.trackStock) }
    val isShop = LocalVendorLabels.current.isShop

    fun save(changes: Map<String, Any?>) {
        saving = true; message = null
        onSave(changes) { err -> saving = false; message = err ?: "Saved" }
    }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            InfoCard("Order hours") {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Own hours for the website", modifier = Modifier.weight(1f))
                    Switch(checked = ownHours, onCheckedChange = { ownHours = it })
                }
                Text(if (ownHours) "The website takes orders only between these times (it can run past midnight, like 18:00 to 02:00)."
                     else "The website takes orders whenever you are open in the app.", fontSize = 13.sp, color = Muted)
                if (ownHours) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(value = openTime, onValueChange = { openTime = it.take(5) }, singleLine = true, label = { Text("Opens (HH:MM)") },
                        isError = !validTime(openTime), modifier = Modifier.weight(1f))
                    OutlinedTextField(value = closeTime, onValueChange = { closeTime = it.take(5) }, singleLine = true, label = { Text("Closes (HH:MM)") },
                        isError = !validTime(closeTime), modifier = Modifier.weight(1f))
                }
            }
        }
        item {
            InfoCard("Orders") {
                OutlinedTextField(value = minOrder, onValueChange = { minOrder = it.filter(Char::isDigit).take(4) }, singleLine = true,
                    label = { Text("Minimum order (₹0 = none)") }, prefix = { Text("₹") },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = radius, onValueChange = { radius = it.filter(Char::isDigit).take(2) }, singleLine = true,
                    label = { Text("Deliver up to (km, empty = Sndmart's city limit)") }, suffix = { Text("km") },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.fillMaxWidth())
                radius.toDoubleOrNull()?.let { km ->
                    Text("Sndmart's delivery charge at $km km: ${rs(WebsiteMath.deliveryCharge(km, website.rules.baseKm, website.rules.baseCharge, website.rules.perKmAfter))}", fontSize = 12.sp, color = Muted)
                }
            }
        }
        item {
            InfoCard("Delivery or pickup") {
                SwitchRow("Home delivery", delivers) { delivers = it }
                SwitchRow("Pickup: the customer collects the order", pickup) { pickup = it }
                if (pickup) {
                    OutlinedTextField(value = pickupNote, onValueChange = { pickupNote = it.take(120) }, singleLine = true, label = { Text("Where to collect (for example: Counter 2)") }, modifier = Modifier.fillMaxWidth())
                    Text("Pickup has no delivery fee. Ask the customer for the 4-digit OTP when you hand over the order.", fontSize = 13.sp, color = Muted)
                }
                if (!delivers && !pickup) Text("Keep at least one on.", color = MaterialTheme.colorScheme.error, fontSize = 13.sp)
            }
        }
        if (isShop) item {
            InfoCard("Stock") {
                SwitchRow("Reduce stock automatically with every order", trackStock) { trackStock = it }
                Text(if (trackStock) "Orders from the app and the website both reduce the stock. A cancelled order puts the stock back. At 0 the item shows \"Sold out\"."
                     else "You change the stock number yourself. An item with 0 stock shows \"Sold out\" on the website.", fontSize = 13.sp, color = Muted)
            }
        }
        item {
            InfoCard("Payment") {
                Row(verticalAlignment = Alignment.CenterVertically) { Text("UPI", modifier = Modifier.weight(1f)); Switch(checked = upi, onCheckedChange = { upi = it }) }
                Row(verticalAlignment = Alignment.CenterVertically) { Text("Cash on delivery", modifier = Modifier.weight(1f)); Switch(checked = cash, onCheckedChange = { cash = it }) }
                if (!cash && !upi) Text("Keep at least one on.", color = MaterialTheme.colorScheme.error, fontSize = 13.sp)
            }
        }
        item {
            InfoCard("Delivery fee and website rates") {
                DeliveryFeeEditor(feeMode, fee, freeAbove, { feeMode = it }, { fee = it }, { freeAbove = it })
                OutlinedTextField(value = discount, onValueChange = { discount = it.filter(Char::isDigit).take(2) }, singleLine = true,
                    label = { Text("% less than app rate") }, suffix = { Text("%") },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.fillMaxWidth().padding(top = 8.dp))
            }
        }
        item {
            InfoCard("Plan") {
                Text("${WebsiteMath.percent(store.websiteCommissionPercent)} per website order" + if (store.plan == "subscription_999") " (monthly plan)" else "")
                TextButton(onClick = onOpenPlan) { Text("Plan and payments") }
            }
        }
        item { DeliveryModeCard(deliveryMode, onSetDeliveryMode) }
        item { WebsiteDomainCard(domain, designActions, onOpenPlan) }
        message?.let { item { Text(it, color = if (it == "Saved") Green else MaterialTheme.colorScheme.error) } }
        item {
            Button(enabled = !saving && (cash || upi) && (delivers || pickup) && (!ownHours || (validTime(openTime) && validTime(closeTime))), modifier = Modifier.fillMaxWidth(), onClick = {
                save(mapOf(
                    "website_open_time" to (if (ownHours) openTime else ""), "website_close_time" to (if (ownHours) closeTime else ""),
                    "min_order_amount" to (minOrder.toDoubleOrNull() ?: 0.0), "delivery_radius_km" to (radius.toDoubleOrNull() ?: 0.0),
                    "accept_cash" to cash, "accept_upi" to upi,
                    "delivery_enabled" to delivers, "pickup_enabled" to pickup, "pickup_note" to pickupNote.trim(), "track_stock" to (isShop && trackStock),
                    "website_discount_percent" to (discount.toDoubleOrNull() ?: 0.0),
                    "customer_delivery_fee_mode" to feeMode, "customer_delivery_fee" to (fee.toDoubleOrNull() ?: 0.0),
                    "free_delivery_above" to (if (feeMode == "free_above") freeAbove.toDoubleOrNull() else null)
                ))
            }) { Text(if (saving) "Saving…" else "Save settings") }
        }
    }
}

private val ThemeColors = listOf("#E23744", "#F97316", "#EAB308", "#16A34A", "#0D9488", "#2563EB", "#7C3AED", "#DB2777", "#334155")

@Composable
private fun LookTab(
    store: Storefront,
    categories: List<WebsiteCategory>,
    logoUrl: String?,
    bannerUrl: String?,
    ai: WebsiteAiActions,
    onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit,
    onLoadCategories: () -> Unit,
    onOpenProfile: () -> Unit
) {
    val uri = LocalUriHandler.current
    var saving by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var tagline by remember(store) { mutableStateOf(store.tagline ?: "") }
    var about by remember(store) { mutableStateOf(store.about ?: "") }
    var announcement by remember(store) { mutableStateOf(store.announcement ?: "") }
    var phone by remember(store) { mutableStateOf(store.contactPhone ?: "") }
    var whatsapp by remember(store) { mutableStateOf(store.whatsappPhone ?: "") }
    var instagram by remember(store) { mutableStateOf(store.instagramUrl ?: "") }
    var facebook by remember(store) { mutableStateOf(store.facebookUrl ?: "") }
    var seoTitle by remember(store) { mutableStateOf(store.seoTitle ?: "") }
    var seoDescription by remember(store) { mutableStateOf(store.seoDescription ?: "") }
    // category ids in website order, and the hidden ones
    var order by remember(categories) { mutableStateOf(categories.map { it.id }) }
    var hidden by remember(categories) { mutableStateOf(categories.filter { it.hidden }.map { it.id }.toSet()) }
    val byId = categories.associateBy { it.id }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            InfoCard("Logo and banner") {
                Text("Colours, font, template and the website banner are now in the Design tab.", fontSize = 13.sp, color = Muted)
                Text(if (logoUrl.isNullOrBlank()) "Logo: not added yet" else "Logo: added ✓")
                Text(if (bannerUrl.isNullOrBlank()) "Banner photo: not added yet" else "Banner photo: added ✓")
                Text("The website uses the same logo and banner as the Sndmart app.", fontSize = 13.sp, color = Muted)
                TextButton(onClick = onOpenProfile) { Text("Change logo or banner") }
            }
        }
        item {
            InfoCard(if (LocalVendorLabels.current.isShop) "About your shop" else "About your hotel") {
                OutlinedTextField(value = tagline, onValueChange = { tagline = it.take(120) }, singleLine = true, label = { Text("One line under your name") }, modifier = Modifier.fillMaxWidth())
                WebsiteAiWriteButton("tagline", ai) { tagline = it.text }
                OutlinedTextField(value = about, onValueChange = { about = it.take(600) }, minLines = 3, label = { Text("About us (${about.length}/600)") }, modifier = Modifier.fillMaxWidth())
                WebsiteAiWriteButton("about", ai) { about = it.text }
                OutlinedTextField(value = announcement, onValueChange = { announcement = it.take(120) }, singleLine = true, label = { Text("Offer line at the top, like \"10% off on first order\"") }, modifier = Modifier.fillMaxWidth())
                WebsiteAiWriteButton("announcement", ai) { announcement = it.text }
            }
        }
        item {
            InfoCard("Contact and social") {
                OutlinedTextField(value = phone, onValueChange = { phone = it.filter { ch -> ch.isDigit() || ch == '+' }.take(13) }, singleLine = true, label = { Text("Call number shown on the website") }, isError = !WebsiteMath.isValidPhone(phone),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone), modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = whatsapp, onValueChange = { whatsapp = it.filter { ch -> ch.isDigit() || ch == '+' }.take(13) }, singleLine = true, label = { Text("WhatsApp number") }, isError = !WebsiteMath.isValidPhone(whatsapp),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone), modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = instagram, onValueChange = { instagram = it.trim() }, singleLine = true, label = { Text("Instagram link (https://instagram.com/...)") },
                    isError = !WebsiteMath.isValidInstagram(instagram), modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = facebook, onValueChange = { facebook = it.trim() }, singleLine = true, label = { Text("Facebook link (https://facebook.com/...)") },
                    isError = !WebsiteMath.isValidFacebook(facebook), modifier = Modifier.fillMaxWidth())
                Text("Leave a box empty to hide it. These numbers are public on your website.", fontSize = 12.sp, color = Muted)
            }
        }
        item {
            InfoCard(if (LocalVendorLabels.current.isShop) "Products on the website" else "Menu on the website") {
                if (categories.isEmpty()) Text(if (LocalVendorLabels.current.isShop) "No product categories yet." else "No menu categories yet.", color = Muted, fontSize = 13.sp)
                Text("Use the arrows to set the order. Switch off to hide a category on the website only.", fontSize = 13.sp, color = Muted)
                order.forEachIndexed { i, id ->
                    val cat = byId[id] ?: return@forEachIndexed
                    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                        Column(Modifier.weight(1f)) {
                            Text(cat.name, fontWeight = FontWeight.SemiBold, color = if (id in hidden) Muted else Color.Unspecified)
                            Text("${cat.items} item(s)", fontSize = 12.sp, color = Muted)
                        }
                        TextButton(enabled = i > 0, onClick = { order = WebsiteMath.move(order, i, i - 1) }) { Text("↑") }
                        TextButton(enabled = i < order.size - 1, onClick = { order = WebsiteMath.move(order, i, i + 1) }) { Text("↓") }
                        Switch(checked = id !in hidden, onCheckedChange = { on -> hidden = if (on) hidden - id else hidden + id })
                    }
                }
            }
        }
        item {
            InfoCard("Google search") {
                WebsiteAiWriteButton("seo", ai) { t -> seoTitle = t.text.take(70); seoDescription = (t.subtitle ?: "").take(160) }
                OutlinedTextField(value = seoTitle, onValueChange = { seoTitle = it.take(70) }, singleLine = true, label = { Text("Title (${seoTitle.length}/70)") }, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = seoDescription, onValueChange = { seoDescription = it.take(160) }, minLines = 2, label = { Text("Description (${seoDescription.length}/160)") }, modifier = Modifier.fillMaxWidth())
                Text("Empty = your name and a standard line.", fontSize = 12.sp, color = Muted)
            }
        }
        item {
            InfoCard("QR poster") {
                Text("A printable poster with your website's QR code, for your counter and tables.", fontSize = 13.sp, color = Muted)
                TextButton(onClick = { uri.openUri("${store.url}/poster") }) { Text("Open QR poster") }
            }
        }
        message?.let { item { Text(it, color = if (it == "Saved") Green else MaterialTheme.colorScheme.error) } }
        item {
            val lookOk = WebsiteMath.isValidPhone(phone) && WebsiteMath.isValidPhone(whatsapp) &&
                WebsiteMath.isValidInstagram(instagram) && WebsiteMath.isValidFacebook(facebook)
            if (!lookOk) Text("Fix the boxes marked in red to save.", color = MaterialTheme.colorScheme.error, fontSize = 13.sp)
            Button(enabled = !saving && lookOk, modifier = Modifier.fillMaxWidth(), onClick = {
                saving = true; message = null
                onSave(mapOf(
                    "tagline" to tagline.trim(), "about" to about.trim(), "announcement" to announcement.trim(),
                    "contact_phone" to phone.trim(), "whatsapp_phone" to whatsapp.trim(), "instagram_url" to instagram.trim(), "facebook_url" to facebook.trim(),
                    "seo_title" to seoTitle.trim(), "seo_description" to seoDescription.trim(),
                    "category_order" to order, "hidden_category_ids" to hidden.toList()
                )) { err -> saving = false; message = err ?: "Saved"; if (err == null) onLoadCategories() }
            }) { Text(if (saving) "Saving…" else "Save look") }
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
private fun CustomersTab(customers: List<WebsiteCustomer>, rpc: WebsiteRpc) {
    val context = LocalContext.current
    // the vendor's own notes and tags per customer (CRM)
    var notes by remember { mutableStateOf<Map<String, com.example.data.model.CustomerNote>>(emptyMap()) }
    var editing by remember { mutableStateOf<WebsiteCustomer?>(null) }
    var noteError by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { rpc("vendor_list_customer_notes", emptyMap()) { raw, _ -> raw?.let { r -> runCatching { com.example.data.model.CustomerNote.mapFrom(r) }.onSuccess { notes = it } } } }
    editing?.let { c ->
        val old = notes[c.customerId]
        var tags by remember { mutableStateOf(old?.tags?.joinToString(", ") ?: "") }
        var note by remember { mutableStateOf(old?.note ?: "") }
        AlertDialog(onDismissRequest = { editing = null }, title = { Text(c.name ?: "Customer") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    OutlinedTextField(value = tags, onValueChange = { tags = it.take(200) }, label = { Text("Tags, separated by commas (VIP, regular)") }, singleLine = true)
                    OutlinedTextField(value = note, onValueChange = { note = it.take(500) }, label = { Text("Note (only you can see it)") })
                    noteError?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    rpc("vendor_save_customer_note", mapOf("p_customer_id" to c.customerId, "p_tags" to com.example.data.model.CustomerNote.tagsFrom(tags), "p_note" to note)) { raw, err ->
                        if (err != null) noteError = err else { raw?.let { r -> runCatching { com.example.data.model.CustomerNote.mapFrom(r) }.onSuccess { notes = it } }; editing = null; noteError = null }
                    }
                }) { Text("Save") }
            },
            dismissButton = { TextButton(onClick = { editing = null }) { Text("Cancel") } })
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item { Text("People who ordered from your website. Their number is shown when you deliver the order yourself; when a Sndmart rider delivers, it stays with the rider.", fontSize = 13.sp, color = Muted) }
        if (customers.isEmpty()) item { Text("No website customers yet. Share your website link to get your first order.", color = Muted) }
        items(customers, key = { it.customerId }) { c ->
            Surface(shape = RoundedCornerShape(12.dp), color = Color.White, border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(c.name ?: "Customer", fontWeight = FontWeight.Bold)
                        Text("${c.phone?.let { "$it • " }.orEmpty()}${c.orders} order(s) • ${rs(c.spent)}", fontSize = 12.sp, color = Muted)
                        notes[c.customerId]?.let { n ->
                            if (n.tags.isNotEmpty()) Text(n.tags.joinToString(" • "), fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                            n.note?.let { Text(it, fontSize = 12.sp, color = Muted) }
                        }
                    }
                    TextButton(onClick = { editing = c }) { Text("Note") }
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
