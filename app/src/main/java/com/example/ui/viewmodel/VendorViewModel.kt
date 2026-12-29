package com.example.ui.viewmodel

import android.app.Application
import android.os.Build
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.example.BuildConfig
import com.example.data.local.SessionManager
import com.example.data.local.LiveCache
import com.example.data.model.*
import com.example.data.network.SupabaseClient
import com.example.data.network.Page
import com.example.data.network.PageCursor
import com.example.data.repository.Resource
import com.example.data.repository.VendorRepository
import com.example.util.AppUpdateState
import com.example.service.OrderAlarmService
import com.example.util.DeviceSession
import com.example.util.OrderAlertTracker
import com.example.util.PulseWatch
import com.example.util.VendorPulse
import com.example.util.evaluateUpdateState
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.firebase.messaging.FirebaseMessaging
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.*
import java.math.BigDecimal
import java.math.RoundingMode
import com.example.util.CurrencyFormatter
import com.example.util.IstDateUtils

sealed interface AuthUiState {
    data object Loading : AuthUiState
    data object Unauthenticated : AuthUiState
    data class Authenticated(val vendor: Vendor) : AuthUiState
    data class PendingApproval(val vendor: Vendor) : AuthUiState
    data class Rejected(val vendor: Vendor, val reason: String?) : AuthUiState
    data class Deactivated(val vendor: Vendor) : AuthUiState
    /** A staff member of a shop (not its owner): only the staff screens. */
    data class Staff(val me: com.example.data.model.StaffMe) : AuthUiState
    /** Signed in, but this number has no shop yet: register one, or join a shop with a staff code. */
    data class NoShop(val phone: String? = null, val otherLogin: String? = null) : AuthUiState
    /** Filling in the application of a new shop, or correcting one that was sent back. */
    data object Registering : AuthUiState
}

/** Everything around the registration form; the answers themselves are in [VendorViewModel.registrationForm]. */
data class RegistrationUiState(
    val cities: List<City> = emptyList(),
    val storeCategories: List<StoreCategoryOption> = emptyList(),
    val loadingCities: Boolean = false,
    val loadingCategories: Boolean = false,
    /** draft, or rejected / pending when the owner corrects an application that was sent. */
    val status: String = "draft",
    val reason: String? = null,
    val phone: String? = null,
    /** The owner came back to a form that already had answers. */
    val resumed: Boolean = false,
    /** "", saving, saved, failed */
    val save: String = "",
    val uploadingLicense: Boolean = false,
    val uploadingAadhaar: Boolean = false,
    val licenseError: String? = null,
    val aadhaarError: String? = null,
    val submitting: Boolean = false,
    val error: String? = null
)

data class DashboardUiState(
    val ordersTodayCount: Int = 0,
    val deliveredOrdersTodayCount: Int = 0,
    val earningsTodaySum: Double = 0.0,
    val todayEarningsVendorAmount: BigDecimal? = null,
    val foodSalesTodayDelivered: Double = 0.0,
    val commissionPercent: Double = 25.0,
    val confirmedOrdersCount: Int = 0, // Orders accepted by City Admin waiting for vendor preparation
    val pendingOrdersCount: Int = 0, // Kept at 0: vendors never see pending orders
    val averageRating: Double = 0.0,
    val walletBalance: Double = 0.0,
    val hasValidWalletBalance: Boolean = false,
    val isWalletBalanceError: Boolean = false,
    val walletErrorMessage: String? = null,
    val recentOrders: List<Order> = emptyList(),
    val isStoreOpen: Boolean = true,
    val hasNotificationPermission: Boolean = true,
    val isOrderAlertsOn: Boolean = false,
    val orderAlertsOffReason: String? = null,
    val isSendingTestAlert: Boolean = false,
    val showBatteryOptimizationWarning: Boolean = false,
    val showAutostartTipDialog: Boolean = false,
    val isLoading: Boolean = false,
    val hasLoadedOnce: Boolean = false,
    val errorMessage: String? = null
)

data class MenuUiState(
    val categories: List<Category> = emptyList(),
    val products: List<Product> = emptyList(),
    val selectedCategoryId: String? = null,
    val searchQuery: String = "",
    /** Where the next page starts. The list can hold older items too, when a search or a filter found them. */
    val next: PageCursor? = null,
    val isFinding: Boolean = false,
    val canLoadMore: Boolean = true,
    val isLoadingMore: Boolean = false,
    val isLoading: Boolean = false,
    val isSubmitting: Boolean = false,
    val errorMessage: String? = null,
    val successMessage: String? = null
) {
    /** The items without a gap, for the list without a filter. */
    val inOrder: List<Product> get() = if (!canLoadMore || next == null) products else products.filterNot { next.isBefore(it.createdAt, it.id) }
}

data class OrdersUiState(
    val orders: List<Order> = emptyList(),
    val activeFilter: String = "ALL", // ALL, PENDING, CONFIRMED, PREPARING, READY, DELIVERED, CANCELLED
    val selectedOrder: Order? = null,
    val selectedOrderHistory: List<OrderStatusHistory> = emptyList(),
    val isLoadingHistory: Boolean = false,
    val searchQuery: String = "",
    val page: Int = 0,
    /** Where the next page starts. The list can hold older orders too, when a search or a filter found them. */
    val next: PageCursor? = null,
    val isFinding: Boolean = false,
    val canLoadMore: Boolean = true,
    val isLoadingMore: Boolean = false,
    val isLoading: Boolean = false,
    val isUpdating: Boolean = false,
    val errorMessage: String? = null,
    val successMessage: String? = null
) {
    /** The orders without a gap, for the list without a filter. */
    val inOrder: List<Order> get() = if (!canLoadMore || next == null) orders else orders.filterNot { next.isBefore(it.created_at, it.id) }

    /** The newest orders came again: they replace what is here for the same time, the older ones stay on the screen. */
    fun refreshed(fresh: Page<Order>): OrdersUiState {
        val older = if (fresh.more) orders.filter { o -> fresh.next?.isBefore(o.created_at, o.id) == true && fresh.rows.none { it.id == o.id } } else emptyList()
        // more new orders than one answer holds: the list goes on right behind the new ones, or some would be missing in between
        val joins = inOrder.firstOrNull().let { top -> top != null && fresh.next?.isBefore(top.created_at, top.id) == false }
        val end = if (fresh.more && joins) PageCursor.older(fresh.next, next) else fresh.next
        return copy(orders = fresh.rows + older, next = end, canLoadMore = fresh.more && (canLoadMore || !joins || end == fresh.next),
            selectedOrder = selectedOrder?.let { sel -> fresh.rows.firstOrNull { it.id == sel.id } ?: sel })
    }

    /** More orders came in: the next page, or what a search found. */
    fun with(more: List<Order>): List<Order> = (orders + more.filter { m -> orders.none { it.id == m.id } }).sortedWith(compareByDescending<Order> { it.created_at.orEmpty() }.thenByDescending { it.id })
}

data class EarningsUiState(
    val walletTransactions: List<WalletTransaction> = emptyList(),
    val payouts: List<Payout> = emptyList(),
    val withdrawals: List<Withdrawal> = emptyList(),
    val runningBalance: Double = 0.0,
    val hasValidWalletBalance: Boolean = false,
    val isWalletBalanceError: Boolean = false,
    val walletErrorMessage: String? = null,
    val inProgressWithdrawalsSum: Double = 0.0,
    val availableToWithdraw: Double = 0.0,
    val withdrawalRules: WithdrawalRules? = null,
    val commissionPercent: Double = 25.0,
    val activeWithdrawalInProgress: Withdrawal? = null,
    val bankDetails: VendorBankDetails? = null,
    val isBankDetailsLoaded: Boolean = false,
    val isSavingBankDetails: Boolean = false,
    val page: Int = 0,
    val canLoadMoreTransactions: Boolean = true,
    val isLoadingMoreTransactions: Boolean = false,
    val isLoading: Boolean = false,
    val isSubmittingWithdrawal: Boolean = false,
    val errorMessage: String? = null,
    val successMessage: String? = null
)

data class ReviewsUiState(
    val reviews: List<Review> = emptyList(),
    val averageRating: Double = 0.0,
    val totalCount: Int = 0,
    val page: Int = 0,
    val canLoadMore: Boolean = true,
    val isLoadingMore: Boolean = false,
    val isLoading: Boolean = false,
    val errorMessage: String? = null
)

data class ProfileUiState(
    val vendor: Vendor? = null,
    val operatingHours: List<OperatingHour> = emptyList(),
    val fcmToken: String = "",
    val isFcmRegistered: Boolean = false,
    val isSoundAlertEnabled: Boolean = true,
    val isLoading: Boolean = false,
    val isSaving: Boolean = false,
    val errorMessage: String? = null,
    val successMessage: String? = null
)

data class BlockingUpdateState(
    val isBlocked: Boolean = false,
    val updateMessage: String? = null,
    val minimumSupportedVersion: String? = null,
    val currentAppVersion: String = BuildConfig.VERSION_NAME,
    val updateUrl: String? = null
)

data class OptionalUpdateState(
    val isAvailable: Boolean = false,
    val updateMessage: String? = null,
    val latestVersion: String = "",
    val currentVersion: String = BuildConfig.VERSION_NAME,
    val updateUrl: String? = null,
    val latestVersionCode: Int? = null
)

data class MaintenanceBannerState(
    val isEnabled: Boolean = false,
    val message: String? = null,
    val isDismissedForSession: Boolean = false
)

/** Same text the server returns when a withdrawal is requested without a payout account. */
const val NO_PAYOUT_ACCOUNT_MESSAGE = "Add your bank account or UPI ID before requesting a withdrawal"

private const val PULSE_MS = 20_000L

class VendorViewModel(application: Application) : AndroidViewModel(application) {

    val sessionManager = SessionManager(application.applicationContext)
    private val supabaseClient = SupabaseClient(sessionManager)
    val repository = VendorRepository(supabaseClient, sessionManager)

    private val _blockingUpdateState = MutableStateFlow(BlockingUpdateState())
    val blockingUpdateState: StateFlow<BlockingUpdateState> = _blockingUpdateState.asStateFlow()

    private val _optionalUpdateState = MutableStateFlow<OptionalUpdateState?>(null)
    val optionalUpdateState: StateFlow<OptionalUpdateState?> = _optionalUpdateState.asStateFlow()

    private val _maintenanceBannerState = MutableStateFlow(MaintenanceBannerState())
    val maintenanceBannerState: StateFlow<MaintenanceBannerState> = _maintenanceBannerState.asStateFlow()

    fun dismissMaintenanceBanner() {
        _maintenanceBannerState.update { it.copy(isDismissedForSession = true) }
    }

    private val _authUiState = MutableStateFlow<AuthUiState>(AuthUiState.Loading)
    val authUiState: StateFlow<AuthUiState> = _authUiState.asStateFlow()
    val authState: StateFlow<AuthUiState> get() = _authUiState.asStateFlow()

    private val _dashboardState = MutableStateFlow(DashboardUiState())
    val dashboardState: StateFlow<DashboardUiState> = _dashboardState.asStateFlow()

    private val _menuState = MutableStateFlow(MenuUiState())
    val menuState: StateFlow<MenuUiState> = _menuState.asStateFlow()

    private val _ordersState = MutableStateFlow(OrdersUiState())
    val ordersState: StateFlow<OrdersUiState> = _ordersState.asStateFlow()

    private val _earningsState = MutableStateFlow(EarningsUiState())
    val earningsState: StateFlow<EarningsUiState> = _earningsState.asStateFlow()

    private val _reviewsState = MutableStateFlow(ReviewsUiState())
    val reviewsState: StateFlow<ReviewsUiState> = _reviewsState.asStateFlow()

    private val _profileState = MutableStateFlow(ProfileUiState(isSoundAlertEnabled = sessionManager.isSoundAlertEnabled))
    val profileState: StateFlow<ProfileUiState> = _profileState.asStateFlow()

    private val _registrationState = MutableStateFlow(RegistrationUiState())
    val registrationState: StateFlow<RegistrationUiState> = _registrationState.asStateFlow()

    private val _inAppOrderAlert = MutableStateFlow<String?>(null)
    val orderAlertNotification: StateFlow<String?> = _inAppOrderAlert.asStateFlow()

    private val _targetNavigation = MutableStateFlow<String?>(null)
    val targetNavigation: StateFlow<String?> = _targetNavigation.asStateFlow()

    private val _sessionExpiredNotice = MutableStateFlow<String?>(sessionManager.sessionExpiredMessage)
    val sessionExpiredNotice: StateFlow<String?> = _sessionExpiredNotice.asStateFlow()

    // Which screens and words this vendor gets: a hotel, or a shop of a given category template
    private val _vendorLabels = MutableStateFlow(com.example.ui.VendorLabels())
    val vendorLabels: StateFlow<com.example.ui.VendorLabels> = _vendorLabels.asStateFlow()

    private fun updateVendorLabels(vendor: Vendor) {
        if ((vendor.vendorType ?: "hotel").lowercase() == "hotel") {
            _vendorLabels.value = com.example.ui.VendorLabels()
            return
        }
        val catId = vendor.storeCategoryId ?: vendor.requestedStoreCategoryId
        // what we remembered, shown at once (a shop with no category yet gets the standard product screens)
        _vendorLabels.value = if (catId != null && catId == sessionManager.cachedShopCategoryId)
            com.example.ui.VendorLabels.forShop(sessionManager.cachedShopCategoryTemplate, sessionManager.cachedShopCategoryName, sessionManager.cachedShopCategoryKey)
        else com.example.ui.VendorLabels.forShop(null, null)
        if (catId != null) {
            viewModelScope.launch {
                val info = repository.getShopCategoryInfo(catId) ?: return@launch
                _vendorLabels.value = com.example.ui.VendorLabels.forShop(info.template, info.name, info.key)
            }
        }
    }

    private var livePollingJob: Job? = null
    private var isAppInForeground = false

    /** A quote push tapped while the app is already open: show the Price requests screen. */
    private val _openQuotesRequest = MutableStateFlow(0)
    val openQuotesRequest: StateFlow<Int> = _openQuotesRequest.asStateFlow()
    fun requestOpenQuotes() { _openQuotesRequest.value += 1 }

    // a call from a table opens the Tables screen (of the owner or of the staff member)
    private val _openTablesRequest = MutableStateFlow(0)
    val openTablesRequest: StateFlow<Int> = _openTablesRequest.asStateFlow()
    fun requestOpenTables() { _openTablesRequest.value += 1 }

    fun navigateToOrders(orderId: String? = null) {
        setOrdersFilter("CONFIRMED")
        _targetNavigation.value = orderId ?: "orders"
        if (!orderId.isNullOrBlank()) {
            val target = _ordersState.value.orders.firstOrNull { it.id == orderId }
            if (target != null) {
                selectOrder(target)
            }
        }
    }

    fun clearTargetNavigation() {
        _targetNavigation.value = null
    }

    init {
        viewModelScope.launch {
            sessionManager.sessionExpiredFlow.collect { reason ->
                handleSessionExpired(reason)
            }
        }
        viewModelScope.launch {
            com.example.util.OrderEventBus.incomingOrderEvents.collect { _ ->
                val vId = currentVendorId()
                if (vId != null) {
                    repository.invalidateLiveData()
                    loadOrders(vId)
                    loadDashboard(vId)
                }
            }
        }
        runStartupChecks()
        checkSession()

        // Low-frequency periodic version check (every 30 minutes)
        viewModelScope.launch {
            while (isActive) {
                delay(30 * 60 * 1000L)
                checkAppVersion(bypassThrottle = false)
            }
        }
    }

    fun runStartupChecks() {
        checkAppVersion(bypassThrottle = true)
        checkMaintenanceMode()
    }

    fun checkAppVersion(bypassThrottle: Boolean = false) {
        val now = System.currentTimeMillis()
        val lastCheck = sessionManager.lastVersionCheckTimestamp
        if (!bypassThrottle && (now - lastCheck < 15 * 60 * 1000L)) {
            if (BuildConfig.DEBUG) {
                android.util.Log.d("VendorViewModel", "Throttling version check (last check was ${(now - lastCheck) / 1000}s ago)")
            }
            return
        }

        viewModelScope.launch {
            try {
                val currentCode = BuildConfig.VERSION_CODE
                val currentName = BuildConfig.VERSION_NAME
                val lastDismissedCode = sessionManager.lastDismissedOptionalVersionCode.takeIf { it >= 0 }
                val lastDismissedName = sessionManager.lastDismissedOptionalVersionName
                val cachedForce = sessionManager.cachedForceUpdateInfo

                when (val versionRes = repository.getAppVersionInfo("vendor_app")) {
                    is Resource.Success -> {
                        sessionManager.lastVersionCheckTimestamp = System.currentTimeMillis()
                        val info = versionRes.data
                        val updateState = evaluateUpdateState(
                            currentCode = currentCode,
                            currentName = currentName,
                            info = info,
                            lastDismissedCode = lastDismissedCode,
                            lastDismissedName = lastDismissedName,
                            cachedForceInfo = cachedForce
                        )

                        when (updateState) {
                            is AppUpdateState.ForceUpdate -> {
                                if (info != null) {
                                    sessionManager.cachedForceUpdateInfo = info
                                }
                                _blockingUpdateState.value = BlockingUpdateState(
                                    isBlocked = true,
                                    updateMessage = updateState.message,
                                    minimumSupportedVersion = updateState.requiredVersion,
                                    currentAppVersion = updateState.currentVersion,
                                    updateUrl = updateState.updateUrl
                                )
                                _optionalUpdateState.value = null
                            }
                            is AppUpdateState.OptionalUpdate -> {
                                sessionManager.clearCachedForceUpdate()
                                _blockingUpdateState.value = BlockingUpdateState(isBlocked = false)
                                _optionalUpdateState.value = OptionalUpdateState(
                                    isAvailable = true,
                                    updateMessage = updateState.message,
                                    latestVersion = updateState.latestVersion,
                                    currentVersion = updateState.currentVersion,
                                    updateUrl = updateState.updateUrl,
                                    latestVersionCode = updateState.latestVersionCode
                                )
                            }
                            is AppUpdateState.UpToDate -> {
                                sessionManager.clearCachedForceUpdate()
                                _blockingUpdateState.value = BlockingUpdateState(isBlocked = false)
                                _optionalUpdateState.value = null
                            }
                        }
                    }
                    is Resource.Error -> {
                        if (BuildConfig.DEBUG) {
                            android.util.Log.w("VendorViewModel", "Version check error: ${versionRes.message}")
                        }
                        // Fail-open policy: do not block unless a previous FORCE result remains unsatisfied
                        val fallbackState = evaluateUpdateState(
                            currentCode = currentCode,
                            currentName = currentName,
                            info = null,
                            lastDismissedCode = lastDismissedCode,
                            lastDismissedName = lastDismissedName,
                            cachedForceInfo = cachedForce
                        )

                        if (fallbackState is AppUpdateState.ForceUpdate) {
                            _blockingUpdateState.value = BlockingUpdateState(
                                isBlocked = true,
                                updateMessage = fallbackState.message,
                                minimumSupportedVersion = fallbackState.requiredVersion,
                                currentAppVersion = fallbackState.currentVersion,
                                updateUrl = fallbackState.updateUrl
                            )
                        } else {
                            _blockingUpdateState.value = BlockingUpdateState(isBlocked = false)
                        }
                    }
                    Resource.Loading -> {}
                }
            } catch (e: Exception) {
                if (BuildConfig.DEBUG) {
                    android.util.Log.w("VendorViewModel", "Exception checking app version: ${e.message}")
                }
            }
        }
    }

    fun dismissOptionalUpdate(latestCode: Int?, latestName: String?) {
        sessionManager.setOptionalUpdateDismissed(latestCode, latestName)
        _optionalUpdateState.value = null
    }

    fun checkMaintenanceMode() {
        viewModelScope.launch {
            try {
                // 2. Platform Maintenance Mode Check (Key: maintenance_mode)
                when (val settingsRes = repository.getMaintenanceModeSetting()) {
                    is Resource.Success -> {
                        val setting = settingsRes.data
                        if (setting?.isMaintenanceEnabled == true) {
                            val msg = setting.maintenanceMessage?.ifBlank { null }
                                ?: "Sndmart is temporarily paused for maintenance — new customer orders are not coming in right now."
                            _maintenanceBannerState.update {
                                it.copy(
                                    isEnabled = true,
                                    message = msg
                                )
                            }
                        } else {
                            _maintenanceBannerState.update {
                                it.copy(isEnabled = false)
                            }
                        }
                    }
                    is Resource.Error -> {
                        if (BuildConfig.DEBUG) {
                            android.util.Log.w("VendorViewModel", "Maintenance check notice: ${settingsRes.message}")
                        }
                    }
                    Resource.Loading -> {}
                }
            } catch (e: Exception) {
                if (BuildConfig.DEBUG) {
                    android.util.Log.w("VendorViewModel", "Maintenance mode error: ${e.message}")
                }
            }
        }
    }

    suspend fun customPhotoUrl(path: String): String? = repository.getCustomPhotoUrl(path)

    fun clearSessionExpiredNotice() {
        sessionManager.sessionExpiredMessage = null
        _sessionExpiredNotice.value = null
    }

    fun handleSessionExpired(reason: String = "Your session expired, please log in again") {
        // A 401 can come from a bad network moment, not only from a really ended session. Before logging out for the
        // generic reason, ask the server once (shared, locked refresh). Only a real refusal logs the vendor out.
        if (reason == "Your session expired, please log in again" && sessionManager.hasValidRefreshToken) {
            viewModelScope.launch {
                val r = repository.validateOrRefreshSession()
                if (r is Resource.Error && r.code == 401) endSessionNow(reason)
            }
            return
        }
        endSessionNow(reason)
    }

    private fun endSessionNow(reason: String) {
        stopAutoPolling()
        repository.logout()
        resetVendorData()
        sessionManager.sessionExpiredMessage = reason
        _sessionExpiredNotice.value = reason
        _authUiState.value = AuthUiState.Unauthenticated
    }

    /** Clears all vendor-specific screen data so a different account never sees stale data. */
    /** Paint the last known orders and numbers at once; the fresh ones replace them a moment later. No alarms from this. */
    private fun restoreFromCache(vendorId: String) {
        if (_ordersState.value.orders.isEmpty()) {
            LiveCache.loadOrders(vendorId)?.takeIf { it.isNotEmpty() }?.let { cached ->
                _ordersState.update { it.copy(orders = cached, isLoading = false) }
            }
        }
        if (!_dashboardState.value.hasLoadedOnce) {
            LiveCache.loadDashboard(vendorId)?.let { d ->
                _dashboardState.update {
                    it.copy(
                        hasLoadedOnce = true,
                        ordersTodayCount = d.ordersTodayCount, deliveredOrdersTodayCount = d.deliveredOrdersTodayCount,
                        earningsTodaySum = d.earningsTodaySum, todayEarningsVendorAmount = d.todayEarningsVendorAmount?.let { s -> BigDecimal(s) },
                        foodSalesTodayDelivered = d.foodSalesTodayDelivered, confirmedOrdersCount = d.confirmedOrdersCount,
                        averageRating = d.averageRating, walletBalance = d.walletBalance, hasValidWalletBalance = d.hasValidWalletBalance,
                        recentOrders = d.recentOrders, isLoading = false
                    )
                }
            }
        }
    }

    private fun resetVendorData() {
        LiveCache.clear()
        OrderAlertTracker.clear()
        _inAppOrderAlert.value = null
        _dashboardState.value = DashboardUiState()
        _menuState.value = MenuUiState()
        _ordersState.value = OrdersUiState()
        _earningsState.value = EarningsUiState()
        _reviewsState.value = ReviewsUiState()
        _orderDashboards.value = null
        pulse.forget()
        _profileState.value = ProfileUiState(isSoundAlertEnabled = sessionManager.isSoundAlertEnabled)
    }

    /** Called from Activity.onStart: live order polling runs only while the app is visible. */
    fun onAppStarted() {
        isAppInForeground = true
        val vendor = (_authUiState.value as? AuthUiState.Authenticated)?.vendor ?: return
        startAutoPolling(vendor.id)
    }

    /** Called from Activity.onStop: background order alerts are delivered by FCM instead. */
    fun onAppStopped() {
        isAppInForeground = false
        if (_authUiState.value == AuthUiState.Registering) viewModelScope.launch { saveRegistrationNow() }
        stopAutoPolling()
    }

    fun onAppForegrounded() {
        runStartupChecks()
        if (!sessionManager.isLoggedIn) {
            // Session ended while the app was in the background (e.g. logged in on another phone).
            if (_authUiState.value !is AuthUiState.Unauthenticated && _authUiState.value !is AuthUiState.Loading) {
                handleSessionExpired(sessionManager.sessionExpiredMessage ?: DeviceSession.OTHER_DEVICE_MESSAGE)
            }
            return
        }

        when (val state = _authUiState.value) {
            is AuthUiState.Authenticated -> {
                syncDeviceRegistration(state.vendor, takeOver = false)
                viewModelScope.launch {
                    if (sessionManager.isTokenExpiredOrExpiringSoon()) {
                        val refreshRes = repository.validateOrRefreshSession()
                        if (refreshRes is Resource.Error && refreshRes.code == 401) {
                            handleSessionExpired("Your session expired, please log in again")
                            return@launch
                        }
                    }
                    refreshActiveVendorProfile()
                    refreshAll()
                }
            }
            // Re-check approval status when a pending/rejected/deactivated vendor returns to the app.
            is AuthUiState.PendingApproval, is AuthUiState.Rejected, is AuthUiState.Deactivated, is AuthUiState.Staff -> checkSession()
            // the number is only missing when the welcome screen opened without internet; otherwise keep it (a staff code may be half typed)
            is AuthUiState.NoShop -> if (state.phone == null) checkSession()
            // coming back from the photo picker or another app: the form stays as it is
            AuthUiState.Registering -> {}
            // Initial session check is still running (or user is logged out): nothing to do.
            AuthUiState.Loading, AuthUiState.Unauthenticated -> {}
        }
    }

    fun checkSession() {
        viewModelScope.launch {
            if (!sessionManager.isLoggedIn) {
                _authUiState.value = AuthUiState.Unauthenticated
                return@launch
            }

            // Fast start: a vendor who was approved last time goes straight to the dashboard from the saved profile.
            // The session and the profile are checked quietly right after (status changes still apply at once).
            val saved = sessionManager.cachedVendor
            if (saved != null && saved.isActive && saved.approvalStatus.equals("approved", ignoreCase = true) && !sessionManager.accessToken.isNullOrBlank()) {
                processVendorStatus(saved)
                if (sessionManager.isTokenExpiredOrExpiringSoon()) {
                    val r = repository.validateOrRefreshSession()
                    if (r is Resource.Error && r.code == 401) { handleSessionExpired("Your session expired, please log in again"); return@launch }
                }
                when (val fresh = repository.fetchVendorProfile()) {
                    is Resource.Success -> processVendorStatus(fresh.data, loadData = false)
                    is Resource.Error -> if (fresh.code == 401) handleSessionExpired("Your session expired, please log in again")
                    Resource.Loading -> {}
                }
                return@launch
            }

            _authUiState.value = AuthUiState.Loading

            // Proactively refresh session if access token is expired or close to expiration
            if (sessionManager.isTokenExpiredOrExpiringSoon() || sessionManager.accessToken.isNullOrBlank()) {
                when (val refreshRes = repository.validateOrRefreshSession()) {
                    is Resource.Error -> {
                        if (refreshRes.code == 401) {
                            handleSessionExpired("Your session expired, please log in again")
                            return@launch
                        }
                    }
                    is Resource.Success -> {}
                    Resource.Loading -> {}
                }
            }

            when (val result = repository.fetchVendorProfile()) {
                is Resource.Success -> {
                    processVendorStatus(result.data)
                }
                is Resource.Error -> {
                    if (isNoVendor(result.message)) { routeNotOwner(); return@launch }
                    if (result.code == 401) {
                        // Attempt one refresh attempt before failing
                        val refreshRes = repository.validateOrRefreshSession()
                        if (refreshRes is Resource.Success) {
                            val retryProfile = repository.fetchVendorProfile()
                            if (retryProfile is Resource.Success) {
                                processVendorStatus(retryProfile.data)
                                return@launch
                            }
                        }
                        handleSessionExpired("Your session expired, please log in again")
                        return@launch
                    }
                    val cached = sessionManager.cachedVendor
                    if (cached != null) {
                        processVendorStatus(cached)
                    } else {
                        _authUiState.value = AuthUiState.Unauthenticated
                    }
                }
                Resource.Loading -> {}
            }
        }
    }

    fun refreshStatus() = checkSession()

    /**
     * Routes the vendor to the right screen. With [loadData] (login / app start) it also loads
     * every tab and registers this phone for order alerts; profile refreshes pass false.
     */
    private fun processVendorStatus(vendor: Vendor, loadData: Boolean = true, takeOverDevice: Boolean = false) {
        // an application that was sent back is switched off too; its owner corrects it, "deactivated" would be a dead end
        if (!vendor.isActive && !vendor.approvalStatus.equals("rejected", ignoreCase = true)) {
            stopAutoPolling()
            _authUiState.value = AuthUiState.Deactivated(vendor)
            return
        }

        when (vendor.approvalStatus.lowercase(Locale.ROOT)) {
            "approved" -> {
                updateVendorLabels(vendor)
                _authUiState.value = AuthUiState.Authenticated(vendor)
                _profileState.update { it.copy(vendor = vendor) }
                _dashboardState.update { it.copy(isStoreOpen = vendor.isOpen) }
                if (loadData) {
                    restoreFromCache(vendor.id)
                    refreshAll()
                    syncDeviceRegistration(vendor, takeOver = takeOverDevice)
                }
                if (isAppInForeground && livePollingJob?.isActive != true) {
                    startAutoPolling(vendor.id)
                }
            }
            "rejected" -> {
                stopAutoPolling()
                _authUiState.value = AuthUiState.Rejected(vendor, vendor.rejectionReason)
            }
            else -> { // 'pending' or others
                stopAutoPolling()
                _authUiState.value = AuthUiState.PendingApproval(vendor)
            }
        }
    }

    fun login(email: String, pass: String, onResult: (Boolean, String?) -> Unit) {
        viewModelScope.launch {
            // the login screen shows its own progress; replacing it here would lose the number and the error message
            when (val result = repository.login(email, pass)) {
                is Resource.Success -> {
                    // A fresh login makes this phone the account's only active device.
                    processVendorStatus(result.data, takeOverDevice = true)
                    onResult(true, null)
                }
                is Resource.Error -> {
                    // signed in, but not a shop owner: a staff member, or someone who can join with a staff code
                    if (isNoVendor(result.message) && sessionManager.isLoggedIn) {
                        routeNotOwner()
                        onResult(true, null)
                    } else {
                        _authUiState.value = AuthUiState.Unauthenticated
                        onResult(false, result.message)
                    }
                }
                Resource.Loading -> {}
            }
        }
    }

    /** Login or registration, step 1: a 6-digit code to the number. The result is a message in plain words, or null when it was sent. */
    fun sendLoginCode(phone: String, onResult: (String?) -> Unit) {
        viewModelScope.launch { onResult((repository.sendLoginCode(phone) as? Resource.Error)?.message) }
    }

    /** Step 2: the code is right, so the shop, the staff screens, the saved application or the welcome screen opens. */
    fun loginWithCode(phone: String, code: String, onResult: (String?) -> Unit) {
        viewModelScope.launch {
            when (val r = repository.loginWithCode(phone, code)) {
                is Resource.Success -> { processVendorStatus(r.data, takeOverDevice = true); onResult(null) }
                is Resource.Error -> {
                    if (sessionManager.isLoggedIn && isNoVendor(r.message)) { routeNotOwner(); onResult(null) }
                    // the code was right, only the shop could not be loaded: the code cannot be used twice, so try again without it
                    else if (sessionManager.isLoggedIn) { checkSession(); onResult(null) }
                    else onResult(r.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    private fun isNoVendor(message: String?) = message?.startsWith("No vendor record found") == true

    /** Not a shop owner: staff of a shop, an application that is not finished, or no shop yet. */
    private suspend fun routeNotOwner() {
        stopAutoPolling()
        val r = repository.websiteRpc("staff_me") { com.example.data.model.StaffMe.from(it) }
        val me = r.getOrNull()
        if (me != null) {
            _authUiState.value = AuthUiState.Staff(me)
            if (me.canTables) registerStaffPhone()
            return
        }
        val info = repository.registrationGet(start = false).getOrNull()
        if (info != null && info.status == "draft") openRegistration(info)
        else _authUiState.value = AuthUiState.NoShop(info?.phone, info?.otherLogin)
    }

    /** This phone rings when a guest needs something. */
    private suspend fun registerStaffPhone() {
        val token = kotlinx.coroutines.suspendCancellableCoroutine<String?> { c ->
            try { FirebaseMessaging.getInstance().token.addOnCompleteListener { t -> if (c.isActive) c.resume(if (t.isSuccessful) t.result else null, null) } }
            catch (_: Throwable) { if (c.isActive) c.resume(null, null) }
        }
        if (token.isNullOrBlank()) return
        sessionManager.fcmToken = token
        repository.websiteRpc("staff_register_device", mapOf("p_token" to token)) { it }
    }

    /** Signed in with an account that exists: joins the shop with the code. */
    fun staffAccept(code: String, onResult: (String?) -> Unit) {
        viewModelScope.launch {
            val r = repository.websiteRpc("staff_accept", mapOf("p_code" to code)) { it }
            val raw = r.getOrNull()
            val problem = r.exceptionOrNull()?.message ?: raw?.let { runCatching { org.json.JSONObject(it).optString("error").takeIf { e -> e.isNotBlank() } }.getOrNull() }
            if (problem != null) { onResult(problem); return@launch }
            routeNotOwner(); onResult(null)
        }
    }

    /** Forgot password, step 1: WhatsApp OTP to the vendor's number. */
    fun requestPasswordResetOtp(phone: String, onResult: (Boolean, String?) -> Unit) {
        viewModelScope.launch {
            when (val r = repository.requestPasswordResetOtp(phone)) {
                is Resource.Success -> onResult(true, null)
                is Resource.Error -> onResult(false, r.message)
                Resource.Loading -> {}
            }
        }
    }

    /** Forgot password, step 2: OTP + new password; on success the vendor is signed in. */
    fun resetPassword(phone: String, otp: String, newPassword: String, onResult: (Boolean, String?) -> Unit) {
        viewModelScope.launch {
            when (val r = repository.resetPasswordWithOtp(phone, otp, newPassword)) {
                is Resource.Success -> {
                    processVendorStatus(r.data, takeOverDevice = true)
                    onResult(true, null)
                }
                is Resource.Error -> onResult(false, r.message)
                Resource.Loading -> {}
            }
        }
    }

    fun logout() {
        val currentVendor = (_authUiState.value as? AuthUiState.Authenticated)?.vendor
            ?: sessionManager.cachedVendor
        val wasStaff = _authUiState.value is AuthUiState.Staff
        val wasRegistering = _authUiState.value == AuthUiState.Registering
        stopAutoPolling()
        OrderAlarmService.stopAlarm(getApplication())
        _authUiState.value = AuthUiState.Loading
        viewModelScope.launch {
            // Deactivate this phone's push token while the session is still valid,
            // otherwise the logged-out phone keeps receiving the vendor's order alarms.
            if (currentVendor != null && currentVendor.id.isNotEmpty()) {
                withTimeoutOrNull(8_000L) { repository.deactivateFcmToken(currentVendor.id) }
            }
            // the same for staff: the empty token takes this phone out, and the duty ends
            if (wasStaff) withTimeoutOrNull(8_000L) { repository.websiteRpc("staff_register_device", mapOf("p_token" to "")) { it } }
            if (wasRegistering) withTimeoutOrNull(8_000L) { saveRegistrationNow() }
            repository.logout()
            resetVendorData()
            _authUiState.value = AuthUiState.Unauthenticated
        }
    }

    fun refreshActiveVendorProfile() {
        viewModelScope.launch {
            when (val result = repository.fetchVendorProfile()) {
                is Resource.Success -> processVendorStatus(result.data, loadData = false)
                is Resource.Error -> {}
                Resource.Loading -> {}
            }
        }
    }

    // Price quotes for custom work: requests from customers, answered with a price
    private val _quotes = MutableStateFlow<List<VendorQuote>>(emptyList())
    val quotes: StateFlow<List<VendorQuote>> = _quotes.asStateFlow()
    private val _quotesError = MutableStateFlow<String?>(null)
    val quotesError: StateFlow<String?> = _quotesError.asStateFlow()
    val quotesWaiting: Int get() = _quotes.value.count { it.status == "requested" }

    fun refreshQuotes() {
        val vid = currentVendorId() ?: return
        viewModelScope.launch {
            repository.getQuotes(vid).onSuccess { _quotes.value = it; _quotesError.value = null }.onFailure { _quotesError.value = it.message }
        }
    }

    fun sendQuote(id: String, price: Double, note: String?, onDone: (String?) -> Unit) {
        viewModelScope.launch { val r = repository.sendQuote(id, price, note); if (r.isSuccess) refreshQuotes(); onDone(r.exceptionOrNull()?.message) }
    }

    fun declineQuote(id: String, reason: String?, onDone: (String?) -> Unit) {
        viewModelScope.launch { val r = repository.declineQuote(id, reason); if (r.isSuccess) refreshQuotes(); onDone(r.exceptionOrNull()?.message) }
    }

    // The hotel's own website ("My Website" screen)
    private val _myWebsite = MutableStateFlow<MyWebsite?>(null)
    val myWebsite: StateFlow<MyWebsite?> = _myWebsite.asStateFlow()
    private val _websiteError = MutableStateFlow<String?>(null)
    val websiteError: StateFlow<String?> = _websiteError.asStateFlow()
    private val _websiteLoading = MutableStateFlow(false)
    val websiteLoading: StateFlow<Boolean> = _websiteLoading.asStateFlow()
    private val _websitePrices = MutableStateFlow<WebsitePrices?>(null)
    val websitePrices: StateFlow<WebsitePrices?> = _websitePrices.asStateFlow()
    private val _websiteCustomers = MutableStateFlow<List<WebsiteCustomer>>(emptyList())
    val websiteCustomers: StateFlow<List<WebsiteCustomer>> = _websiteCustomers.asStateFlow()
    private val _websiteCharges = MutableStateFlow<List<WebsiteDeliveryCharge>>(emptyList())
    val websiteCharges: StateFlow<List<WebsiteDeliveryCharge>> = _websiteCharges.asStateFlow()

    private val _websiteDashboard = MutableStateFlow<WebsiteDashboard?>(null)
    val websiteDashboard: StateFlow<WebsiteDashboard?> = _websiteDashboard.asStateFlow()
    private val _websiteCategories = MutableStateFlow<List<WebsiteCategory>>(emptyList())
    val websiteCategories: StateFlow<List<WebsiteCategory>> = _websiteCategories.asStateFlow()

    fun loadWebsiteDashboard(days: Int) {
        viewModelScope.launch { repository.getWebsiteDashboard(days).onSuccess { _websiteDashboard.value = it }.onFailure { _websiteError.value = it.message } }
    }

    // Own delivery or Sndmart delivery (all orders of this shop)
    private val _deliveryMode = MutableStateFlow<DeliveryMode?>(null)
    val deliveryMode: StateFlow<DeliveryMode?> = _deliveryMode.asStateFlow()
    // ---- the three order dashboards (tables, website, app): the cards on Home; the last numbers stay when the internet is off
    private val _orderDashboards = MutableStateFlow<com.example.data.model.OrderDashboards?>(null)
    val orderDashboards: StateFlow<com.example.data.model.OrderDashboards?> = _orderDashboards.asStateFlow()
    fun loadOrderDashboards() {
        viewModelScope.launch {
            repository.websiteRpc("vendor_order_dashboards", emptyMap()) { com.example.data.model.OrderDashboards.parse(it) }.onSuccess { _orderDashboards.value = it }
        }
    }
    /** From a dashboard to the Orders tab: opens this order, also when it is too old for the loaded list. */
    fun openOrder(orderId: String) {
        val vId = currentVendorId() ?: return
        _ordersState.update { it.copy(activeFilter = "ALL", searchQuery = "") }
        viewModelScope.launch {
            val order = _ordersState.value.orders.firstOrNull { it.id == orderId } ?: repository.getOrder(vId, orderId)
            if (order != null) selectOrder(order)
        }
    }

    fun loadDeliveryMode() {
        viewModelScope.launch { repository.getDeliveryMode().onSuccess { _deliveryMode.value = it } }
    }
    fun setDeliveryMode(mode: String, onDone: (String?) -> Unit) {
        viewModelScope.launch {
            val r = repository.setDeliveryMode(mode)
            r.onSuccess { _deliveryMode.value = it }
            onDone(r.exceptionOrNull()?.message)
        }
    }
    suspend fun orderContact(orderId: String): OrderContact? = repository.getOrderContact(orderId).getOrNull()

    /** Own delivery: "delivered" only with the customer's OTP. onDone(false, message) on a wrong OTP or an error. */
    /** An order from a table: served and paid. */
    fun finishTableOrder(orderId: String, onDone: (Boolean, String?) -> Unit) {
        if (_ordersState.value.isUpdating) return
        _ordersState.update { it.copy(isUpdating = true, errorMessage = null) }
        viewModelScope.launch {
            val r = repository.websiteRpc("vendor_finish_table_order", mapOf("p_order_id" to orderId)) { it }
            _ordersState.update { s ->
                if (r.isFailure) s.copy(isUpdating = false)
                else s.copy(isUpdating = false, orders = s.orders.map { o -> if (o.id == orderId) o.copy(status = "delivered") else o },
                    selectedOrder = s.selectedOrder?.let { o -> if (o.id == orderId) o.copy(status = "delivered") else o })
            }
            if (r.isSuccess) loadDashboard() else loadOrders()
            onDone(r.isSuccess, r.exceptionOrNull()?.message)
        }
    }

    fun completeOwnDelivery(orderId: String, otp: String, onDone: (Boolean, String?) -> Unit) {
        if (_ordersState.value.isUpdating) return
        _ordersState.update { it.copy(isUpdating = true, errorMessage = null) }
        viewModelScope.launch {
            val r = repository.completeOwnDelivery(orderId, otp)
            val res = r.getOrNull()
            if (res?.ok == true) {
                _ordersState.update {
                    it.copy(
                        orders = it.orders.map { o -> if (o.id == orderId) o.copy(status = "delivered") else o },
                        selectedOrder = if (it.selectedOrder?.id == orderId) it.selectedOrder.copy(status = "delivered") else it.selectedOrder,
                        isUpdating = false
                    )
                }
                loadDashboard()
                if (_ordersState.value.selectedOrder?.id == orderId) {
                    val historyRes = repository.getOrderStatusHistory(orderId)
                    if (historyRes is Resource.Success) _ordersState.update { it.copy(selectedOrderHistory = historyRes.data) }
                }
                onDone(true, null)
            } else {
                _ordersState.update { it.copy(isUpdating = false) }
                // the order may have moved on elsewhere (City Admin closed it): show the list as it is now
                if (res == null) loadOrders()
                onDone(false, res?.message ?: r.exceptionOrNull()?.message ?: "Could not mark it delivered. Please try again.")
            }
        }
    }

    fun sendOwnDeliveryOtp(orderId: String, onDone: (String) -> Unit) {
        viewModelScope.launch {
            val r = repository.sendOwnDeliveryOtp(orderId)
            onDone(r.getOrNull()?.message ?: r.exceptionOrNull()?.message ?: "Could not send the OTP. Please try again.")
        }
    }

    // Website design (Design tab) and the hotel's own domain
    private val _websiteDesign = MutableStateFlow<WebsiteDesignState?>(null)
    val websiteDesign: StateFlow<WebsiteDesignState?> = _websiteDesign.asStateFlow()
    private val _websiteDomain = MutableStateFlow<WebsiteDomain?>(null)
    val websiteDomain: StateFlow<WebsiteDomain?> = _websiteDomain.asStateFlow()

    fun loadWebsiteDesign() {
        viewModelScope.launch { repository.getWebsiteDesign().onSuccess { _websiteDesign.value = it }.onFailure { _websiteError.value = it.message } }
    }

    /** Runs one design call; a new design state replaces the old one, and onDone gets the error message or null. */
    private fun designStep(onDone: (String?) -> Unit, call: suspend () -> Result<WebsiteDesignState?>) {
        viewModelScope.launch {
            val r = call()
            r.onSuccess { it?.let { s -> _websiteDesign.value = s } }
            onDone(r.exceptionOrNull()?.message)
        }
    }
    fun saveWebsiteDesign(design: WebsiteDesign, onDone: (String?) -> Unit) = designStep(onDone) { repository.saveWebsiteDesign(design) }
    fun applyWebsiteTemplate(key: String, keepContent: Boolean, onDone: (String?) -> Unit) = designStep(onDone) { repository.applyWebsiteTemplate(key, keepContent) }
    fun publishWebsiteDesign(onDone: (String?) -> Unit) = designStep(onDone) { repository.publishWebsiteDesign() }
    fun restoreWebsiteVersion(version: Int, onDone: (String?) -> Unit) = designStep(onDone) { repository.restoreWebsiteVersion(version) }
    fun discardWebsiteDraft(onDone: (String?) -> Unit) = designStep(onDone) { repository.discardWebsiteDraft() }
    fun resetWebsitePreviewLink(onDone: (String?) -> Unit) = designStep(onDone) { repository.resetWebsitePreviewLink() }

    fun uploadWebsitePhoto(bytes: ByteArray, onDone: (String?, String?) -> Unit) {
        val vendorId = currentVendorId() ?: return onDone(null, "Please log in again")
        viewModelScope.launch {
            when (val r = repository.uploadWebsitePhoto(vendorId, bytes, "image/jpeg")) {
                is Resource.Success -> onDone(r.data, null)
                is Resource.Error -> onDone(null, r.message)
                else -> onDone(null, "Upload failed")
            }
        }
    }

    fun loadWebsiteDomain() {
        viewModelScope.launch { repository.getWebsiteDomain().onSuccess { _websiteDomain.value = it }.onFailure { _websiteError.value = it.message } }
    }
    private fun domainStep(onDone: (String?) -> Unit, call: suspend () -> Result<WebsiteDomain?>) {
        viewModelScope.launch {
            val r = call()
            r.onSuccess { _websiteDomain.value = it }
            onDone(r.exceptionOrNull()?.message)
        }
    }
    fun setWebsiteDomain(domain: String, onDone: (String?) -> Unit) = domainStep(onDone) { repository.setWebsiteDomain(domain) }
    fun checkWebsiteDomain(onDone: (String?) -> Unit) = domainStep(onDone) { repository.checkWebsiteDomain() }
    fun removeWebsiteDomain(onDone: (String?) -> Unit) = domainStep(onDone) { repository.removeWebsiteDomain() }

    // ---- the website's monthly plan (Razorpay or wallet). The server confirms every payment; the app only starts it.
    private val _websitePlan = MutableStateFlow<WebsitePlan?>(null)
    val websitePlan: StateFlow<WebsitePlan?> = _websitePlan.asStateFlow()
    private val _websitePayRequest = MutableStateFlow<WebsitePayOrder?>(null)
    /** set = MainActivity opens Razorpay with it, once */
    val websitePayRequest: StateFlow<WebsitePayOrder?> = _websitePayRequest.asStateFlow()
    private val _websitePayMessage = MutableStateFlow<String?>(null)
    val websitePayMessage: StateFlow<String?> = _websitePayMessage.asStateFlow()
    private var openWebsitePayment: WebsitePayOrder? = null

    fun loadWebsitePlan() {
        viewModelScope.launch {
            val r = repository.websiteRpc("vendor_get_website_plan") { WebsitePlan.parse(it) }
            r.onSuccess { _websitePlan.value = it }.onFailure { _websiteError.value = it.message }
            // the thank-you of an earlier tap must not stand next to a bank that could not pay
            val auto = r.getOrNull()?.autopay?.status
            if (r.isSuccess && auto != "active" && auto != "authenticated" && _websitePayMessage.value?.startsWith("Auto pay is on") == true) _websitePayMessage.value = null
            if (openWebsitePayment != null) return@launch
            // a UPI payment, or an auto pay, that this phone never heard back about
            r.getOrNull()?.autopayOpenId?.let { if (askWebsiteAutopay(it) == "on") websiteAutopayOn() }
            r.getOrNull()?.pendingPaymentId?.let { syncWebsitePayment(it, quiet = true) }
        }
    }
    /** The price on the screen, in paise. The server refuses when it is another one by now (an offer ended or started). */
    private fun shownPaise(tier: String, months: Int): Int? = _websitePlan.value?.tiers?.find { it.tier == tier }?.quotes?.find { it.months == months }?.paise
    private fun reloadWhenPriceChanged(error: String?) { if (error?.contains("price has just changed") == true) loadWebsitePlan() }

    /** kind "plan" (Growth), "plan:pro" / "plan:enterprise" (another plan), "ai_credits" / "wa_credits" (a pack) or "ai_amount" / "wa_amount" (any rupees) */
    fun startWebsitePayment(kind: String, quantity: Int, onDone: (String?) -> Unit) {
        viewModelScope.launch {
            _websitePayMessage.value = null
            val (what0, tier) = com.example.util.WebsiteMath.planKind(kind)
            val what = when (what0) {
                "plan" -> "Website ${tier.replaceFirstChar { it.uppercase() }} plan, $quantity month(s)"
                "wa_credits" -> "$quantity WhatsApp messages"
                "wa_amount" -> "WhatsApp messages recharge"
                "ai_amount" -> "AI credits recharge"
                else -> "$quantity AI credits"
            }
            val body = mapOf("action" to "create", "kind" to what0, "quantity" to quantity) + (if (what0 == "plan" && tier != "growth") mapOf("tier" to tier) else emptyMap()) +
                (if (what0 == "plan") shownPaise(tier, quantity)?.let { mapOf("expect_paise" to it) } ?: emptyMap() else emptyMap())
            val r = repository.websiteFunction("website-payment", body) { WebsitePayOrder.parse(it, what) }
            r.onSuccess { openWebsitePayment = it; _websitePayRequest.value = it }
            reloadWhenPriceChanged(r.exceptionOrNull()?.message)
            onDone(r.exceptionOrNull()?.message)
        }
    }

    // ---- auto pay: the shop approves once in its UPI app, then its bank pays the plan
    private val _websiteAutopayStep = MutableStateFlow<WebsiteAutopayStep?>(null)
    /** set = the offer price is paid and auto pay still has to be approved */
    val websiteAutopayStep: StateFlow<WebsiteAutopayStep?> = _websiteAutopayStep.asStateFlow()
    fun closeWebsiteAutopayStep() { _websiteAutopayStep.value = null }
    private val _websiteApprovalUrl = MutableStateFlow<String?>(null)
    /** Razorpay's own page for the same approval, for a phone whose payment screen did not finish it */
    val websiteApprovalUrl: StateFlow<String?> = _websiteApprovalUrl.asStateFlow()

    /** payNow false = the plan is paid already: approve today, the bank pays when the plan ends */
    fun startWebsiteAutopay(tier: String, months: Int, payNow: Boolean, onDone: (String?) -> Unit) {
        viewModelScope.launch {
            _websitePayMessage.value = null; _websiteApprovalUrl.value = null; _websiteAutopayStep.value = null
            val t = _websitePlan.value?.tiers?.find { it.tier == tier }
            val name = t?.name ?: tier.replaceFirstChar { it.uppercase() }
            val body = mapOf("action" to "autopay_create", "tier" to tier, "months" to months, "pay_now" to payNow) +
                (if (payNow) shownPaise(tier, months)?.let { mapOf("expect_paise" to it) } ?: emptyMap() else emptyMap())
            val next = WebsiteAutopayStep(tier, name, months, t?.quote(months)?.renew ?: 0.0)
            val r = repository.websiteFunction("website-payment", body) { WebsitePayOrder.parse(it, "Website $name plan, ${WebsiteAutopay.every(months)}", next) }
            r.onSuccess { openWebsitePayment = it; _websitePayRequest.value = it }
            reloadWhenPriceChanged(r.exceptionOrNull()?.message)
            onDone(r.exceptionOrNull()?.message)
        }
    }
    fun stopWebsiteAutopay(onDone: (String?) -> Unit) {
        viewModelScope.launch {
            val r = repository.websiteFunction("website-payment", mapOf("action" to "autopay_stop")) { true }
            if (r.isSuccess) { _websitePayMessage.value = "Auto pay is off. Your plan stays until its last day."; reloadWebsitePlanAndSite() }
            onDone(r.exceptionOrNull()?.message)
        }
    }
    private suspend fun askWebsiteAutopay(id: String): String? =
        repository.websiteFunction("website-payment", mapOf("action" to "autopay_sync", "autopay_id" to id)) { org.json.JSONObject(it).optString("result") }.getOrNull()
    private suspend fun websiteAutopayOn() {
        _websiteApprovalUrl.value = null; _websiteAutopayStep.value = null
        _websitePayMessage.value = "Auto pay is on. Thank you!"
        reloadWebsitePlanAndSite()
    }
    private suspend fun onAutopayResult(open: WebsitePayOrder, paymentId: String?, signature: String?, failed: Boolean) {
        val id = open.autopayId ?: return
        val result = if (failed || paymentId.isNullOrBlank() || signature.isNullOrBlank()) null
            else repository.websiteFunction("website-payment", mapOf("action" to "autopay_verify", "autopay_id" to id, "razorpay_payment_id" to paymentId, "razorpay_signature" to signature)) { org.json.JSONObject(it).optString("result") }.getOrNull()
        when (if (result == "on") result else askWebsiteAutopay(id)) {
            "on" -> websiteAutopayOn()
            "not_approved" -> { _websitePayMessage.value = "Auto pay was not approved. Nothing was taken from your account."; _websiteApprovalUrl.value = open.payUrl }
            else -> _websitePayMessage.value = "Your bank has not answered yet. Auto pay turns on by itself in a few minutes."
        }
    }
    fun websitePayRequestOpened(error: String?) {
        _websitePayRequest.value = null
        if (error != null) { openWebsitePayment = null; _websitePayMessage.value = error }
    }

    /** Razorpay's answer. A failed or closed screen is checked once with the server: the money may still have gone through in the UPI app. */
    fun onWebsitePaymentResult(orderId: String?, paymentId: String?, signature: String?, failed: Boolean) {
        val open = openWebsitePayment ?: return
        openWebsitePayment = null
        viewModelScope.launch {
            if (open.subscriptionId != null) { onAutopayResult(open, paymentId, signature, failed); return@launch }
            if (failed || paymentId.isNullOrBlank() || signature.isNullOrBlank()) { syncWebsitePayment(open.paymentId, quiet = false, then = open.then); return@launch }
            val r = repository.websiteFunction("website-payment", mapOf("action" to "verify", "payment_id" to open.paymentId,
                "razorpay_order_id" to (orderId ?: open.razorpayOrderId), "razorpay_payment_id" to paymentId, "razorpay_signature" to signature)) { true }
            if (r.isSuccess) websitePaid(open.then) else syncWebsitePayment(open.paymentId, quiet = false, fallback = r.exceptionOrNull()?.message, then = open.then)
        }
    }
    private suspend fun syncWebsitePayment(id: String, quiet: Boolean, fallback: String? = null, then: WebsiteAutopayStep? = null) {
        val result = repository.websiteFunction("website-payment", mapOf("action" to "sync", "payment_id" to id)) { org.json.JSONObject(it).optString("result") }.getOrNull()
        if (result == "paid" || result == "already_paid") websitePaid(then)
        else if (!quiet) _websitePayMessage.value = fallback ?: "Payment not completed. If money was deducted, the plan or recharge starts by itself in a few minutes."
    }
    private suspend fun websitePaid(then: WebsiteAutopayStep? = null) {
        _websitePayMessage.value = "Payment done. Thank you!"
        reloadWebsitePlanAndSite()
        _websiteAutopayStep.value = then
    }
    private suspend fun reloadWebsitePlanAndSite() {
        repository.websiteRpc("vendor_get_website_plan") { WebsitePlan.parse(it) }.onSuccess { _websitePlan.value = it }
        repository.getMyWebsite().onSuccess { _myWebsite.value = it }
    }

    fun payWebsiteFromWallet(kind: String, quantity: Int, onDone: (String?) -> Unit) {
        viewModelScope.launch {
            val (k, tier) = com.example.util.WebsiteMath.planKind(kind)
            val r = repository.websiteRpc("vendor_pay_website_from_wallet", mapOf("p_kind" to k, "p_quantity" to quantity) + (if (k == "plan" && tier != "growth") mapOf("p_tier" to tier) else emptyMap()) +
                (if (k == "plan") shownPaise(tier, quantity)?.let { mapOf("p_expect_paise" to it) } ?: emptyMap() else emptyMap())) { WebsitePlan.parse(it) }
            reloadWhenPriceChanged(r.exceptionOrNull()?.message)
            r.onSuccess { _websitePlan.value = it; repository.getMyWebsite().onSuccess { w -> _myWebsite.value = w } }
            onDone(r.exceptionOrNull()?.message)
        }
    }

    // ---- the AI writer and designer of the website
    fun askWebsiteAi(body: Map<String, Any?>, onDone: (WebsiteAiAnswer?, String?) -> Unit) {
        viewModelScope.launch {
            val r = repository.askWebsiteAi(body)
            onDone(r.getOrNull(), r.exceptionOrNull()?.message)
            // how many uses are left now
            repository.websiteRpc("vendor_get_website_plan") { WebsitePlan.parse(it) }.onSuccess { _websitePlan.value = it }
        }
    }

    // ---- the vendor's own coupons for the website
    private val _websiteCoupons = MutableStateFlow<List<WebsiteCoupon>?>(null)
    val websiteCoupons: StateFlow<List<WebsiteCoupon>?> = _websiteCoupons.asStateFlow()
    private fun couponCall(name: String, body: Map<String, Any?>, onDone: (String?) -> Unit) {
        viewModelScope.launch {
            val r = repository.websiteRpc(name, body) { WebsiteCoupon.listFrom(it) }
            r.onSuccess { _websiteCoupons.value = it }
            onDone(r.exceptionOrNull()?.message)
        }
    }
    /** Any website RPC by name; the answer is the raw JSON (the Marketing and Reviews tabs parse it themselves). */
    fun websiteRawRpc(name: String, body: Map<String, Any?>, onDone: (String?, String?) -> Unit) {
        viewModelScope.launch {
            val r = repository.websiteRpc(name, body) { it }
            onDone(r.getOrNull(), r.exceptionOrNull()?.message)
        }
    }
    fun loadWebsiteCoupons() = couponCall("vendor_list_website_coupons", emptyMap()) { if (it != null) _websiteError.value = it }
    fun saveWebsiteCoupon(values: Map<String, Any?>, onDone: (String?) -> Unit) = couponCall("vendor_save_website_coupon", mapOf("p" to values), onDone)
    fun deleteWebsiteCoupon(id: String, onDone: (String?) -> Unit) = couponCall("vendor_delete_website_coupon", mapOf("p_id" to id), onDone)

    fun loadWebsiteCategories() {
        viewModelScope.launch { repository.getWebsiteCategories().onSuccess { _websiteCategories.value = it }.onFailure { _websiteError.value = it.message } }
    }

    fun refreshWebsite() {
        viewModelScope.launch {
            _websiteLoading.value = true
            repository.getMyWebsite().onSuccess { _myWebsite.value = it; _websiteError.value = null }.onFailure { _websiteError.value = it.message }
            _websiteLoading.value = false
        }
    }

    suspend fun checkWebsiteSlug(slug: String): SlugCheck? = repository.checkWebsiteSlug(slug).getOrNull()

    fun saveWebsite(changes: Map<String, Any?>, onDone: (String?) -> Unit) {
        viewModelScope.launch {
            val r = repository.saveWebsite(changes)
            r.onSuccess { _myWebsite.value = it; _websiteError.value = null }
            onDone(r.exceptionOrNull()?.message)
        }
    }

    fun loadWebsitePrices() {
        viewModelScope.launch { repository.getWebsitePrices().onSuccess { _websitePrices.value = it }.onFailure { _websiteError.value = it.message } }
    }

    fun saveWebsitePrices(changes: List<WebsitePriceChange>, onDone: (String?) -> Unit) {
        viewModelScope.launch {
            val r = repository.setWebsitePrices(changes)
            if (r.isSuccess) loadWebsitePrices()
            onDone(r.exceptionOrNull()?.message)
        }
    }

    fun loadWebsiteCustomers() {
        viewModelScope.launch { repository.getWebsiteCustomers().onSuccess { _websiteCustomers.value = it }.onFailure { _websiteError.value = it.message } }
    }

    fun loadWebsiteCharges() {
        viewModelScope.launch { repository.getWebsiteDeliveryCharges().onSuccess { _websiteCharges.value = it }.onFailure { _websiteError.value = it.message } }
    }

    /** Refreshes the remote control data (banners, flags) for this vendor's city. */
    suspend fun refreshRemoteConfig(context: android.content.Context, cityId: String?) {
        com.example.remote.RemoteConfigStore.refresh(context, minGapMs = 30 * 60_000L) { repository.getRemoteConfigRaw(cityId, com.example.BuildConfig.VERSION_CODE) }
    }

    private fun currentVendorId(): String? {
        return (_authUiState.value as? AuthUiState.Authenticated)?.vendor?.id
            ?: _profileState.value.vendor?.id
            ?: sessionManager.cachedVendor?.id
    }

    private var lastMenuLoadAt = 0L

    fun refreshAll() {
        val vendorId = currentVendorId() ?: return
        // One fresh start: the loaders below share identical requests (orders, reviews, wallet) instead of repeating them.
        repository.invalidateLiveData()
        // What the vendor sees first: today's numbers and the live orders.
        loadDashboard(vendorId)
        loadOrders(vendorId)
        // The other tabs a moment later, so they never compete with the first screen.
        viewModelScope.launch {
            delay(700)
            val menuStale = System.currentTimeMillis() - lastMenuLoadAt > 60_000L
            if (menuStale) { lastMenuLoadAt = System.currentTimeMillis(); loadMenu(vendorId, forceRefresh = true) }
            loadEarnings(vendorId)
            loadReviews(vendorId)
        }
    }

    // --- Dashboard & Store Toggle ---
    fun loadDashboard(vendorId: String? = null) {
        if (_orderDashboards.value != null) loadOrderDashboards()
        viewModelScope.launch {
            val vId = vendorId ?: currentVendorId() ?: return@launch
            _dashboardState.update { it.copy(isLoading = !it.hasLoadedOnce, errorMessage = null) }
            
            // Rule 4: Run independent requests in parallel, not one after another
            try {
                coroutineScope {
                    val (startUtcIso, endUtcIso) = IstDateUtils.getTodayIstRangeUtcStrings()
                    val ordersDeferred = async { repository.getOrders(vId, limit = 20) }
                    val todayOrdersDeferred = async { repository.getTodayOrders(vId, startUtcIso, endUtcIso) }
                    val reviewsDeferred = async { repository.getReviews(vId, limit = 20) }
                    val walletDeferred = async { repository.getVendorWallet() }

                    val ordersRes = ordersDeferred.await()
                    val todayOrdersRes = todayOrdersDeferred.await()
                    val reviewsRes = reviewsDeferred.await()
                    val walletRes = walletDeferred.await()

                    if (ordersRes.code == 401 || reviewsRes.code == 401 || walletRes.code == 401 || todayOrdersRes.code == 401) {
                        handleSessionExpired("Your session expired, please log in again")
                        return@coroutineScope
                    }

                    if (ordersRes is Resource.Error) {
                        _dashboardState.update { it.copy(isLoading = false, errorMessage = ordersRes.message) }
                        return@coroutineScope
                    }

                    val orders = (ordersRes as Resource.Success).data.rows
                    val todayOrders = if (todayOrdersRes is Resource.Success) todayOrdersRes.data else emptyList()
                    val reviews = if (reviewsRes is Resource.Success) reviewsRes.data else emptyList()
                    val avgRating = if (reviews.isNotEmpty()) reviews.map { it.rating }.average() else 0.0

                    // 3.1: loadDashboard fallback: purana balance dikhao agar hai, aur error/retry dikhao, 0.0 nahi
                    val prevBalance = _dashboardState.value.walletBalance
                    val prevHasValid = _dashboardState.value.hasValidWalletBalance
                    val (balance, isWalletError, hasValidWallet) = if (walletRes is Resource.Success) {
                        Triple(walletRes.data.balance, false, true)
                    } else {
                        Triple(prevBalance, true, prevHasValid)
                    }

                    // 3.2: Calculate Today's stats based on server-side filtered IST orders (without 20-order limit)
                    val ordersTodayCount = todayOrders.size
                    val deliveredTodayOrders = todayOrders.filter { it.status?.lowercase() == "delivered" }
                    val deliveredOrdersTodayCount = deliveredTodayOrders.size

                    // Kamai ke liye order ka vendor_amount use karo (subtotal x commission estimate aur hardcoded 25% fallback hatao; vendor_amount na ho to "--" dikhao)
                    val todayEarningsVendorAmount: BigDecimal? = if (deliveredTodayOrders.isEmpty()) {
                        BigDecimal.ZERO.setScale(2, RoundingMode.HALF_UP)
                    } else {
                        val allHaveVendorAmount = deliveredTodayOrders.all { it.vendor_amount != null }
                        if (allHaveVendorAmount) {
                            deliveredTodayOrders.fold(BigDecimal.ZERO) { acc, o ->
                                acc + (CurrencyFormatter.toBigDecimal(o.vendor_amount) ?: BigDecimal.ZERO)
                            }.setScale(2, RoundingMode.HALF_UP)
                        } else {
                            null
                        }
                    }

                    val foodSalesTodayDelivered = deliveredTodayOrders.sumOf { it.subtotal ?: it.totalAmount ?: 0.0 }
                    val confirmedOrdersCount = orders.count { it.status?.lowercase() == "confirmed" }
                    val vendorCommission = (sessionManager.cachedVendor?.commissionPercent ?: 25.0)

                    _dashboardState.update {
                        it.copy(
                            hasLoadedOnce = true,
                            ordersTodayCount = ordersTodayCount,
                            deliveredOrdersTodayCount = deliveredOrdersTodayCount,
                            earningsTodaySum = todayEarningsVendorAmount?.toDouble() ?: 0.0,
                            todayEarningsVendorAmount = todayEarningsVendorAmount,
                            foodSalesTodayDelivered = foodSalesTodayDelivered,
                            commissionPercent = vendorCommission,
                            confirmedOrdersCount = confirmedOrdersCount,
                            pendingOrdersCount = 0,
                            averageRating = if (avgRating.isNaN()) 0.0 else avgRating,
                            walletBalance = balance,
                            hasValidWalletBalance = hasValidWallet,
                            isWalletBalanceError = isWalletError,
                            walletErrorMessage = if (isWalletError) "Wallet balance unavailable. Tap to retry." else null,
                            recentOrders = orders.take(10),
                            isLoading = false,
                            errorMessage = if (isWalletError && !hasValidWallet) "Failed to load wallet balance" else null
                        )
                    }
                    if (!isWalletError) {
                        LiveCache.saveDashboard(vId, DashboardSnapshot(
                            ordersTodayCount, deliveredOrdersTodayCount, todayEarningsVendorAmount?.toDouble() ?: 0.0, todayEarningsVendorAmount?.toPlainString(),
                            foodSalesTodayDelivered, confirmedOrdersCount, if (avgRating.isNaN()) 0.0 else avgRating, balance, hasValidWallet, orders.take(10)
                        ))
                    }
                }
            } catch (e: Exception) {
                _dashboardState.update { it.copy(isLoading = false, errorMessage = e.localizedMessage ?: "Failed to load dashboard") }
            }
        }
    }

    fun toggleStoreOpen(isOpen: Boolean) {
        val vendorId = currentVendorId() ?: return
        viewModelScope.launch {
            _dashboardState.update { it.copy(isStoreOpen = isOpen) }
            when (val res = repository.updateStoreOpenStatus(vendorId, isOpen)) {
                is Resource.Success -> {
                    _profileState.update { it.copy(vendor = res.data) }
                }
                is Resource.Error -> {
                    // revert
                    _dashboardState.update { it.copy(isStoreOpen = !isOpen, errorMessage = res.message) }
                }
                Resource.Loading -> {}
            }
        }
    }

    // --- Menu (Rule 1: Paginated 30 at a time, Rule 4: Parallel Fetching) ---
    fun loadMenu(vendorId: String? = null, forceRefresh: Boolean = false) {
        viewModelScope.launch {
            val vId = vendorId ?: currentVendorId() ?: return@launch
            _menuState.update { it.copy(isLoading = true, errorMessage = null) }
            try {
                coroutineScope {
                    val catDeferred = async { repository.getCategories(vId, forceRefresh = forceRefresh) }
                    val prodDeferred = async { repository.getProducts(vId, limit = 30) }

                    val catRes = catDeferred.await()
                    val prodRes = prodDeferred.await()

                    if (catRes.code == 401 || prodRes.code == 401) {
                        handleSessionExpired("Your session expired, please log in again")
                        return@coroutineScope
                    }

                    if (catRes is Resource.Error) {
                        _menuState.update { it.copy(isLoading = false, errorMessage = catRes.message) }
                        return@coroutineScope
                    }

                    if (prodRes is Resource.Error) {
                        _menuState.update { it.copy(isLoading = false, errorMessage = prodRes.message) }
                        return@coroutineScope
                    }

                    val cats = (catRes as Resource.Success).data
                    val prods = (prodRes as Resource.Success).data

                    _menuState.update {
                        it.copy(
                            categories = cats,
                            products = prods.rows,
                            next = prods.next,
                            canLoadMore = prods.more,
                            isLoadingMore = false,
                            isLoading = false,
                            errorMessage = null
                        )
                    }
                    menuFound = null
                    menuFilter.let { (query, categoryId, soldOut) -> findProducts(query, categoryId, soldOut) }
                }
            } catch (e: Exception) {
                _menuState.update { it.copy(isLoading = false, errorMessage = e.localizedMessage ?: "Failed to load menu") }
            }
        }
    }

    fun loadMoreProducts() {
        val vId = currentVendorId() ?: return
        val currentState = _menuState.value
        if (!currentState.canLoadMore || currentState.isLoadingMore || currentState.isLoading) return

        viewModelScope.launch {
            _menuState.update { it.copy(isLoadingMore = true) }
            when (val res = repository.getProducts(vId, limit = 60, after = currentState.next)) {
                is Resource.Success -> {
                    _menuState.update {
                        if (it.next != currentState.next) it.copy(isLoadingMore = false) // the menu was loaded again meanwhile
                        else it.copy(
                            products = sortedMenu(it.products + res.data.rows),
                            next = res.data.next,
                            canLoadMore = res.data.more,
                            isLoadingMore = false
                        )
                    }
                }
                is Resource.Error -> {
                    _menuState.update { it.copy(isLoadingMore = false) }
                }
                Resource.Loading -> {}
            }
        }
    }

    private fun showMenuSuccess(message: String) {
        _menuState.update { it.copy(successMessage = message, errorMessage = null) }
        viewModelScope.launch {
            delay(3_000L)
            _menuState.update { if (it.successMessage == message) it.copy(successMessage = null) else it }
        }
    }

    fun setMenuSearchQuery(query: String) {
        _menuState.update { it.copy(searchQuery = query) }
    }

    private fun sortedMenu(items: List<Product>): List<Product> =
        items.distinctBy { it.id }.sortedWith(compareByDescending<Product> { it.createdAt.orEmpty() }.thenByDescending { it.id })

    private var menuFindJob: Job? = null
    private var menuFilter: Triple<String, String?, Boolean> = Triple("", null, false)
    private var menuFound: Triple<String, String?, Boolean>? = null

    /** A search, a category or "sold out" on the Menu screen: the server finds the items that the list has not reached yet. */
    fun findProducts(query: String, categoryId: String?, soldOut: Boolean) {
        menuFindJob?.cancel()
        _menuState.update { it.copy(isFinding = false) }
        val asked = Triple(query.trim(), categoryId, soldOut)
        menuFilter = asked
        val vId = currentVendorId() ?: return
        if (!_menuState.value.canLoadMore || (asked.first.length < 2 && categoryId == null && !soldOut) || asked == menuFound) return
        menuFindJob = viewModelScope.launch {
            _menuState.update { it.copy(isFinding = true) }
            val res = repository.getProducts(vId, limit = 200, search = asked.first, categoryId = categoryId, soldOut = soldOut)
            if (res is Resource.Success) menuFound = asked
            _menuState.update { it.copy(isFinding = false, products = if (res is Resource.Success) sortedMenu(it.products + res.data.rows) else it.products) }
        }
    }

    fun uploadCategoryImage(
        fileName: String,
        fileBytes: ByteArray,
        mimeType: String,
        onComplete: (Boolean, String?, String?) -> Unit
    ) {
        val vendorId = currentVendorId()
        if (vendorId == null) {
            onComplete(false, null, "Vendor session missing. Please log in.")
            return
        }
        viewModelScope.launch {
            when (val res = repository.uploadCategoryImage(vendorId, fileName, fileBytes, mimeType)) {
                is Resource.Success -> onComplete(true, res.data, null)
                is Resource.Error -> onComplete(false, null, res.message)
                Resource.Loading -> {}
            }
        }
    }

    fun uploadProductImage(
        fileName: String,
        fileBytes: ByteArray,
        mimeType: String,
        onComplete: (Boolean, String?, String?) -> Unit
    ) {
        val vendorId = currentVendorId()
        if (vendorId == null) {
            onComplete(false, null, "Vendor session missing. Please log in.")
            return
        }
        viewModelScope.launch {
            when (val res = repository.uploadProductImage(vendorId, fileName, fileBytes, mimeType)) {
                is Resource.Success -> onComplete(true, res.data, null)
                is Resource.Error -> onComplete(false, null, res.message)
                Resource.Loading -> {}
            }
        }
    }

    fun uploadStoreBanner(
        fileName: String,
        fileBytes: ByteArray,
        mimeType: String,
        onComplete: (Boolean, String?, String?) -> Unit
    ) {
        val vendorId = currentVendorId()
        if (vendorId == null) {
            onComplete(false, null, "Vendor session missing. Please log in.")
            return
        }
        viewModelScope.launch {
            when (val res = repository.uploadStoreBanner(vendorId, fileName, fileBytes, mimeType)) {
                is Resource.Success -> onComplete(true, res.data, null)
                is Resource.Error -> onComplete(false, null, res.message)
                Resource.Loading -> {}
            }
        }
    }

    /** Uploads the shop logo; the customer app shows it on the shop's card and page. */
    fun uploadStoreLogo(fileName: String, fileBytes: ByteArray, mimeType: String, onComplete: (Boolean, String?, String?) -> Unit) {
        val vendorId = currentVendorId()
        if (vendorId == null) { onComplete(false, null, "Vendor session missing. Please log in."); return }
        viewModelScope.launch {
            when (val res = repository.uploadStoreLogo(vendorId, fileName, fileBytes, mimeType)) {
                is Resource.Success -> {
                    _profileState.update { st -> st.copy(vendor = st.vendor?.copy(logoUrl = res.data)) }
                    onComplete(true, res.data, null)
                }
                is Resource.Error -> onComplete(false, null, res.message)
                Resource.Loading -> {}
            }
        }
    }

    fun removeStoreLogo(onComplete: (Boolean, String?) -> Unit) {
        viewModelScope.launch {
            when (val res = repository.clearStoreLogo()) {
                is Resource.Success -> { _profileState.update { st -> st.copy(vendor = st.vendor?.copy(logoUrl = null)) }; onComplete(true, null) }
                is Resource.Error -> onComplete(false, res.message)
                Resource.Loading -> {}
            }
        }
    }

    fun addCategory(name: String, imageUrl: String, onComplete: (Boolean, String?) -> Unit) {
        val vendorId = currentVendorId()
        if (vendorId == null) {
            val err = "No active vendor profile found. Please re-login."
            _menuState.update { it.copy(isSubmitting = false, errorMessage = err) }
            onComplete(false, err)
            return
        }
        val cityId = _profileState.value.vendor?.cityId ?: sessionManager.cachedVendor?.cityId
        viewModelScope.launch {
            _menuState.update { it.copy(isSubmitting = true, errorMessage = null, successMessage = null) }
            when (val res = repository.createCategory(vendorId, name, imageUrl, cityId)) {
                is Resource.Success -> {
                    _menuState.update { it.copy(categories = it.categories + res.data, isSubmitting = false) }
                    showMenuSuccess("Category added successfully")
                    onComplete(true, null)
                }
                is Resource.Error -> {
                    _menuState.update { it.copy(isSubmitting = false, errorMessage = res.message) }
                    onComplete(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    fun updateCategory(id: String, name: String, imageUrl: String, onComplete: (Boolean, String?) -> Unit) {
        viewModelScope.launch {
            _menuState.update { it.copy(isSubmitting = true, errorMessage = null, successMessage = null) }
            when (val res = repository.updateCategory(id, name, imageUrl)) {
                is Resource.Success -> {
                    _menuState.update {
                        it.copy(
                            categories = it.categories.map { c -> if (c.id == id) res.data else c },
                            isSubmitting = false
                        )
                    }
                    showMenuSuccess("Category updated")
                    onComplete(true, null)
                }
                is Resource.Error -> {
                    _menuState.update { it.copy(isSubmitting = false, errorMessage = res.message) }
                    onComplete(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    fun deleteCategory(id: String, onComplete: (Boolean, String?) -> Unit) {
        viewModelScope.launch {
            _menuState.update { it.copy(isSubmitting = true, errorMessage = null, successMessage = null) }
            when (val res = repository.deleteCategory(id)) {
                is Resource.Success -> {
                    _menuState.update {
                        it.copy(
                            categories = it.categories.filter { c -> c.id != id },
                            products = it.products.map { p -> if (p.categoryId == id) p.copy(categoryId = null) else p },
                            isSubmitting = false
                        )
                    }
                    showMenuSuccess("Category deleted")
                    onComplete(true, null)
                }
                is Resource.Error -> {
                    _menuState.update { it.copy(isSubmitting = false, errorMessage = res.message) }
                    onComplete(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    fun addProduct(
        categoryId: String?,
        name: String,
        description: String?,
        price: Double,
        imageUrl: String?,
        isActive: Boolean,
        availableFrom: String?,
        availableUntil: String?,
        stockQty: Int = 100,
        isAvailable: Boolean = true,
        unit: String? = null,
        custom: ProductCustomization? = null,
        onComplete: (Boolean, String?) -> Unit
    ) {
        val vendorId = currentVendorId()
        if (vendorId == null) {
            onComplete(false, "No active vendor profile found. Please re-login.")
            return
        }
        viewModelScope.launch {
            _menuState.update { it.copy(isSubmitting = true, errorMessage = null, successMessage = null) }
            when (val res = repository.createProduct(vendorId, categoryId, name, description, price, imageUrl, isActive, availableFrom, availableUntil, stockQty, isAvailable, unit, custom)) {
                is Resource.Success -> {
                    val vs = custom?.variants.orEmpty()
                    if (vs.isNotEmpty()) {
                        val vr = repository.saveProductVariants(res.data.id, vs)
                        if (vr is Resource.Error) {
                            _menuState.update { it.copy(products = listOf(res.data) + it.products, isSubmitting = false) }
                            onComplete(false, "Item added, but its sizes were not saved: ${vr.message}. Open the item to add them again.")
                            return@launch
                        }
                    }
                    _menuState.update { it.copy(products = listOf(res.data) + it.products, isSubmitting = false) }
                    showMenuSuccess(if (_vendorLabels.value.isHotel) "Item added to menu" else "Product added")
                    onComplete(true, null)
                }
                is Resource.Error -> {
                    _menuState.update { it.copy(isSubmitting = false, errorMessage = res.message) }
                    onComplete(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    fun quickRestockProduct(productId: String, targetStock: Int = 100, onComplete: (Boolean, String?) -> Unit = { _, _ -> }) {
        val updates = mapOf(
            "stock_qty" to targetStock,
            "is_available" to true
        )
        updateProduct(productId, updates) { success, err ->
            if (success) {
                showMenuSuccess("Restocked item to $targetStock portions")
            }
            onComplete(success, err)
        }
    }

    fun restockZeroStockProducts(targetStock: Int = 100, onComplete: (Boolean, String?) -> Unit = { _, _ -> }) {
        val zeroItems = _menuState.value.products.filter { it.isSoldOut }
        if (zeroItems.isEmpty()) {
            showMenuSuccess("All items already have stock!")
            onComplete(true, null)
            return
        }
        viewModelScope.launch {
            _menuState.update { it.copy(isSubmitting = true, errorMessage = null, successMessage = null) }
            val updates = mapOf(
                "stock_qty" to targetStock,
                "is_available" to true
            )
            val results: List<Pair<String, Resource<Product>>> = coroutineScope {
                zeroItems.map { item ->
                    async { item.id to repository.updateProduct(item.id, updates) }
                }.awaitAll()
            }
            var successCount = 0
            var lastError: String? = null
            val updatedMap = mutableMapOf<String, Product>()
            for (entry in results) {
                val id = entry.first
                when (val res = entry.second) {
                    is Resource.Success<Product> -> {
                        successCount++
                        updatedMap[id] = res.data
                    }
                    is Resource.Error -> {
                        lastError = res.message
                    }
                    Resource.Loading -> {}
                }
            }
            if (updatedMap.isNotEmpty()) {
                _menuState.update { s ->
                    s.copy(products = s.products.map { p -> updatedMap[p.id] ?: p })
                }
            }
            _menuState.update {
                it.copy(
                    isSubmitting = false,
                    errorMessage = if (successCount == 0) lastError else null
                )
            }
            if (successCount > 0) showMenuSuccess("Restocked $successCount item(s) to $targetStock portions")
            onComplete(successCount > 0, lastError)
        }
    }

    fun updateProduct(productId: String, updates: Map<String, Any?>, onComplete: (Boolean, String?) -> Unit) {
        viewModelScope.launch {
            _menuState.update { it.copy(isSubmitting = true, errorMessage = null, successMessage = null) }
            when (val res = repository.updateProduct(productId, updates)) {
                is Resource.Success -> {
                    _menuState.update {
                        it.copy(
                            products = it.products.map { p -> if (p.id == productId) res.data else p },
                            isSubmitting = false
                        )
                    }
                    showMenuSuccess(if (_vendorLabels.value.isHotel) "Item updated" else "Product updated")
                    onComplete(true, null)
                }
                is Resource.Error -> {
                    _menuState.update { it.copy(isSubmitting = false, errorMessage = res.message) }
                    onComplete(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    /** One discount on all items of the store (0 removes it); reloads the menu and reports a short message. */
    fun discountAllItems(percent: Int, onDone: (Boolean, String) -> Unit) {
        viewModelScope.launch {
            when (val r = repository.setAllDiscount(percent)) {
                is Resource.Success -> {
                    loadMenu(forceRefresh = true)
                    val (n, skipped) = r.data
                    val extra = if (skipped > 0) " $skipped item(s) with sizes were not changed: set their offer price inside the item." else ""
                    onDone(true, (if (percent == 0) "Discount removed on $n item(s)." else "$percent% OFF applied on $n item(s).") + extra)
                }
                is Resource.Error -> onDone(false, r.message)
                Resource.Loading -> {}
            }
        }
    }

    /**
     * Imports products read from a sheet: creates the categories that do not exist yet, skips products already in the
     * catalogue (optional) and adds the rest 50 at a time. Progress and a final summary are reported back.
     */
    fun importProducts(
        rows: List<com.example.util.ProductSheetRow>,
        skipExisting: Boolean,
        onProgress: (done: Int, total: Int) -> Unit,
        onDone: (com.example.util.BulkImportResult) -> Unit
    ) {
        val vendorId = currentVendorId()
        if (vendorId == null) { onDone(com.example.util.BulkImportResult(0, 0, rows.size, listOf("Please log in again."))); return }
        val cityId = _profileState.value.vendor?.cityId ?: sessionManager.cachedVendor?.cityId
        viewModelScope.launch {
            val messages = ArrayList<String>()
            var created = 0; var skipped = 0; var failed = 0
            // 1) categories (matched by name, any letter case)
            val catIds = HashMap<String, String>()
            _menuState.value.categories.forEach { catIds[it.name.trim().lowercase()] = it.id }
            val defaultImage = _profileState.value.vendor?.bannerUrl?.takeIf { it.isNotBlank() }
                ?: _profileState.value.vendor?.logoUrl?.takeIf { it.isNotBlank() }
                ?: "https://images.unsplash.com/photo-1542838132-92c53300491e?w=400"
            for (name in rows.mapNotNull { it.category?.trim() }.filter { it.isNotEmpty() }.distinctBy { it.lowercase() }) {
                if (catIds.containsKey(name.lowercase())) continue
                when (val c = repository.createCategory(vendorId, name, defaultImage, cityId)) {
                    is Resource.Success -> { catIds[name.lowercase()] = c.data.id; _menuState.update { it.copy(categories = it.categories + c.data) } }
                    is Resource.Error -> messages.add("Category \"$name\" could not be created: ${c.message}")
                    Resource.Loading -> {}
                }
            }
            // 2) skip what is already there
            val existing = if (skipExisting) repository.getExistingProductKeys(vendorId) else emptySet()
            val toAdd = ArrayList<com.example.util.ProductSheetRow>()
            for (r in rows) {
                val key = r.name.trim().lowercase() + "|" + (r.unit ?: "").trim().lowercase()
                if (skipExisting && key in existing) skipped++ else toAdd.add(r)
            }
            onProgress(skipped, rows.size)
            // 3) add 50 at a time
            var done = skipped
            for (chunk in toAdd.chunked(50)) {
                val body = chunk.map { r ->
                    mapOf<String, Any?>(
                        "vendor_id" to vendorId,
                        "category_id" to r.category?.trim()?.lowercase()?.let { catIds[it] },
                        "name" to r.name,
                        "description" to r.description,
                        "price" to r.price,
                        "mrp" to r.mrp,
                        "unit" to (r.unit ?: "piece"),
                        "image_url" to r.imageUrl,
                        "stock_qty" to (r.stock ?: 100),
                        "min_order_qty" to (r.minOrderQty ?: 1),
                        "is_active" to true,
                        "is_available" to ((r.stock ?: 100) > 0)
                    )
                }
                when (val res = repository.createProductsBulk(body)) {
                    is Resource.Success -> created += chunk.size
                    is Resource.Error -> {
                        // one bad row must not lose the other 49: retry them one by one
                        for ((i, row) in body.withIndex()) {
                            when (val one = repository.createProductsBulk(listOf(row))) {
                                is Resource.Success -> created++
                                is Resource.Error -> { failed++; messages.add("Row ${chunk[i].rowNumber} (${chunk[i].name}): ${one.message}") }
                                Resource.Loading -> {}
                            }
                        }
                    }
                    Resource.Loading -> {}
                }
                done += chunk.size
                onProgress(done.coerceAtMost(rows.size), rows.size)
            }
            repository.invalidateLiveData()
            loadMenu(vendorId, forceRefresh = true)
            onDone(com.example.util.BulkImportResult(created, skipped, failed, messages))
        }
    }

    suspend fun loadProductVariants(productId: String): List<ProductVariant> =
        (repository.getProductVariants(productId) as? Resource.Success)?.data.orEmpty()

    /** More photos and details of a product for its page on the website. Null + message when it did not work. */
    fun loadProductDetails(productId: String, onDone: (ProductDetails?, String?) -> Unit) {
        viewModelScope.launch {
            repository.websiteRpc("vendor_get_product_details", mapOf("p_product_id" to productId)) { ProductDetails.parse(it) }
                .onSuccess { onDone(it, null) }.onFailure { onDone(null, it.message ?: "The details could not be opened.") }
        }
    }
    fun saveProductDetails(productId: String, details: ProductDetails, onDone: (String?) -> Unit) {
        viewModelScope.launch {
            repository.websiteRpc("vendor_save_product_details", details.toBody(productId)) { ProductDetails.parse(it) }
                .onSuccess { onDone(null) }.onFailure { onDone(it.message ?: "Not saved.") }
        }
    }

    /** Saves the sizes of an existing product (after the product itself was updated). */
    fun saveProductVariants(productId: String, rows: List<VariantInput>, onComplete: (Boolean, String?) -> Unit) {
        viewModelScope.launch {
            when (val r = repository.saveProductVariants(productId, rows)) {
                is Resource.Success -> onComplete(true, null)
                is Resource.Error -> onComplete(false, r.message)
                Resource.Loading -> {}
            }
        }
    }

    fun toggleProductActive(product: Product) {
        val newStatus = !product.isActive
        viewModelScope.launch {
            // Optimistic update
            _menuState.update {
                it.copy(products = it.products.map { p -> if (p.id == product.id) p.copy(isActive = newStatus) else p })
            }
            val updates = mapOf(
                "is_active" to newStatus,
                "is_available" to (newStatus && !product.isSoldOut)
            )
            when (val res = repository.updateProduct(product.id, updates)) {
                is Resource.Success -> {
                    _menuState.update {
                        it.copy(products = it.products.map { p -> if (p.id == product.id) res.data else p })
                    }
                }
                is Resource.Error -> {
                    // rollback
                    _menuState.update {
                        it.copy(products = it.products.map { p -> if (p.id == product.id) product else p }, errorMessage = res.message)
                    }
                }
                Resource.Loading -> {}
            }
        }
    }

    fun deleteProduct(productId: String, onComplete: (Boolean, String?) -> Unit) {
        viewModelScope.launch {
            _menuState.update { it.copy(isSubmitting = true, errorMessage = null, successMessage = null) }
            when (val res = repository.deleteProduct(productId)) {
                is Resource.Success -> {
                    _menuState.update {
                        it.copy(
                            products = it.products.filter { p -> p.id != productId },
                            isSubmitting = false
                        )
                    }
                    showMenuSuccess(if (_vendorLabels.value.isHotel) "Item deleted" else "Product deleted")
                    onComplete(true, null)
                }
                is Resource.Error -> {
                    _menuState.update { it.copy(isSubmitting = false, errorMessage = res.message) }
                    onComplete(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    // --- Orders (Rule 1: Paginated 20 at a time) ---
    fun loadOrders(vendorId: String? = null) {
        viewModelScope.launch {
            val vId = vendorId ?: currentVendorId() ?: return@launch
            // Keep the pages the vendor already loaded when the list is refreshed by polling.
            val pagesLoaded = (_ordersState.value.page + 1).coerceIn(1, 5)
            val limit = pagesLoaded * 20
            // Silent refresh: the list stays on screen while it updates (no spinner flash every few seconds)
            _ordersState.update { it.copy(isLoading = it.orders.isEmpty(), errorMessage = null) }
            when (val res = repository.getOrders(vId, limit = limit)) {
                is Resource.Success -> {
                    _ordersState.update { it.refreshed(res.data).copy(isLoading = false, errorMessage = null) }
                    LiveCache.saveOrders(vId, res.data.rows)
                    alertForNewConfirmedOrders(res.data.rows)
                }
                is Resource.Error -> {
                    if (res.code == 401) {
                        handleSessionExpired("Your session expired, please log in again")
                    } else {
                        _ordersState.update { it.copy(isLoading = false, errorMessage = res.message) }
                    }
                }
                Resource.Loading -> {}
            }
        }
    }

    /**
     * Rings the new-order alarm once for every confirmed order not announced yet.
     * Orders already announced by a push notification are skipped (see [OrderAlertTracker]).
     */
    private fun alertForNewConfirmedOrders(orders: List<Order>) {
        val newOrders = orders.filter {
            // a guest whom the waiters check first rings here only when nobody looked for 2 minutes
            (it.status?.lowercase() == "confirmed" || it.waitsForVendor) &&
                (!it.mustCheckGuest || com.example.util.OrderAge.minutesSince(it.created_at ?: "", System.currentTimeMillis()).let { m -> m != null && m >= 2 }) &&
                OrderAlertTracker.markIfNew(if (it.mustCheckGuest) "late:" + it.id else it.id)
        }
        if (newOrders.isEmpty()) return

        val first = newOrders.first()
        val orderLabel = first.orderNumber ?: first.id.take(6).uppercase()
        _inAppOrderAlert.value = if (newOrders.size == 1) {
            "🛎️ New Order #$orderLabel - Please Prepare!"
        } else {
            "🛎️ ${newOrders.size} New Orders - Please Prepare!"
        }
        if (sessionManager.isSoundAlertEnabled && isAppInForeground) {
            OrderAlarmService.startAlarm(
                getApplication(),
                first.id,
                "New Order - Please Prepare",
                "Order #$orderLabel is waiting. Tap to open."
            )
        }
    }

    fun loadMoreOrders() {
        val vId = currentVendorId() ?: return
        val currentState = _ordersState.value
        if (!currentState.canLoadMore || currentState.isLoadingMore || currentState.isLoading) return

        viewModelScope.launch {
            _ordersState.update { it.copy(isLoadingMore = true) }
            when (val res = repository.getOrders(vId, limit = 20, after = currentState.next)) {
                is Resource.Success -> {
                    _ordersState.update {
                        if (it.next != currentState.next) it.copy(orders = it.with(res.data.rows), isLoadingMore = false) // the list was refreshed meanwhile
                        else it.copy(orders = it.with(res.data.rows), page = it.page + 1, next = res.data.next, canLoadMore = res.data.more, isLoadingMore = false)
                    }
                }
                is Resource.Error -> {
                    _ordersState.update { it.copy(isLoadingMore = false) }
                }
                Resource.Loading -> {}
            }
        }
    }

    fun setOrdersSearchQuery(query: String) {
        _ordersState.update { it.copy(searchQuery = query) }
        findOrders()
    }

    private var ordersFindJob: Job? = null

    /** A chip or a search on the Orders screen: the server finds the orders that the list has not reached yet. */
    private fun findOrders() {
        ordersFindJob?.cancel()
        _ordersState.update { it.copy(isFinding = false) }
        val vId = currentVendorId() ?: return
        val s = _ordersState.value
        val number = s.searchQuery.trim()
        if (!s.canLoadMore || (s.activeFilter == "ALL" && number.length < 2)) return
        ordersFindJob = viewModelScope.launch {
            _ordersState.update { it.copy(isFinding = true) }
            val found = if (number.length >= 2) repository.findOrders(vId, number = number) else when (s.activeFilter) {
                "SCHEDULED" -> repository.findOrders(vId, "in.(confirmed,preparing,ready,out_for_delivery)", scheduledOnly = true)
                "CONFIRMED" -> repository.findOrders(vId, "in.(pending,confirmed)")
                else -> repository.findOrders(vId, "eq.${s.activeFilter.lowercase()}")
            }
            _ordersState.update { it.copy(orders = it.with(found), isFinding = false) }
        }
    }

    fun selectOrder(order: Order?) {
        _ordersState.update { it.copy(selectedOrder = order, selectedOrderHistory = emptyList(), isLoadingHistory = order != null) }
        if (order != null) {
            OrderAlarmService.stopAlarm(getApplication())
            viewModelScope.launch {
                when (val historyRes = repository.getOrderStatusHistory(order.id)) {
                    is Resource.Success -> {
                        _ordersState.update { it.copy(selectedOrderHistory = historyRes.data, isLoadingHistory = false) }
                    }
                    is Resource.Error -> {
                        _ordersState.update { it.copy(isLoadingHistory = false) }
                    }
                    Resource.Loading -> {}
                }
            }
        }
    }

    fun setOrdersFilter(filter: String) {
        _ordersState.update { it.copy(activeFilter = filter) }
        findOrders()
    }

    /** The store cannot give this item: the server updates the order total, the refund and tells the customer and the delivery partner. */
    fun rejectOrderItem(itemId: String, reason: String?, onComplete: (Boolean, String?) -> Unit) {
        if (_ordersState.value.isUpdating) return
        _ordersState.update { it.copy(isUpdating = true, errorMessage = null) }
        viewModelScope.launch {
            when (val res = repository.rejectOrderItem(itemId, reason)) {
                is Resource.Success -> {
                    _ordersState.update { it.copy(isUpdating = false) }
                    val cancelled = res.data.optBoolean("cancelled", false)
                    if (cancelled) _ordersState.update { it.copy(selectedOrder = null) }
                    loadOrders()
                    loadDashboard()
                    onComplete(true, if (cancelled) "All items were unavailable, so the order is cancelled" else null)
                }
                is Resource.Error -> {
                    _ordersState.update { it.copy(isUpdating = false, errorMessage = res.message) }
                    onComplete(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    /**
     * Vendor actions: "confirmed" -> "preparing" (Start Preparing) or "confirmed" -> "cancelled".
     * The update is applied only if the order is still in [fromStatus] on the server.
     */
    fun updateOrderStatus(
        orderId: String,
        fromStatus: String,
        newStatus: String,
        onComplete: (Boolean, String?) -> Unit
    ) {
        if (_ordersState.value.isUpdating) return
        _ordersState.update { it.copy(isUpdating = true, errorMessage = null) }
        OrderAlarmService.stopAlarm(getApplication())
        viewModelScope.launch {
            when (val res = repository.updateOrderStatus(orderId, newStatus, fromStatus)) {
                is Resource.Success -> {
                    _ordersState.update {
                        it.copy(
                            orders = it.orders.map { o -> if (o.id == orderId) o.copy(status = newStatus) else o },
                            selectedOrder = if (it.selectedOrder?.id == orderId) it.selectedOrder.copy(status = newStatus) else it.selectedOrder,
                            isUpdating = false
                        )
                    }
                    if (_inAppOrderAlert.value != null &&
                        _ordersState.value.orders.none { o -> o.status?.lowercase() == "confirmed" }
                    ) {
                        _inAppOrderAlert.value = null
                    }
                    loadDashboard()
                    if (_ordersState.value.selectedOrder?.id == orderId) {
                        val historyRes = repository.getOrderStatusHistory(orderId)
                        if (historyRes is Resource.Success) {
                            _ordersState.update { it.copy(selectedOrderHistory = historyRes.data) }
                        }
                    }
                    onComplete(true, null)
                }
                is Resource.Error -> {
                    _ordersState.update { it.copy(isUpdating = false, errorMessage = res.message) }
                    if (res.code == 409) loadOrders()
                    onComplete(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    // --- Earnings & Withdrawals (Rule 1: Paginated 20 at a time, Rule 4: Parallel Fetching) ---
    fun loadEarnings(vendorId: String? = null) {
        viewModelScope.launch {
            val vId = vendorId ?: currentVendorId() ?: return@launch
            _earningsState.update { it.copy(isLoading = true, errorMessage = null) }
            try {
                coroutineScope {
                    val walletDeferred = async { repository.getVendorWallet() }
                    val txDeferred = async { repository.getWalletTransactions(vId, limit = 20) }
                    val payDeferred = async { repository.getPayouts(vId, limit = 20) }
                    val withDeferred = async { repository.getWithdrawals(vId, limit = 50, offset = 0) }
                    val vendorDeferred = async { repository.fetchVendorProfile() }
                    val bankDeferred = async { repository.getBankDetails(vId) }

                    val walletRes = walletDeferred.await()
                    val txRes = txDeferred.await()
                    val payRes = payDeferred.await()
                    val withRes = withDeferred.await()
                    val vendorRes = vendorDeferred.await()
                    val bankRes = bankDeferred.await()

                    if (walletRes.code == 401 || txRes.code == 401 || payRes.code == 401 || withRes.code == 401) {
                        handleSessionExpired("Your session expired, please log in again")
                        return@coroutineScope
                    }

                    if (txRes is Resource.Error) {
                        _earningsState.update { it.copy(isLoading = false, errorMessage = txRes.message) }
                        return@coroutineScope
                    }
                    if (withRes is Resource.Error) {
                        _earningsState.update { it.copy(isLoading = false, errorMessage = withRes.message) }
                        return@coroutineScope
                    }

                    val txs = if (txRes is Resource.Success) txRes.data else _earningsState.value.walletTransactions
                    val pays = if (payRes is Resource.Success) payRes.data else _earningsState.value.payouts
                    val withs = if (withRes is Resource.Success) withRes.data else _earningsState.value.withdrawals

                    val inProgressList = withs.filter { it.status.lowercase() in listOf("pending", "approved") }
                    val inProgressSum = inProgressList.sumOf { it.amount }

                    // 3.1: Fallback 20 transactions sum hatao. Fail hone par purana balance dikhao (agar hai) aur error/retry dikhao
                    val prevBalance = _earningsState.value.runningBalance
                    val prevHasValid = _earningsState.value.hasValidWalletBalance
                    val (balance, isWalletError, hasValidBalance) = if (walletRes is Resource.Success) {
                        Triple(walletRes.data.balance, false, true)
                    } else {
                        Triple(prevBalance, true, prevHasValid)
                    }

                    val available = (balance - inProgressSum).coerceAtLeast(0.0)

                    val vendor = if (vendorRes is Resource.Success) vendorRes.data else (_authUiState.value as? AuthUiState.Authenticated)?.vendor ?: sessionManager.cachedVendor
                    val commPercent = vendor?.commissionPercent?.takeIf { it > 0.0 } ?: 25.0

                    _earningsState.update {
                        it.copy(
                            bankDetails = if (bankRes is Resource.Success) bankRes.data else it.bankDetails,
                            isBankDetailsLoaded = bankRes is Resource.Success || it.isBankDetailsLoaded,
                            walletTransactions = txs,
                            payouts = pays,
                            withdrawals = withs,
                            runningBalance = balance,
                            hasValidWalletBalance = hasValidBalance,
                            isWalletBalanceError = isWalletError,
                            walletErrorMessage = if (isWalletError) "Could not update wallet balance from server" else null,
                            inProgressWithdrawalsSum = inProgressSum,
                            availableToWithdraw = available,
                            withdrawalRules = (walletRes as? Resource.Success)?.data?.rules ?: it.withdrawalRules,
                            commissionPercent = commPercent,
                            activeWithdrawalInProgress = inProgressList.firstOrNull(),
                            page = 0,
                            canLoadMoreTransactions = (txRes as? Resource.Success)?.data?.size?.let { s -> s >= 20 } ?: false,
                            isLoadingMoreTransactions = false,
                            isLoading = false,
                            errorMessage = when {
                                isWalletError && !hasValidBalance -> "Wallet balance unavailable. Tap to retry."
                                else -> null
                            }
                        )
                    }

                    if (!isWalletError) {
                        // Keep dashboard balance in sync with total server balance
                        _dashboardState.update { it.copy(walletBalance = balance, hasValidWalletBalance = true, isWalletBalanceError = false) }
                    }
                }
            } catch (e: Exception) {
                _earningsState.update { it.copy(isLoading = false, errorMessage = e.localizedMessage ?: "Failed to load earnings") }
            }
        }
    }

    fun loadMoreTransactions() {
        val vId = currentVendorId() ?: return
        val currentState = _earningsState.value
        if (!currentState.canLoadMoreTransactions || currentState.isLoadingMoreTransactions || currentState.isLoading) return

        viewModelScope.launch {
            _earningsState.update { it.copy(isLoadingMoreTransactions = true) }
            val nextPage = currentState.page + 1
            val last = currentState.walletTransactions.lastOrNull()
            when (val res = repository.getWalletTransactions(vId, limit = 20, after = PageCursor.of(last?.createdAt, last?.id))) {
                is Resource.Success -> {
                    val newItems = res.data
                    val combined = (currentState.walletTransactions + newItems).distinctBy { it.id }
                    _earningsState.update {
                        it.copy(
                            walletTransactions = combined,
                            page = nextPage,
                            canLoadMoreTransactions = newItems.size >= 20,
                            isLoadingMoreTransactions = false
                        )
                    }
                }
                is Resource.Error -> {
                    _earningsState.update { it.copy(isLoadingMoreTransactions = false) }
                }
                Resource.Loading -> {}
            }
        }
    }

    fun requestWithdrawal(amount: Double, onComplete: (Boolean, String?) -> Unit) {
        val vendor = (_authUiState.value as? AuthUiState.Authenticated)?.vendor
            ?: sessionManager.cachedVendor ?: return
        val currentState = _earningsState.value

        if (currentState.isSubmittingWithdrawal) return

        val amountBigDecimal = CurrencyFormatter.toBigDecimal(amount) ?: BigDecimal.ZERO
        val availableBigDecimal = CurrencyFormatter.toBigDecimal(currentState.availableToWithdraw) ?: BigDecimal.ZERO

        // Only one open request in progress allowed
        if (currentState.activeWithdrawalInProgress != null) {
            val msg = "You already have a withdrawal request of ${CurrencyFormatter.format(currentState.activeWithdrawalInProgress.amount)} in progress. Please wait for City Admin to process it before requesting another."
            _earningsState.update { it.copy(errorMessage = msg) }
            onComplete(false, msg)
            return
        }

        // The server refuses withdrawals without a payout account; say so before calling it.
        if (currentState.isBankDetailsLoaded && currentState.bankDetails == null) {
            val msg = NO_PAYOUT_ACCOUNT_MESSAGE
            _earningsState.update { it.copy(errorMessage = msg) }
            onComplete(false, msg)
            return
        }

        if (amountBigDecimal <= BigDecimal.ZERO) {
            val msg = "Withdrawal amount must be greater than 0"
            _earningsState.update { it.copy(errorMessage = msg) }
            onComplete(false, msg)
            return
        }

        currentState.withdrawalRules?.let { r ->
            val rulesMsg = when {
                !r.canWithdrawToday -> "Withdrawals are accepted on ${r.daysText} only."
                r.minWithdrawal > 0 && amount < r.minWithdrawal -> "The minimum withdrawal is ${CurrencyFormatter.format(r.minWithdrawal)}."
                r.maxWithdrawal != null && amount > r.maxWithdrawal -> "You can withdraw at most ${CurrencyFormatter.format(r.maxWithdrawal)} at a time."
                else -> null
            }
            if (rulesMsg != null) {
                _earningsState.update { it.copy(errorMessage = rulesMsg) }
                onComplete(false, rulesMsg)
                return
            }
        }

        if (amountBigDecimal > availableBigDecimal) {
            val msg = "Withdrawal amount ${CurrencyFormatter.format(amountBigDecimal)} exceeds available balance ${CurrencyFormatter.format(availableBigDecimal)}"
            _earningsState.update { it.copy(errorMessage = msg) }
            onComplete(false, msg)
            return
        }

        // Button submit hote hi synchronously disable ho
        _earningsState.update { it.copy(isSubmittingWithdrawal = true, errorMessage = null, successMessage = null) }

        viewModelScope.launch {
            when (val res = repository.requestWithdrawal(amountBigDecimal.toDouble())) {
                is Resource.Success -> {
                    _earningsState.update {
                        it.copy(
                            withdrawals = listOf(res.data) + it.withdrawals.filter { w -> w.id != res.data.id },
                            activeWithdrawalInProgress = res.data,
                            isSubmittingWithdrawal = false
                        )
                    }
                    showEarningsSuccess("Withdrawal request submitted for approval")
                    loadEarnings(vendor.id)
                    onComplete(true, null)
                }
                is Resource.Error -> {
                    // A timeout can hide a request that was actually created: check before reporting failure.
                    val checkRes = repository.getWithdrawals(vendor.id, limit = 5, offset = 0)
                    val created = (checkRes as? Resource.Success)?.data?.firstOrNull { w ->
                        w.status.lowercase() == "pending" && Math.abs(w.amount - amountBigDecimal.toDouble()) < 0.01
                    }
                    if (res.code == null && created != null) {
                        _earningsState.update { it.copy(isSubmittingWithdrawal = false) }
                        showEarningsSuccess("Withdrawal request submitted for approval")
                        loadEarnings(vendor.id)
                        onComplete(true, null)
                    } else {
                        _earningsState.update { it.copy(isSubmittingWithdrawal = false, errorMessage = res.message) }
                        onComplete(false, res.message)
                    }
                }
                Resource.Loading -> {}
            }
        }
    }

    /**
     * Saves the hotel's bank account or UPI ID. Any change resets verification on the server,
     * so the City Admin has to verify it again. Server validation messages are shown as-is.
     */
    fun saveBankDetails(
        payoutMethod: String,
        accountHolderName: String,
        accountNumber: String?,
        ifscCode: String?,
        bankName: String?,
        upiId: String?,
        onComplete: (Boolean, String?) -> Unit
    ) {
        if (_earningsState.value.isSavingBankDetails) return
        _earningsState.update { it.copy(isSavingBankDetails = true) }
        viewModelScope.launch {
            when (val res = repository.saveBankDetails(payoutMethod, accountHolderName, accountNumber, ifscCode, bankName, upiId)) {
                is Resource.Success -> {
                    _earningsState.update {
                        it.copy(
                            bankDetails = res.data,
                            isBankDetailsLoaded = true,
                            isSavingBankDetails = false,
                            errorMessage = if (it.errorMessage == NO_PAYOUT_ACCOUNT_MESSAGE) null else it.errorMessage
                        )
                    }
                    showEarningsSuccess("Payout details saved. City Admin will verify them.")
                    onComplete(true, null)
                }
                is Resource.Error -> {
                    _earningsState.update { it.copy(isSavingBankDetails = false) }
                    if (res.code == 401) {
                        handleSessionExpired("Your session expired, please log in again")
                    }
                    onComplete(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    private fun showEarningsSuccess(message: String) {
        _earningsState.update { it.copy(successMessage = message) }
        viewModelScope.launch {
            delay(4_000L)
            _earningsState.update { if (it.successMessage == message) it.copy(successMessage = null) else it }
        }
    }

    // --- Reviews (Rule 1: Paginated 20 at a time) ---
    fun loadReviews(vendorId: String? = null) {
        viewModelScope.launch {
            val vId = vendorId ?: currentVendorId() ?: return@launch
            _reviewsState.update { it.copy(isLoading = true, errorMessage = null) }
            when (val res = repository.getReviews(vId, limit = 20)) {
                is Resource.Success -> {
                    val reviews = res.data
                    val avg = if (reviews.isNotEmpty()) reviews.map { it.rating }.average() else 0.0
                    _reviewsState.update {
                        it.copy(
                            reviews = reviews,
                            averageRating = if (avg.isNaN()) 0.0 else avg,
                            totalCount = reviews.size,
                            page = 0,
                            canLoadMore = reviews.size >= 20,
                            isLoadingMore = false,
                            isLoading = false,
                            errorMessage = null
                        )
                    }
                }
                is Resource.Error -> {
                    if (res.code == 401) {
                        handleSessionExpired("Your session expired, please log in again")
                    } else {
                        _reviewsState.update { it.copy(isLoading = false, errorMessage = res.message) }
                    }
                }
                Resource.Loading -> {}
            }
        }
    }

    fun loadMoreReviews() {
        val vId = currentVendorId() ?: return
        val currentState = _reviewsState.value
        if (!currentState.canLoadMore || currentState.isLoadingMore || currentState.isLoading) return

        viewModelScope.launch {
            _reviewsState.update { it.copy(isLoadingMore = true) }
            val nextPage = currentState.page + 1
            val last = currentState.reviews.lastOrNull()
            when (val res = repository.getReviews(vId, limit = 20, after = PageCursor.of(last?.createdAt, last?.id))) {
                is Resource.Success -> {
                    val newItems = res.data
                    val combined = (currentState.reviews + newItems).distinctBy { it.id }
                    val avg = if (combined.isNotEmpty()) combined.map { it.rating }.average() else 0.0
                    _reviewsState.update {
                        it.copy(
                            reviews = combined,
                            averageRating = if (avg.isNaN()) 0.0 else avg,
                            totalCount = combined.size,
                            page = nextPage,
                            canLoadMore = newItems.size >= 20,
                            isLoadingMore = false
                        )
                    }
                }
                is Resource.Error -> {
                    _reviewsState.update { it.copy(isLoadingMore = false) }
                }
                Resource.Loading -> {}
            }
        }
    }

    // --- Store Profile & Operating Hours ---
    fun loadProfile() {
        viewModelScope.launch {
            _profileState.update { it.copy(isLoading = true, errorMessage = null) }
            when (val res = repository.fetchVendorProfile()) {
                is Resource.Success -> {
                    _profileState.update { it.copy(vendor = res.data, isLoading = false, errorMessage = null) }
                    processVendorStatus(res.data, loadData = false)
                    loadOperatingHours(res.data.id)
                }
                is Resource.Error -> {
                    if (res.code == 401) {
                        handleSessionExpired("Your session expired, please log in again")
                    } else {
                        _profileState.update { it.copy(isLoading = false, errorMessage = res.message) }
                    }
                }
                Resource.Loading -> {}
            }
        }
    }

    fun updateVendorProfile(
        name: String,
        ownerName: String?,
        phone: String?,
        address: String?,
        latitude: Double?,
        longitude: Double?,
        openingTime: String?,
        closingTime: String?,
        bannerUrl: String?,
        cityId: String? = null,
        onComplete: (Boolean, String?) -> Unit
    ) {
        updateStoreProfile(name, ownerName, phone, address, latitude, longitude, openingTime, closingTime, bannerUrl, cityId, onComplete)
    }

    fun updateStoreProfile(
        name: String,
        ownerName: String?,
        phone: String?,
        address: String?,
        latitude: Double?,
        longitude: Double?,
        openingTime: String?,
        closingTime: String?,
        bannerUrl: String?,
        cityId: String? = null,
        onComplete: (Boolean, String?) -> Unit
    ) {
        val vendorId = currentVendorId() ?: return
        viewModelScope.launch {
            _profileState.update { it.copy(isSaving = true, errorMessage = null, successMessage = null) }

            // Ensure vendor's current city_id is carried over, never null
            val resolvedCityId = cityId?.ifBlank { null }
                ?: _profileState.value.vendor?.cityId
                ?: sessionManager.cachedVendor?.cityId

            when (val res = repository.updateStoreProfile(
                vendorId = vendorId,
                name = name,
                ownerName = ownerName,
                phone = phone,
                address = address,
                latitude = latitude,
                longitude = longitude,
                openingTime = openingTime,
                closingTime = closingTime,
                bannerUrl = bannerUrl,
                cityId = resolvedCityId
            )) {
                is Resource.Success -> {
                    _profileState.update { it.copy(vendor = res.data, isSaving = false, successMessage = "Store profile updated successfully", errorMessage = null) }
                    _authUiState.value = AuthUiState.Authenticated(res.data)
                    onComplete(true, null)
                }
                is Resource.Error -> {
                    _profileState.update { it.copy(isSaving = false, errorMessage = res.message, successMessage = null) }
                    onComplete(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    fun loadOperatingHours(vendorId: String? = null) {
        viewModelScope.launch {
            val vId = vendorId ?: currentVendorId() ?: return@launch
            when (val res = repository.getOperatingHours(vId)) {
                is Resource.Success -> _profileState.update { it.copy(operatingHours = res.data) }
                is Resource.Error -> {}
                Resource.Loading -> {}
            }
        }
    }

    fun addOperatingHour(
        startTime: String,
        endTime: String,
        isActive: Boolean = true,
        isClosed: Boolean = false,
        dayOfWeek: String? = null,
        onComplete: (Boolean, String?) -> Unit = { _, _ -> }
    ) {
        val vendorId = currentVendorId()
        if (vendorId.isNullOrBlank()) {
            val errMsg = "Active vendor profile not found. Please ensure you are logged in."
            _profileState.update { it.copy(errorMessage = errMsg) }
            onComplete(false, errMsg)
            return
        }
        viewModelScope.launch {
            _profileState.update { it.copy(errorMessage = null) }
            when (val res = repository.addOperatingHour(vendorId, startTime, endTime, isActive)) {
                is Resource.Success -> {
                    val saved = if (dayOfWeek != null) res.data.copy(dayOfWeek = dayOfWeek) else res.data
                    _profileState.update { it.copy(operatingHours = it.operatingHours + saved, successMessage = "Operating hour slot added") }
                    onComplete(true, null)
                }
                is Resource.Error -> {
                    android.util.Log.e("VendorViewModel", "Add operating hour error: ${res.message}")
                    _profileState.update { it.copy(errorMessage = res.message) }
                    onComplete(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    fun updateOperatingHour(
        id: String,
        startTime: String,
        endTime: String,
        isActive: Boolean = true,
        isClosed: Boolean = false,
        dayOfWeek: String? = null,
        onComplete: (Boolean, String?) -> Unit = { _, _ -> }
    ) {
        viewModelScope.launch {
            _profileState.update { it.copy(errorMessage = null) }
            when (val res = repository.updateOperatingHour(id, startTime, endTime, isActive)) {
                is Resource.Success -> {
                    val saved = if (dayOfWeek != null) res.data.copy(dayOfWeek = dayOfWeek) else res.data
                    _profileState.update {
                        it.copy(
                            operatingHours = it.operatingHours.map { h -> if (h.id == id) saved else h },
                            successMessage = "Operating hour slot updated"
                        )
                    }
                    onComplete(true, null)
                }
                is Resource.Error -> {
                    android.util.Log.e("VendorViewModel", "Update operating hour error: ${res.message}")
                    _profileState.update { it.copy(errorMessage = res.message) }
                    onComplete(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    fun toggleOperatingHourActive(hour: OperatingHour) {
        val newActive = !hour.isActive
        viewModelScope.launch {
            // Optimistic update
            _profileState.update {
                it.copy(operatingHours = it.operatingHours.map { h -> if (h.id == hour.id) h.copy(isActive = newActive) else h })
            }
            when (val res = repository.toggleOperatingHourActive(hour.id, newActive)) {
                is Resource.Success -> {}
                is Resource.Error -> {
                    // Revert
                    _profileState.update {
                        it.copy(operatingHours = it.operatingHours.map { h -> if (h.id == hour.id) hour else h }, errorMessage = res.message)
                    }
                }
                Resource.Loading -> {}
            }
        }
    }

    fun deleteOperatingHour(id: String, onComplete: ((Boolean, String?) -> Unit)? = null) {
        viewModelScope.launch {
            when (val res = repository.deleteOperatingHour(id)) {
                is Resource.Success -> {
                    _profileState.update { it.copy(operatingHours = it.operatingHours.filter { h -> h.id != id }, successMessage = "Operating hour slot deleted") }
                    onComplete?.invoke(true, null)
                }
                is Resource.Error -> {
                    _profileState.update { it.copy(errorMessage = res.message) }
                    onComplete?.invoke(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    // --- FCM Push Notification Registration ---
    private fun isEmulatorOrPlayServicesUnavailable(): Boolean {
        val isEmulator = (Build.FINGERPRINT.startsWith("generic")
                || Build.FINGERPRINT.startsWith("unknown")
                || Build.FINGERPRINT.contains("test-keys")
                || Build.MODEL.contains("google_sdk")
                || Build.MODEL.contains("Emulator")
                || Build.MODEL.contains("Android SDK built for x86")
                || Build.MODEL.contains("Cuttlefish")
                || Build.MANUFACTURER.contains("Genymotion")
                || (Build.BRAND.startsWith("generic") && Build.DEVICE.startsWith("generic"))
                || (Build.BRAND.startsWith("google") && Build.DEVICE.contains("generic"))
                || "google_sdk" == Build.PRODUCT
                || Build.PRODUCT.contains("sdk")
                || Build.PRODUCT.contains("emulator")
                || Build.HARDWARE.contains("goldfish")
                || Build.HARDWARE.contains("ranchu")
                || Build.HARDWARE.contains("cutf"))

        if (isEmulator) return true

        return try {
            val code = GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(getApplication())
            code != ConnectionResult.SUCCESS
        } catch (_: Throwable) {
            true
        }
    }

    private var fcmRegistrationRetryCount = 0
    private var isFcmRegistering = false

    fun registerClientFcmToken(vendor: Vendor) {
        val email = sessionManager.userEmail ?: "${vendor.id}@sndmart.vendor"

        if (isFcmRegistering) {
            android.util.Log.d("VendorViewModel", "FCM token registration already in progress")
            return
        }

        viewModelScope.launch {
            isFcmRegistering = true
            try {
                // Fetch real Firebase token without fake fallback
                val token = kotlinx.coroutines.suspendCancellableCoroutine<String?> { cont ->
                    try {
                        FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                            if (task.isSuccessful && !task.result.isNullOrBlank()) {
                                if (cont.isActive) cont.resume(task.result, null)
                            } else {
                                android.util.Log.w("VendorViewModel", "FCM token retrieval failed: ${task.exception?.message}")
                                if (cont.isActive) cont.resume(null, null)
                            }
                        }
                    } catch (t: Throwable) {
                        android.util.Log.e("VendorViewModel", "FirebaseMessaging token exception", t)
                        if (cont.isActive) cont.resume(null, null)
                    }
                }

                if (!token.isNullOrBlank()) {
                    sessionManager.fcmToken = token
                    _profileState.update { it.copy(fcmToken = token) }

                    when (val res = repository.registerFcmToken(vendor.id, email, token)) {
                        is Resource.Success -> {
                            android.util.Log.i("VendorViewModel", "FCM token registered successfully for vendor ${vendor.id}")
                            fcmRegistrationRetryCount = 0
                            _profileState.update { it.copy(isFcmRegistered = true) }
                            val hasPerm = _dashboardState.value.hasNotificationPermission
                            _dashboardState.update {
                                it.copy(
                                    isOrderAlertsOn = hasPerm,
                                    orderAlertsOffReason = if (hasPerm) null else "Notification permission denied"
                                )
                            }
                        }
                        is Resource.Error -> {
                            android.util.Log.e("VendorViewModel", "Failed to register FCM token with backend: ${res.message}")
                            _profileState.update { it.copy(isFcmRegistered = false) }
                            val hasPerm = _dashboardState.value.hasNotificationPermission
                            val reason = if (!hasPerm) "Notification permission denied" else "Push token not registered on server"
                            _dashboardState.update {
                                it.copy(
                                    isOrderAlertsOn = false,
                                    orderAlertsOffReason = reason
                                )
                            }
                            retryFcmRegistrationIfNeeded(vendor)
                        }
                        Resource.Loading -> {}
                    }
                } else {
                    android.util.Log.w("VendorViewModel", "No valid FCM token obtained. Order alerts: OFF")
                    _profileState.update { it.copy(isFcmRegistered = false) }
                    val hasPerm = _dashboardState.value.hasNotificationPermission
                    val reason = if (!hasPerm) "Notification permission denied" else "Push token not registered on server"
                    _dashboardState.update {
                        it.copy(
                            isOrderAlertsOn = false,
                            orderAlertsOffReason = reason
                        )
                    }
                    retryFcmRegistrationIfNeeded(vendor)
                }
            } catch (e: Exception) {
                android.util.Log.e("VendorViewModel", "Exception during FCM registration", e)
                _profileState.update { it.copy(isFcmRegistered = false) }
                val hasPerm = _dashboardState.value.hasNotificationPermission
                val reason = if (!hasPerm) "Notification permission denied" else "Push token not registered on server"
                _dashboardState.update {
                    it.copy(
                        isOrderAlertsOn = false,
                        orderAlertsOffReason = reason
                    )
                }
                retryFcmRegistrationIfNeeded(vendor)
            } finally {
                isFcmRegistering = false
            }
        }
    }

    private fun retryFcmRegistrationIfNeeded(vendor: Vendor) {
        if (fcmRegistrationRetryCount < 3) {
            fcmRegistrationRetryCount++
            android.util.Log.i("VendorViewModel", "Scheduling FCM registration retry #$fcmRegistrationRetryCount in 30 seconds")
            viewModelScope.launch {
                delay(30_000L)
                registerClientFcmToken(vendor)
            }
        } else {
            android.util.Log.w("VendorViewModel", "Max FCM registration retries (3) reached. Order alerts remain OFF.")
        }
    }

    fun sendTestAlert(onResult: (Boolean, String) -> Unit) {
        viewModelScope.launch {
            _dashboardState.update { it.copy(isSendingTestAlert = true) }
            when (val res = repository.sendTestAlert()) {
                is Resource.Success -> {
                    val data = res.data
                    _dashboardState.update { it.copy(isSendingTestAlert = false) }
                    if (data.sent) {
                        onResult(true, "Test sent - you should hear the alarm in a few seconds")
                    } else {
                        if (data.reason == "no_device_registered") {
                            val cachedVendor = sessionManager.cachedVendor
                            if (cachedVendor != null) {
                                syncDeviceRegistration(cachedVendor, takeOver = false)
                            }
                            onResult(false, "This phone is not registered for alerts")
                        } else {
                            onResult(false, "Test alert not sent: ${data.reason ?: "Unknown reason"}")
                        }
                    }
                }
                is Resource.Error -> {
                    _dashboardState.update { it.copy(isSendingTestAlert = false) }
                    onResult(false, res.message)
                }
                Resource.Loading -> {}
            }
        }
    }

    fun updateNotificationPermissionStatus(granted: Boolean) {
        val isRegistered = _profileState.value.isFcmRegistered
        val alertsOn = granted && isRegistered
        val reason = when {
            !granted -> "Notification permission denied"
            !isRegistered -> "Push token not registered on server"
            else -> null
        }
        _dashboardState.update {
            it.copy(
                hasNotificationPermission = granted,
                isOrderAlertsOn = alertsOn,
                orderAlertsOffReason = reason
            )
        }
    }

    fun updateBatteryOptimizationWarning(isIgnoring: Boolean) {
        _dashboardState.update { it.copy(showBatteryOptimizationWarning = !isIgnoring) }
    }

    fun dismissAutostartTip() {
        sessionManager.hasSeenAutostartTip = true
        _dashboardState.update { it.copy(showAutostartTipDialog = false) }
    }

    fun checkAndShowAutostartTip() {
        if (!sessionManager.hasSeenAutostartTip) {
            val manufacturer = Build.MANUFACTURER.lowercase(Locale.ROOT)
            val isOemNeedingAutostart = manufacturer.contains("xiaomi") ||
                    manufacturer.contains("redmi") ||
                    manufacturer.contains("poco") ||
                    manufacturer.contains("vivo") ||
                    manufacturer.contains("oppo") ||
                    manufacturer.contains("realme") ||
                    manufacturer.contains("huawei") ||
                    manufacturer.contains("samsung")
            if (isOemNeedingAutostart) {
                _dashboardState.update { it.copy(showAutostartTipDialog = true) }
            }
        }
    }

    // --- Sound Alert Preference ---
    fun toggleSoundAlert(enabled: Boolean) {
        sessionManager.isSoundAlertEnabled = enabled
        _profileState.update { it.copy(isSoundAlertEnabled = enabled) }
        if (!enabled) {
            OrderAlarmService.stopAlarm(getApplication())
        }
    }

    /** Plays the same alarm a real order uses, so the vendor can check the volume. */
    fun testSoundAlert() {
        OrderAlarmService.startAlarm(
            getApplication(),
            "test",
            "Test Order Alert",
            "This is how a new order will sound."
        )
    }

    fun clearOrderAlert() {
        _inAppOrderAlert.value = null
        OrderAlarmService.stopAlarm(getApplication())
    }

    /**
     * Single-device login. A fresh login ([takeOver]) registers this phone as the account's only
     * device (the previous phone gets a logout push). On app start/resume the phone first checks
     * that no other phone has logged in since, so an old phone never takes the account back.
     */
    fun syncDeviceRegistration(vendor: Vendor, takeOver: Boolean) {
        if (takeOver) {
            registerClientFcmToken(vendor)
            return
        }
        viewModelScope.launch {
            when (val res = repository.isThisDeviceActive()) {
                is Resource.Success -> {
                    if (res.data) registerClientFcmToken(vendor) else forceLogoutThisDevice()
                }
                is Resource.Error -> {
                    if (res.code == 401) handleSessionExpired("Your session expired, please log in again")
                }
                Resource.Loading -> {}
            }
        }
    }

    private val pulse = PulseWatch()
    private val _ordersChanged = MutableStateFlow(0)
    /** Goes up when orders changed, so that an open dashboard loads its numbers again. */
    val ordersChanged: StateFlow<Int> = _ordersChanged.asStateFlow()

    /**
     * Asks the server in one small call if an order or a price request changed, and loads only that again.
     * Returns false (and logs out) when this phone is no longer the account's active device.
     */
    private suspend fun checkForChanges(vendorId: String): Boolean {
        if (!sessionManager.isLoggedIn) {
            // Session was ended in the background, e.g. by the "logged in elsewhere" push.
            handleSessionExpired(sessionManager.sessionExpiredMessage ?: DeviceSession.OTHER_DEVICE_MESSAGE)
            return false
        }
        // Only a phone that registered itself in this session can be replaced by another one.
        val device = sessionManager.deviceId.takeIf { _profileState.value.isFcmRegistered }
        val answer = repository.websiteRpc("vendor_pulse", mapOf("p_device_id" to device)) { VendorPulse.from(it) }.getOrNull()
        if (answer?.active == false) {
            forceLogoutThisDevice()
            return false
        }
        val reload = pulse.see(answer, android.os.SystemClock.elapsedRealtime())
        if (reload.orders) {
            repository.invalidateLiveData()
            loadOrders(vendorId)
            loadDashboard(vendorId)
            _ordersChanged.update { it + 1 }
        }
        if (reload.quotes && (_profileState.value.vendor?.vendorType ?: "hotel") != "hotel") refreshQuotes()
        return true
    }

    private fun forceLogoutThisDevice() {
        stopAutoPolling()
        DeviceSession.endLocalSession(getApplication(), sessionManager, DeviceSession.OTHER_DEVICE_MESSAGE)
        repository.logout()
        resetVendorData()
        _sessionExpiredNotice.value = DeviceSession.OTHER_DEVICE_MESSAGE
        _authUiState.value = AuthUiState.Unauthenticated
    }

    private fun startAutoPolling(vendorId: String) {
        livePollingJob?.cancel()
        livePollingJob = viewModelScope.launch {
            // back in the app: look at once; right after the login everything was loaded a moment ago
            if (!pulse.started) delay(PULSE_MS)
            // every 20 seconds while the app is visible (new orders also ring by push)
            while (isActive && checkForChanges(vendorId)) delay(PULSE_MS)
        }
    }

    private fun stopAutoPolling() {
        livePollingJob?.cancel()
        livePollingJob = null
    }

    // --- Registration of a new hotel or shop: saved on the server while the owner types ---
    var registrationForm by mutableStateOf(RegistrationForm())
        private set
    var registrationStep by mutableIntStateOf(1)
        private set
    private var registrationSaveJob: Job? = null
    private val registrationSaving = Mutex()
    private var registrationDirty = false

    /** "Register my hotel or shop", or "Correct and send again" on a rejected application. */
    fun startRegistration(onResult: (String?) -> Unit = {}) {
        viewModelScope.launch {
            repository.registrationGet(start = true)
                .onSuccess { info -> if (info.status == "approved") checkSession() else openRegistration(info); onResult(null) }
                .onFailure { onResult(it.message ?: "That did not work. Please try again.") }
        }
    }

    private fun openRegistration(info: RegistrationInfo) {
        val answers = info.form != RegistrationForm(whatsapp = info.form.whatsapp, ownerName = info.form.ownerName, cityId = info.form.cityId)
        registrationForm = info.form
        registrationStep = if (info.status == "draft") info.step else 1
        registrationDirty = false
        _registrationState.update { RegistrationUiState(cities = it.cities, storeCategories = it.storeCategories, status = info.status, reason = info.reason, phone = info.phone, resumed = info.status == "draft" && answers) }
        _authUiState.value = AuthUiState.Registering
        loadRegistrationLists()
    }

    fun loadRegistrationLists() {
        viewModelScope.launch {
            if (_registrationState.value.cities.isEmpty()) {
                _registrationState.update { it.copy(loadingCities = true) }
                val r = repository.getActiveCities()
                _registrationState.update { it.copy(loadingCities = false, cities = (r as? Resource.Success)?.data ?: it.cities) }
            }
            // Sndmart works in one city: nothing to choose
            _registrationState.value.cities.singleOrNull()?.let { only -> if (registrationForm.cityId == null) changeRegistration { it.copy(cityId = only.id) } }
        }
        viewModelScope.launch {
            if (_registrationState.value.storeCategories.isEmpty()) {
                _registrationState.update { it.copy(loadingCategories = true) }
                val r = repository.getStoreCategories()
                _registrationState.update { it.copy(loadingCategories = false, storeCategories = (r as? Resource.Success)?.data ?: it.storeCategories) }
            }
        }
    }

    fun changeRegistration(change: (RegistrationForm) -> RegistrationForm) {
        val next = change(registrationForm)
        if (next == registrationForm) return
        registrationForm = next
        registrationDirty = true
        _registrationState.update { it.copy(error = null) }
        registrationSaveJob?.cancel()
        registrationSaveJob = viewModelScope.launch { delay(900); launch { saveRegistrationNow() } }
    }

    fun goToRegistrationStep(step: Int) {
        val to = step.coerceIn(1, RegistrationForm.STEPS)
        if (to == registrationStep) return
        registrationStep = to
        registrationDirty = true
        _registrationState.update { it.copy(error = null) }
        viewModelScope.launch { saveRegistrationNow() }
    }

    /** One save at a time, always with the newest answers. An application that was already sent is only changed by sending it again. */
    private suspend fun saveRegistrationNow() {
        if (_registrationState.value.status != "draft") return
        registrationSaving.withLock {
            if (!registrationDirty) return
            registrationDirty = false
            _registrationState.update { it.copy(save = "saving") }
            val ok = repository.registrationSave(registrationStep, registrationForm).isSuccess
            if (!ok) registrationDirty = true
            _registrationState.update { it.copy(save = if (ok) "saved" else "failed") }
        }
    }

    fun uploadRegistrationDocument(license: Boolean, doc: SelectedDocument) {
        val userId = sessionManager.userId ?: return
        viewModelScope.launch {
            _registrationState.update { if (license) it.copy(uploadingLicense = true, licenseError = null, error = null) else it.copy(uploadingAadhaar = true, aadhaarError = null, error = null) }
            val name = (if (license) "food-license-" else "aadhar-") + "${System.currentTimeMillis()}.${doc.extension}"
            val r = repository.uploadKycDocument(userId, name, doc.bytes, doc.mimeType)
            val problem = (r as? Resource.Error)?.let { android.util.Log.e("VendorViewModel", "Document upload: ${it.message}"); "The photo did not upload. Check the internet and try again." }
            (r as? Resource.Success)?.data?.let { path -> changeRegistration { if (license) it.copy(licensePath = path) else it.copy(aadhaarPath = path) }; saveRegistrationNow() }
            _registrationState.update { if (license) it.copy(uploadingLicense = false, licenseError = problem) else it.copy(uploadingAadhaar = false, aadhaarError = problem) }
        }
    }

    fun submitRegistration() {
        if (_registrationState.value.submitting) return
        registrationSaveJob?.cancel()
        viewModelScope.launch {
            _registrationState.update { it.copy(submitting = true, error = null) }
            val r = repository.registrationSubmit(registrationForm)
            if (r.isFailure) { _registrationState.update { it.copy(submitting = false, error = r.exceptionOrNull()?.message ?: "Could not send the application. Please try again.") }; return@launch }
            registrationDirty = false
            when (val v = repository.fetchVendorProfile()) {
                is Resource.Success -> processVendorStatus(v.data)
                else -> checkSession()
            }
            _registrationState.update { it.copy(submitting = false) }
        }
    }

    /** "Save and finish later": the answers stay on the server; the next login with this number opens them again. */
    fun leaveRegistration() {
        viewModelScope.launch {
            withTimeoutOrNull(8_000L) { saveRegistrationNow() }
            if (_registrationState.value.status == "draft") _authUiState.value = AuthUiState.NoShop(_registrationState.value.phone) else checkSession()
        }
    }
}
