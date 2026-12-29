@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package com.example.ui.orders

import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import kotlinx.coroutines.launch
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.clickable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.Order
import com.example.util.CurrencyFormatter
import com.example.util.OrderAge
import com.example.ui.components.OrderCardSkeleton
import com.example.ui.components.StatusBadge
import com.example.ui.theme.*
import com.example.ui.viewmodel.OrdersUiState
import kotlinx.coroutines.delay

val ORDER_STATUS_FILTERS = listOf(
    "ALL" to "All",
    "CONFIRMED" to "Confirmed",
    "SCHEDULED" to "Scheduled",
    "PREPARING" to "Preparing",
    "READY" to "Ready",
    "OUT_FOR_DELIVERY" to "Out for Delivery",
    "DELIVERED" to "Delivered",
    "CANCELLED" to "Cancelled",
    "REJECTED" to "Rejected"
)

/** A scheduled order that is still to be made (not yet delivered, cancelled or rejected). */
private fun isActiveScheduled(o: Order): Boolean =
    o.isScheduled && o.status?.lowercase() in setOf("confirmed", "preparing", "ready", "out_for_delivery")

/** Waiting for the kitchen: accepted by the City Admin, or a new order from the shop's own website. */
private fun isNewOrder(o: Order): Boolean = o.status?.lowercase() == "confirmed" || o.waitsForVendor

private fun matchesOrderFilter(o: Order, key: String): Boolean = when (key) {
    "ALL" -> true
    "SCHEDULED" -> isActiveScheduled(o)
    "CONFIRMED" -> isNewOrder(o)
    else -> o.status.equals(key, ignoreCase = true)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun OrdersScreen(
    state: OrdersUiState,
    loadCustomPhotoUrl: suspend (String) -> String? = { null },
    // the customer's number and address, only for orders this shop delivers itself and website orders
    loadOrderContact: suspend (String) -> com.example.data.model.OrderContact? = { null },
    onFilterChange: (String) -> Unit,
    onSelectOrder: (Order?) -> Unit,
    onUpdateOrderStatus: (orderId: String, fromStatus: String, newStatus: String, onComplete: (Boolean, String?) -> Unit) -> Unit,
    onRejectItem: (itemId: String, reason: String?, onComplete: (Boolean, String?) -> Unit) -> Unit = { _, _, _ -> },
    // own delivery: "delivered" needs the customer's 4-digit OTP; the OTP can be sent to the customer again
    onCompleteOwnDelivery: (orderId: String, otp: String, onComplete: (Boolean, String?) -> Unit) -> Unit = { _, _, _ -> },
    onSendOwnDeliveryOtp: (orderId: String, onResult: (String) -> Unit) -> Unit = { _, _ -> },
    // an order from a table (QR on the table): served and paid, no OTP
    onFinishTableOrder: (orderId: String, onComplete: (Boolean, String?) -> Unit) -> Unit = { _, _ -> },
    onRefresh: () -> Unit,
    onLoadMore: () -> Unit = {},
    onSearchQueryChange: (String) -> Unit = {},
    modifier: Modifier = Modifier
) {
    val context = LocalContext.current
    // ticks every 30 s so a scheduled order's "Prepare from" button opens by itself
    var nowMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) { while (true) { kotlinx.coroutines.delay(30_000); nowMs = System.currentTimeMillis() } }
    var orderToCancel by remember { mutableStateOf<Order?>(null) }
    var orderToDeliver by remember { mutableStateOf<Order?>(null) }
    var orderToFinish by remember { mutableStateOf<Order?>(null) }
    var localSearchText by remember { mutableStateOf(state.searchQuery) }

    // Rule 5: Debounce search inputs by 400ms
    LaunchedEffect(localSearchText) {
        if (localSearchText != state.searchQuery) {
            delay(400)
            onSearchQueryChange(localSearchText)
        }
    }

    val filteredOrders = remember(state.orders, state.next, state.canLoadMore, state.activeFilter, state.searchQuery) {
        val visibleOrders = (if (state.activeFilter == "ALL" && state.searchQuery.isBlank()) state.inOrder else state.orders).filter { it.isVisibleToVendor }
        val byFilter = visibleOrders.filter { matchesOrderFilter(it, state.activeFilter) }
            // the scheduled list reads by time: the order due first comes first
            .let { l -> if (state.activeFilter == "SCHEDULED") l.sortedBy { it.scheduledForMillis ?: Long.MAX_VALUE } else l }

        if (state.searchQuery.isBlank()) {
            byFilter
        } else {
            val q = state.searchQuery.trim().lowercase()
            byFilter.filter { order ->
                (order.orderNumber?.lowercase()?.contains(q) == true) ||
                order.id.lowercase().contains(q) ||
                (order.customer?.full_name?.lowercase()?.contains(q) == true) ||
                (order.customerName?.lowercase()?.contains(q) == true) ||
                (order.customer?.phone?.contains(q) == true) ||
                (order.customerPhone?.contains(q) == true) ||
                (order.address?.address_line?.lowercase()?.contains(q) == true) ||
                (order.deliveryAddress?.lowercase()?.contains(q) == true)
            }
        }
    }

    // "New" = confirmed orders still waiting for the kitchen; shown first under their own header
    val newOrders = remember(filteredOrders) { filteredOrders.filter(::isNewOrder) }
    val otherOrders = remember(filteredOrders) { filteredOrders.filterNot(::isNewOrder) }

    // Refreshes the "x min ago" label on new orders
    var nowMillis by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) {
        while (true) {
            delay(30_000)
            nowMillis = System.currentTimeMillis()
        }
    }

    // Beyond "New vs Earlier", group non-pending orders by day so a hotel owner can tell a
    // fresh order from an old one at a glance, not just by its status badge.
    val otherOrdersByDay = remember(otherOrders) {
        val groups = LinkedHashMap<String, MutableList<Order>>()
        otherOrders.forEach { order ->
            val key = OrderAge.dateGroup(order.createdAt)
            groups.getOrPut(key) { mutableListOf() }.add(order)
        }
        groups
    }

    val listState = rememberLazyListState()
    com.example.ui.components.LoadMoreNearEnd(listState, filteredOrders.size, state.canLoadMore && !state.isLoadingMore && !state.isLoading && !state.isFinding, onLoadMore)

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(PolishBackgroundLight)
    ) {
        // Search Input (Rule 5: Debounced 400ms)
        Surface(
            color = PolishSurfaceLight,
            modifier = Modifier.fillMaxWidth()
        ) {
            OutlinedTextField(
                value = localSearchText,
                onValueChange = { localSearchText = it },
                placeholder = { Text("Search by order #, customer, phone...", fontSize = 13.sp) },
                leadingIcon = {
                    Icon(imageVector = Icons.Default.Search, contentDescription = null, tint = Slate400, modifier = Modifier.size(18.dp))
                },
                trailingIcon = {
                    if (localSearchText.isNotEmpty()) {
                        IconButton(onClick = { localSearchText = "" }) {
                            Icon(imageVector = Icons.Default.Close, contentDescription = "Clear", tint = Slate400, modifier = Modifier.size(16.dp))
                        }
                    }
                },
                singleLine = true,
                shape = RoundedCornerShape(12.dp),
                colors = OutlinedTextFieldDefaults.colors(
                    focusedBorderColor = SprucePrimary,
                    unfocusedBorderColor = PolishBorderLight,
                    focusedContainerColor = PolishBackgroundLight,
                    unfocusedContainerColor = PolishBackgroundLight
                ),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 8.dp)
            )
        }

        // Filter Chips Row
        Surface(
            color = PolishSurfaceLight,
            border = BorderStroke(1.dp, PolishBorderLight),
            modifier = Modifier.fillMaxWidth()
        ) {
            LazyRow(
                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                items(ORDER_STATUS_FILTERS) { (filterKey, label) ->
                    val isSelected = state.activeFilter.equals(filterKey, ignoreCase = true)
                    val visibleOrders = state.orders.filter { it.isVisibleToVendor }
                    val count = (if (filterKey == "ALL") state.inOrder.filter { it.isVisibleToVendor } else visibleOrders).count { matchesOrderFilter(it, filterKey) }

                    FilterChip(
                        selected = isSelected,
                        onClick = { onFilterChange(filterKey) },
                        label = {
                            Text(
                                text = "$label ($count${if (state.canLoadMore && filterKey in setOf("ALL", "DELIVERED", "CANCELLED")) "+" else ""})", // "20+": the list goes on
                                fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Medium
                            )
                        },
                        colors = FilterChipDefaults.filterChipColors(
                            selectedContainerColor = if (filterKey == "CONFIRMED") SprucePrimary else SpruceContainer,
                            selectedLabelColor = if (filterKey == "CONFIRMED") Color.White else SpruceOnContainer,
                            containerColor = PolishBackgroundLight,
                            labelColor = Slate700
                        ),
                        shape = RoundedCornerShape(50)
                    )
                }
            }
        }

        // Orders List
        LazyColumn(
            state = listState,
            modifier = Modifier
                .fillMaxSize()
                .padding(horizontal = 16.dp),
            contentPadding = PaddingValues(vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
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

            // Rule 7: Show skeleton loaders while initial data is fetching
            if ((state.isLoading && state.orders.isEmpty()) || (state.isFinding && filteredOrders.isEmpty())) {
                items(4) {
                    OrderCardSkeleton()
                }
            } else if (filteredOrders.isEmpty()) {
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
                                .padding(40.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.Center
                        ) {
                            Icon(
                                imageVector = if (!state.errorMessage.isNullOrBlank()) Icons.Default.Warning else Icons.Outlined.ReceiptLong,
                                contentDescription = null,
                                tint = if (!state.errorMessage.isNullOrBlank()) PolishRose else Slate400,
                                modifier = Modifier.size(48.dp)
                            )
                            Spacer(modifier = Modifier.height(12.dp))
                            Text(
                                text = if (!state.errorMessage.isNullOrBlank()) "Unable to load orders"
                                else "No ${if (state.activeFilter != "ALL") state.activeFilter.lowercase() else ""} orders found",
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.Bold,
                                color = Slate900
                            )
                            Text(
                                text = if (!state.errorMessage.isNullOrBlank()) state.errorMessage
                                else "Orders placed by customers will appear here in real time.",
                                style = MaterialTheme.typography.bodySmall,
                                color = Slate500,
                                textAlign = androidx.compose.ui.text.style.TextAlign.Center
                            )
                            if (!state.errorMessage.isNullOrBlank()) {
                                Spacer(modifier = Modifier.height(14.dp))
                                Button(
                                    onClick = onRefresh,
                                    shape = RoundedCornerShape(10.dp),
                                    colors = ButtonDefaults.buttonColors(containerColor = PolishRose)
                                ) {
                                    Icon(imageVector = Icons.Default.Refresh, contentDescription = null, modifier = Modifier.size(16.dp))
                                    Spacer(modifier = Modifier.width(6.dp))
                                    Text("Retry Loading Orders", fontWeight = FontWeight.Bold)
                                }
                            }
                        }
                    }
                }
            } else {
                val renderOrder: @Composable (Order) -> Unit = { order ->
                    val isConfirmed = isNewOrder(order)
                    val isPreparing = order.status?.lowercase() == "preparing"

                    OrderCardSurface(
                        status = order.status,
                        onClick = { onSelectOrder(order) }
                    ) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            // Top Row: Order # + Status
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                // on small phones the tags go to a second line instead of pushing the status away
                                FlowRow(
                                    modifier = Modifier.weight(1f).padding(end = 8.dp),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    verticalArrangement = Arrangement.spacedBy(4.dp)
                                ) {
                                    Text(
                                        text = "#${order.orderNumber ?: order.id.take(6).uppercase()}",
                                        style = MaterialTheme.typography.titleMedium,
                                        fontWeight = FontWeight.Bold,
                                        color = Slate900
                                    )
                                    if (order.isWebsiteOrder) {
                                        Surface(color = Color(0xFFDBEAFE), shape = RoundedCornerShape(6.dp), border = BorderStroke(1.dp, Color(0xFF2563EB))) {
                                            Text("🌐 Website", modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = Color(0xFF1D4ED8))
                                        }
                                    }
                                    if (order.isTable) {
                                        Surface(color = Color(0xFFDCFCE7), shape = RoundedCornerShape(6.dp), border = BorderStroke(1.dp, Color(0xFF16A34A))) {
                                            Text("🍽️ ${order.table_name}", modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp), fontSize = 12.sp, fontWeight = FontWeight.ExtraBold, color = Color(0xFF15803D))
                                        }
                                        if (order.mustCheckGuest) Surface(color = Color(0xFFFFFBEB), shape = RoundedCornerShape(6.dp), border = BorderStroke(1.dp, Color(0xFFF59E0B))) {
                                            Text("👀 Check the guest", modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp), fontSize = 12.sp, fontWeight = FontWeight.ExtraBold, color = Color(0xFFC2410C))
                                        }
                                    } else if (order.isPickup) {
                                        Surface(color = Color(0xFFF3E8FF), shape = RoundedCornerShape(6.dp), border = BorderStroke(1.dp, Color(0xFF9333EA))) {
                                            Text("🛍️ Pickup", modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = Color(0xFF7E22CE))
                                        }
                                    } else if (order.isOwnDelivery) {
                                        Surface(color = Color(0xFFFFEDD5), shape = RoundedCornerShape(6.dp), border = BorderStroke(1.dp, Color(0xFFEA580C))) {
                                            Text("🛵 Own delivery", modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = Color(0xFFC2410C))
                                        }
                                    }
                                    scheduledWindowLabel(order.scheduled_for, order.scheduled_until)?.let { w ->
                                        Surface(color = PolishAmberLight, shape = RoundedCornerShape(6.dp), border = BorderStroke(1.dp, PolishAmber)) {
                                            Text("⏰ $w", modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = PolishAmberDark)
                                        }
                                    }
                                    if (isConfirmed) {
                                        Surface(
                                            color = PolishAmberDark,
                                            shape = RoundedCornerShape(6.dp)
                                        ) {
                                            Text(
                                                text = "NEW",
                                                color = Color.White,
                                                fontSize = 10.sp,
                                                fontWeight = FontWeight.ExtraBold,
                                                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                                            )
                                        }
                                        val age = OrderAge.label(OrderAge.minutesSince(order.createdAt, nowMillis))
                                        if (age.isNotEmpty()) {
                                            Text(
                                                text = age,
                                                fontSize = 11.sp,
                                                fontWeight = FontWeight.SemiBold,
                                                color = PolishAmberDark
                                            )
                                        }
                                    }
                                }

                                Column(horizontalAlignment = Alignment.End) {
                                    StatusBadge(status = order.status ?: "pending")
                                    val placedAt = OrderAge.timeLabel(order.createdAt)
                                    if (placedAt.isNotEmpty()) {
                                        Text(
                                            text = placedAt,
                                            fontSize = 11.sp,
                                            color = Slate500,
                                            modifier = Modifier.padding(top = 2.dp)
                                        )
                                    }
                                }
                            }

                            ResponseTimer(order, Modifier.padding(vertical = 6.dp))

                            val foodSubtotal = order.subtotal
                                ?: order.orderItems?.sumOf { it.totalPrice.takeIf { p -> p > 0 } ?: (it.unitPrice * (it.quantity ?: 1.0)) }
                                ?: order.totalAmount
                            val hasFees = (order.deliveryFee ?: 0.0) > 0 || (order.handlingFee ?: 0.0) > 0 || foodSubtotal < order.totalAmount

                            // Customer & Price
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column {
                                    val customerDisplayName = order.customer?.full_name?.takeIf { it.isNotBlank() }
                                        ?: order.customer?.fullName?.takeIf { it.isNotBlank() } 
                                        ?: order.customerName 
                                        ?: "Guest Customer"
                                    Text(
                                        text = customerDisplayName,
                                        fontWeight = FontWeight.SemiBold,
                                        style = MaterialTheme.typography.bodyLarge,
                                        color = Slate900
                                    )
                                    Text(
                                        text = "${order.orderItems?.size ?: 0} items ordered",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = Slate500
                                    )
                                }

                                Column(horizontalAlignment = Alignment.End) {
                                    Text(
                                        text = CurrencyFormatter.format(foodSubtotal),
                                        fontSize = 18.sp,
                                        fontWeight = FontWeight.Bold,
                                        color = PolishEmeraldDark
                                    )
                                    Text(
                                        text = if (hasFees) (if (com.example.ui.LocalVendorLabels.current.isHotel) "Food" else "Items") + " (Total ${CurrencyFormatter.format(order.totalAmount)})" else (if (com.example.ui.LocalVendorLabels.current.isHotel) "Food Subtotal" else "Items Subtotal"),
                                        fontSize = 10.5.sp,
                                        color = Slate500
                                    )
                                }
                            }

                            // If order is delivered, show credit banner
                            if (order.status?.lowercase() == "delivered") {
                                Surface(
                                    color = PolishEmeraldLight.copy(alpha = 0.5f),
                                    shape = RoundedCornerShape(8.dp),
                                    border = BorderStroke(1.dp, PolishEmeraldDark.copy(alpha = 0.2f)),
                                    modifier = Modifier.fillMaxWidth()
                                ) {
                                    Row(
                                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                                    ) {
                                        Icon(
                                            imageVector = Icons.Default.CheckCircle,
                                            contentDescription = null,
                                            tint = PolishEmeraldDark,
                                            modifier = Modifier.size(15.dp)
                                        )
                                        Column {
                                            Text(
                                                text = "Credited to wallet: ${CurrencyFormatter.format(walletCreditFor(order, foodSubtotal))}",
                                                fontWeight = FontWeight.Bold,
                                                fontSize = 12.sp,
                                                color = PolishEmeraldDark
                                            )
                                            commissionNote(order, foodSubtotal)?.let {
                                                Text(text = it, fontSize = 10.5.sp, color = PolishEmeraldDark.copy(alpha = 0.8f))
                                            }
                                        }
                                    }
                                }
                            }

                            // Order items summary preview
                            val summaryItems = order.orderItems
                            if (!summaryItems.isNullOrEmpty()) {
                                Surface(
                                    color = PolishBackgroundLight,
                                    shape = RoundedCornerShape(10.dp),
                                    modifier = Modifier.fillMaxWidth()
                                ) {
                                    Column(modifier = Modifier.padding(10.dp)) {
                                        summaryItems.take(3).forEach { item ->
                                            Text(
                                                text = "• ${item.intQuantity}x ${item.nameWithVariant}",
                                                fontSize = 12.sp,
                                                color = Slate700
                                            )
                                        }
                                        if (summaryItems.size > 3) {
                                            Text(
                                                text = "+ ${summaryItems.size - 3} more items...",
                                                fontSize = 11.sp,
                                                color = SprucePrimary,
                                                fontWeight = FontWeight.SemiBold
                                            )
                                        }
                                    }
                                }
                            }

                            // Quick Action Buttons based on Vendor Workflow:
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                when (order.status?.lowercase()) {
                                    "pending" -> if (order.waitsForVendor) {
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                                            verticalAlignment = Alignment.CenterVertically
                                        ) {
                                            OutlinedButton(
                                                onClick = { orderToCancel = order },
                                                enabled = !state.isUpdating,
                                                colors = ButtonDefaults.outlinedButtonColors(contentColor = PolishRose),
                                                shape = RoundedCornerShape(12.dp),
                                                modifier = Modifier.weight(0.7f)
                                            ) {
                                                Text("Reject")
                                            }
                                            Button(
                                                onClick = {
                                                    onUpdateOrderStatus(order.id, "pending", "confirmed") { success, err ->
                                                        if (!success) Toast.makeText(context, err ?: "Could not accept the order. Please try again.", Toast.LENGTH_LONG).show()
                                                    }
                                                },
                                                enabled = !state.isUpdating,
                                                colors = ButtonDefaults.buttonColors(containerColor = SprucePrimary),
                                                shape = RoundedCornerShape(12.dp),
                                                modifier = Modifier.weight(1.3f)
                                            ) {
                                                Icon(imageVector = Icons.Default.CheckCircle, contentDescription = null, modifier = Modifier.size(16.dp))
                                                Spacer(modifier = Modifier.width(6.dp))
                                                Text("Accept order", fontWeight = FontWeight.Bold)
                                            }
                                        }
                                    }
                                    "confirmed" -> {
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                                            verticalAlignment = Alignment.CenterVertically
                                        ) {
                                            OutlinedButton(
                                                onClick = { orderToCancel = order },
                                                enabled = !state.isUpdating,
                                                colors = ButtonDefaults.outlinedButtonColors(contentColor = PolishRose),
                                                shape = RoundedCornerShape(12.dp),
                                                modifier = Modifier.weight(0.7f)
                                            ) {
                                                Text("Cancel")
                                            }
                                            val waitUntil = order.prepareFromMillis?.takeIf { order.isScheduled && it > nowMs }
                                            Button(
                                                onClick = {
                                                    onUpdateOrderStatus(order.id, "confirmed", "preparing") { success, err ->
                                                        if (!success) {
                                                            Toast.makeText(context, err ?: "Could not start preparing. Please try again.", Toast.LENGTH_LONG).show()
                                                        }
                                                    }
                                                },
                                                enabled = !state.isUpdating && waitUntil == null,
                                                colors = ButtonDefaults.buttonColors(containerColor = SprucePrimary),
                                                shape = RoundedCornerShape(12.dp),
                                                modifier = Modifier.weight(1.3f)
                                            ) {
                                                Icon(imageVector = if (waitUntil != null) Icons.Default.Schedule else Icons.Default.Kitchen, contentDescription = null, modifier = Modifier.size(16.dp))
                                                Spacer(modifier = Modifier.width(6.dp))
                                                Text(
                                                    if (waitUntil != null) "Prepare from " + java.text.SimpleDateFormat("h:mm a", java.util.Locale.ENGLISH).apply { timeZone = java.util.TimeZone.getTimeZone("Asia/Kolkata") }.format(java.util.Date(waitUntil))
                                                    else "Start Preparing",
                                                    fontWeight = FontWeight.Bold
                                                )
                                            }
                                        }
                                    }
                                    "preparing", "ready", "out_for_delivery" -> if (order.isOwnDelivery) {
                                        val st = order.status!!.lowercase()
                                        // pickup: ready -> the customer collects it with the OTP; own delivery: out for delivery -> OTP at the door
                                        // table: ready -> it is served and paid at the counter
                                        val stays = order.isPickup || order.isTable
                                        val outNow = st == if (stays) "ready" else "out_for_delivery"
                                        val next = if (stays) "ready" else "out_for_delivery"
                                        Button(
                                            onClick = {
                                                if (outNow && order.isTable) orderToFinish = order
                                                else if (outNow) orderToDeliver = order
                                                else onUpdateOrderStatus(order.id, st, next) { success, err ->
                                                    if (!success) Toast.makeText(context, err ?: "Could not update the order. Please try again.", Toast.LENGTH_LONG).show()
                                                }
                                            },
                                            enabled = !state.isUpdating,
                                            colors = ButtonDefaults.buttonColors(containerColor = if (outNow) PolishEmeraldDark else Color(0xFFEA580C)),
                                            shape = RoundedCornerShape(12.dp),
                                            modifier = Modifier.fillMaxWidth()
                                        ) {
                                            Icon(imageVector = if (outNow || stays) Icons.Default.CheckCircle else Icons.Default.DeliveryDining, contentDescription = null, modifier = Modifier.size(16.dp))
                                            Spacer(modifier = Modifier.width(6.dp))
                                            Text(when { outNow && order.isTable -> if (order.cashToCollect) "Served and paid" else "Served"; order.isTable -> "Ready for ${order.table_name}"; outNow && order.isPickup -> "Customer collected it (OTP)"; order.isPickup -> "Ready, tell the customer"; outNow -> "Mark delivered"; else -> "Out for delivery (you deliver)" }, fontWeight = FontWeight.Bold)
                                        }
                                    } else if (order.status?.lowercase() == "preparing") {
                                        Surface(
                                            color = SpruceContainer,
                                            shape = RoundedCornerShape(12.dp),
                                            modifier = Modifier.fillMaxWidth()
                                        ) {
                                            Row(
                                                modifier = Modifier.padding(10.dp),
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.Center
                                            ) {
                                                Icon(
                                                    imageVector = Icons.Default.DeliveryDining,
                                                    contentDescription = null,
                                                    tint = SprucePrimary,
                                                    modifier = Modifier.size(18.dp)
                                                )
                                                Spacer(modifier = Modifier.width(6.dp))
                                                Text(
                                                    text = "Assigning delivery partner...",
                                                    fontSize = 12.sp,
                                                    fontWeight = FontWeight.SemiBold,
                                                    color = SpruceOnContainer
                                                )
                                            }
                                        }
                                    } else {
                                        Surface(
                                            color = PolishPurpleLight,
                                            shape = RoundedCornerShape(12.dp),
                                            modifier = Modifier.fillMaxWidth()
                                        ) {
                                            Row(
                                                modifier = Modifier.padding(10.dp),
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.Center
                                            ) {
                                                Icon(
                                                    imageVector = Icons.Default.DeliveryDining,
                                                    contentDescription = null,
                                                    tint = PolishPurple,
                                                    modifier = Modifier.size(18.dp)
                                                )
                                                Spacer(modifier = Modifier.width(6.dp))
                                                Text(
                                                    text = if (order.status?.lowercase() == "out_for_delivery") "Out for delivery" else "Delivery partner assigned",
                                                    fontSize = 12.sp,
                                                    fontWeight = FontWeight.Medium,
                                                    color = PolishPurple
                                                )
                                            }
                                        }
                                    }
                                    "delivered" -> {
                                        Surface(color = PolishEmeraldLight, shape = RoundedCornerShape(50), border = BorderStroke(1.dp, PolishEmerald.copy(alpha = 0.5f))) {
                                            Text(
                                                text = if (order.isTable) "✓ Served at ${order.table_name}" else "✓ Order completed & delivered",
                                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 5.dp),
                                                fontSize = 12.sp,
                                                color = PolishEmeraldDark,
                                                fontWeight = FontWeight.Bold
                                            )
                                        }
                                    }
                                    "cancelled" -> {
                                        Surface(color = PolishRoseLight, shape = RoundedCornerShape(50), border = BorderStroke(1.dp, PolishRose.copy(alpha = 0.5f))) {
                                            Text(
                                                text = "✕ Order cancelled",
                                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 5.dp),
                                                fontSize = 12.sp,
                                                color = PolishRoseDark,
                                                fontWeight = FontWeight.Bold
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                if (newOrders.isNotEmpty() && otherOrders.isNotEmpty()) {
                    item(key = "header_new") { OrderSectionHeader("New orders", newOrders.size, isNew = true) }
                    items(newOrders, key = { it.id }) { renderOrder(it) }
                    item(key = "header_earlier") { OrderSectionHeader("Earlier orders", otherOrders.size, isNew = false) }
                    otherOrdersByDay.forEach { (day, dayOrders) ->
                        item(key = "day_$day") { OrderDayHeader(day) }
                        items(dayOrders, key = { it.id }) { renderOrder(it) }
                    }
                } else if (otherOrders.isNotEmpty()) {
                    // No pending "new" orders right now — still group the rest by day so a
                    // fresh order never looks identical to an old, already-settled one.
                    otherOrdersByDay.forEach { (day, dayOrders) ->
                        item(key = "day_$day") { OrderDayHeader(day) }
                        items(dayOrders, key = { it.id }) { renderOrder(it) }
                    }
                } else {
                    if (newOrders.isNotEmpty() && state.activeFilter == "ALL") {
                        item(key = "header_new") { OrderSectionHeader("New orders", newOrders.size, isNew = true) }
                    }
                    items(filteredOrders, key = { it.id }) { renderOrder(it) }
                }
            }

            // Pagination footer (Rule 1)
            if (state.isLoadingMore) {
                item {
                    OrderCardSkeleton()
                }
            } else if (state.canLoadMore && filteredOrders.isNotEmpty()) {
                item {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 12.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        OutlinedButton(
                            onClick = onLoadMore,
                            shape = RoundedCornerShape(12.dp),
                            border = BorderStroke(1.dp, SprucePrimary.copy(alpha = 0.5f)),
                            colors = ButtonDefaults.outlinedButtonColors(contentColor = SprucePrimary)
                        ) {
                            Icon(imageVector = Icons.Default.ExpandMore, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("Load more orders", fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
                        }
                    }
                }
            }
        }
    }

    // --- Order Detail Sheet / Dialog ---
    if (state.selectedOrder != null) {
        val order = state.selectedOrder
        AlertDialog(
            modifier = androidx.compose.ui.Modifier.then(com.example.util.TapFeedbackModifier),
            onDismissRequest = { onSelectOrder(null) },
            title = {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "Order #${order.orderNumber ?: order.id.take(6).uppercase()}",
                        fontWeight = FontWeight.Bold,
                        color = Slate900
                    )
                    StatusBadge(status = order.status ?: "pending")
                }
            },
            text = {
                LazyColumn(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    item { ResponseTimer(order) }
                    // Customer info card
                    item {
                        Surface(
                            modifier = Modifier.fillMaxWidth(),
                            color = PolishBackgroundLight,
                            shape = RoundedCornerShape(14.dp),
                            border = BorderStroke(1.dp, PolishBorderLight)
                        ) {
                            Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text("Customer Details", fontWeight = FontWeight.Bold, fontSize = 13.sp, color = Slate900)
                                val detailCustName = order.customer?.full_name?.takeIf { it.isNotBlank() }
                                    ?: order.customer?.fullName?.takeIf { it.isNotBlank() }
                                    ?: order.customerName
                                    ?: "Guest Customer"
                                // the number and address are shown only when this shop delivers the order itself
                                val contact by produceState<com.example.data.model.OrderContact?>(null, order.id, order.showsCustomerContact) {
                                    value = if (order.showsCustomerContact) loadOrderContact(order.id) else null
                                }
                                Text("Name: ${contact?.name ?: detailCustName}", color = Slate700)
                                val detailCustPhone = if (!order.showsCustomerContact) null
                                    else contact?.phone ?: order.customer?.phone?.takeIf { it.isNotBlank() } ?: order.customerPhone
                                if (!order.showsCustomerContact) {
                                    Text("A Sndmart rider delivers this order, so the customer's number and address stay with the rider.", fontSize = 12.sp, color = Slate500)
                                }
                                if (!detailCustPhone.isNullOrBlank()) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Text("Phone: $detailCustPhone", color = Slate700)
                                        Row {
                                            IconButton(
                                                onClick = {
                                                    try {
                                                        context.startActivity(Intent(Intent.ACTION_DIAL, Uri.parse("tel:$detailCustPhone")))
                                                    } catch (_: Exception) {
                                                        Toast.makeText(context, "No phone app found", Toast.LENGTH_SHORT).show()
                                                    }
                                                },
                                                modifier = Modifier.size(32.dp)
                                            ) {
                                                Icon(imageVector = Icons.Default.Phone, contentDescription = "Call", tint = PolishEmeraldDark)
                                            }
                                            IconButton(
                                                onClick = {
                                                    try {
                                                        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://wa.me/${detailCustPhone.replace("+", "")}")))
                                                    } catch (_: Exception) {
                                                        Toast.makeText(context, "WhatsApp is not available", Toast.LENGTH_SHORT).show()
                                                    }
                                                },
                                                modifier = Modifier.size(32.dp)
                                            ) {
                                                Icon(imageVector = Icons.Default.Chat, contentDescription = "WhatsApp", tint = SprucePrimary)
                                            }
                                        }
                                    }
                                }
                                val displayAddress = order.address?.address_line?.let { line ->
                                    val lmk = order.address.landmark?.takeIf { it.isNotBlank() }
                                    if (lmk != null) "$line (Near $lmk)" else line
                                } ?: order.address?.addressLine?.let { line ->
                                    val lmk = order.address.landmark?.takeIf { it.isNotBlank() }
                                    if (lmk != null) "$line (Near $lmk)" else line
                                } ?: order.deliveryAddress
                                val contactAddress = contact?.address?.let { line -> contact?.landmark?.let { "$line (Near $it)" } ?: line }
                                val shownAddress = if (order.showsCustomerContact) contactAddress ?: displayAddress else null
                                if (order.mustCheckGuest) Text("First order of this guest. Look at ${order.table_name} before you accept it: is somebody there?", fontSize = 13.sp, fontWeight = FontWeight.Bold, color = PolishRose)
                                if (order.isTable) Text("The customer sits at ${order.table_name}. Bring the order there.", fontSize = 12.sp, color = Slate500)
                                else if (order.isPickup) Text("Pickup: the customer collects it from your shop.", fontSize = 12.sp, color = Slate500)
                                else if (!shownAddress.isNullOrBlank()) {
                                    Text("Delivery Address: $shownAddress", fontSize = 12.sp, color = Slate500)
                                    val lat = contact?.lat; val lng = contact?.lng
                                    if (lat != null && lng != null) {
                                        TextButton(onClick = {
                                            try { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://www.google.com/maps/dir/?api=1&destination=$lat,$lng"))) }
                                            catch (_: Exception) { Toast.makeText(context, "No maps app found", Toast.LENGTH_SHORT).show() }
                                        }, contentPadding = PaddingValues(0.dp)) { Text("Open in Maps", fontSize = 12.sp) }
                                    }
                                }
                                val payStatus = order.paymentStatus
                                if (!payStatus.isNullOrBlank()) {
                                    Text("Payment: ${payStatus.uppercase()} (${order.paymentMethod ?: "Online"})", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = Slate700)
                                }
                            }
                        }
                    }

                    // Scheduled shop order: deliver in the chosen window; start preparing shortly before it
                    scheduledWindowLabel(order.scheduled_for, order.scheduled_until)?.let { w ->
                        item {
                            Surface(modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(12.dp), color = PolishAmberLight, border = BorderStroke(1.dp, PolishAmber)) {
                                Column(modifier = Modifier.padding(12.dp)) {
                                    Text("⏰ Scheduled delivery", fontWeight = FontWeight.Bold, fontSize = 13.sp, color = PolishAmberDark)
                                    Spacer(modifier = Modifier.height(4.dp))
                                    Text(w, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = Slate900)
                                    Text("Accept now. Start preparing close to this time. The delivery partner is called when you tap Preparing.", fontSize = 12.sp, color = Slate700)
                                }
                            }
                        }
                    }

                    // Cooking instructions from the customer (for the kitchen)
                    order.cookingInstructions?.let { ci ->
                        item {
                            Surface(
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(12.dp),
                                color = PolishAmberLight,
                                border = BorderStroke(1.dp, PolishAmber)
                            ) {
                                Column(modifier = Modifier.padding(12.dp)) {
                                    Text(com.example.ui.LocalVendorLabels.current.orderInstructions, fontWeight = FontWeight.Bold, fontSize = 13.sp, color = PolishAmberDark)
                                    Spacer(modifier = Modifier.height(4.dp))
                                    Text(ci, fontSize = 13.sp, color = Slate700)
                                }
                            }
                        }
                    }

                    // Order Items
                    item {
                        Text("Ordered Items", fontWeight = FontWeight.Bold, fontSize = 14.sp, color = Slate900)
                    }

                    val detailItems = order.orderItems
                    if (detailItems.isNullOrEmpty()) {
                        item {
                            Text("No item details available", color = Slate500, fontSize = 12.sp)
                        }
                    } else {
                        items(detailItems) { item ->
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    text = "${item.intQuantity}x ${item.nameWithVariant}",
                                    modifier = Modifier.weight(1f),
                                    fontWeight = FontWeight.Medium,
                                    color = if (item.isRejected) Slate500 else Slate900,
                                    textDecoration = if (item.isRejected) androidx.compose.ui.text.style.TextDecoration.LineThrough else null
                                )
                                val itemTotal = item.totalPrice.takeIf { it > 0 } ?: (item.unitPrice * (item.quantity ?: 1.0))
                                Text(
                                    text = CurrencyFormatter.format(itemTotal),
                                    fontWeight = FontWeight.Bold,
                                    color = if (item.isRejected) Slate500 else Slate900,
                                    textDecoration = if (item.isRejected) androidx.compose.ui.text.style.TextDecoration.LineThrough else null
                                )
                            }
                            // The store cannot give this item: one tap, the customer and the delivery partner are told and the total follows
                            if (item.isRejected) {
                                Text("Not available", fontSize = 12.sp, fontWeight = FontWeight.Bold, color = Color(0xFFB91C1C))
                            } else if (order.status?.lowercase() in setOf("pending", "confirmed", "preparing") && item.id.isNotBlank()) {
                                var askReject by remember(item.id) { mutableStateOf(false) }
                                TextButton(onClick = { askReject = true }, enabled = !state.isUpdating, contentPadding = PaddingValues(horizontal = 4.dp, vertical = 0.dp)) {
                                    Text("Not available", fontSize = 12.sp, fontWeight = FontWeight.Bold, color = Color(0xFFB91C1C))
                                }
                                if (askReject) AlertDialog(
                                    onDismissRequest = { askReject = false },
                                    title = { Text("${item.nameWithVariant} is not available?") },
                                    text = { Text("The customer and the delivery partner are told, the item is removed from the bill and any payment for it goes back to the customer. The item is also switched off in your menu.") },
                                    confirmButton = {
                                        TextButton(onClick = {
                                            askReject = false
                                            onRejectItem(item.id, "Not available") { ok, msg ->
                                                Toast.makeText(context, if (ok) (msg ?: "Item removed, customer informed") else (msg ?: "Could not update"), Toast.LENGTH_LONG).show()
                                            }
                                        }) { Text("Yes, remove it", color = Color(0xFFB91C1C), fontWeight = FontWeight.Bold) }
                                    },
                                    dismissButton = { TextButton(onClick = { askReject = false }) { Text("Cancel") } }
                                )
                            }
                            // Made-to-order line: what the customer wants written + their photo
                            if (!item.custom_note.isNullOrBlank() || !item.custom_photo_path.isNullOrBlank()) {
                                Surface(
                                    modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
                                    shape = RoundedCornerShape(10.dp),
                                    color = PolishAmberLight,
                                    border = BorderStroke(1.dp, PolishAmber)
                                ) {
                                    Column(modifier = Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                        Text("✏️ Customer's customisation", fontWeight = FontWeight.Bold, fontSize = 12.sp, color = PolishAmberDark)
                                        item.custom_note?.takeIf { it.isNotBlank() }?.let { Text(it, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = Slate900) }
                                        item.custom_photo_path?.takeIf { it.isNotBlank() }?.let { path ->
                                            var photoUrl by remember(path) { mutableStateOf<String?>(null) }
                                            var photoFailed by remember(path) { mutableStateOf(false) }
                                            LaunchedEffect(path) { photoUrl = loadCustomPhotoUrl(path); photoFailed = photoUrl == null }
                                            if (photoUrl != null) {
                                                coil.compose.AsyncImage(
                                                    model = photoUrl, contentDescription = "Customer photo",
                                                    contentScale = androidx.compose.ui.layout.ContentScale.Crop,
                                                    modifier = Modifier.size(140.dp).clip(RoundedCornerShape(10.dp)).clickable {
                                                        runCatching { context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse(photoUrl)).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)) }
                                                    }
                                                )
                                                val photoScope = rememberCoroutineScope()
                                                val photoName = "SndmartOrder-${order.orderNumber ?: order.id.take(6)}"
                                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                                    OutlinedButton(
                                                        onClick = {
                                                            photoScope.launch {
                                                                com.example.util.PhotoFiles.saveToGallery(context, photoUrl!!, photoName)
                                                                    .onSuccess { Toast.makeText(context, "Photo saved in Gallery (SndmartVendor)", Toast.LENGTH_LONG).show() }
                                                                    .onFailure { Toast.makeText(context, "Could not save the photo: ${it.message}", Toast.LENGTH_LONG).show() }
                                                            }
                                                        },
                                                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp)
                                                    ) { Icon(Icons.Default.Download, contentDescription = null, modifier = Modifier.size(16.dp)); Spacer(Modifier.width(6.dp)); Text("Save photo", fontSize = 12.sp) }
                                                    OutlinedButton(
                                                        onClick = {
                                                            photoScope.launch {
                                                                com.example.util.PhotoFiles.share(context, photoUrl!!, photoName)
                                                                    .onFailure { Toast.makeText(context, "Could not share the photo: ${it.message}", Toast.LENGTH_LONG).show() }
                                                            }
                                                        },
                                                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp)
                                                    ) { Icon(Icons.Default.Share, contentDescription = null, modifier = Modifier.size(16.dp)); Spacer(Modifier.width(6.dp)); Text("Share", fontSize = 12.sp) }
                                                }
                                                Text("Tap the photo to open it full size", fontSize = 11.sp, color = Slate500)
                                            } else Text(if (photoFailed) "Photo could not be loaded" else "Loading photo...", fontSize = 12.sp, color = Slate500)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Financial Breakdown
                    val detailFoodSubtotal = order.subtotal
                        ?: detailItems?.sumOf { it.totalPrice.takeIf { p -> p > 0 } ?: (it.unitPrice * (it.quantity ?: 1.0)) }
                        ?: order.totalAmount
                    val deliveryFee = order.deliveryFee ?: 0.0
                    val handlingFee = order.handlingFee ?: 0.0

                    item {
                        HorizontalDivider(color = PolishBorderLight)
                        Column(
                            modifier = Modifier.fillMaxWidth(),
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                Text(com.example.ui.LocalVendorLabels.current.itemsSubtotal, fontSize = 13.sp, color = Slate700, fontWeight = FontWeight.SemiBold)
                                Text(CurrencyFormatter.format(detailFoodSubtotal), fontSize = 13.5.sp, fontWeight = FontWeight.Bold, color = PolishEmeraldDark)
                            }
                            if (deliveryFee > 0) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.SpaceBetween
                                ) {
                                    Text("Delivery Fee (Partner):", fontSize = 12.sp, color = Slate500)
                                    Text(CurrencyFormatter.format(deliveryFee), fontSize = 12.sp, color = Slate600)
                                }
                            }
                            if (handlingFee > 0) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.SpaceBetween
                                ) {
                                    Text("Handling / Platform Fee:", fontSize = 12.sp, color = Slate500)
                                    Text(CurrencyFormatter.format(handlingFee), fontSize = 12.sp, color = Slate600)
                                }
                            }
                            HorizontalDivider(color = PolishBorderLight.copy(alpha = 0.6f), modifier = Modifier.padding(vertical = 2.dp))
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                Text("Total Paid by Customer:", fontWeight = FontWeight.Bold, color = Slate900)
                                Text(CurrencyFormatter.format(order.totalAmount), fontWeight = FontWeight.Bold, color = Slate900, fontSize = 15.sp)
                            }

                            // Notice for Hotel earnings
                            if (order.status?.lowercase() == "delivered") {
                                Surface(
                                    color = PolishEmeraldLight.copy(alpha = 0.5f),
                                    shape = RoundedCornerShape(10.dp),
                                    border = BorderStroke(1.dp, PolishEmeraldDark.copy(alpha = 0.25f)),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(top = 4.dp)
                                ) {
                                    Row(
                                        modifier = Modifier.padding(10.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        Icon(
                                            imageVector = Icons.Default.CheckCircle,
                                            contentDescription = null,
                                            tint = PolishEmeraldDark,
                                            modifier = Modifier.size(18.dp)
                                        )
                                        Column {
                                            Text(
                                                text = "Credited to wallet: ${CurrencyFormatter.format(walletCreditFor(order, detailFoodSubtotal))}" +
                                                    (commissionNote(order, detailFoodSubtotal)?.let { " ($it)" } ?: ""),
                                                fontWeight = FontWeight.Bold,
                                                fontSize = 12.5.sp,
                                                color = PolishEmeraldDark
                                            )
                                            Text(
                                                text = com.example.ui.LocalVendorLabels.current.creditedNote,
                                                fontSize = 11.sp,
                                                color = PolishEmeraldDark.copy(alpha = 0.85f)
                                            )
                                        }
                                    }
                                }
                            } else {
                                Surface(
                                    color = SpruceContainerLight.copy(alpha = 0.6f),
                                    shape = RoundedCornerShape(10.dp),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(top = 4.dp)
                                ) {
                                    Row(
                                        modifier = Modifier.padding(10.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        Icon(
                                            imageVector = Icons.Default.Info,
                                            contentDescription = null,
                                            tint = SprucePrimary,
                                            modifier = Modifier.size(16.dp)
                                        )
                                        Text(
                                            text = "${com.example.ui.LocalVendorLabels.current.earningLabel} ${CurrencyFormatter.format(walletCreditFor(order, detailFoodSubtotal))} will be credited to wallet when delivered (after commission).",
                                            fontSize = 11.5.sp,
                                            color = SpruceOnContainer
                                        )
                                    }
                                }
                            }
                        }
                    }

                    // Order Status Timeline
                    if (state.isLoadingHistory) {
                        item {
                            HorizontalDivider(color = PolishBorderLight)
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(vertical = 8.dp),
                                horizontalArrangement = Arrangement.Center,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp, color = SprucePrimary)
                                Spacer(modifier = Modifier.width(8.dp))
                                Text("Loading timeline...", fontSize = 12.sp, color = Slate500)
                            }
                        }
                    } else if (state.selectedOrderHistory.isNotEmpty()) {
                        item {
                            HorizontalDivider(color = PolishBorderLight)
                            Text("Status Timeline", fontWeight = FontWeight.Bold, fontSize = 13.sp, color = Slate900)
                        }
                        items(state.selectedOrderHistory) { historyItem ->
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(vertical = 2.dp),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    Box(
                                        modifier = Modifier
                                            .size(8.dp)
                                            .background(SprucePrimary, CircleShape)
                                    )
                                    Text(
                                        text = (historyItem.status ?: "Updated").replace("_", " ").replaceFirstChar { it.uppercase() },
                                        fontWeight = FontWeight.SemiBold,
                                        fontSize = 12.sp,
                                        color = Slate700
                                    )
                                }
                                val formattedTime = historyItem.createdAt?.let { formatStatusTime(it) } ?: ""
                                if (formattedTime.isNotBlank()) {
                                    Text(text = formattedTime, fontSize = 11.sp, color = Slate500)
                                }
                            }
                        }
                    }
                }
            },
            confirmButton = {
                Button(
                    onClick = { onSelectOrder(null) },
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = SprucePrimary)
                ) {
                    Text("Close", fontWeight = FontWeight.Bold)
                }
            },
            shape = RoundedCornerShape(24.dp)
        )
    }

    // --- Table order: served, and paid at the counter ---
    orderToFinish?.let { o ->
        AlertDialog(
            onDismissRequest = { if (!state.isUpdating) orderToFinish = null },
            title = { Text("${o.table_name}: finish order #${o.orderNumber ?: o.id.take(6).uppercase()}?", fontWeight = FontWeight.Bold, color = Slate900) },
            text = { Text(if (o.cashToCollect) "Collect ${CurrencyFormatter.format(o.totalAmount)} at the counter first. To close all orders of this table together, use Website > Tables." else "This order is already paid by UPI.") },
            confirmButton = {
                Button(enabled = !state.isUpdating, onClick = {
                    onFinishTableOrder(o.id) { ok, err ->
                        if (ok) orderToFinish = null else Toast.makeText(context, err ?: "Could not finish the order. Please try again.", Toast.LENGTH_LONG).show()
                    }
                }) { Text(if (o.cashToCollect) "Paid, finish" else "Finish") }
            },
            dismissButton = { TextButton(enabled = !state.isUpdating, onClick = { orderToFinish = null }) { Text("Back") } }
        )
    }

    // --- Own delivery: the customer's OTP confirms the order reached them ---
    orderToDeliver?.let { targetOrder ->
        // the server stores cash on delivery as "cash" (payment_method enum: cash, upi, card, online)
        val cashToCollect = targetOrder.paymentMethod?.lowercase() in setOf("cash", "cod") && targetOrder.paymentStatus?.lowercase() != "paid"
        OwnDeliveryOtpDialog(
            orderLabel = targetOrder.orderNumber ?: targetOrder.id.take(6).uppercase(),
            cashToCollect = cashToCollect,
            busy = state.isUpdating,
            pickup = targetOrder.isPickup,
            onConfirm = { otp, onResult ->
                onCompleteOwnDelivery(targetOrder.id, otp) { success, err ->
                    if (success) {
                        orderToDeliver = null
                        Toast.makeText(context, if (targetOrder.isPickup) "Order handed over" else "Order delivered", Toast.LENGTH_SHORT).show()
                    }
                    onResult(success, err)
                }
            },
            onSendOtp = { onResult -> onSendOwnDeliveryOtp(targetOrder.id, onResult) },
            onDismiss = { orderToDeliver = null }
        )
    }

    // --- Cancel Order Confirmation ---
    orderToCancel?.let { targetOrder ->
        AlertDialog(
            modifier = androidx.compose.ui.Modifier.then(com.example.util.TapFeedbackModifier),
            onDismissRequest = { if (!state.isUpdating) orderToCancel = null },
            title = {
                Text("${if (targetOrder.waitsForVendor) "Reject" else "Cancel"} Order #${targetOrder.orderNumber ?: targetOrder.id.take(6).uppercase()}?", fontWeight = FontWeight.Bold, color = Slate900)
            },
            text = {
                Text(
                    text = if (targetOrder.waitsForVendor) "The customer will be told that you cannot take this order. Money paid online goes back to the customer. This cannot be undone."
                        else "The customer will be informed that this order was cancelled. This cannot be undone.",
                    style = MaterialTheme.typography.bodySmall,
                    color = Slate500
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        val reject = targetOrder.waitsForVendor
                        onUpdateOrderStatus(targetOrder.id, if (reject) "pending" else "confirmed", if (reject) "rejected" else "cancelled") { success, err ->
                            orderToCancel = null
                            if (!success) {
                                Toast.makeText(context, err ?: "Could not cancel the order. Please try again.", Toast.LENGTH_LONG).show()
                            }
                        }
                    },
                    enabled = !state.isUpdating,
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = PolishRose)
                ) {
                    Text(if (targetOrder.waitsForVendor) "Yes, Reject Order" else "Yes, Cancel Order", fontWeight = FontWeight.Bold)
                }
            },
            dismissButton = {
                OutlinedButton(
                    onClick = { orderToCancel = null },
                    enabled = !state.isUpdating,
                    shape = RoundedCornerShape(12.dp)
                ) {
                    Text("Keep Order")
                }
            },
            shape = RoundedCornerShape(24.dp)
        )
    }
}

@Composable
private fun OrderSectionHeader(title: String, count: Int, isNew: Boolean) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        if (isNew) {
            Box(
                modifier = Modifier
                    .size(10.dp)
                    .clip(CircleShape)
                    .background(PolishAmber)
            )
        }
        Text(
            text = title.uppercase(),
            fontSize = 12.sp,
            fontWeight = FontWeight.ExtraBold,
            color = if (isNew) PolishAmberDark else Slate500,
            letterSpacing = 0.8.sp
        )
        Surface(
            color = if (isNew) PolishAmber else Slate200,
            shape = RoundedCornerShape(10.dp)
        ) {
            Text(
                text = count.toString(),
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
                color = if (isNew) Color.White else Slate700,
                modifier = Modifier.padding(horizontal = 7.dp, vertical = 1.dp)
            )
        }
        HorizontalDivider(
            modifier = Modifier.weight(1f),
            color = if (isNew) PolishAmber.copy(alpha = 0.4f) else PolishBorderLight
        )
    }
}

/** Lighter sub-header ("Today" / "Yesterday" / "Mon, 20 Oct") grouping orders within a status section by day. */
@Composable
private fun OrderDayHeader(day: String) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 8.dp, bottom = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Text(
            text = day.uppercase(),
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            color = Slate500,
            letterSpacing = 0.6.sp
        )
        HorizontalDivider(modifier = Modifier.weight(1f), color = PolishBorderLight)
    }
}

/** "Today 4 PM - 6 PM" / "23 Nov 4 PM - 6 PM" for a scheduled shop order, or null for a normal order. */
internal fun scheduledWindowLabel(fromIso: String?, untilIso: String?): String? {
    if (fromIso.isNullOrBlank()) return null
    return try {
        val utc = java.util.TimeZone.getTimeZone("UTC")
        val ist = java.util.TimeZone.getTimeZone("Asia/Kolkata")
        val parser = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", java.util.Locale.US).apply { timeZone = utc }
        val from = parser.parse(fromIso.take(19)) ?: return null
        val until = untilIso?.takeIf { it.isNotBlank() }?.let { parser.parse(it.take(19)) }
        val day = java.text.SimpleDateFormat("d MMM", java.util.Locale.ENGLISH).apply { timeZone = ist }
        val tm = java.text.SimpleDateFormat("h:mm a", java.util.Locale.ENGLISH).apply { timeZone = ist }
        val today = day.format(java.util.Date()) == day.format(from)
        (if (today) "Today" else day.format(from)) + " " + tm.format(from) + (until?.let { " - " + tm.format(it) } ?: "")
    } catch (_: Exception) { null }
}

private fun formatStatusTime(isoString: String): String {
    return try {
        val parser = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", java.util.Locale.US).apply {
            timeZone = java.util.TimeZone.getTimeZone("UTC")
        }
        val cleanIso = isoString.take(19)
        val date = parser.parse(cleanIso) ?: return ""
        val formatter = java.text.SimpleDateFormat("MMM d, h:mm a", java.util.Locale.getDefault())
        formatter.format(date)
    } catch (_: Exception) {
        ""
    }
}

/**
 * What an order puts into the vendor's wallet: the server's own figure (item amount minus commission), or, for an order
 * without it, the item amount minus the commission. The same for a hotel and for every kind of shop.
 */
internal fun walletCreditFor(order: Order, itemAmount: Double): Double =
    order.vendor_amount?.takeIf { it > 0.0 } ?: (itemAmount - (order.commission_amount ?: 0.0)).coerceAtLeast(0.0)

/** "₹100 − ₹15 commission" under the credited amount, so the vendor sees where the number comes from. */
internal fun commissionNote(order: Order, itemAmount: Double): String? {
    val c = order.commission_amount ?: return null
    if (c <= 0.0) return null
    return "${CurrencyFormatter.format(itemAmount)} − ${CurrencyFormatter.format(c)} commission"
}
