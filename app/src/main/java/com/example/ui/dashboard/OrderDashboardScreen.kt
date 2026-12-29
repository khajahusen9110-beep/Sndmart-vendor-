@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)

package com.example.ui.dashboard

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.repeatOnLifecycle
import com.example.data.model.DashboardDay
import com.example.data.model.DashboardKind
import com.example.data.model.DashboardOrder
import com.example.data.model.DashboardPeriod
import com.example.data.model.OrderDashboard
import com.example.data.model.OrderDashboard.Companion.money
import com.example.data.model.OrderDashboard.Companion.orders
import com.example.data.model.OrderDashboards
import com.example.ui.components.StatusBadge
import com.example.ui.theme.*
import com.example.ui.website.WebsiteRpc
import com.example.util.OrderAge
import com.example.util.WebsiteMath
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay

// Where the money is, the same three colours everywhere on these screens
private val UpiColor = PolishBlue
private val CashColor = PolishEmeraldDark
private val PendingColor = Color(0xFFD97706)

fun dashboardIcon(kind: DashboardKind): ImageVector = when (kind) {
    DashboardKind.TABLE -> Icons.Filled.QrCode2
    DashboardKind.WEBSITE -> Icons.Filled.Language
    DashboardKind.APP -> Icons.Filled.PhoneAndroid
}

/** Home: one line per dashboard with today's numbers. Each one opens its own screen. */
@Composable
fun OrderDashboardsCard(data: OrderDashboards, onOpen: (DashboardKind) -> Unit, onOpenWebsite: (() -> Unit)?) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text("Order dashboards", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold, color = Slate900)
        DashboardKind.entries.forEach { kind ->
            val noWebsite = kind == DashboardKind.WEBSITE && !data.hasWebsite
            if (kind == DashboardKind.TABLE && !data.hasTables || noWebsite && onOpenWebsite == null) return@forEach
            val t = data.of(kind)
            Surface(onClick = { if (noWebsite) onOpenWebsite?.invoke() else onOpen(kind) }, shape = RoundedCornerShape(20.dp), color = PolishSurfaceLight, border = BorderStroke(1.dp, PolishBorderLight), modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Box(Modifier.size(42.dp).clip(RoundedCornerShape(14.dp)).background(SpruceContainerLight), contentAlignment = Alignment.Center) {
                        Icon(dashboardIcon(kind), contentDescription = null, tint = SprucePrimary, modifier = Modifier.size(22.dp))
                    }
                    Column(Modifier.weight(1f)) {
                        Text(kind.title, fontWeight = FontWeight.Bold, fontSize = 15.sp, color = Slate900)
                        Text(if (noWebsite) "You have no website yet. Tap to make it." else if (t.orders == 0) "No orders today" else "Today: ${orders(t.orders)}", fontSize = 12.sp, color = Slate500)
                        if (t.pending > 0) Text("${money(t.pending)} pending", fontSize = 12.sp, fontWeight = FontWeight.Bold, color = PolishAmberDark)
                    }
                    if (!noWebsite) Text(money(t.amount), fontWeight = FontWeight.ExtraBold, fontSize = 16.sp, color = Slate900)
                    Icon(Icons.Filled.ChevronRight, contentDescription = null, tint = Slate400)
                }
            }
        }
    }
}

/** One dashboard on its own screen: the money of the chosen days, and every order behind it. */
@Composable
fun OrderDashboardScreen(kind: DashboardKind, rpc: WebsiteRpc, onBack: () -> Unit, onOpenOrder: (id: String) -> Unit, onOpenTables: (() -> Unit)? = null) {
    BackHandler { onBack() }
    var period by remember(kind) { mutableStateOf(DashboardPeriod.TODAY) }
    var tab by remember(kind) { mutableIntStateOf(0) }
    var filter by remember(kind) { mutableStateOf("all") }
    var search by remember(kind) { mutableStateOf("") }
    var data by remember(kind) { mutableStateOf<OrderDashboard?>(null) }
    var message by remember(kind) { mutableStateOf<String?>(null) }
    var rows by remember(kind) { mutableStateOf<List<DashboardOrder>?>(null) }
    var more by remember(kind) { mutableStateOf(false) }
    var loadingMore by remember(kind) { mutableStateOf(false) }
    var listMessage by remember(kind) { mutableStateOf<String?>(null) }
    var reload by remember(kind) { mutableIntStateOf(0) }
    var choosing by remember { mutableStateOf(false) }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current

    fun loadSummary() {
        val asked = period
        val (from, to) = asked.range()
        rpc("vendor_order_dashboard", mapOf("p_kind" to kind.key, "p_from" to from, "p_to" to to)) { raw, err ->
            if (asked != period) return@rpc  // other days were chosen meanwhile
            val parsed = raw?.let { runCatching { OrderDashboard.parse(it) }.getOrNull() }
            if (parsed != null) { data = parsed; message = null } else message = err ?: "Could not load the dashboard. Please try again."
        }
    }

    fun loadList(offset: Int) {
        val asked = Triple(period, filter, search)
        val (from, to) = period.range()
        if (offset > 0) loadingMore = true
        rpc("vendor_order_dashboard_list", mapOf("p_kind" to kind.key, "p_from" to from, "p_to" to to, "p_filter" to filter, "p_search" to search.trim(), "p_offset" to offset)) { raw, err ->
            loadingMore = false
            if (asked != Triple(period, filter, search)) return@rpc
            val page = raw?.let { runCatching { DashboardOrder.pageFrom(it) }.getOrNull() }
            if (page != null) {
                rows = if (offset == 0) page.first else (rows.orEmpty() + page.first).distinctBy { it.id }
                more = page.second; listMessage = null
            } else listMessage = err ?: "Could not load the orders. Please try again."
        }
    }

    // today moves: fresh numbers every 30 seconds while the screen is open
    LaunchedEffect(kind, period, reload) {
        data = null; message = null
        lifecycle.lifecycle.repeatOnLifecycle(androidx.lifecycle.Lifecycle.State.STARTED) {
            while (true) { loadSummary(); if (!period.includesToday()) awaitCancellation(); delay(30_000) }
        }
    }
    LaunchedEffect(kind, period, reload, filter, search) {
        rows = null; more = false; listMessage = null
        if (search.isNotBlank()) delay(400)
        lifecycle.lifecycle.repeatOnLifecycle(androidx.lifecycle.Lifecycle.State.STARTED) {
            while (true) { if (rows.orEmpty().size <= 30) loadList(0); if (!period.includesToday()) awaitCancellation(); delay(30_000) }
        }
    }
    fun show(f: String) { filter = f; search = ""; tab = 1 }

    // small texts on two lines: lines close together, as big as the text needs
    CompositionLocalProvider(LocalTextStyle provides LocalTextStyle.current.copy(lineHeight = androidx.compose.ui.unit.TextUnit.Unspecified)) { Scaffold(
        containerColor = PolishBackgroundLight,
        topBar = {
            TopAppBar(
                title = { Text(kind.title, fontWeight = FontWeight.Bold) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } },
                actions = { IconButton(onClick = { reload++ }) { Icon(Icons.Filled.Refresh, "Refresh") } }
            )
        }
    ) { pad ->
        Column(Modifier.padding(pad).fillMaxSize()) {
            Column(Modifier.padding(horizontal = 16.dp)) {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    DashboardPeriod.FIXED.forEach { p -> FilterChip(selected = period.key == p.key, onClick = { period = p }, label = { Text(p.label) }) }
                    FilterChip(selected = period.key == "dates", onClick = { choosing = true }, label = { Text("Choose dates") }, leadingIcon = { Icon(Icons.Filled.CalendarMonth, null, Modifier.size(16.dp)) })
                }
                Text(period.text(), fontSize = 12.sp, color = Slate500, modifier = Modifier.padding(bottom = 6.dp))
            }
            TabRow(selectedTabIndex = tab, containerColor = PolishBackgroundLight) {
                val n = data?.let { it.orders + it.cancelled }
                listOf("Summary", if (n == null) "Orders" else "Orders ($n)").forEachIndexed { i, t -> Tab(selected = tab == i, onClick = { tab = i }, text = { Text(t, fontWeight = FontWeight.Bold) }) }
            }
            if (tab == 0) SummaryTab(kind, data, message, { reload++ }, ::show, onOpenTables) {
                period = DashboardPeriod.dates(WebsiteMath.dayFromToday(-92, dayMillis(period.range().first)), WebsiteMath.dayFromToday(-1, dayMillis(period.range().first))); show("pending")
            }
            else OrdersTab(kind, rows, more, loadingMore, listMessage, filter, search, { filter = it }, { search = it.take(40) }, { reload++ }, { loadList(rows.orEmpty().size) }, onOpenOrder, onOpenTables)
        }
    }
    }
    if (choosing) ChooseDates({ choosing = false }) { from, to -> period = DashboardPeriod.dates(from, to); choosing = false }
}

/** Noon of a day in India, to count days from it. */
private fun dayMillis(day: String): Long = runCatching {
    java.text.SimpleDateFormat("yyyy-MM-dd HH", java.util.Locale.ENGLISH).apply { timeZone = java.util.TimeZone.getTimeZone("Asia/Kolkata") }.parse("$day 12")!!.time
}.getOrDefault(System.currentTimeMillis())

@Composable
private fun ChooseDates(onClose: () -> Unit, onChosen: (String, String) -> Unit) {
    val state = rememberDateRangePickerState(yearRange = 2024..(WebsiteMath.dayFromToday(0).take(4).toIntOrNull() ?: 2030))
    fun day(ms: Long?): String? = ms?.let { java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.ENGLISH).apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }.format(java.util.Date(it)) }
    val from = day(state.selectedStartDateMillis)
    val to = day(state.selectedEndDateMillis)
    val problem = DashboardPeriod.problem(from, to)
    DatePickerDialog(
        onDismissRequest = onClose,
        confirmButton = { TextButton(enabled = problem == null, onClick = { from?.let { onChosen(it, to ?: it) } }) { Text("Show") } },
        dismissButton = { TextButton(onClick = onClose) { Text("Cancel") } }
    ) {
        DateRangePicker(state = state, modifier = Modifier.weight(1f), showModeToggle = false,
            title = { Text("Choose one day, or the first and the last day", fontSize = 14.sp, modifier = Modifier.padding(start = 24.dp, top = 16.dp, end = 24.dp)) },
            headline = {
                Text(if (from == null) "No day chosen" else if (to == null || to == from) WebsiteMath.niceDate(from) else "${WebsiteMath.niceDate(from)} – ${WebsiteMath.niceDate(to)}",
                    fontSize = 18.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(start = 24.dp, end = 24.dp, bottom = 8.dp))
            })
        if (from != null && problem != null) Text(problem, fontSize = 12.sp, color = PolishRoseDark, modifier = Modifier.padding(horizontal = 24.dp))
    }
}

@Composable
private fun DashCard(title: String? = null, content: @Composable ColumnScope.() -> Unit) {
    Surface(shape = RoundedCornerShape(20.dp), color = PolishSurfaceLight, border = BorderStroke(1.dp, PolishBorderLight), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            title?.let { Text(it, fontWeight = FontWeight.ExtraBold, fontSize = 16.sp, color = Slate900) }
            content()
        }
    }
}

@Composable
private fun Line(label: String, value: String, bold: Boolean = false) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(label, fontSize = 14.sp, color = if (bold) Slate900 else Slate700, fontWeight = if (bold) FontWeight.Bold else FontWeight.Normal, modifier = Modifier.weight(1f))
        Text(value, fontSize = 14.sp, color = Slate900, fontWeight = if (bold) FontWeight.ExtraBold else FontWeight.Medium, textAlign = TextAlign.End)
    }
}

/** UPI, cash and pending of one amount as one bar; the parts have a small gap. Nothing is drawn for a part of 0. */
@Composable
private fun SplitBar(upi: Double, cash: Double, pending: Double, height: Int, modifier: Modifier = Modifier) {
    val parts = listOf(upi to UpiColor, cash to CashColor, pending to PendingColor).filter { it.first > 0 }
    val sum = parts.sumOf { it.first }
    Row(modifier.height(height.dp).clip(RoundedCornerShape(4.dp)), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        parts.forEach { (v, c) -> Box(Modifier.weight((v / sum).toFloat().coerceAtLeast(0.02f)).fillMaxHeight().background(c)) }
    }
}

@Composable
private fun Dot(color: Color) = Box(Modifier.size(10.dp).clip(CircleShape).background(color))

@Composable
private fun MoneyRow(color: Color, label: String, note: String, amount: Double, onClick: () -> Unit) {
    Surface(onClick = onClick, color = Color.Transparent, shape = RoundedCornerShape(12.dp), modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Dot(color)
            Column(Modifier.weight(1f)) {
                Text(label, fontSize = 15.sp, fontWeight = FontWeight.Bold, color = Slate900)
                Text(note, fontSize = 12.sp, color = Slate500)
            }
            Text(money(amount), fontSize = 16.sp, fontWeight = FontWeight.ExtraBold, color = Slate900)
            Icon(Icons.Filled.ChevronRight, contentDescription = null, tint = Slate400, modifier = Modifier.size(18.dp))
        }
    }
}

@Composable
private fun Problem(text: String, onRetry: () -> Unit) = DashCard {
    Text(text, color = PolishRoseDark, fontSize = 14.sp)
    OutlinedButton(onClick = onRetry) { Text("Try again") }
}

@Composable
private fun SummaryTab(kind: DashboardKind, data: OrderDashboard?, message: String?, onRetry: () -> Unit, onShow: (String) -> Unit, onOpenTables: (() -> Unit)?, onShowEarlier: () -> Unit) {
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        message?.let { item { Problem(it, onRetry) } }
        val d = data
        if (d == null) { if (message == null) item { Box(Modifier.fillMaxWidth().padding(32.dp)) { CircularProgressIndicator(Modifier.align(Alignment.Center)) } }; return@LazyColumn }

        item {
            DashCard {
                Text(kind.about, fontSize = 12.sp, color = Slate500)
                Text(money(d.amount), fontSize = 32.sp, fontWeight = FontWeight.ExtraBold, color = Slate900)
                Text(if (d.isEmpty) kind.empty else listOfNotNull(orders(d.orders), "${d.delivered} done".takeIf { d.delivered > 0 }, "${d.open} in progress".takeIf { d.open > 0 }, "${d.cancelled} cancelled".takeIf { d.cancelled > 0 }).joinToString(" • "),
                    fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Slate600)
                if (d.amount > 0) SplitBar(d.upi, d.cash, d.pending, 12, Modifier.fillMaxWidth())
                Column {
                    MoneyRow(UpiColor, "UPI paid", orders(d.upiOrders), d.upi) { onShow("upi") }
                    HorizontalDivider(color = PolishBorderLight)
                    MoneyRow(CashColor, if (kind == DashboardKind.TABLE) "Cash received" else "COD / cash received",
                        orders(d.cashOrders) + (if (d.cashWithRider > 0) " • riders took ${money(d.cashWithRider)}" else ""), d.cash) { onShow("cash") }
                    HorizontalDivider(color = PolishBorderLight)
                    MoneyRow(PendingColor, "Pending payment",
                        if (d.pending <= 0) "Nothing is pending" else listOfNotNull("Cash ${money(d.cashDue)} (${d.cashDueOrders})".takeIf { d.cashDue > 0 }, "UPI ${money(d.upiDue)} (${d.upiDueOrders})".takeIf { d.upiDue > 0 }).joinToString(" • "), d.pending) { onShow("pending") }
                }
                if (kind == DashboardKind.TABLE && onOpenTables != null) OutlinedButton(onClick = onOpenTables, modifier = Modifier.fillMaxWidth()) { Text(if (d.pending > 0) "Open tables to close bills" else "Open tables") }
            }
        }
        if (d.earlierOrders > 0) item {
            Surface(onClick = onShowEarlier, shape = RoundedCornerShape(16.dp), color = PolishAmberLight, border = BorderStroke(1.dp, PolishAmber), modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Icon(Icons.Filled.Warning, contentDescription = null, tint = PolishAmberDark)
                    Text("From the days before: ${orders(d.earlierOrders)} with ${money(d.earlierAmount)} still to be paid.", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Slate900, modifier = Modifier.weight(1f))
                    Text("SHOW", fontSize = 12.sp, fontWeight = FontWeight.ExtraBold, color = PolishAmberDark)
                }
            }
        }
        if (d.orders > 0) item {
            DashCard("Your earnings") {
                Line("You earned (${orders(d.delivered)} done)", money(d.earning), bold = true)
                if (d.commission > 0) Line("Sndmart fee, already taken off", money(d.commission))
                if (d.deliveryCharges > 0) Line("Sndmart delivery charge, already taken off", money(d.deliveryCharges))
                if (d.discounts > 0) Line("Discounts you gave", money(d.discounts))
                if (d.deliveryFees > 0) Line("Delivery fees customers paid", money(d.deliveryFees))
                if (d.refunds > 0) Line("Refunded for returns", money(d.refunds))
                if (d.wallet > 0) Line("Paid from customers' Sndmart wallets, on top", money(d.wallet))
                HorizontalDivider(color = PolishBorderLight)
                Line("Average order", money(d.average))
                Line("Customers", "${d.customers}")
                if (kind == DashboardKind.WEBSITE) Line("Delivery / pickup", "${d.orders - d.pickupOrders} / ${d.pickupOrders}")
                if (d.open > 0) Text("Orders in progress are counted here when they are done.", fontSize = 12.sp, color = Slate500)
            }
        }
        if (d.tables.isNotEmpty()) item {
            DashCard("Table by table") {
                d.tables.forEach { t ->
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(t.name, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = Slate900)
                            Text(orders(t.orders), fontSize = 12.sp, color = Slate500)
                        }
                        Column(horizontalAlignment = Alignment.End) {
                            Text(money(t.amount), fontSize = 14.sp, fontWeight = FontWeight.Bold, color = Slate900)
                            if (t.pending > 0) Text("${money(t.pending)} pending", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = PolishAmberDark)
                        }
                    }
                }
            }
        }
        val bars = d.bars()
        if (bars.size > 1) item { DayBars(bars) }
        if (d.topItems.isNotEmpty()) item {
            DashCard("Best sellers") { d.topItems.forEach { t -> Line("${t.name} × ${WebsiteMath.plain(t.qty)}", money(t.revenue)) } }
        }
    }
}

@Composable
private fun DayBars(bars: List<DashboardDay>) = DashCard(if (bars.first().day.length == 7) "Month by month" else "Day by day") {
    Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        listOf(UpiColor to "UPI paid", CashColor to "Cash", PendingColor to "Pending").forEach { (c, l) ->
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) { Dot(c); Text(l, fontSize = 12.sp, color = Slate600) }
        }
    }
    val max = bars.maxOf { it.amount }.coerceAtLeast(1.0)
    bars.asReversed().forEach { b ->
        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(Modifier.fillMaxWidth()) {
                Text(OrderDashboard.barLabel(b.day), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Slate900)
                Text("  ${orders(b.orders)}", fontSize = 12.sp, color = Slate500, modifier = Modifier.weight(1f).alignByBaseline())
                Text(money(b.amount), fontSize = 13.sp, fontWeight = FontWeight.Bold, color = Slate900)
            }
            if (b.amount > 0) SplitBar(b.upi, b.cash, b.pending, 8, Modifier.fillMaxWidth((b.amount / max).toFloat().coerceIn(0.03f, 1f)))
        }
    }
}

@Composable
private fun OrdersTab(
    kind: DashboardKind, rows: List<DashboardOrder>?, more: Boolean, loadingMore: Boolean, message: String?, filter: String, search: String,
    onFilter: (String) -> Unit, onSearch: (String) -> Unit, onRetry: () -> Unit, onMore: () -> Unit, onOpenOrder: (String) -> Unit, onOpenTables: (() -> Unit)?
) {
    var opened by remember { mutableStateOf<String?>(null) }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        item {
            OutlinedTextField(value = search, onValueChange = onSearch, singleLine = true, modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(16.dp),
                placeholder = { Text(if (kind == DashboardKind.TABLE) "Order number, table or name" else "Order number or name", fontSize = 14.sp) },
                leadingIcon = { Icon(Icons.Filled.Search, null) },
                trailingIcon = if (search.isEmpty()) null else ({ IconButton(onClick = { onSearch("") }) { Icon(Icons.Filled.Close, "Clear") } }))
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                DashboardOrder.FILTERS.forEach { (k, l) -> FilterChip(selected = filter == k, onClick = { onFilter(k) }, label = { Text(l, fontSize = 12.sp) }) }
            }
        }
        message?.let { item { Problem(it, onRetry) } }
        if (rows == null) { if (message == null) item { Box(Modifier.fillMaxWidth().padding(24.dp)) { CircularProgressIndicator(Modifier.align(Alignment.Center)) } }; return@LazyColumn }
        if (rows.isEmpty()) item { Text(if (search.isNotBlank() || filter != "all") "No orders found. Try another choice." else kind.empty, color = Slate500, fontSize = 14.sp, modifier = Modifier.padding(vertical = 16.dp)) }
        rows.groupBy { OrderAge.dateGroup(it.at) }.forEach { (day, list) ->
            item(key = "day-$day") { Text(day, fontSize = 13.sp, fontWeight = FontWeight.Bold, color = Slate600, modifier = Modifier.padding(top = 4.dp)) }
            items(list, key = { it.id }) { o ->
                OrderRow(o, opened == o.id, { opened = if (opened == o.id) null else o.id }, onOpenOrder, onOpenTables)
            }
        }
        if (more) item {
            OutlinedButton(onClick = onMore, enabled = !loadingMore, modifier = Modifier.fillMaxWidth()) { Text(if (loadingMore) "Loading…" else "Show more orders") }
        }
    }
}

@Composable
private fun PayChip(o: DashboardOrder) {
    val (ink, back, icon) = when (o.pay) {
        "upi_paid" -> Triple(Color(0xFF075985), PolishBlueLight, Icons.Filled.CheckCircle)
        "cash_paid" -> Triple(PolishEmeraldDark, PolishEmeraldLight, Icons.Filled.Payments)
        "cash_due", "upi_due" -> Triple(Color(0xFF92400E), PolishAmberLight, Icons.Filled.Schedule)
        "paid_cancelled" -> Triple(PolishRoseDark, PolishRoseLight, Icons.Filled.Warning)
        else -> Triple(Slate600, Slate100, Icons.Filled.Block)
    }
    Surface(color = back, shape = RoundedCornerShape(8.dp)) {
        Row(Modifier.padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Icon(icon, contentDescription = null, tint = ink, modifier = Modifier.size(14.dp))
            Text(o.payLabel, fontSize = 12.sp, fontWeight = FontWeight.Bold, color = ink)
        }
    }
}

/** One order; a tap opens its full bill right below. */
@Composable
private fun OrderRow(o: DashboardOrder, open: Boolean, onToggle: () -> Unit, onOpenOrder: (String) -> Unit, onOpenTables: (() -> Unit)?) {
    Surface(onClick = onToggle, shape = RoundedCornerShape(18.dp), color = PolishSurfaceLight, border = BorderStroke(if (open) 1.5.dp else 1.dp, if (open) SprucePrimary else PolishBorderLight), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("#${o.number}", fontWeight = FontWeight.Bold, fontSize = 14.sp, color = Slate900, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                if (o.way == "table" && o.status == "delivered") StatusBadge("delivered", label = "BILL CLOSED") else StatusBadge(o.status)
            }
            Text(listOf(o.wayLabel, o.customer, OrderAge.timeLabel(o.at)).filter { it.isNotBlank() }.joinToString(" • "), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Slate700)
            if (!open) Text(o.items.filter { !it.removed }.joinToString(", ") { "${WebsiteMath.plain(it.qty)}x ${it.name}" }, fontSize = 12.sp, color = Slate500, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Row(verticalAlignment = Alignment.CenterVertically) {
                PayChip(o)
                Spacer(Modifier.weight(1f))
                Text(money(o.total), fontSize = 16.sp, fontWeight = FontWeight.ExtraBold, color = if (o.isClosed) Slate500 else Slate900)
                Icon(if (open) Icons.Filled.ExpandLess else Icons.Filled.ExpandMore, contentDescription = if (open) "Close" else "Details", tint = Slate400)
            }
            if (open) OrderBill(o, onOpenOrder, onOpenTables)
        }
    }
}

@Composable
private fun OrderBill(o: DashboardOrder, onOpenOrder: (String) -> Unit, onOpenTables: (() -> Unit)?) {
    HorizontalDivider(color = PolishBorderLight)
    o.items.forEach { i ->
        Line("${WebsiteMath.plain(i.qty)} × ${i.name}${i.size?.let { " ($it)" } ?: ""}" + if (i.removed) " – not available" else "", if (i.removed) "–" else money(i.total))
    }
    HorizontalDivider(color = PolishBorderLight)
    if (o.subtotal != o.total) Line("Items", money(o.subtotal))
    if (o.discount > 0) Line("Discount", "− ${money(o.discount)}")
    if (o.promo > 0) Line("Sndmart offer", "− ${money(o.promo)}")
    if (o.deliveryFee > 0) Line("Delivery fee", money(o.deliveryFee))
    if (o.fees > 0) Line("Handling and platform fee", money(o.fees))
    if (o.wallet > 0) Line("Paid from the customer's Sndmart wallet", "− ${money(o.wallet)}")
    Line(if (o.isOpen) "Total to pay" else "Total", money(o.total), bold = true)
    if (!o.isClosed && listOf(o.upi, o.cash, o.cashDue, o.upiDue).count { it > 0 } > 1) {
        if (o.upi > 0) Line("Paid online in advance", money(o.upi))
        if (o.cash > 0) Line("Cash received", money(o.cash))
        if (o.cashDue > 0) Line("Cash to collect", money(o.cashDue))
    }
    if (o.payNote.isNotBlank()) Text(o.payNote, fontSize = 12.sp, color = Slate600)
    val paid = listOfNotNull(stamp(o.paidAt)?.let { "Paid $it" }, o.paymentRef?.let { "Payment no. $it" })
    if (paid.isNotEmpty()) Text(paid.joinToString(" • "), fontSize = 12.sp, color = Slate600)
    o.refund?.let { Text("${money(it)} was refunded for a return.", fontSize = 12.sp, color = PolishRoseDark) }
    if (!o.isClosed) {
        HorizontalDivider(color = PolishBorderLight)
        if (o.commission > 0) Line("Sndmart fee, already taken off", money(o.commission))
        if (o.deliveryCharge > 0) Line("Sndmart delivery charge, already taken off", money(o.deliveryCharge))
        Line(if (o.isOpen) "You will earn" else "You earned", money(o.earning), bold = true)
    }
    val facts = listOfNotNull(
        o.note?.let { "Note: $it" }, o.scheduledFor?.let { s -> stamp(s)?.let { "Scheduled for $it" } },
        o.deliveredAt?.takeIf { o.status == "delivered" }?.let { s -> stamp(s)?.let { (if (o.way == "table") "Served and closed " else if (o.way == "pickup") "Picked up " else "Delivered ") + it } },
        o.cancelledAt?.takeIf { o.isClosed }?.let { s -> stamp(s)?.let { "Cancelled $it" } }, o.lastStep?.let { if (o.isClosed) "Reason: $it" else it }, o.billNo?.let { "Bill no. $it" })
    if (facts.isNotEmpty()) Column(verticalArrangement = Arrangement.spacedBy(2.dp)) { facts.forEach { Text(it, fontSize = 12.sp, color = Slate600) } }
    if (o.isOpen) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Button(onClick = { onOpenOrder(o.id) }, modifier = Modifier.weight(1f), shape = RoundedCornerShape(12.dp)) { Text("Open order") }
        if (o.way == "table" && onOpenTables != null) OutlinedButton(onClick = onOpenTables, modifier = Modifier.weight(1f), shape = RoundedCornerShape(12.dp)) { Text("Open tables") }
    }
}

/** "Today 7:05 PM", "Sat, 27 Dec 7:05 PM" */
private fun stamp(iso: String?): String? = iso?.let { val t = OrderAge.timeLabel(it); if (t.isEmpty()) null else "${OrderAge.dateGroup(it)} $t" }
