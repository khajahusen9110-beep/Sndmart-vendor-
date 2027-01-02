package com.example.ui.dashboard

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.Order
import com.example.data.model.Vendor
import com.example.ui.components.OrderCardSkeleton
import com.example.ui.components.StatusBadge
import com.example.ui.components.AppCard
import com.example.ui.components.ShortcutTile
import com.example.ui.theme.*
import com.example.ui.viewmodel.DashboardUiState
import com.example.util.CurrencyFormatter

@Composable
fun DashboardScreen(
    vendor: Vendor,
    state: DashboardUiState,
    onToggleStoreOpen: (Boolean) -> Unit,
    onNavigateToEarnings: () -> Unit,
    onNavigateToOrders: (statusFilter: String?) -> Unit,
    onOrderClick: (Order) -> Unit,
    onRefresh: () -> Unit,
    onSendTestAlert: () -> Unit = {},
    onFixAlerts: () -> Unit = {},
    onRequestIgnoreBatteryOptimization: () -> Unit = {},
    onDismissAutostartTip: () -> Unit = {},
    onOpenAppInfo: () -> Unit = {},
    quotesWaiting: Int = 0,
    onOpenQuotes: (() -> Unit)? = null,
    websiteLive: Boolean = false,
    websiteUrl: String? = null,
    onOpenWebsite: (() -> Unit)? = null,
    deliveryMode: com.example.data.model.DeliveryMode? = null,
    onSetDeliveryMode: ((String, (String?) -> Unit) -> Unit)? = null,
    orderDashboards: com.example.data.model.OrderDashboards? = null,
    onOpenOrderDashboard: (com.example.data.model.DashboardKind) -> Unit = {},
    onOpenPlans: (() -> Unit)? = null,
    planName: String? = null,
    onOpenReviews: () -> Unit = {},
    modifier: Modifier = Modifier
) {
    val remoteCfg by com.example.remote.RemoteConfigStore.config.collectAsState()
    val hasRemote = remoteCfg.blocks.any { it.slot == "home" }
    LazyColumn(
        modifier = modifier
            .fillMaxSize()
            .background(PolishBackgroundLight),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        // Announcements from the City Admin (no app update needed)
        if (hasRemote) item { com.example.remote.RemoteBlocksStrip("home", onScreen = { com.example.remote.RemoteActions.open(it) }, modifier = Modifier.offset(x = (-16).dp)) }

        if (!state.errorMessage.isNullOrBlank()) {
            item {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = PolishRoseLight,
                    border = BorderStroke(1.dp, PolishRose.copy(alpha = 0.35f)),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier.padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Default.Warning,
                            contentDescription = null,
                            tint = PolishRose,
                            modifier = Modifier.size(20.dp)
                        )
                        Text(
                            text = state.errorMessage,
                            style = MaterialTheme.typography.bodySmall,
                            color = PolishRoseDark,
                            fontWeight = FontWeight.Medium,
                            modifier = Modifier.weight(1f)
                        )
                        OutlinedButton(
                            onClick = onRefresh,
                            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp),
                            shape = RoundedCornerShape(8.dp)
                        ) {
                            Text("Retry", fontSize = 12.sp)
                        }
                    }
                }
            }
        }

        // A closed shop is the one thing that must not be missed (the switch itself is in the top bar, on every tab)
        if (!state.isStoreOpen) item {
            AppCard(color = PolishRoseLight) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("Your shop is closed", fontSize = 18.sp, fontWeight = FontWeight.ExtraBold, color = PolishRoseDark)
                    Text("Customers cannot order right now.", fontSize = 14.sp, color = Slate700)
                    Button(onClick = { onToggleStoreOpen(true) }, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
                        Text("Open the shop", fontWeight = FontWeight.ExtraBold, fontSize = 15.sp)
                    }
                }
            }
        }

        // 1.5. New orders: what needs the vendor's attention right now (the same for a hotel and for every kind of shop)
        item {
            val labels = com.example.ui.LocalVendorLabels.current
            var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
            LaunchedEffect(Unit) { while (true) { kotlinx.coroutines.delay(30_000); now = System.currentTimeMillis() } }
            val newOrders = state.recentOrders.filter { it.status?.trim()?.lowercase() == "confirmed" }
            val count = maxOf(state.confirmedOrdersCount, newOrders.size)
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("New Orders", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold, color = Slate900)
                        if (count > 0) Surface(color = PolishAmberDark, shape = RoundedCornerShape(50)) {
                            Text("$count", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.ExtraBold, modifier = Modifier.padding(horizontal = 9.dp, vertical = 2.dp))
                        }
                    }
                    TextButton(onClick = { onNavigateToOrders("CONFIRMED") }) {
                        Text("See all", color = SprucePrimary, fontWeight = FontWeight.Bold, fontSize = 12.sp)
                    }
                }
                if (state.isLoading && state.recentOrders.isEmpty()) {
                    OrderCardSkeleton()
                } else if (newOrders.isEmpty()) {
                    Surface(
                        modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(20.dp),
                        color = PolishEmeraldLight.copy(alpha = 0.45f), border = BorderStroke(1.dp, PolishEmerald.copy(alpha = 0.3f))
                    ) {
                        Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Icon(Icons.Default.CheckCircle, contentDescription = null, tint = PolishEmerald, modifier = Modifier.size(28.dp))
                            Column {
                                Text("No new orders right now", fontWeight = FontWeight.Bold, color = PolishEmeraldDark)
                                Text(if (state.isStoreOpen) "New orders appear here the moment they arrive." else "Your store is closed, so customers cannot order.", fontSize = 12.sp, color = Slate600)
                            }
                        }
                    }
                } else {
                    newOrders.take(5).forEach { order ->
                        com.example.ui.orders.OrderCardSurface(status = order.status, onClick = { onOrderClick(order) }) {
                            Column(Modifier.fillMaxWidth().padding(start = 18.dp, end = 14.dp, top = 14.dp, bottom = 14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                        Text("#${order.orderNumber ?: order.id.take(6).uppercase()}", fontWeight = FontWeight.Bold, color = Slate900)
                                        Surface(color = PolishAmberDark, shape = RoundedCornerShape(6.dp)) {
                                            Text("NEW", color = Color.White, fontSize = 10.sp, fontWeight = FontWeight.ExtraBold, modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp))
                                        }
                                    }
                                    val age = com.example.util.OrderAge.label(com.example.util.OrderAge.minutesSince(order.createdAt, now))
                                    if (age.isNotEmpty()) Text(age, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = PolishAmberDark)
                                }
                                Text(
                                    order.customer?.full_name?.takeIf { it.isNotBlank() } ?: order.customer?.fullName?.takeIf { it.isNotBlank() } ?: order.customerName ?: "Guest Customer",
                                    fontWeight = FontWeight.SemiBold, fontSize = 14.sp, color = Slate900
                                )
                                val names = order.orderItems.orEmpty().joinToString(", ") { "${(it.quantity ?: 1.0).toInt()}x ${it.nameWithVariant}" }
                                if (names.isNotBlank()) Text(names, fontSize = 12.sp, color = Slate600, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                com.example.ui.orders.scheduledWindowLabel(order.scheduled_for, order.scheduled_until)?.let { w ->
                                    Text("⏰ Scheduled: $w", fontSize = 11.5.sp, fontWeight = FontWeight.Bold, color = PolishAmberDark)
                                }
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                                    Text("${order.orderItems?.size ?: 1} ${if (labels.isHotel) "items" else "products"} • ${CurrencyFormatter.format(order.totalAmount)}", fontSize = 12.sp, color = Slate500)
                                    Text("Open order ›", fontSize = 11.5.sp, fontWeight = FontWeight.ExtraBold, color = SprucePrimary)
                                }
                            }
                        }
                    }
                    if (count > newOrders.size) {
                        TextButton(onClick = { onNavigateToOrders("CONFIRMED") }) { Text("See all $count new orders", fontWeight = FontWeight.Bold, color = SprucePrimary) }
                    }
                }
            }
        }

        // 2. Today, in three numbers
        item {
            AppCard {
                Column(Modifier.padding(vertical = 14.dp)) {
                    Text("Today", fontSize = 14.sp, fontWeight = FontWeight.Bold, color = Slate500, modifier = Modifier.padding(horizontal = 16.dp))
                    Row(Modifier.fillMaxWidth().padding(top = 6.dp)) {
                        TodayNumber(state.ordersTodayCount.toString(), "Orders", Modifier.weight(1f)) { onNavigateToOrders(null) }
                        TodayNumber(state.todayEarningsVendorAmount?.let { CurrencyFormatter.format(it) } ?: "--", "You earned", Modifier.weight(1.3f), onClick = onNavigateToEarnings)
                        TodayNumber(state.confirmedOrdersCount.toString(), "To prepare", Modifier.weight(1f), highlight = state.confirmedOrdersCount > 0) { onNavigateToOrders("CONFIRMED") }
                    }
                }
            }
        }

        // 3. Money in the wallet
        item {
            Surface(shape = RoundedCornerShape(20.dp), color = SprucePrimaryDark, modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Column(Modifier.weight(1f)) {
                        Text("Wallet balance", fontSize = 13.sp, color = Color.White.copy(alpha = 0.8f))
                        Text(if (state.hasValidWalletBalance || !state.isWalletBalanceError) CurrencyFormatter.format(state.walletBalance) else "--",
                            fontSize = 28.sp, fontWeight = FontWeight.ExtraBold, color = Color.White)
                        if (state.isWalletBalanceError) Text(if (state.hasValidWalletBalance) "Old balance. Tap to retry" else "Could not load. Tap to retry",
                            fontSize = 12.sp, color = Color.White, modifier = Modifier.clip(RoundedCornerShape(6.dp)).clickable { onRefresh() })
                    }
                    Button(onClick = onNavigateToEarnings, shape = RoundedCornerShape(14.dp),
                        colors = ButtonDefaults.buttonColors(containerColor = BrandOrange, contentColor = InkOnOrange),
                        modifier = Modifier.heightIn(min = 48.dp)) { Text("Withdraw", fontWeight = FontWeight.ExtraBold, fontSize = 15.sp) }
                }
            }
        }

        // 4. Shortcuts: what a seller looks for, each with a name
        item {
            val tiles = buildList<@Composable (Modifier) -> Unit> {
                if (onOpenPlans != null) add { m -> ShortcutTile(Icons.Filled.WorkspacePremium, "Plans", planName?.let { "Your plan: $it" } ?: "Prices and benefits", onOpenPlans, m, BrandOrangeText, BrandOrangeSoft) }
                if (onOpenWebsite != null) add { m -> ShortcutTile(Icons.Filled.Language, "My website", if (websiteLive) "It is on" else "Create it", onOpenWebsite, m) }
                if (onOpenQuotes != null) add { m -> ShortcutTile(Icons.Filled.RequestQuote, "Price requests", if (quotesWaiting > 0) "$quotesWaiting waiting" else "None waiting", onOpenQuotes, m, alert = quotesWaiting > 0) }
                add { m -> ShortcutTile(Icons.Filled.Star, "Reviews", if (state.averageRating > 0.0) "${"%.1f".format(state.averageRating)} ★ rating" else "No reviews yet", onOpenReviews, m, PolishAmberDark, PolishAmberLight) }
            }
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                tiles.chunked(2).forEach { pair ->
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        pair.forEach { tile -> tile(Modifier.weight(1f)) }
                        if (pair.size == 1) Spacer(Modifier.weight(1f))
                    }
                }
            }
        }

        // Own delivery or Myzaar riders
        if (onSetDeliveryMode != null) item { com.example.ui.delivery.DeliveryModeCard(deliveryMode, onSetDeliveryMode) }

        // Tables, website and app: a dashboard of their own for each
        if (orderDashboards != null) item { OrderDashboardsCard(orderDashboards, onOpenOrderDashboard, onOpenWebsite) }

        // 4. Recent Orders Section Header
        item {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 4.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = "Recent Orders",
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Bold,
                    color = Slate900
                )
                TextButton(onClick = { onNavigateToOrders(null) }) {
                    Text(
                        text = "See all",
                        color = SprucePrimary,
                        fontWeight = FontWeight.Bold,
                        fontSize = 14.sp
                    )
                }
            }
        }

        // Recent Orders List
        if (state.isLoading && state.recentOrders.isEmpty()) {
            items(2) {
                OrderCardSkeleton()
            }
        } else if (state.recentOrders.isEmpty()) {
            item {
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(20.dp),
                    color = PolishSurfaceLight,
                    border = BorderStroke(1.dp, PolishBorderLight)
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(28.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.ReceiptLong,
                            contentDescription = null,
                            tint = Slate400,
                            modifier = Modifier.size(36.dp)
                        )
                        Spacer(modifier = Modifier.height(8.dp))
                        Text(
                            text = "No recent orders",
                            style = MaterialTheme.typography.bodyMedium,
                            color = Slate500
                        )
                    }
                }
            }
        } else {
            items(state.recentOrders.filter { it.status?.trim()?.lowercase() != "confirmed" }.take(6), key = { it.id }) { order ->
                Surface(
                    onClick = { onOrderClick(order) },
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(20.dp),
                    color = PolishSurfaceLight,
                    border = BorderStroke(1.dp, PolishBorderLight)
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(16.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(14.dp),
                            modifier = Modifier.weight(1f)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(42.dp)
                                    .clip(CircleShape)
                                    .background(PolishBackgroundLight),
                                contentAlignment = Alignment.Center
                            ) {
                                Text(
                                    text = "#${order.orderNumber?.takeLast(3) ?: order.id.take(3).uppercase()}",
                                    color = SprucePrimary,
                                    fontWeight = FontWeight.Bold,
                                    fontSize = 13.sp
                                )
                            }
                            Column {
                                Text(
                                    text = order.customer?.full_name?.takeIf { it.isNotBlank() } ?: order.customer?.fullName?.takeIf { it.isNotBlank() } ?: order.customerName ?: "Guest Customer",
                                    fontWeight = FontWeight.Bold,
                                    fontSize = 14.sp,
                                    color = Slate900
                                )
                                Text(
                                    text = "${order.orderItems?.size ?: 1} Items • ${CurrencyFormatter.format(order.totalAmount)}",
                                    fontSize = 12.sp,
                                    color = Slate500
                                )
                            }
                        }

                        StatusBadge(status = order.status ?: "pending")
                    }
                }
            }
        }
    }

    // One-time Autostart & Background Protection Tip for OEM phones (Xiaomi, Vivo, Oppo, Realme, Samsung)
    if (state.showAutostartTipDialog) {
        val oemName = android.os.Build.MANUFACTURER.replaceFirstChar { it.uppercase() }
        AlertDialog(
            modifier = androidx.compose.ui.Modifier.then(com.example.util.TapFeedbackModifier),
            onDismissRequest = onDismissAutostartTip,
            icon = {
                Icon(
                    imageVector = Icons.Default.Security,
                    contentDescription = null,
                    tint = PolishAmberDark,
                    modifier = Modifier.size(32.dp)
                )
            },
            title = {
                Text(
                    text = "Background Order Alerts",
                    fontWeight = FontWeight.Bold,
                    fontSize = 17.sp,
                    color = Slate900
                )
            },
            text = {
                Text(
                    text = "On $oemName phones, please enable 'Auto-start' and set Battery to 'No restrictions' in App Info so you never miss new customer order alarms when the phone is locked or app is closed.",
                    fontSize = 13.5.sp,
                    lineHeight = 19.sp,
                    color = Slate700
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        onDismissAutostartTip()
                        onOpenAppInfo()
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = SprucePrimary),
                    shape = RoundedCornerShape(10.dp)
                ) {
                    Text("Open App Info", fontWeight = FontWeight.Bold)
                }
            },
            dismissButton = {
                TextButton(onClick = onDismissAutostartTip) {
                    Text("Got it", color = Slate600)
                }
            },
            shape = RoundedCornerShape(20.dp)
        )
    }
}


/** One big number with its name under it; the whole column is the button. */
@Composable
private fun TodayNumber(value: String, label: String, modifier: Modifier, highlight: Boolean = false, onClick: () -> Unit) {
    Column(modifier.clip(RoundedCornerShape(14.dp)).clickable(onClick = onClick).padding(vertical = 6.dp, horizontal = 4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Text(value, fontSize = 24.sp, fontWeight = FontWeight.ExtraBold, color = if (highlight) BrandOrangeText else Slate900, maxLines = 1)
        Text(label, fontSize = 13.sp, color = Slate500, maxLines = 1)
    }
}
