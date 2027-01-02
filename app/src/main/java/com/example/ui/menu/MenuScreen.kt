package com.example.ui.menu

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import com.example.data.model.Category
import com.example.data.model.Product
import com.example.data.model.ProductCustomization
import com.example.util.BulkImportResult
import com.example.util.ProductSheetRow
import com.example.data.model.ProductVariant
import com.example.data.model.VariantInput
import com.example.util.listedPrice
import com.example.util.CurrencyFormatter
import com.example.ui.components.ConfirmationDialog
import com.example.ui.components.ProductCardSkeleton
import com.example.ui.theme.SndmartGreen
import com.example.ui.theme.SndmartOrange
import com.example.ui.theme.polishTextFieldColors
import com.example.ui.theme.*
import com.example.ui.viewmodel.MenuUiState
import kotlinx.coroutines.delay

enum class MenuSectionTab(val title: String) {
    ITEMS("Menu Items"),
    CATEGORIES("Categories"),
    AVAILABILITY("Availability")
}

// Helpful preset image URLs for food categories and items
val SAMPLE_FOOD_IMAGES = listOf(
    "https://images.unsplash.com/photo-1546069901-ba9599a7e63c?w=400" to "Salad & Healthy",
    "https://images.unsplash.com/photo-1568901346375-23c9450c58cd?w=400" to "Burgers & Sandwiches",
    "https://images.unsplash.com/photo-1513104890138-7c749659a591?w=400" to "Pizza & Italian",
    "https://images.unsplash.com/photo-1589302168068-964664d93dc0?w=400" to "Biryani & Rice",
    "https://images.unsplash.com/photo-1565557623262-b51c2513a641?w=400" to "Curry & Indian",
    "https://images.unsplash.com/photo-1578985545062-69928b1d9587?w=400" to "Desserts & Cakes",
    "https://images.unsplash.com/photo-1544145945-f90425340c7e?w=400" to "Beverages & Drinks",
    "https://images.unsplash.com/photo-1550547660-d9450f859349?w=400" to "Fast Food & Snacks"
)

/** 24-hour time of day such as 7:00, 07:00 or 22:30:00. */
private val TIME_OF_DAY_REGEX = Regex("^([01]?\\d|2[0-3]):[0-5]\\d(:[0-5]\\d)?$")

/** A maker's name the shop owner knows, as an example in the brand field. */
private fun brandExample(categoryKey: String?): String = when (categoryKey) {
    "electronics" -> "Samsung"; "footwear" -> "Bata"; "watches" -> "Titan"; "bags" -> "Skybags"; "stationery" -> "Classmate"
    "electrical" -> "Philips"; "plumbing" -> "Jaquar"; "hardware" -> "Bosch"; "automobile" -> "Castrol"; "sports_toys" -> "Nivia"
    "beauty" -> "Lakme"; "home_kitchen" -> "Prestige"; "pets" -> "Pedigree"; "agri" -> "IFFCO"; else -> "Fortune"
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MenuScreen(
    state: MenuUiState,
    isShop: Boolean = false,
    loadVariants: suspend (String) -> List<ProductVariant> = { emptyList() },
    onBulkImport: (rows: List<ProductSheetRow>, skipExisting: Boolean, onProgress: (done: Int, total: Int) -> Unit, onDone: (BulkImportResult) -> Unit) -> Unit = { _, _, _, done -> done(BulkImportResult(0, 0, 0, listOf("Import is not available"))) },
    onSaveVariants: (productId: String, rows: List<VariantInput>, onComplete: (Boolean, String?) -> Unit) -> Unit = { _, _, done -> done(true, null) },
    onDiscountAll: (percent: Int, onDone: (Boolean, String) -> Unit) -> Unit = { _, done -> done(false, "Not available") },
    detailsActions: ProductDetailsActions? = null,
    onAddCategory: (name: String, imageUrl: String, onComplete: (Boolean, String?) -> Unit) -> Unit,
    onUpdateCategory: (id: String, name: String, imageUrl: String, onComplete: (Boolean, String?) -> Unit) -> Unit,
    onDeleteCategory: (id: String, onComplete: (Boolean, String?) -> Unit) -> Unit,
    onAddProduct: (categoryId: String?, name: String, description: String?, price: Double, imageUrl: String?, isActive: Boolean, availableFrom: String?, availableUntil: String?, stockQty: Int, isAvailable: Boolean, unit: String?, custom: ProductCustomization?, onComplete: (Boolean, String?) -> Unit) -> Unit,
    onUpdateProduct: (productId: String, updates: Map<String, Any?>, onComplete: (Boolean, String?) -> Unit) -> Unit,
    onToggleProductActive: (Product) -> Unit,
    onDeleteProduct: (productId: String, onComplete: (Boolean, String?) -> Unit) -> Unit,
    onUploadCategoryImage: (fileName: String, fileBytes: ByteArray, mimeType: String, onComplete: (Boolean, String?, String?) -> Unit) -> Unit = { _, _, _, cb -> cb(false, null, "Not configured") },
    onUploadProductImage: (fileName: String, fileBytes: ByteArray, mimeType: String, onComplete: (Boolean, String?, String?) -> Unit) -> Unit = { _, _, _, cb -> cb(false, null, "Not configured") },
    onQuickRestockItem: ((productId: String, targetStock: Int) -> Unit)? = null,
    onRestockAllZeroStock: ((targetStock: Int) -> Unit)? = null,
    onRefresh: () -> Unit,
    onLoadMore: () -> Unit = {},
    onSearchQueryChange: (String) -> Unit = {},
    // items of a search, a category or "sold out" that the list has not reached yet
    onFind: (query: String, categoryId: String?, soldOut: Boolean) -> Unit = { _, _, _ -> },
    modifier: Modifier = Modifier
) {
    val labels = com.example.ui.LocalVendorLabels.current
    var activeSubTab by remember { mutableStateOf(MenuSectionTab.ITEMS) }
    var selectedCategoryFilter by remember { mutableStateOf<String?>(null) }
    var filterSoldOutOnly by remember { mutableStateOf(false) }
    var localSearchText by remember { mutableStateOf(state.searchQuery) }

    // Rule 5: Debounce search inputs by 400ms
    LaunchedEffect(localSearchText) {
        if (localSearchText != state.searchQuery) {
            delay(400)
            onSearchQueryChange(localSearchText)
        }
    }

    // Dialog states
    var showAddCategoryDialog by remember { mutableStateOf(false) }
    var editingCategory by remember { mutableStateOf<Category?>(null) }
    var categoryToDelete by remember { mutableStateOf<Category?>(null) }

    var showAddProductDialog by remember { mutableStateOf(false) }
    var showQuickAdd by remember { mutableStateOf(false) }
    var showBulkImport by remember { mutableStateOf(false) }
    var showDiscountAll by remember { mutableStateOf(false) }
    var editingProduct by remember { mutableStateOf<Product?>(null) }
    var productToDelete by remember { mutableStateOf<Product?>(null) }

    // "30+": the list goes on
    val plus = if (state.canLoadMore) "+" else ""
    val zeroStockProducts = remember(state.products) {
        state.products.filter { it.isSoldOut }
    }

    LaunchedEffect(state.searchQuery, selectedCategoryFilter, filterSoldOutOnly) { onFind(state.searchQuery, selectedCategoryFilter, filterSoldOutOnly) }

    val filteredProducts = remember(state.products, state.next, state.canLoadMore, selectedCategoryFilter, filterSoldOutOnly, state.searchQuery) {
        var list = if (selectedCategoryFilter == null && !filterSoldOutOnly && state.searchQuery.isBlank()) state.inOrder
        else if (selectedCategoryFilter == null) state.products
        else state.products.filter { it.categoryId == selectedCategoryFilter }
        if (filterSoldOutOnly) {
            list = list.filter { it.isSoldOut }
        }
        if (state.searchQuery.isNotBlank()) {
            val q = state.searchQuery.trim().lowercase()
            list = list.filter {
                it.name.lowercase().contains(q) ||
                (it.description?.lowercase()?.contains(q) == true)
            }
        }
        list
    }

    val itemsListState = rememberLazyListState()
    com.example.ui.components.LoadMoreNearEnd(itemsListState, filteredProducts.size, state.canLoadMore && !state.isLoadingMore && !state.isLoading && !state.isFinding, onLoadMore)

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
    ) {
        // Top Sub-tab selector
        TabRow(
            selectedTabIndex = activeSubTab.ordinal,
            containerColor = MaterialTheme.colorScheme.surface,
            contentColor = SndmartOrange
        ) {
            MenuSectionTab.values().forEach { tab ->
                Tab(
                    selected = activeSubTab == tab,
                    onClick = { activeSubTab = tab },
                    text = {
                        Text(
                            text = if (tab == MenuSectionTab.ITEMS) labels.itemsTab else tab.title,
                            fontWeight = if (activeSubTab == tab) FontWeight.Bold else FontWeight.Normal,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                )
            }
        }

        if (state.errorMessage != null) {
            Surface(
                color = MaterialTheme.colorScheme.errorContainer,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 8.dp),
                shape = RoundedCornerShape(8.dp)
            ) {
                Row(
                    modifier = Modifier.padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(
                        imageVector = Icons.Default.ErrorOutline,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.error,
                        modifier = Modifier.size(18.dp)
                    )
                    Text(
                        text = state.errorMessage,
                        color = MaterialTheme.colorScheme.onErrorContainer,
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.weight(1f)
                    )
                }
            }
        }

        if (state.successMessage != null) {
            Surface(
                color = Color(0xFFE3F1E6),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 8.dp),
                shape = RoundedCornerShape(8.dp)
            ) {
                Row(
                    modifier = Modifier.padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(
                        imageVector = Icons.Default.CheckCircle,
                        contentDescription = null,
                        tint = Color(0xFF177A48),
                        modifier = Modifier.size(18.dp)
                    )
                    Text(
                        text = state.successMessage,
                        color = Color(0xFF0E4F30),
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.weight(1f)
                    )
                }
            }
        }

        when (activeSubTab) {
            MenuSectionTab.ITEMS -> {
                LazyColumn(
                    state = itemsListState,
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(horizontal = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                    contentPadding = PaddingValues(vertical = 16.dp)
                ) {
                    // Header with count & Add Button
                    item {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(
                                modifier = Modifier.weight(1f).padding(end = 8.dp)
                            ) {
                                Text(
                                    text = if (state.errorMessage != null && state.products.isEmpty()) labels.catalogTitle else labels.itemsCount(state.inOrder.size, state.canLoadMore),
                                    style = MaterialTheme.typography.titleMedium,
                                    fontWeight = FontWeight.Bold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Text(
                                    text = labels.catalogSubtitle,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            Button(
                                onClick = { showAddProductDialog = true },
                                shape = RoundedCornerShape(10.dp),
                                colors = ButtonDefaults.buttonColors(containerColor = SndmartOrange),
                                contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp)
                            ) {
                                Icon(imageVector = Icons.Default.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                                Spacer(modifier = Modifier.width(4.dp))
                                Text("Add Item", fontSize = 13.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }

                    // Faster ways to fill a shop's catalogue: a photo + name + price, or a whole sheet at once
                    if (isShop) item {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                            FilledTonalButton(onClick = { showQuickAdd = true }, modifier = Modifier.weight(1f), shape = RoundedCornerShape(10.dp), contentPadding = PaddingValues(horizontal = 10.dp, vertical = 8.dp)) {
                                Icon(Icons.Default.PhotoCamera, contentDescription = null, modifier = Modifier.size(16.dp)); Spacer(Modifier.width(6.dp)); Text("Quick add", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                            }
                            FilledTonalButton(onClick = { showBulkImport = true }, modifier = Modifier.weight(1f), shape = RoundedCornerShape(10.dp), contentPadding = PaddingValues(horizontal = 10.dp, vertical = 8.dp)) {
                                Icon(Icons.Default.UploadFile, contentDescription = null, modifier = Modifier.size(16.dp)); Spacer(Modifier.width(6.dp)); Text("Import sheet", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                            }
                        }
                    }

                    // Own discount: one percentage on every item (shop and hotel owners)
                    item {
                        FilledTonalButton(onClick = { showDiscountAll = true }, modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(10.dp), contentPadding = PaddingValues(horizontal = 10.dp, vertical = 8.dp)) {
                            Text("\uD83C\uDFF7\uFE0F  Discount on all items", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                        }
                    }

                    // Rule 5: Debounced search text field for products
                    item {
                        OutlinedTextField(
                            value = localSearchText,
                            onValueChange = { localSearchText = it },
                            placeholder = { Text(labels.searchHint, fontSize = 13.sp) },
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
                                focusedBorderColor = SndmartOrange,
                                unfocusedBorderColor = MaterialTheme.colorScheme.outlineVariant,
                                focusedContainerColor = MaterialTheme.colorScheme.surface,
                                unfocusedContainerColor = MaterialTheme.colorScheme.surface
                            ),
                            modifier = Modifier.fillMaxWidth()
                        )
                    }

                    // Zero Stock Alert Banner
                    if (zeroStockProducts.isNotEmpty()) {
                        item {
                            Card(
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(12.dp),
                                colors = CardDefaults.cardColors(containerColor = Color(0xFFFFF0E2)),
                                border = BorderStroke(1.dp, Color(0xFFF7A955))
                            ) {
                                Column(
                                    modifier = Modifier.padding(14.dp),
                                    verticalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.Top,
                                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                                    ) {
                                        Icon(
                                            imageVector = Icons.Default.WarningAmber,
                                            contentDescription = null,
                                            tint = Color(0xFFB4530C),
                                            modifier = Modifier.size(24.dp)
                                        )
                                        Column(modifier = Modifier.weight(1f)) {
                                            Text(
                                                text = "${zeroStockProducts.size} item(s) sold out",
                                                fontWeight = FontWeight.Bold,
                                                fontSize = 14.sp,
                                                color = Color(0xFF8A3A00)
                                            )
                                            Text(
                                                text = "Customers cannot order them. Restock all, or change one item.",
                                                fontSize = 12.sp,
                                                color = Color(0xFF5A4636)
                                            )
                                        }
                                    }
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Button(
                                            onClick = { onRestockAllZeroStock?.invoke(100) },
                                            shape = RoundedCornerShape(8.dp),
                                            colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFB4530C)),
                                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                                            modifier = Modifier.weight(1f)
                                        ) {
                                            Icon(imageVector = Icons.Default.Bolt, contentDescription = null, modifier = Modifier.size(16.dp))
                                            Spacer(modifier = Modifier.width(4.dp))
                                            Text("Restock all (100)", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                                        }
                                        OutlinedButton(
                                            onClick = { filterSoldOutOnly = !filterSoldOutOnly },
                                            shape = RoundedCornerShape(8.dp),
                                            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 6.dp)
                                        ) {
                                            Text(if (filterSoldOutOnly) "Show All" else "View (${zeroStockProducts.size})", fontSize = 12.sp)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Category Filter Chips
                    if (state.categories.isNotEmpty() || zeroStockProducts.isNotEmpty()) {
                        item {
                            LazyRow(
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                item {
                                    FilterChip(
                                        selected = selectedCategoryFilter == null && !filterSoldOutOnly,
                                        onClick = {
                                            selectedCategoryFilter = null
                                            filterSoldOutOnly = false
                                        },
                                        label = { Text("All (${state.inOrder.size}$plus)") }
                                    )
                                }
                                if (zeroStockProducts.isNotEmpty()) {
                                    item {
                                        FilterChip(
                                            selected = filterSoldOutOnly,
                                            onClick = {
                                                filterSoldOutOnly = !filterSoldOutOnly
                                                if (filterSoldOutOnly) selectedCategoryFilter = null
                                            },
                                            label = { Text("⚠️ Sold Out (${zeroStockProducts.size}$plus)") },
                                            colors = FilterChipDefaults.filterChipColors(
                                                selectedContainerColor = Color(0xFFFCE6E1),
                                                selectedLabelColor = Color(0xFFB3261E)
                                            )
                                        )
                                    }
                                }
                                items(state.categories, key = { it.id }) { cat ->
                                    val count = state.products.count { it.categoryId == cat.id }
                                    FilterChip(
                                        selected = selectedCategoryFilter == cat.id && !filterSoldOutOnly,
                                        onClick = {
                                            filterSoldOutOnly = false
                                            selectedCategoryFilter = if (selectedCategoryFilter == cat.id) null else cat.id
                                        },
                                        label = { Text("${cat.name} ($count$plus)") }
                                    )
                                }
                            }
                        }
                    }

                    // Products list
                    if (state.isLoading && state.products.isEmpty()) {
                        items(5) {
                            ProductCardSkeleton()
                        }
                    } else if (state.errorMessage != null && state.products.isEmpty()) {
                        item {
                            Card(
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(16.dp),
                                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.35f))
                            ) {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(28.dp),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.Center
                                ) {
                                    Icon(
                                        imageVector = Icons.Default.Warning,
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.error,
                                        modifier = Modifier.size(42.dp)
                                    )
                                    Spacer(modifier = Modifier.height(12.dp))
                                    Text(
                                        text = labels.loadFailed,
                                        fontWeight = FontWeight.Bold,
                                        style = MaterialTheme.typography.titleMedium,
                                        color = MaterialTheme.colorScheme.onErrorContainer
                                    )
                                    Spacer(modifier = Modifier.height(6.dp))
                                    Text(
                                        text = state.errorMessage,
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onErrorContainer.copy(alpha = 0.85f),
                                        textAlign = androidx.compose.ui.text.style.TextAlign.Center
                                    )
                                    Spacer(modifier = Modifier.height(16.dp))
                                    Button(
                                        onClick = onRefresh,
                                        colors = ButtonDefaults.buttonColors(containerColor = SndmartOrange)
                                    ) {
                                        Icon(imageVector = Icons.Default.Refresh, contentDescription = null, modifier = Modifier.size(16.dp))
                                        Spacer(modifier = Modifier.width(6.dp))
                                        Text(labels.retryLoad)
                                    }
                                }
                            }
                        }
                    } else if (filteredProducts.isEmpty() && state.isFinding) {
                        items(3) { ProductCardSkeleton() }
                    } else if (filteredProducts.isEmpty()) {
                        item {
                            Card(
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(16.dp),
                                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                            ) {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(32.dp),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.Center
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.Restaurant,
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.size(40.dp)
                                    )
                                    Spacer(modifier = Modifier.height(12.dp))
                                    Text(
                                        text = if (state.categories.isEmpty()) labels.emptyCategories else if (state.searchQuery.isNotBlank()) "Nothing found for \"${state.searchQuery.trim()}\"" else if (filterSoldOutOnly) "Nothing is sold out" else "No items in this category",
                                        fontWeight = FontWeight.SemiBold,
                                        color = MaterialTheme.colorScheme.onSurface
                                    )
                                    Spacer(modifier = Modifier.height(8.dp))
                                    Button(
                                        onClick = {
                                            if (state.categories.isEmpty()) showAddCategoryDialog = true
                                            else showAddProductDialog = true
                                        },
                                        colors = ButtonDefaults.buttonColors(containerColor = SndmartOrange)
                                    ) {
                                        Text(if (state.categories.isEmpty()) "Add Category First" else "Add Item", maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    }
                                }
                            }
                        }
                    } else {
                        items(filteredProducts, key = { it.id }) { product ->
                            val categoryName = state.categories.find { it.id == product.categoryId }?.name ?: "Uncategorized"
                            ElevatedCard(
                                shape = RoundedCornerShape(16.dp),
                                colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                                elevation = CardDefaults.elevatedCardElevation(defaultElevation = 2.dp),
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                                ) {
                                    // Product Image
                                    if (!product.imageUrl.isNullOrBlank()) {
                                        AsyncImage(
                                            model = product.imageUrl,
                                            contentDescription = product.name,
                                            contentScale = ContentScale.Crop,
                                            modifier = Modifier
                                                .size(72.dp)
                                                .clip(RoundedCornerShape(12.dp))
                                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                        )
                                    } else {
                                        Box(
                                            modifier = Modifier
                                                .size(72.dp)
                                                .clip(RoundedCornerShape(12.dp))
                                                .background(SndmartOrange.copy(alpha = 0.1f)),
                                            contentAlignment = Alignment.Center
                                        ) {
                                            Icon(
                                                imageVector = Icons.Default.Fastfood,
                                                contentDescription = null,
                                                tint = SndmartOrange,
                                                modifier = Modifier.size(32.dp)
                                            )
                                        }
                                    }

                                    // Product Details
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = product.name,
                                            style = MaterialTheme.typography.titleMedium,
                                            fontWeight = FontWeight.Bold,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                        Text(
                                            text = categoryName,
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                        if (!product.description.isNullOrBlank()) {
                                            Text(
                                                text = product.description,
                                                style = MaterialTheme.typography.bodySmall,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis
                                            )
                                        }
                                        Spacer(modifier = Modifier.height(4.dp))
                                        // the stock tag goes under the price when the two do not fit side by side
                                        @OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
                                        androidx.compose.foundation.layout.FlowRow(
                                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                                            verticalArrangement = Arrangement.spacedBy(4.dp)
                                        ) {
                                            Text(
                                                text = CurrencyFormatter.format(product.price),
                                                style = MaterialTheme.typography.titleMedium,
                                                fontWeight = FontWeight.Bold,
                                                color = SndmartOrange,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis
                                            )
                                            // Stock Badge
                                            if (product.isSoldOut) {
                                                Surface(
                                                    color = Color(0xFFFCE6E1),
                                                    shape = RoundedCornerShape(6.dp),
                                                    border = BorderStroke(1.dp, Color(0xFFF5C9C0))
                                                ) {
                                                    Row(
                                                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                                                        verticalAlignment = Alignment.CenterVertically,
                                                        horizontalArrangement = Arrangement.spacedBy(3.dp)
                                                    ) {
                                                        Box(modifier = Modifier.size(6.dp).background(Color(0xFFB3261E), CircleShape))
                                                        Text(
                                                            text = "Sold Out (0)",
                                                            color = Color(0xFFB3261E),
                                                            fontSize = 10.sp,
                                                            fontWeight = FontWeight.Bold,
                                                            maxLines = 1,
                                                            overflow = TextOverflow.Ellipsis
                                                        )
                                                    }
                                                }
                                            } else {
                                                val stock = product.effectiveStock
                                                val isLow = stock <= 10
                                                Surface(
                                                    color = if (isLow) Color(0xFFFFF0E2) else Color(0xFFE3F1E6),
                                                    shape = RoundedCornerShape(6.dp),
                                                    border = BorderStroke(1.dp, if (isLow) Color(0xFFFFE0B2) else Color(0xFFC6E2CB))
                                                ) {
                                                    Row(
                                                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                                                        verticalAlignment = Alignment.CenterVertically,
                                                        horizontalArrangement = Arrangement.spacedBy(3.dp)
                                                    ) {
                                                        Box(modifier = Modifier.size(6.dp).background(if (isLow) Color(0xFFD9660F) else Color(0xFF177A48), CircleShape))
                                                        Text(
                                                            text = if (isLow) "Low: $stock" else "Stock: $stock",
                                                            color = if (isLow) Color(0xFFB4530C) else Color(0xFF0E4F30),
                                                            fontSize = 10.sp,
                                                            fontWeight = FontWeight.SemiBold,
                                                            maxLines = 1,
                                                            overflow = TextOverflow.Ellipsis
                                                        )
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    // Action buttons & Active Toggle
                                    Column(
                                        horizontalAlignment = Alignment.End,
                                        verticalArrangement = Arrangement.spacedBy(4.dp)
                                    ) {
                                        if (product.isSoldOut && onQuickRestockItem != null) {
                                            FilledTonalButton(
                                                onClick = { onQuickRestockItem(product.id, 100) },
                                                contentPadding = PaddingValues(horizontal = 6.dp, vertical = 2.dp),
                                                shape = RoundedCornerShape(6.dp),
                                                colors = ButtonDefaults.filledTonalButtonColors(
                                                    containerColor = Color(0xFFFFE0B2),
                                                    contentColor = Color(0xFFB4530C)
                                                ),
                                                modifier = Modifier.height(24.dp)
                                            ) {
                                                Text("+100 Stock", fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                            }
                                        }
                                        Row(
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(4.dp)
                                        ) {
                                            Text(
                                                text = if (product.isActive) "Active" else "Off",
                                                fontSize = 11.sp,
                                                fontWeight = FontWeight.Medium,
                                                color = if (product.isActive) SndmartGreen else MaterialTheme.colorScheme.onSurfaceVariant
                                            )
                                            Switch(
                                                checked = product.isActive,
                                                onCheckedChange = { onToggleProductActive(product) },
                                                modifier = Modifier.height(24.dp)
                                            )
                                        }

                                        Row {
                                            IconButton(
                                                onClick = { editingProduct = product },
                                                modifier = Modifier.size(32.dp)
                                            ) {
                                                Icon(
                                                    imageVector = Icons.Default.Edit,
                                                    contentDescription = "Edit",
                                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                                    modifier = Modifier.size(18.dp)
                                                )
                                            }
                                            IconButton(
                                                onClick = { productToDelete = product },
                                                modifier = Modifier.size(32.dp)
                                            ) {
                                                Icon(
                                                    imageVector = Icons.Default.Delete,
                                                    contentDescription = "Delete",
                                                    tint = MaterialTheme.colorScheme.error,
                                                    modifier = Modifier.size(18.dp)
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Rule 1: Pagination footer (30 items at a time)
                    if (state.isLoadingMore) {
                        item {
                            ProductCardSkeleton()
                        }
                    } else if (state.canLoadMore && filteredProducts.isNotEmpty()) {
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
                                    border = BorderStroke(1.dp, SndmartOrange.copy(alpha = 0.5f)),
                                    colors = ButtonDefaults.outlinedButtonColors(contentColor = SndmartOrange)
                                ) {
                                    Icon(imageVector = Icons.Default.ExpandMore, contentDescription = null, modifier = Modifier.size(16.dp))
                                    Spacer(modifier = Modifier.width(6.dp))
                                    Text("Load more items", fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
                                }
                            }
                        }
                    }
                }
            }

            MenuSectionTab.CATEGORIES -> {
                LazyColumn(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(horizontal = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                    contentPadding = PaddingValues(vertical = 16.dp)
                ) {
                    item {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column {
                                Text(
                                    text = labels.categoriesTitle(state.categories.size),
                                    style = MaterialTheme.typography.titleMedium,
                                    fontWeight = FontWeight.Bold
                                )
                                Text(
                                    text = labels.categoriesHint,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            Button(
                                onClick = { showAddCategoryDialog = true },
                                shape = RoundedCornerShape(10.dp),
                                colors = ButtonDefaults.buttonColors(containerColor = SndmartOrange),
                                contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp)
                            ) {
                                Icon(imageVector = Icons.Default.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                                Spacer(modifier = Modifier.width(4.dp))
                                Text("Add Category", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                            }
                        }
                    }

                    if (state.errorMessage != null && state.categories.isEmpty()) {
                        item {
                            Card(
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(16.dp),
                                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.35f))
                            ) {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(28.dp),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.Center
                                ) {
                                    Icon(
                                        imageVector = Icons.Default.Warning,
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.error,
                                        modifier = Modifier.size(42.dp)
                                    )
                                    Spacer(modifier = Modifier.height(12.dp))
                                    Text(
                                        text = "Unable to load categories",
                                        fontWeight = FontWeight.Bold,
                                        style = MaterialTheme.typography.titleMedium,
                                        color = MaterialTheme.colorScheme.onErrorContainer
                                    )
                                    Spacer(modifier = Modifier.height(6.dp))
                                    Text(
                                        text = state.errorMessage,
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onErrorContainer.copy(alpha = 0.85f),
                                        textAlign = androidx.compose.ui.text.style.TextAlign.Center
                                    )
                                    Spacer(modifier = Modifier.height(16.dp))
                                    Button(
                                        onClick = onRefresh,
                                        colors = ButtonDefaults.buttonColors(containerColor = SndmartOrange)
                                    ) {
                                        Icon(imageVector = Icons.Default.Refresh, contentDescription = null, modifier = Modifier.size(16.dp))
                                        Spacer(modifier = Modifier.width(6.dp))
                                        Text("Retry Loading Categories")
                                    }
                                }
                            }
                        }
                    } else if (state.categories.isEmpty()) {
                        item {
                            Card(
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(16.dp),
                                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                            ) {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(32.dp),
                                    horizontalAlignment = Alignment.CenterHorizontally
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.Category,
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.size(40.dp)
                                    )
                                    Spacer(modifier = Modifier.height(12.dp))
                                    Text(
                                        text = "No categories yet",
                                        fontWeight = FontWeight.SemiBold
                                    )
                                    Text(
                                        text = "Create categories like Starters, Main Course, Beverages, etc.",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                    Spacer(modifier = Modifier.height(12.dp))
                                    Button(
                                        onClick = { showAddCategoryDialog = true },
                                        colors = ButtonDefaults.buttonColors(containerColor = SndmartOrange)
                                    ) {
                                        Text("Create First Category")
                                    }
                                }
                            }
                        }
                    } else {
                        items(state.categories, key = { it.id }) { category ->
                            val itemsCount = state.products.count { it.categoryId == category.id }
                            ElevatedCard(
                                shape = RoundedCornerShape(16.dp),
                                colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                                elevation = CardDefaults.elevatedCardElevation(defaultElevation = 2.dp),
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                                ) {
                                    if (!category.imageUrl.isNullOrBlank()) {
                                        AsyncImage(
                                            model = category.imageUrl,
                                            contentDescription = category.name,
                                            contentScale = ContentScale.Crop,
                                            modifier = Modifier
                                                .size(64.dp)
                                                .clip(RoundedCornerShape(12.dp))
                                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                        )
                                    } else {
                                        Box(
                                            modifier = Modifier
                                                .size(64.dp)
                                                .clip(RoundedCornerShape(12.dp))
                                                .background(SndmartOrange.copy(alpha = 0.1f)),
                                            contentAlignment = Alignment.Center
                                        ) {
                                            Icon(
                                                imageVector = Icons.Default.Category,
                                                contentDescription = null,
                                                tint = SndmartOrange,
                                                modifier = Modifier.size(28.dp)
                                            )
                                        }
                                    }

                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = category.name,
                                            style = MaterialTheme.typography.titleMedium,
                                            fontWeight = FontWeight.Bold
                                        )
                                        Text(
                                            text = "$itemsCount items assigned",
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }

                                    Row {
                                        IconButton(onClick = { editingCategory = category }) {
                                            Icon(
                                                imageVector = Icons.Default.Edit,
                                                contentDescription = "Edit",
                                                tint = MaterialTheme.colorScheme.onSurfaceVariant
                                            )
                                        }
                                        IconButton(onClick = { categoryToDelete = category }) {
                                            Icon(
                                                imageVector = Icons.Default.Delete,
                                                contentDescription = "Delete",
                                                tint = MaterialTheme.colorScheme.error
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            MenuSectionTab.AVAILABILITY -> {
                LazyColumn(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(horizontal = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                    contentPadding = PaddingValues(vertical = 16.dp)
                ) {
                    item {
                        Column {
                            Text(
                                text = "Item Availability Timing",
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.Bold
                            )
                            Text(
                                text = "Set specific hours when breakfast, lunch, or special items can be ordered",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }

                    items(state.products, key = { it.id }) { product ->
                        var isEditingTiming by remember { mutableStateOf(false) }
                        var fromTime by remember { mutableStateOf(product.availableFrom ?: "08:00") }
                        var untilTime by remember { mutableStateOf(product.availableUntil ?: "22:00") }
                        var timingError by remember { mutableStateOf<String?>(null) }

                        ElevatedCard(
                            shape = RoundedCornerShape(16.dp),
                            colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                            elevation = CardDefaults.elevatedCardElevation(defaultElevation = 1.dp),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(14.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = product.name,
                                            style = MaterialTheme.typography.titleMedium,
                                            fontWeight = FontWeight.Bold
                                        )
                                        Text(
                                            text = if (product.availableFrom != null && product.availableUntil != null) {
                                                "Available: ${product.availableFrom} — ${product.availableUntil}"
                                            } else {
                                                "Available all day (default)"
                                            },
                                            style = MaterialTheme.typography.bodySmall,
                                            color = if (product.availableFrom != null) SndmartOrange else MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }

                                    TextButton(onClick = { isEditingTiming = !isEditingTiming }) {
                                        Text(if (isEditingTiming) "Close" else "Set Timing")
                                    }
                                }

                                if (isEditingTiming) {
                                    HorizontalDivider(color = MaterialTheme.colorScheme.surfaceVariant)

                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        OutlinedTextField(
                                            value = fromTime,
                                            onValueChange = { fromTime = it },
                                            label = { Text("From (e.g. 07:00)") },
                                            modifier = Modifier.weight(1f),
                                            shape = RoundedCornerShape(10.dp),
                                            singleLine = true
                                        )
                                        OutlinedTextField(
                                            value = untilTime,
                                            onValueChange = { untilTime = it },
                                            label = { Text("Until (e.g. 11:30)") },
                                            modifier = Modifier.weight(1f),
                                            shape = RoundedCornerShape(10.dp),
                                            singleLine = true
                                        )
                                    }

                                    timingError?.let { err ->
                                        Text(text = err, color = MaterialTheme.colorScheme.error, fontSize = 12.sp)
                                    }

                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.End,
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        TextButton(
                                            onClick = {
                                                onUpdateProduct(
                                                    product.id,
                                                    mapOf("available_from" to null, "available_until" to null)
                                                ) { success, err ->
                                                    if (success) isEditingTiming = false else timingError = err
                                                }
                                            }
                                        ) {
                                            Text("Clear Timing", color = MaterialTheme.colorScheme.error)
                                        }
                                        Spacer(modifier = Modifier.width(8.dp))
                                        Button(
                                            onClick = {
                                                val from = fromTime.trim()
                                                val until = untilTime.trim()
                                                if (!TIME_OF_DAY_REGEX.matches(from) || !TIME_OF_DAY_REGEX.matches(until)) {
                                                    timingError = "Enter time as HH:MM in 24-hour format, e.g. 07:00 or 22:30"
                                                    return@Button
                                                }
                                                timingError = null
                                                onUpdateProduct(
                                                    product.id,
                                                    mapOf("available_from" to from, "available_until" to until)
                                                ) { success, err ->
                                                    if (success) isEditingTiming = false else timingError = err
                                                }
                                            },
                                            colors = ButtonDefaults.buttonColors(containerColor = SndmartOrange),
                                            shape = RoundedCornerShape(10.dp)
                                        ) {
                                            Text("Save Timing")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // --- Dialogs ---

    // 1. Add / Edit Category Dialog
    if (showAddCategoryDialog || editingCategory != null) {
        val isEdit = editingCategory != null
        var name by remember { mutableStateOf(editingCategory?.name ?: "") }
        var imageUrl by remember { mutableStateOf(editingCategory?.imageUrl ?: "") }
        var selectedCategoryPhoto by remember { mutableStateOf<SelectedImageFile?>(null) }
        var isUploadingCategoryPhoto by remember { mutableStateOf(false) }
        var uploadError by remember { mutableStateOf<String?>(null) }
        var errorMsg by remember { mutableStateOf<String?>(null) }
        var isSubmitting by remember { mutableStateOf(false) }

        AlertDialog(
            modifier = androidx.compose.ui.Modifier.then(com.example.util.TapFeedbackModifier),
            onDismissRequest = {
                if (!isSubmitting && !isUploadingCategoryPhoto) {
                    showAddCategoryDialog = false
                    editingCategory = null
                }
            },
            title = {
                Text(if (isEdit) "Edit Category" else labels.addCategory, fontWeight = FontWeight.Bold, color = Slate900)
            },
            text = {
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    if (errorMsg != null) {
                        Surface(
                            color = MaterialTheme.colorScheme.errorContainer,
                            shape = RoundedCornerShape(8.dp),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Row(
                                modifier = Modifier.padding(10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Default.ErrorOutline,
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.error,
                                    modifier = Modifier.size(16.dp)
                                )
                                Text(
                                    text = errorMsg ?: "",
                                    color = MaterialTheme.colorScheme.onErrorContainer,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Medium,
                                    modifier = Modifier.weight(1f)
                                )
                            }
                        }
                    }

                    OutlinedTextField(
                        value = name,
                        onValueChange = { name = it; errorMsg = null },
                        label = { Text("Category Name *") },
                        placeholder = { Text("e.g. Biryani, Starters, Drinks") },
                        singleLine = true,
                        colors = polishTextFieldColors(),
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(10.dp)
                    )

                    // Image Upload Dropzone (Required for categories)
                    ImageUploadDropzone(
                        label = "Category Image",
                        isRequired = true,
                        selectedImage = selectedCategoryPhoto,
                        existingImageUrl = imageUrl.ifBlank { null },
                        isUploading = isUploadingCategoryPhoto,
                        uploadProgressText = "Uploading category photo...",
                        errorMessage = uploadError,
                        onImageSelected = { file ->
                            selectedCategoryPhoto = file
                            uploadError = null
                            errorMsg = null
                        },
                        onImageRemoved = {
                            selectedCategoryPhoto = null
                            imageUrl = ""
                        },
                        onError = { err ->
                            uploadError = err
                        }
                    )

                    Text(
                        text = "Or choose a preset category image:",
                        style = MaterialTheme.typography.labelSmall,
                        color = Slate500
                    )

                    LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        items(SAMPLE_FOOD_IMAGES) { (url, label) ->
                            val isSelected = selectedCategoryPhoto == null && imageUrl == url
                            Surface(
                                onClick = {
                                    selectedCategoryPhoto = null
                                    imageUrl = url
                                    uploadError = null
                                    errorMsg = null
                                },
                                shape = RoundedCornerShape(8.dp),
                                border = if (isSelected) androidx.compose.foundation.BorderStroke(2.dp, SndmartOrange) else BorderStroke(1.dp, PolishBorderLight),
                                modifier = Modifier.size(52.dp)
                            ) {
                                AsyncImage(
                                    model = url,
                                    contentDescription = label,
                                    contentScale = ContentScale.Crop,
                                    modifier = Modifier.fillMaxSize()
                                )
                            }
                        }
                    }
                }
            },
            confirmButton = {
                Button(
                    onClick = {
                        val cleanName = name.trim()
                        if (cleanName.isBlank()) {
                            errorMsg = "Category name is required"
                            return@Button
                        }
                        if (selectedCategoryPhoto == null && imageUrl.isBlank()) {
                            errorMsg = "Category image is required. Please upload or choose a photo."
                            return@Button
                        }

                        // Upload image if a new photo was selected from device
                        if (selectedCategoryPhoto != null) {
                            val photo = selectedCategoryPhoto!!
                            val fileName = "${System.currentTimeMillis()}.${photo.extension}"
                            isSubmitting = true
                            isUploadingCategoryPhoto = true
                            uploadError = null
                            errorMsg = null

                            onUploadCategoryImage(fileName, photo.bytes, photo.mimeType) { success, uploadedUrl, err ->
                                isUploadingCategoryPhoto = false
                                if (success && uploadedUrl != null) {
                                    if (isEdit) {
                                        onUpdateCategory(editingCategory!!.id, cleanName, uploadedUrl) { catSuccess, catErr ->
                                            isSubmitting = false
                                            if (catSuccess) {
                                                editingCategory = null
                                            } else {
                                                errorMsg = catErr ?: "Failed to update category"
                                            }
                                        }
                                    } else {
                                        onAddCategory(cleanName, uploadedUrl) { catSuccess, catErr ->
                                            isSubmitting = false
                                            if (catSuccess) {
                                                showAddCategoryDialog = false
                                            } else {
                                                errorMsg = catErr ?: "Failed to add category"
                                            }
                                        }
                                    }
                                } else {
                                    isSubmitting = false
                                    uploadError = (err ?: "Could not upload image").let { if (it.startsWith("Upload failed")) it else "Upload failed: $it" }
                                }
                            }
                        } else {
                            // Using existing or preset URL
                            isSubmitting = true
                            if (isEdit) {
                                onUpdateCategory(editingCategory!!.id, cleanName, imageUrl) { success, err ->
                                    isSubmitting = false
                                    if (success) {
                                        editingCategory = null
                                    } else {
                                        errorMsg = err ?: "Failed to update category"
                                    }
                                }
                            } else {
                                onAddCategory(cleanName, imageUrl) { success, err ->
                                    isSubmitting = false
                                    if (success) {
                                        showAddCategoryDialog = false
                                    } else {
                                        errorMsg = err ?: "Failed to add category"
                                    }
                                }
                            }
                        }
                    },
                    enabled = !isSubmitting && !isUploadingCategoryPhoto,
                    colors = ButtonDefaults.buttonColors(containerColor = SndmartOrange)
                ) {
                    if (isSubmitting || isUploadingCategoryPhoto) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            color = Color.White,
                            strokeWidth = 2.dp
                        )
                        Spacer(modifier = Modifier.width(8.dp))
                        Text(if (isUploadingCategoryPhoto) "Uploading Photo..." else "Saving...")
                    } else {
                        Text(if (isEdit) "Save Changes" else "Add Category")
                    }
                }
            },
            dismissButton = {
                OutlinedButton(
                    onClick = {
                        showAddCategoryDialog = false
                        editingCategory = null
                    },
                    enabled = !isSubmitting && !isUploadingCategoryPhoto
                ) {
                    Text("Cancel")
                }
            },
            shape = RoundedCornerShape(16.dp)
        )
    }

    // 2. Add / Edit Product Dialog
    if (showQuickAdd) {
        QuickAddProductSheet(
            categories = state.categories, labels = labels,
            onUploadImage = onUploadProductImage, onAddProduct = onAddProduct,
            onDismiss = { showQuickAdd = false }
        )
    }
    if (showDiscountAll) {
        DiscountAllDialog(
            onApply = onDiscountAll,
            onDismiss = { showDiscountAll = false }
        )
    }
    if (showBulkImport) {
        BulkImportDialog(
            existingCategories = state.categories, labels = labels,
            onImport = onBulkImport, onDismiss = { showBulkImport = false }
        )
    }

    if (showAddProductDialog || editingProduct != null) {
        val isEdit = editingProduct != null
        val currentStock = editingProduct?.effectiveStock
        val isCurrentSoldOut = isEdit && (currentStock == null || currentStock <= 0)

        var name by remember { mutableStateOf(editingProduct?.name ?: "") }
        var categoryId by remember { mutableStateOf(editingProduct?.categoryId ?: state.categories.firstOrNull()?.id) }
        var priceStr by remember { mutableStateOf(if (isEdit) editingProduct!!.price.toString() else "") }
        var description by remember { mutableStateOf(editingProduct?.description ?: "") }
        var unitStr by remember { mutableStateOf(editingProduct?.unit?.takeIf { it != "piece" } ?: "") }
        // Made-to-order options (shops only)
        // customised categories (bakery, gifts, frames, printing) start with the made-to-order options on
        var customOn by remember { mutableStateOf(editingProduct?.isCustomizable ?: labels.allowsCustomisation) }
        var needsQuote by remember { mutableStateOf(editingProduct?.needsQuote ?: false) }
        var customNote by remember { mutableStateOf(editingProduct?.customAllowNote ?: true) }
        var customPhoto by remember { mutableStateOf(editingProduct?.customAllowPhoto ?: false) }
        var customLabel by remember { mutableStateOf(editingProduct?.customNoteLabel ?: "") }
        var customRequired by remember { mutableStateOf(editingProduct?.customRequired ?: false) }
        var customLeadStr by remember { mutableStateOf((editingProduct?.customLeadHours ?: 0).let { if (it > 0) it.toString() else "" }) }
        // Sizes / options with their own price (shops only). Existing ones are loaded when a product is edited.
        class VariantRow(val id: String?, label: String, price: String) {
            var label by mutableStateOf(label)
            var price by mutableStateOf(price)
        }
        val variantRows = remember { mutableStateListOf<VariantRow>().apply { if (isShop && !isEdit) add(VariantRow(null, "", "")) } }
        var variantsLoaded by remember { mutableStateOf(!isEdit) }
        LaunchedEffect(editingProduct?.id) {
            val pid = editingProduct?.id
            if (isShop && pid != null) {
                runCatching { loadVariants(pid) }.onSuccess { list ->
                    variantRows.clear()
                    list.forEach { variantRows.add(VariantRow(it.id, it.label, it.price.toString().removeSuffix(".0"))) }
                    variantsLoaded = true
                }
            }
        }
        val variantInputs = variantRows.mapNotNull { r ->
            val pr = r.price.toDoubleOrNull()
            if (r.label.isBlank() || pr == null || pr <= 0) null else VariantInput(r.id, r.label.trim(), pr)
        }
        // Offer (MRP), minimum order and customisation charge (shops only)
        var mrpStr by remember { mutableStateOf(editingProduct?.mrp?.let { it.toString().removeSuffix(".0") } ?: "") }
        var minQtyStr by remember { mutableStateOf((editingProduct?.minOrderQty ?: 1).let { if (it > 1) it.toString() else "" }) }
        var extraStr by remember { mutableStateOf((editingProduct?.customExtraCharge ?: 0.0).let { if (it > 0) it.toString().removeSuffix(".0") else "" }) }
        var brandStr by remember { mutableStateOf(editingProduct?.brandName ?: "") }
        var showDetails by remember { mutableStateOf(false) }
        val customization = ProductCustomization(
            customOn, customNote, customPhoto, customLabel, customRequired, customLeadStr.toIntOrNull() ?: 0,
            if (isShop && variantsLoaded) variantInputs else null,
            extraStr.toDoubleOrNull() ?: 0.0, mrpStr.toDoubleOrNull(), minQtyStr.toIntOrNull() ?: 1, needsQuote, brandStr
        )
        var imageUrl by remember { mutableStateOf(editingProduct?.imageUrl ?: "") }
        var selectedProductPhoto by remember { mutableStateOf<SelectedImageFile?>(null) }
        var isUploadingProductPhoto by remember { mutableStateOf(false) }
        var uploadError by remember { mutableStateOf<String?>(null) }
        var isActive by remember { mutableStateOf(editingProduct?.isActive ?: true) }
        var availableFrom by remember { mutableStateOf(editingProduct?.availableFrom ?: "") }
        var availableUntil by remember { mutableStateOf(editingProduct?.availableUntil ?: "") }
        var errorMsg by remember { mutableStateOf<String?>(null) }
        var isSubmitting by remember { mutableStateOf(false) }

        // Stock quantity state - restaurant default is 100 so items are orderable
        var isUnlimitedStock by remember {
            mutableStateOf(!isEdit || (currentStock != null && currentStock >= 100))
        }
        var stockQtyStr by remember {
            mutableStateOf(
                if (isEdit) {
                    if (currentStock != null && currentStock > 0) currentStock.toString() else "100"
                } else {
                    "100"
                }
            )
        }

        var categoryDropdownExpanded by remember { mutableStateOf(false) }

        val detailsOf = editingProduct
        if (showDetails && detailsOf != null && detailsActions != null) ProductDetailsDialog(
            detailsOf.id, detailsOf.name, labels.categoryKey, detailsActions, onUploadProductImage, onClose = { showDetails = false }
        )

        AlertDialog(
            modifier = androidx.compose.ui.Modifier.then(com.example.util.TapFeedbackModifier),
            onDismissRequest = {
                if (!isSubmitting && !isUploadingProductPhoto) {
                    showAddProductDialog = false
                    editingProduct = null
                }
            },
            title = {
                Text(labels.itemDialogTitle(isEdit), fontWeight = FontWeight.Bold, color = Slate900)
            },
            text = {
                LazyColumn(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    if (isCurrentSoldOut) {
                        item {
                            Surface(
                                color = Color(0xFFFCE6E1),
                                shape = RoundedCornerShape(10.dp),
                                border = BorderStroke(1.dp, Color(0xFFF5C9C0)),
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Row(
                                    modifier = Modifier.padding(12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                                ) {
                                    Icon(
                                        imageVector = Icons.Default.Warning,
                                        contentDescription = null,
                                        tint = Color(0xFFB3261E),
                                        modifier = Modifier.size(20.dp)
                                    )
                                    Column {
                                        Text(
                                            text = "Stock is currently 0 (Sold Out)",
                                            fontWeight = FontWeight.Bold,
                                            fontSize = 13.sp,
                                            color = Color(0xFF8C1D18)
                                        )
                                        Text(
                                            text = "Customers cannot order this item right now. Update stock below (suggested: 100) to make it orderable.",
                                            fontSize = 11.sp,
                                            color = Color(0xFF5A4636)
                                        )
                                    }
                                }
                            }
                        }
                    }

                    if (errorMsg != null) {
                        item {
                            Surface(
                                color = MaterialTheme.colorScheme.errorContainer,
                                shape = RoundedCornerShape(8.dp),
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Row(
                                    modifier = Modifier.padding(10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                                ) {
                                    Icon(
                                        imageVector = Icons.Default.ErrorOutline,
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.error,
                                        modifier = Modifier.size(16.dp)
                                    )
                                    Text(
                                        text = errorMsg ?: "",
                                        color = MaterialTheme.colorScheme.onErrorContainer,
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.Medium
                                    )
                                }
                            }
                        }
                    }

                    // Category dropdown
                    item {
                        ExposedDropdownMenuBox(
                            expanded = categoryDropdownExpanded,
                            onExpandedChange = { categoryDropdownExpanded = !categoryDropdownExpanded }
                        ) {
                            val selectedCat = state.categories.find { it.id == categoryId }
                            OutlinedTextField(
                                value = selectedCat?.name ?: "Select Category",
                                onValueChange = {},
                                readOnly = true,
                                label = { Text("Category") },
                                colors = polishTextFieldColors(),
                                trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(expanded = categoryDropdownExpanded) },
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .menuAnchor(),
                                shape = RoundedCornerShape(10.dp)
                            )
                            ExposedDropdownMenu(
                                expanded = categoryDropdownExpanded,
                                onDismissRequest = { categoryDropdownExpanded = false }
                            ) {
                                state.categories.forEach { cat ->
                                    DropdownMenuItem(
                                        text = { Text(cat.name, color = Slate900) },
                                        onClick = {
                                            categoryId = cat.id
                                            categoryDropdownExpanded = false
                                        }
                                    )
                                }
                            }
                        }
                    }

                    // Item Name
                    item {
                        OutlinedTextField(
                            value = name,
                            onValueChange = { name = it; errorMsg = null },
                            label = { Text("Item Name *") },
                            placeholder = { Text("e.g. Chicken Hyderabadi Dum Biryani") },
                            singleLine = true,
                            colors = polishTextFieldColors(),
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(10.dp)
                        )
                    }

                    // Shops: the sizes / options editor comes first (see above). The Price box is only for food items and for an older
                    // shop product that has no sizes yet.
                    // Sizes / options (shops): FIRST, right under the name. Each option has its own price; the lowest one is the item price.
                    // Required for a new product (an older product without sizes can still be edited as before).
                    if (isShop) {
                        item {
                            Surface(shape = RoundedCornerShape(12.dp), color = PolishBackgroundLight, border = BorderStroke(1.dp, PolishBorderLight), modifier = Modifier.fillMaxWidth()) {
                                Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Text(if (isEdit) "Sizes / options" else "Sizes / options *", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                                    Text(if (isEdit) "e.g. 500 g and 1 kg, or S / M / L. The customer chooses one. The item price shown is the lowest." else "Add at least one size with its price, e.g. 250 g ₹30, 500 g ₹55, or S / M / L. The customer chooses one. The item price shown is the lowest.", fontSize = 11.sp, color = Slate500)
                                    if (!variantsLoaded) Text("Loading sizes...", fontSize = 12.sp, color = Slate500)
                                    variantRows.forEachIndexed { i, row ->
                                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                            OutlinedTextField(
                                                value = row.label, onValueChange = { row.label = it; errorMsg = null }, label = { Text("Option") },
                                                placeholder = { Text("1 kg") }, singleLine = true, colors = polishTextFieldColors(),
                                                modifier = Modifier.weight(1.3f), shape = RoundedCornerShape(10.dp)
                                            )
                                            OutlinedTextField(
                                                value = row.price, onValueChange = { row.price = it.filter { c -> c.isDigit() || c == '.' }; errorMsg = null }, label = { Text("Price ₹") },
                                                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, colors = polishTextFieldColors(),
                                                modifier = Modifier.weight(1f), shape = RoundedCornerShape(10.dp)
                                            )
                                            if (isEdit || variantRows.size > 1) IconButton(onClick = { variantRows.removeAt(i) }) { Icon(Icons.Default.Delete, contentDescription = "Remove option", tint = MaterialTheme.colorScheme.error) }
                                        }
                                    }
                                    if (variantRows.size < 12) OutlinedButton(onClick = { variantRows.add(VariantRow(null, "", "")) }, enabled = variantsLoaded) { Icon(Icons.Default.Add, contentDescription = null); Spacer(Modifier.width(6.dp)); Text("Add size / option") }
                                }
                            }
                        }
                    }

                    item {
                        if (!isShop || variantRows.isEmpty()) {
                            OutlinedTextField(
                                value = priceStr,
                                onValueChange = { priceStr = it; errorMsg = null },
                                label = { Text("Price (₹) *") },
                                placeholder = { Text("249.00") },
                                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                                singleLine = true,
                                colors = polishTextFieldColors(),
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(10.dp)
                            )
                        }
                    }

                    // Unit / pack size (shops only, an older product without sizes): "500 g", "1 kg", "1 litre"...
                    item {
                        if (isShop && variantRows.isEmpty()) {
                            OutlinedTextField(
                                value = unitStr,
                                onValueChange = { unitStr = it; errorMsg = null },
                                label = { Text(if (labels.unitFirst) "Unit * (e.g. 1 kg, 500 g, 1 dozen)" else "Quantity / Unit (e.g. 500 g, 1 kg, 1 litre)") },
                                singleLine = true,
                                colors = polishTextFieldColors(),
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(10.dp)
                            )
                        }
                    }

                    // Brand (shops only): customers can filter by it on the shop's website
                    if (isShop) {
                        item {
                            OutlinedTextField(
                                value = brandStr, onValueChange = { brandStr = it.take(40) }, label = { Text("Brand (optional, e.g. ${brandExample(labels.categoryKey)})") },
                                singleLine = true, colors = polishTextFieldColors(), modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(10.dp)
                            )
                        }
                    }

                    // Hotels: original price for an offer (the customer app shows the % OFF; 30%+ dishes appear in Today's Discounts)
                    if (!isShop) {
                        item {
                            val mrpVal = mrpStr.toDoubleOrNull()
                            val sellPrice = priceStr.toDoubleOrNull()
                            OutlinedTextField(
                                value = mrpStr, onValueChange = { mrpStr = it.filter { c -> c.isDigit() || c == '.' }; errorMsg = null },
                                label = { Text("Original price ₹ (optional, for a discount)") },
                                supportingText = {
                                    if (mrpVal != null && sellPrice != null && mrpVal > sellPrice) Text("Customers see ${"%.0f".format((mrpVal - sellPrice) * 100 / mrpVal)}% OFF. You bear this discount; commission is on the selling price.", color = SprucePrimary)
                                    else Text("Set it higher than the selling price to give a discount")
                                },
                                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, colors = polishTextFieldColors(),
                                modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(10.dp)
                            )
                        }
                    }

                    // Offer and minimum order (shops only)
                    if (isShop) {
                        item {
                            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                val basePrice = listedPrice(variantInputs.map { it.price }, priceStr.toDoubleOrNull())
                                val mrpVal = mrpStr.toDoubleOrNull()
                                OutlinedTextField(
                                    value = mrpStr, onValueChange = { mrpStr = it.filter { c -> c.isDigit() || c == '.' }; errorMsg = null },
                                    label = { Text("Original price / MRP ₹ (optional, for an offer)") },
                                    supportingText = {
                                        if (mrpVal != null && basePrice != null && mrpVal > basePrice) Text("Customers see ${"%.0f".format((mrpVal - basePrice) * 100 / mrpVal)}% OFF", color = SprucePrimary)
                                        else Text("Set it higher than the selling price to show a discount")
                                    },
                                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, colors = polishTextFieldColors(),
                                    modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(10.dp)
                                )
                                OutlinedTextField(
                                    value = minQtyStr, onValueChange = { minQtyStr = it.filter { c -> c.isDigit() }.take(4); errorMsg = null },
                                    label = { Text("Minimum order quantity (optional)") }, placeholder = { Text("1") },
                                    supportingText = { Text("e.g. 5 if you only sell this in 5s. Leave empty for no minimum.") },
                                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), singleLine = true, colors = polishTextFieldColors(),
                                    modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(10.dp)
                                )
                            }
                        }
                    }

                    // Price by quote: the customer asks, the shop sends a price for each request (custom work)
                    if (isShop) {
                        item {
                            Surface(shape = RoundedCornerShape(12.dp), color = PolishBackgroundLight, border = BorderStroke(1.dp, PolishBorderLight), modifier = Modifier.fillMaxWidth()) {
                                Row(modifier = Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text("Price by quote", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                                        Text("Custom work (tailoring, cake design...): customers ask for a price and you send it for each request. The listed price is only a guide.", fontSize = 11.sp, color = Slate500)
                                    }
                                    Switch(checked = needsQuote, onCheckedChange = { needsQuote = it })
                                }
                            }
                        }
                    }

                    // Made-to-order options: only for customised categories (or a product that already uses them)
                    if (isShop && (labels.allowsCustomisation || customOn)) {
                        item {
                            Surface(shape = RoundedCornerShape(12.dp), color = PolishBackgroundLight, border = BorderStroke(1.dp, PolishBorderLight), modifier = Modifier.fillMaxWidth()) {
                                Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        Column(modifier = Modifier.weight(1f)) {
                                            Text("Customisable product", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                                            Text("Cake, gift, frame: ask the customer for a message and/or photo", fontSize = 11.sp, color = Slate500)
                                        }
                                        Switch(checked = customOn, onCheckedChange = { customOn = it })
                                    }
                                    if (customOn) {
                                        Row(verticalAlignment = Alignment.CenterVertically) { Checkbox(checked = customNote, onCheckedChange = { customNote = it }); Text("Ask for a message / name") }
                                        if (customNote) OutlinedTextField(
                                            value = customLabel, onValueChange = { customLabel = it }, label = { Text("Question shown to the customer") },
                                            placeholder = { Text("e.g. Name to write on the cake") }, singleLine = true, colors = polishTextFieldColors(),
                                            modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(10.dp)
                                        )
                                        Row(verticalAlignment = Alignment.CenterVertically) { Checkbox(checked = customPhoto, onCheckedChange = { customPhoto = it }); Text("Ask for a photo") }
                                        Row(verticalAlignment = Alignment.CenterVertically) { Checkbox(checked = customRequired, onCheckedChange = { customRequired = it }); Text("Customer must fill these before ordering") }
                                        OutlinedTextField(
                                            value = customLeadStr, onValueChange = { customLeadStr = it.filter { ch -> ch.isDigit() }.take(3) },
                                            label = { Text("Notice needed (hours, 0 = none)") }, placeholder = { Text("e.g. 24 for a cake") },
                                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), singleLine = true, colors = polishTextFieldColors(),
                                            modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(10.dp)
                                        )
                                        OutlinedTextField(
                                            value = extraStr, onValueChange = { extraStr = it.filter { ch -> ch.isDigit() || ch == '.' }; errorMsg = null },
                                            label = { Text("Extra charge for customising ₹ (per piece, optional)") }, placeholder = { Text("e.g. 50 for a photo print") },
                                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, colors = polishTextFieldColors(),
                                            modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(10.dp)
                                        )
                                        if (!customNote && !customPhoto) Text("Choose at least a message or a photo.", fontSize = 11.sp, color = MaterialTheme.colorScheme.error)
                                    }
                                }
                            }
                        }
                    }

                    // Description
                    item {
                        OutlinedTextField(
                            value = description,
                            onValueChange = { description = it },
                            label = { Text("Description (Optional)") },
                            placeholder = { Text("Ingredients, spice level, portion size...") },
                            colors = polishTextFieldColors(),
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(10.dp),
                            maxLines = 3
                        )
                    }

                    // Photo Upload Dropzone
                    item {
                        ImageUploadDropzone(
                            label = "Item Photo",
                            isRequired = false,
                            selectedImage = selectedProductPhoto,
                            existingImageUrl = imageUrl.ifBlank { null },
                            isUploading = isUploadingProductPhoto,
                            uploadProgressText = "Uploading product photo...",
                            errorMessage = uploadError,
                            onImageSelected = { file ->
                                selectedProductPhoto = file
                                uploadError = null
                                errorMsg = null
                            },
                            onImageRemoved = {
                                selectedProductPhoto = null
                                imageUrl = ""
                            },
                            onError = { err ->
                                uploadError = err
                            }
                        )
                    }

                    item {
                        Text(
                            text = "Or choose a quick preset photo:",
                            style = MaterialTheme.typography.labelSmall,
                            color = Slate500
                        )
                        Spacer(modifier = Modifier.height(4.dp))
                        LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            items(SAMPLE_FOOD_IMAGES) { (url, label) ->
                                val isSelected = selectedProductPhoto == null && imageUrl == url
                                Surface(
                                    onClick = {
                                        selectedProductPhoto = null
                                        imageUrl = url
                                        uploadError = null
                                        errorMsg = null
                                    },
                                    shape = RoundedCornerShape(8.dp),
                                    border = if (isSelected) androidx.compose.foundation.BorderStroke(2.dp, SndmartOrange) else BorderStroke(1.dp, PolishBorderLight),
                                    modifier = Modifier.size(48.dp)
                                ) {
                                    AsyncImage(
                                        model = url,
                                        contentDescription = label,
                                        contentScale = ContentScale.Crop,
                                        modifier = Modifier.fillMaxSize()
                                    )
                                }
                            }
                        }
                    }

                    // More photos and details for the product's page on the shop's website
                    if (isShop && detailsActions != null) {
                        item {
                            Surface(shape = RoundedCornerShape(12.dp), color = PolishBackgroundLight, border = BorderStroke(1.dp, PolishBorderLight), modifier = Modifier.fillMaxWidth()) {
                                Row(modifier = Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text("Website: photos & details", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                                        Text(if (isEdit) "5 more photos, size, material, warranty... shown on this product's page" else "Add the product first, then open it again to add more photos and details", fontSize = 11.sp, color = Slate500)
                                    }
                                    if (isEdit) TextButton(onClick = { showDetails = true }) { Text("Open") }
                                }
                            }
                        }
                    }

                    // Stock & Inventory (Required) Card
                    item {
                        Card(
                            shape = RoundedCornerShape(12.dp),
                            colors = CardDefaults.cardColors(containerColor = Color(0xFFFBF9F3)),
                            border = BorderStroke(1.dp, PolishBorderLight),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Column(
                                modifier = Modifier.padding(14.dp),
                                verticalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        modifier = Modifier.weight(1f)
                                    ) {
                                        Icon(
                                            imageVector = Icons.Default.Inventory2,
                                            contentDescription = null,
                                            tint = SndmartOrange,
                                            modifier = Modifier.size(20.dp)
                                        )
                                        Column {
                                            Text(
                                                text = "Always In Stock (Made to order)",
                                                style = MaterialTheme.typography.bodyMedium,
                                                fontWeight = FontWeight.Bold,
                                                color = Slate900
                                            )
                                            Text(
                                                text = if (isUnlimitedStock) labels.stockOn else "Tracking exact portion count",
                                                style = MaterialTheme.typography.bodySmall,
                                                color = Slate500,
                                                fontSize = 11.sp
                                            )
                                        }
                                    }
                                    Switch(
                                        checked = isUnlimitedStock,
                                        onCheckedChange = { checked ->
                                            isUnlimitedStock = checked
                                            if (checked && stockQtyStr.toIntOrNull()?.let { it <= 0 } != false) {
                                                stockQtyStr = "100"
                                            }
                                        }
                                    )
                                }

                                Divider(color = PolishBorderLight)

                                OutlinedTextField(
                                    value = stockQtyStr,
                                    onValueChange = {
                                        stockQtyStr = it.filter { char -> char.isDigit() }
                                        errorMsg = null
                                    },
                                    label = { Text("Stock Quantity (Portions Available) *") },
                                    placeholder = { Text("e.g. 100") },
                                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                                    singleLine = true,
                                    colors = polishTextFieldColors(),
                                    modifier = Modifier.fillMaxWidth(),
                                    shape = RoundedCornerShape(10.dp),
                                    supportingText = {
                                        if (isUnlimitedStock) {
                                            Text(
                                                "✓ Maintained at high buffer ($stockQtyStr) so customers can order whenever store is open.",
                                                color = SndmartGreen,
                                                fontSize = 11.sp
                                            )
                                        } else {
                                            Text(
                                                "Item automatically shows as Sold Out when stock reaches 0.",
                                                color = Slate500,
                                                fontSize = 11.sp
                                            )
                                        }
                                    }
                                )

                                Text(
                                    text = "Quick Stock Fill:",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = Slate500
                                )
                                LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    val stockPresets = listOf(10, 25, 50, 100, 250, 500)
                                    items(stockPresets) { preset ->
                                        val isSelected = stockQtyStr == preset.toString()
                                        SuggestionChip(
                                            onClick = {
                                                stockQtyStr = preset.toString()
                                                if (preset >= 100) isUnlimitedStock = true
                                                errorMsg = null
                                            },
                                            label = { Text("$preset units", fontSize = 11.sp) },
                                            colors = SuggestionChipDefaults.suggestionChipColors(
                                                containerColor = if (isSelected) SndmartOrange.copy(alpha = 0.15f) else Color.Transparent,
                                                labelColor = if (isSelected) SndmartOrange else Slate700
                                            ),
                                            border = BorderStroke(1.dp, if (isSelected) SndmartOrange else PolishBorderLight)
                                        )
                                    }
                                }
                            }
                        }
                    }

                    // Active Switch
                    item {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text("Item Available on Store", fontWeight = FontWeight.Medium, color = Slate900)
                            Switch(checked = isActive, onCheckedChange = { isActive = it })
                        }
                    }
                }
            },
            confirmButton = {
                Button(
                    onClick = {
                        val cleanName = name.trim()
                        // with sizes, the item price is the lowest size price
                        val price = if (isShop) listedPrice(variantInputs.map { it.price }, priceStr.toDoubleOrNull()) else priceStr.toDoubleOrNull()
                        if (cleanName.isBlank()) {
                            errorMsg = "Item name is required"
                            return@Button
                        }
                        if (isShop && variantRows.any { (it.label.isNotBlank() && it.price.toDoubleOrNull().let { p -> p == null || p <= 0 }) || (it.label.isBlank() && it.price.isNotBlank()) || (it.label.isBlank() && it.price.isBlank()) }) {
                            errorMsg = "Each size needs a name and a price above 0 (or remove the empty row)"
                            return@Button
                        }
                        if (isShop && !isEdit && variantInputs.isEmpty()) {
                            errorMsg = "Add at least one size / option with its price"
                            return@Button
                        }
                        if (price == null || price <= 0) {
                            errorMsg = "Please enter a valid price greater than 0"
                            return@Button
                        }

                        val finalStock = stockQtyStr.toIntOrNull()
                        if (finalStock == null || finalStock < 0) {
                            errorMsg = "Please enter a valid stock quantity (0 or greater)"
                            return@Button
                        }
                        if (mrpStr.isNotBlank() && (mrpStr.toDoubleOrNull() == null || mrpStr.toDouble() <= price)) {
                            errorMsg = "The original price (MRP) must be higher than the selling price, or leave it empty"
                            return@Button
                        }
                        if (isShop && labels.unitFirst && unitStr.isBlank() && variantRows.isEmpty()) {
                            errorMsg = "Please enter the unit (for example 1 kg or 500 g)"
                            return@Button
                        }
                        if (isShop && customOn && !customNote && !customPhoto) {
                            errorMsg = "Customisable product: choose a message, a photo, or both"
                            return@Button
                        }

                        // Upload image if a new photo was selected
                        if (selectedProductPhoto != null) {
                            val photo = selectedProductPhoto!!
                            val fileName = "${System.currentTimeMillis()}.${photo.extension}"
                            isSubmitting = true
                            isUploadingProductPhoto = true
                            uploadError = null
                            errorMsg = null

                            onUploadProductImage(fileName, photo.bytes, photo.mimeType) { success, uploadedUrl, err ->
                                isUploadingProductPhoto = false
                                if (success && uploadedUrl != null) {
                                    if (isEdit) {
                                        val updates = mutableMapOf<String, Any?>(
                                            "name" to cleanName,
                                            "price" to price,
                                            "is_active" to isActive,
                                            "stock_qty" to finalStock,
                                            "is_available" to (isActive && finalStock > 0),
                                            "image_url" to uploadedUrl
                                        )
                                        if (categoryId != null) updates["category_id"] = categoryId
                                        if (isShop) updates["unit"] = unitStr.trim().ifBlank { "piece" }
                                        if (isShop) { updates.putAll(customization.toMap()); updates.putAll(customization.shopMap()) } else updates["mrp"] = mrpStr.toDoubleOrNull()
                                        updates["description"] = description.ifBlank { null }

                                        onUpdateProduct(editingProduct!!.id, updates) { pSuccess, pErr ->
                                            if (pSuccess && isShop && variantsLoaded) {
                                                onSaveVariants(editingProduct!!.id, variantInputs) { vOk, vErr ->
                                                    isSubmitting = false
                                                    if (vOk) editingProduct = null else errorMsg = vErr
                                                }
                                            } else {
                                                isSubmitting = false
                                                if (pSuccess) editingProduct = null
                                                else errorMsg = pErr
                                            }
                                        }
                                    } else {
                                        onAddProduct(
                                            categoryId,
                                            cleanName,
                                            description.ifBlank { null },
                                            price,
                                            uploadedUrl,
                                            isActive,
                                            availableFrom.ifBlank { null },
                                            availableUntil.ifBlank { null },
                                            finalStock,
                                            isActive && finalStock > 0,
                                            if (isShop) unitStr.trim().ifBlank { null } else null,
                                            if (isShop) customization else ProductCustomization(mrp = mrpStr.toDoubleOrNull())
                                        ) { pSuccess, pErr ->
                                            isSubmitting = false
                                            if (pSuccess) showAddProductDialog = false
                                            else errorMsg = pErr
                                        }
                                    }
                                } else {
                                    isSubmitting = false
                                    uploadError = (err ?: "Could not upload image").let { if (it.startsWith("Upload failed")) it else "Upload failed: $it" }
                                }
                            }
                        } else {
                            // Using existing or preset URL
                            isSubmitting = true
                            if (isEdit) {
                                val updates = mutableMapOf<String, Any?>(
                                    "name" to cleanName,
                                    "price" to price,
                                    "is_active" to isActive,
                                    "stock_qty" to finalStock,
                                    "is_available" to (isActive && finalStock > 0)
                                )
                                if (categoryId != null) updates["category_id"] = categoryId
                                if (isShop) updates["unit"] = unitStr.trim().ifBlank { "piece" }
                                if (isShop) { updates.putAll(customization.toMap()); updates.putAll(customization.shopMap()) } else updates["mrp"] = mrpStr.toDoubleOrNull()
                                updates["description"] = description.ifBlank { null }
                                updates["image_url"] = imageUrl.ifBlank { null }

                                onUpdateProduct(editingProduct!!.id, updates) { success, err ->
                                    if (success && isShop && variantsLoaded) {
                                        onSaveVariants(editingProduct!!.id, variantInputs) { vOk, vErr ->
                                            isSubmitting = false
                                            if (vOk) editingProduct = null else errorMsg = vErr
                                        }
                                    } else {
                                        isSubmitting = false
                                        if (success) editingProduct = null
                                        else errorMsg = err
                                    }
                                }
                            } else {
                                onAddProduct(
                                    categoryId,
                                    cleanName,
                                    description.ifBlank { null },
                                    price,
                                    imageUrl.ifBlank { null },
                                    isActive,
                                    availableFrom.ifBlank { null },
                                    availableUntil.ifBlank { null },
                                    finalStock,
                                    isActive && finalStock > 0,
                                    if (isShop) unitStr.trim().ifBlank { null } else null,
                                    if (isShop) customization else ProductCustomization(mrp = mrpStr.toDoubleOrNull())
                                ) { success, err ->
                                    isSubmitting = false
                                    if (success) showAddProductDialog = false
                                    else errorMsg = err
                                }
                            }
                        }
                    },
                    enabled = !isSubmitting && !isUploadingProductPhoto,
                    colors = ButtonDefaults.buttonColors(containerColor = SndmartOrange)
                ) {
                    if (isSubmitting || isUploadingProductPhoto) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            color = Color.White,
                            strokeWidth = 2.dp
                        )
                        Spacer(modifier = Modifier.width(8.dp))
                        Text(if (isUploadingProductPhoto) "Uploading Photo..." else "Saving...", maxLines = 1, overflow = TextOverflow.Ellipsis)
                    } else {
                        Text(if (isEdit) "Save Item" else "Add Item", maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            },
            dismissButton = {
                OutlinedButton(
                    onClick = {
                        showAddProductDialog = false
                        editingProduct = null
                    },
                    enabled = !isSubmitting && !isUploadingProductPhoto
                ) {
                    Text("Cancel")
                }
            },
            shape = RoundedCornerShape(16.dp)
        )
    }

    // 3. Delete Confirmation Dialogs
    if (categoryToDelete != null) {
        ConfirmationDialog(
            title = "Delete Category",
            message = "Are you sure you want to delete \"${categoryToDelete?.name}\"? Items in this category will become uncategorized.",
            confirmText = "Delete Category",
            isDestructive = true,
            onConfirm = {
                val cat = categoryToDelete ?: return@ConfirmationDialog
                onDeleteCategory(cat.id) { _, _ -> categoryToDelete = null }
            },
            onDismiss = { categoryToDelete = null }
        )
    }

    if (productToDelete != null) {
        ConfirmationDialog(
            title = labels.deleteTitle,
            message = labels.deleteMessage(productToDelete?.name),
            confirmText = "Delete Item",
            isDestructive = true,
            onConfirm = {
                val p = productToDelete ?: return@ConfirmationDialog
                onDeleteProduct(p.id) { _, _ -> productToDelete = null }
            },
            onDismiss = { productToDelete = null }
        )
    }
}


/** One percentage on every item of the store; 0 removes it. The vendor bears the discount (commission is on the selling price). */
@Composable
private fun DiscountAllDialog(onApply: (Int, (Boolean, String) -> Unit) -> Unit, onDismiss: () -> Unit) {
    var pctStr by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var ok by remember { mutableStateOf(true) }
    val pct = pctStr.toIntOrNull()
    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text("Discount on all items", fontWeight = FontWeight.Bold) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("Every item gets this % OFF. Customers see the old price cut and the new price. You can remove it any time.", fontSize = 13.sp, color = Slate500)
                OutlinedTextField(
                    value = pctStr, onValueChange = { pctStr = it.filter { c -> c.isDigit() }.take(2); message = null },
                    label = { Text("Discount %  (1 to 90)") }, singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.fillMaxWidth()
                )
                Text("Items with 30% or more appear in Today's Discounts (best discount first, up to 3 items per hotel). You bear the discount; the Myzaar commission is on the discounted price.", fontSize = 12.sp, color = Slate500)
                message?.let { Text(it, fontSize = 12.sp, color = if (ok) SprucePrimary else MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = {
            Button(enabled = !busy && pct != null && pct in 1..90, onClick = {
                busy = true
                onApply(pct ?: 0) { success, msg -> busy = false; ok = success; message = msg }
            }) { Text(if (busy) "Saving..." else "Apply") }
        },
        dismissButton = {
            Row {
                TextButton(enabled = !busy, onClick = { busy = true; onApply(0) { success, msg -> busy = false; ok = success; message = msg } }) { Text("Remove discount") }
                TextButton(enabled = !busy, onClick = onDismiss) { Text("Close") }
            }
        }
    )
}
