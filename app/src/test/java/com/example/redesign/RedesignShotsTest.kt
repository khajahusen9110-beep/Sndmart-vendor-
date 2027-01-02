package com.example.redesign

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.dp
import com.example.data.model.*
import com.example.ui.auth.PhoneLoginScreen
import com.example.ui.components.VendorBottomBar
import com.example.ui.components.VendorNavTab
import com.example.ui.components.VendorTopBar
import com.example.ui.dashboard.DashboardScreen
import com.example.ui.earnings.EarningsScreen
import com.example.ui.menu.MenuScreen
import com.example.ui.orders.OrdersScreen
import com.example.ui.profile.StoreProfileScreen
import com.example.ui.reviews.ReviewsScreen
import com.example.ui.theme.SndmartVendorTheme
import androidx.compose.runtime.getValue
import com.example.ui.viewmodel.*
import com.example.ui.website.WebsitePlanActions
import com.example.ui.website.WebsitePlanTab
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.captureScreenRoboImage
import org.json.JSONObject
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.math.BigDecimal
import java.time.Instant

/** Temporary: pictures of the main screens with made-up sample data. */
@OptIn(ExperimentalRoborazziApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w360dp-h760dp-xhdpi", sdk = [36], application = android.app.Application::class)
class RedesignShotsTest {
    @get:Rule val rule = createComposeRule()

    private fun shot(name: String, height: Int = 760, width: Int = 360, content: @Composable () -> Unit) {
        RuntimeEnvironment.setQualifiers("w${width}dp-h${height}dp-xhdpi")
        rule.mainClock.autoAdvance = false
        rule.setContent { SndmartVendorTheme { Surface(Modifier.fillMaxSize()) { content() } } }
        rule.mainClock.advanceTimeBy(1500)
        captureScreenRoboImage("src/test/screenshots/redesign/$name.png")
    }

    private fun ago(min: Long) = Instant.now().minusSeconds(min * 60).toString()

    private val vendor = Vendor(id = "v1", name = "Hotel Sample Darshini", ownerName = "Sample Owner", phone = "9000000000", address = "Main Road, Sindhanur",
        isOpen = true, approvalStatus = "approved", openingTime = "07:00", closingTime = "22:00")

    private fun order(n: String, status: String, total: Double, min: Long, who: String, vararg items: Pair<String, Int>) = Order(
        id = "o$n", order_number = n, status = status, total_amount = total, subtotal = total - 30, vendor_amount = (total - 30) * 0.85, commission_amount = (total - 30) * 0.15,
        payment_method = "cash", created_at = ago(min), customer = Customer(full_name = who), address = Address(address_line = "2nd Cross, Gandhi Nagar"),
        order_items = items.mapIndexed { i, it -> OrderItem(id = "$n-$i", product_name = it.first, quantity = it.second.toDouble(), unit_price = 60.0, total_price = 60.0 * it.second) })

    private val orders = listOf(
        order("1042", "confirmed", 390.0, 3, "Ravi Kumar", "Chicken Biryani" to 2, "Gulab Jamun" to 1),
        order("1041", "preparing", 240.0, 18, "Lakshmi", "Masala Dosa" to 3),
        order("1040", "ready", 180.0, 34, "Imran", "Veg Meals" to 2),
        order("1039", "delivered", 520.0, 95, "Suresh", "Mutton Biryani" to 2))

    private val cats = listOf(Category(id = "c1", name = "Biryani", nameKn = "ಬಿರಿಯಾನಿ"), Category(id = "c2", name = "Tiffin", nameKn = "ತಿಂಡಿ"), Category(id = "c3", name = "Sweets"))
    private val products = listOf(
        Product(id = "p1", categoryId = "c1", name = "Chicken Biryani", nameKn = "ಚಿಕನ್ ಬಿರಿಯಾನಿ", price = 160.0, stockQty = 100),
        Product(id = "p2", categoryId = "c2", name = "Masala Dosa", nameKn = "ಮಸಾಲೆ ದೋಸೆ", price = 60.0, stockQty = 40),
        Product(id = "p3", categoryId = "c2", name = "Idli Vada", price = 45.0, stockQty = 0),
        Product(id = "p4", categoryId = "c3", name = "Gulab Jamun", price = 30.0, stockQty = 25, isActive = false))

    private fun home(state: DashboardUiState): @Composable () -> Unit = {
        Scaffold(topBar = { VendorTopBar(vendor, {}, onToggleOpen = {}) }, bottomBar = { VendorBottomBar(VendorNavTab.HOME, {}, 1) }) { p ->
            DashboardScreen(vendor, state, {}, {}, {}, {}, {}, modifier = Modifier.padding(p),
                websiteLive = false, onOpenWebsite = {}, onOpenPlans = {}, planName = "Free", deliveryMode = DeliveryMode.parse("""{"mode": "sndmart", "allowed": true}"""), onSetDeliveryMode = { _, _ -> })
        }
    }

    private fun tab(which: VendorNavTab, body: @Composable () -> Unit): @Composable () -> Unit = {
        Scaffold(topBar = { VendorTopBar(vendor, {}, onToggleOpen = {}) }, bottomBar = { VendorBottomBar(which, {}, 1) }) { p -> Box(Modifier.padding(p)) { body() } }
    }

    private val dash = DashboardUiState(ordersTodayCount = 12, deliveredOrdersTodayCount = 9, todayEarningsVendorAmount = BigDecimal("2840"), confirmedOrdersCount = 1,
        averageRating = 4.4, walletBalance = 5260.0, hasValidWalletBalance = true, recentOrders = orders, isStoreOpen = true, isOrderAlertsOn = true, hasLoadedOnce = true)

    @Test fun t01_home() = shot("01_home", content = home(dash))
    @Test fun t02_home_full() = shot("02_home_full", height = 1500, content = home(dash))
    @Test fun t03_orders() = shot("03_orders", content = tab(VendorNavTab.ORDERS) {
        OrdersScreen(OrdersUiState(orders = orders, canLoadMore = false), onFilterChange = {}, onSelectOrder = {}, onUpdateOrderStatus = { _, _, _, _ -> }, onRefresh = {}) })
    @Test fun t04_menu() = shot("04_menu", content = tab(VendorNavTab.MENU) {
        MenuScreen(MenuUiState(categories = cats, products = products, canLoadMore = false),
            onAddCategory = { _, _, _ -> }, onUpdateCategory = { _, _, _, _ -> }, onDeleteCategory = { _, _ -> },
            onAddProduct = { _, _, _, _, _, _, _, _, _, _, _, _, _ -> }, onUpdateProduct = { _, _, _ -> }, onQuickRestockItem = { _, _ -> }, onRestockAllZeroStock = {},
            onToggleProductActive = {}, onDeleteProduct = { _, _ -> }, onUploadCategoryImage = { _, _, _, _ -> }, onUploadProductImage = { _, _, _, _ -> }, onRefresh = {}) })
    @Test fun t05_money() = shot("05_money", content = tab(VendorNavTab.EARNINGS) {
        EarningsScreen(EarningsUiState(runningBalance = 5260.0, hasValidWalletBalance = true, availableToWithdraw = 5260.0, isBankDetailsLoaded = true, canLoadMoreTransactions = false,
            walletTransactions = listOf(WalletTransaction(id = "t1", type = "order_credit", amount = 306.0, description = "Order #1039", createdAt = ago(60)),
                WalletTransaction(id = "t2", type = "order_credit", amount = 212.0, description = "Order #1036", createdAt = ago(200)),
                WalletTransaction(id = "t3", type = "withdrawal", amount = 2000.0, description = "Withdrawal paid", createdAt = ago(2000)))),
            onRequestWithdrawal = { _, _ -> }, onSaveBankDetails = { _, _, _, _, _, _, _ -> }, onRefresh = {}) })
    @Test fun t06_reviews() = shot("06_reviews", content = tab(VendorNavTab.REVIEWS) {
        ReviewsScreen(ReviewsUiState(averageRating = 4.4, totalCount = 2, canLoadMore = false, reviews = listOf(
            Review(id = "r1", rating = 5.0, comment = "Biryani was hot and tasty.", rawCustomerName = "Ravi", createdAt = ago(300)),
            Review(id = "r2", rating = 4.0, comment = "ಚೆನ್ನಾಗಿತ್ತು", rawCustomerName = "Lakshmi", createdAt = ago(3000)))), onRefresh = {}) })
    @Test fun t07_login() = shot("07_login") { PhoneLoginScreen({ _, _ -> }, { _, _, _ -> }, {}) }
    @Test fun t08_profile() = shot("08_profile", height = 1500) {
        StoreProfileScreen(ProfileUiState(vendor = vendor), { _, _, _, _, _, _, _, _, _, _, _ -> }, { _, _, _, _ -> },
            onAddOperatingHour = { _, _, _, _, _, _ -> }, onUpdateOperatingHour = { _, _, _, _, _, _, _ -> }, onToggleOperatingHourActive = {}, onDeleteOperatingHour = { _, _ -> },
            onToggleSoundAlert = {}, onTestSoundAlert = {}, onLogout = {}, onBack = {}) }

    @Test fun t12_more() = shot("12_more", content = tab(VendorNavTab.MORE) {
        com.example.ui.more.MoreScreen(vendor, "Free, Growth, Pro: prices and what you get", {}, null, {}, "4.4 ★ from your customers", {}, 0, null, {}) })
    @Test fun t13_home_closed() = shot("13_home_closed") {
        Scaffold(topBar = { VendorTopBar(vendor, {}, isOpen = false, onToggleOpen = {}) }, bottomBar = { VendorBottomBar(VendorNavTab.HOME, {}, 0) }) { p ->
            DashboardScreen(vendor, dash.copy(isStoreOpen = false), {}, {}, {}, {}, {}, modifier = Modifier.padding(p))
        }
    }
    @Test fun t14_compare() = shot("14_plan_table", height = 1100) {
        androidx.compose.foundation.layout.Column(Modifier.padding(16.dp)) { com.example.ui.website.PlanCompare(WebsitePlan.parse(planJson)) }
    }
    @Test fun t15_compare_small() = shot("15_plan_table_small", height = 760, width = 320) {
        androidx.compose.foundation.layout.Column(Modifier.padding(16.dp)) { com.example.ui.website.PlanCompare(WebsitePlan.parse(planJson)) }
    }

    // ---- the Plans page, with the prices the live database has (2 Jan 2027) ----
    private val free = """["website","templates","ai_basic","products","orders","coupons","reviews","wishlist"]"""
    private val growth = """["website","templates","ai_basic","products","orders","coupons","reviews","wishlist","custom_domain","hide_badge","ai_advanced","ai_chatbot","push_offers","ai_photos","whatsapp_campaigns","flash_sale","bundle_offers","loyalty","referral","saved_carts","marketing_analytics","table_ordering"]"""
    private val pro = """["website","templates","ai_basic","products","orders","coupons","reviews","wishlist","custom_domain","hide_badge","ai_advanced","ai_chatbot","push_offers","ai_photos","whatsapp_campaigns","flash_sale","bundle_offers","loyalty","referral","saved_carts","marketing_analytics","gst_invoice","advanced_reports","staff_accounts","export_data","integrations","table_ordering"]"""
    private val ent = """["website","templates","ai_basic","products","orders","coupons","reviews","wishlist","custom_domain","hide_badge","ai_advanced","ai_chatbot","push_offers","ai_photos","whatsapp_campaigns","flash_sale","bundle_offers","loyalty","referral","saved_carts","marketing_analytics","gst_invoice","advanced_reports","staff_accounts","export_data","integrations","api_access","multi_branch","b2b_pricing","table_ordering"]"""
    private fun quotes(p: Int) = listOf(1, 3, 6, 12).joinToString(",", "[", "]") { """{"months":$it,"amount":${p * it},"regular":${p * it},"renew":${p * it},"offer_months":0,"autopay":true}""" }
    private val labels = """{"website":"Your own website and Sndmart subdomain","templates":"Designs, colours and fonts","ai_basic":"AI designer and writer (uses credits)","products":"Products, sizes and stock","orders":"Orders, delivery and pickup","table_ordering":"QR ordering at the tables, with a waiter app","coupons":"Coupons","reviews":"Customer reviews and ratings","wishlist":"Wishlist","custom_domain":"Your own domain","hide_badge":"Remove the \"Made on Sndmart\" badge","ai_advanced":"AI tools (product text, posts, tips)","ai_chatbot":"AI answers customers' questions","push_offers":"Offer notifications to customers","ai_photos":"AI photo background","whatsapp_campaigns":"WhatsApp offer campaign","flash_sale":"Flash sale","bundle_offers":"Buy X get Y offers","loyalty":"Loyalty points","referral":"Referral program","saved_carts":"Carts left behind","marketing_analytics":"Marketing report","gst_invoice":"GST bill","advanced_reports":"Profit-loss and detailed reports","staff_accounts":"Staff accounts and permissions","export_data":"Data export (Excel)","integrations":"Connect other apps","api_access":"API access","multi_branch":"Many branches in one account","b2b_pricing":"Wholesale and B2B rates"}"""
    private val planJson = """{"has_website":true,"features":{"plan_active":false,"free_access":false,"plan_ended":false,"commission_percent":5,"tier":"free","tier_name":"Free"},
        "on_sale":true,"price":499,"commission_percent":5,"months":[1,3,6,12],"wallet_available":5260,"orders_30d":64,"sales_30d":18500,"commission_would_be_30d":925,"payment_fee_percent":2.36,
        "autopay_available":true,"feature_labels":$labels,"payments":[],
        "tiers":[{"tier":"free","name":"Free","blurb":"Website, AI design, products and orders","features":$free,"price":0,"commission_percent":5,"welcome_credits":5,"on_sale":true,"current":true},
          {"tier":"growth","name":"Growth","blurb":"More AI, marketing and reports","features":$growth,"price":499,"commission_percent":2,"ai_credits":20,"on_sale":true,"current":false,"quotes":${quotes(499)}},
          {"tier":"pro","name":"Pro","blurb":"GST bills, detailed reports and staff accounts","features":$pro,"price":999,"commission_percent":0,"ai_credits":60,"on_sale":true,"current":false,"quotes":${quotes(999)}},
          {"tier":"enterprise","name":"Enterprise","blurb":"API, many branches and tools for big businesses","features":$ent,"price":null,"commission_percent":0,"on_sale":false,"current":false}]}"""

    /** [autopay] false is what the live server says today (2 Jan 2027). */
    private fun plans(autopay: Boolean = false): @Composable () -> Unit = {
        val store = Storefront.from(JSONObject("""{"id":"s1","slug":"sample","url":"https://sample.sndmart.in","status":"live"}"""))!!
        WebsitePlanTab(store, WebsitePlan.parse(planJson.replace("\"autopay_available\":true", "\"autopay_available\":$autopay")), null, WebsitePlanActions({}, { _, _, _ -> }, { _, _, _ -> }), { _, _ -> })
    }

    @Test fun t09_plans() = shot("09_plans", content = plans())
    @Test fun t10_plans_full() = shot("10_plans_full", height = 3200, content = plans())
    @Test fun t16_plans_autopay() = shot("16_plans_autopay_on", height = 2000, content = plans(true))
    @Test fun t11_plans_small() = shot("11_plans_small_phone", height = 640, width = 320, content = plans())
}
