package com.example

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.animation.*
import androidx.activity.result.IntentSenderRequest
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.example.data.model.Vendor
import com.example.util.globalTapFeedback
import com.example.service.OrderAlarmService
import com.example.ui.auth.DeactivatedScreen
import com.example.ui.auth.LoginScreen
import com.example.ui.auth.PendingApprovalScreen
import com.example.ui.auth.NoShopScreen
import com.example.ui.auth.PhoneLoginScreen
import com.example.ui.auth.RegisterShopScreen
import com.example.ui.auth.RejectedScreen
import com.example.ui.components.BlockingUpdateScreen
import com.example.ui.components.InAppOrderAlertBanner
import com.example.ui.components.MaintenanceBanner
import com.example.ui.components.OptionalUpdateDialog
import com.example.ui.components.openUpdateDestination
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
import com.example.ui.viewmodel.AuthUiState
import com.example.ui.viewmodel.VendorViewModel
import com.example.ui.components.FullScreenPermissionScreen
import com.example.util.NotificationHelper
import com.example.util.PlayUpdateManager

class MainActivity : ComponentActivity(), com.razorpay.PaymentResultWithDataListener {
    private val viewModel: VendorViewModel by viewModels()
    private lateinit var playUpdateManager: PlayUpdateManager
    private var isFlexibleUpdateDownloaded by mutableStateOf(false)

    // Android 14+: the app shows the full-screen permission screen until alerts are allowed OR the
    // vendor skips it once. After a skip it never hard-blocks again (they can enable it anytime from
    // Profile → Full-Screen Alert); once actually granted, the screen disappears for good.
    private var isFullScreenPermissionRequired by mutableStateOf(false)
    private var fullScreenPromptSkipped = false

    private fun readFullScreenSkipped(): Boolean =
        getSharedPreferences("sndmart_vendor_prefs", Context.MODE_PRIVATE)
            .getBoolean("fullscreen_prompt_skipped", false)

    private fun setFullScreenSkipped(value: Boolean) {
        fullScreenPromptSkipped = value
        getSharedPreferences("sndmart_vendor_prefs", Context.MODE_PRIVATE)
            .edit().putBoolean("fullscreen_prompt_skipped", value).apply()
    }

    // The full-screen permission screen is shown ONCE: never again after the vendor allowed it or skipped it. Some phones
    // switch the permission off again by themselves after a while; that used to bring the blocking screen back every time.
    // Now it only shows a small reminder strip (see fullScreenLost) that the vendor can close.
    private var fullScreenEverGranted = false
    private var fullScreenLost by mutableStateOf(false)
    private var fullScreenBannerDismissed by mutableStateOf(false)

    private fun readFullScreenEverGranted(): Boolean =
        getSharedPreferences("sndmart_vendor_prefs", Context.MODE_PRIVATE).getBoolean("fullscreen_ever_granted", false)

    private fun setFullScreenEverGranted() {
        fullScreenEverGranted = true
        getSharedPreferences("sndmart_vendor_prefs", Context.MODE_PRIVATE).edit().putBoolean("fullscreen_ever_granted", true).apply()
    }

    private fun shouldGateFullScreen(): Boolean =
        NotificationHelper.isFullScreenPermissionRequired(this) && !fullScreenPromptSkipped && !fullScreenEverGranted

    private val playUpdateResultLauncher = registerForActivityResult(
        ActivityResultContracts.StartIntentSenderForResult()
    ) { result ->
        if (result.resultCode != RESULT_OK) {
            if (BuildConfig.DEBUG) {
                Log.w("MainActivity", "Play update flow canceled or failed: ${result.resultCode}")
            }
        }
    }

    private val notificationPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { isGranted ->
        viewModel.updateNotificationPermissionStatus(isGranted)
        if (!isGranted) {
            Toast.makeText(this, "Notification permission is required for new order alerts", Toast.LENGTH_SHORT).show()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        com.example.util.AppFeedback.init(this)
        com.example.data.local.LiveCache.init(this)
        enableEdgeToEdge()
        playUpdateManager = PlayUpdateManager(this)
        fullScreenPromptSkipped = readFullScreenSkipped()
        fullScreenEverGranted = readFullScreenEverGranted()
        // "Hide" on the reminder strip lasts 3 days (it used to come back at every app start)
        val hiddenAt = getSharedPreferences("sndmart_vendor_prefs", Context.MODE_PRIVATE).getLong("fullscreen_banner_hidden_at", 0L)
        fullScreenBannerDismissed = System.currentTimeMillis() - hiddenAt < 3L * 24 * 60 * 60 * 1000
        isFullScreenPermissionRequired = shouldGateFullScreen()
        checkNotificationPermission()
        handleIntent(intent)

        setContent {
            val currentDensity = androidx.compose.ui.platform.LocalDensity.current
            val clampedFontScale = currentDensity.fontScale.coerceIn(0.85f, 1.3f)
            androidx.compose.runtime.CompositionLocalProvider(
                androidx.compose.ui.platform.LocalDensity provides androidx.compose.ui.unit.Density(
                    currentDensity.density,
                    clampedFontScale
                )
            ) {
            SndmartVendorTheme {
                if (isFullScreenPermissionRequired) {
                    FullScreenPermissionScreen(
                        onAllow = { openFullScreenPermissionSettings() },
                        onSkip = {
                            setFullScreenSkipped(true)
                            isFullScreenPermissionRequired = false
                        }
                    )
                } else {
                    val blockingUpdate by viewModel.blockingUpdateState.collectAsStateWithLifecycle()
                    val optionalUpdate by viewModel.optionalUpdateState.collectAsStateWithLifecycle()

                    Column(modifier = Modifier.fillMaxSize()) {
                    if (fullScreenLost && !fullScreenBannerDismissed) {
                        Surface(color = androidx.compose.ui.graphics.Color(0xFFFFF0E2), modifier = Modifier.fillMaxWidth().statusBarsPadding()) {
                            Row(
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Text(
                                    "Full-screen order alert is OFF on this phone. New orders still ring, but may not open on a locked screen.",
                                    fontSize = 12.sp, color = androidx.compose.ui.graphics.Color(0xFFB4530C), modifier = Modifier.weight(1f)
                                )
                                TextButton(onClick = { openFullScreenPermissionSettings() }, contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp)) { Text("Turn on", fontSize = 12.sp, fontWeight = androidx.compose.ui.text.font.FontWeight.Bold) }
                                TextButton(onClick = {
                                    fullScreenBannerDismissed = true
                                    getSharedPreferences("sndmart_vendor_prefs", Context.MODE_PRIVATE).edit().putLong("fullscreen_banner_hidden_at", System.currentTimeMillis()).apply()
                                }, contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp)) { Text("Hide", fontSize = 12.sp) }
                            }
                        }
                    }
                    Box(modifier = Modifier.weight(1f)) {
                    MainVendorApp(
                        viewModel = viewModel,
                        initialTargetTab = intent.getStringExtra("NAVIGATE_TO"),
                        isUpdateDownloaded = isFlexibleUpdateDownloaded,
                        onUpdateNow = {
                            playUpdateManager.startImmediateUpdate(
                                activity = this@MainActivity,
                                launcher = playUpdateResultLauncher,
                                onFallback = {
                                    openUpdateDestination(this@MainActivity, blockingUpdate.updateUrl)
                                }
                            )
                        },
                        onStartFlexibleUpdate = {
                            val fallbackUrl = optionalUpdate?.updateUrl
                            playUpdateManager.startFlexibleUpdate(
                                activity = this@MainActivity,
                                launcher = playUpdateResultLauncher,
                                onDownloaded = {
                                    isFlexibleUpdateDownloaded = true
                                },
                                onFallback = {
                                    openUpdateDestination(this@MainActivity, fallbackUrl)
                                }
                            )
                        },
                        onCompleteFlexibleUpdate = {
                            playUpdateManager.completeUpdate()
                        },
                        onSendTestAlert = {
                            viewModel.sendTestAlert { success, msg ->
                                Toast.makeText(this@MainActivity, msg, Toast.LENGTH_LONG).show()
                            }
                        },
                        onFixAlerts = { vendor ->
                            val notifGranted = androidx.core.app.NotificationManagerCompat.from(this@MainActivity).areNotificationsEnabled()
                            if (!notifGranted) {
                                requestNotificationPermissionOrOpenSettings()
                            } else {
                                viewModel.syncDeviceRegistration(vendor, takeOver = false)
                                Toast.makeText(this@MainActivity, "Retrying alert registration...", Toast.LENGTH_SHORT).show()
                            }
                        },
                        onRequestIgnoreBatteryOptimization = { requestIgnoreBatteryOptimization() },
                        onDismissAutostartTip = { viewModel.dismissAutostartTip() },
                        onOpenAppInfo = { openAppInfo() }
                    )
                    }
                    }
                }
            }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        viewModel.onAppStarted()
    }

    override fun onStop() {
        viewModel.onAppStopped()
        // The blocking permission screen is shown at most once: the moment the vendor leaves the app while it is up
        // (tapping Allow opens the system settings), it counts as shown and never blocks again, even when this phone
        // keeps reporting the permission as off. A small reminder strip is all that stays.
        if (isFullScreenPermissionRequired) setFullScreenSkipped(true)
        super.onStop()
    }

    /** Razorpay result for the website plan or AI credits: the server confirms it before anything is switched on. */
    override fun onPaymentSuccess(razorpayPaymentId: String?, data: com.razorpay.PaymentData?) {
        viewModel.onWebsitePaymentResult(data?.orderId, razorpayPaymentId ?: data?.paymentId, data?.signature, failed = false)
    }

    override fun onPaymentError(code: Int, response: String?, data: com.razorpay.PaymentData?) {
        Log.w("WebsitePayment", "Razorpay closed or failed, code $code")
        viewModel.onWebsitePaymentResult(data?.orderId, data?.paymentId, null, failed = true)
    }

    override fun onDestroy() {
        super.onDestroy()
        playUpdateManager.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun checkNotificationPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
    }

    fun requestNotificationPermissionOrOpenSettings() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                return
            }
        }
        val notifGranted = androidx.core.app.NotificationManagerCompat.from(this).areNotificationsEnabled()
        if (!notifGranted) {
            try {
                val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                }
                startActivity(intent)
            } catch (e: Exception) {
                openAppInfo()
            }
        }
    }

    private fun handleIntent(intent: Intent?) {
        try {
            // Stop the order alarm whenever the user opens the app from a notification
            OrderAlarmService.stopAlarm(this)
            if (intent?.getStringExtra("NAVIGATE_TO").equals("quotes", ignoreCase = true)) viewModel.requestOpenQuotes()
            if (intent?.getStringExtra("NAVIGATE_TO").equals("tables", ignoreCase = true)) viewModel.requestOpenTables()
            val selectedOrderId = intent?.getStringExtra("SELECTED_ORDER_ID")
            if (!selectedOrderId.isNullOrBlank()) {
                viewModel.navigateToOrders(selectedOrderId)
            }
        } catch (e: Exception) {
            Log.e("MainActivity", "Error handling notification intent", e)
        }
    }

    override fun onResume() {
        super.onResume()
        // Re-check after the vendor returns from the system settings page.
        // Once actually granted, clear the skip so Profile reflects the true state.
        val fullScreenRequired = NotificationHelper.isFullScreenPermissionRequired(this)
        if (!fullScreenRequired) {
            // allowed: remember it for good (the skip flag stays as it was, so the blocking screen never returns)
            if (!fullScreenEverGranted) setFullScreenEverGranted()
            fullScreenBannerDismissed = false
        }
        // switched off again later (by the vendor or by the phone): a quiet reminder, never the blocking screen
        fullScreenLost = fullScreenRequired && (fullScreenEverGranted || fullScreenPromptSkipped)
        isFullScreenPermissionRequired = shouldGateFullScreen()
        val notifGranted = androidx.core.app.NotificationManagerCompat.from(this).areNotificationsEnabled()
        viewModel.updateNotificationPermissionStatus(notifGranted)
        checkBatteryOptimizationStatus()
        viewModel.onAppForegrounded()
        viewModel.checkAppVersion(bypassThrottle = false)
        playUpdateManager.resumeImmediateUpdate(this)
    }

    private fun checkBatteryOptimizationStatus() {
        try {
            val powerManager = getSystemService(Context.POWER_SERVICE) as? PowerManager
            val isIgnoring = powerManager?.isIgnoringBatteryOptimizations(packageName) ?: true
            viewModel.updateBatteryOptimizationWarning(isIgnoring)
            viewModel.checkAndShowAutostartTip()
        } catch (e: Exception) {
            Log.w("MainActivity", "Notice checking battery optimization: ${e.message}")
        }
    }

    fun requestIgnoreBatteryOptimization() {
        // Opens the system battery optimization list; the vendor selects Sndmart Vendor → "Don't optimize".
        try {
            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            Toast.makeText(this, "Select Myzaar Vendor and choose \"Don't optimize\"", Toast.LENGTH_LONG).show()
        } catch (e: Exception) {
            openAppInfo()
        }
    }

    private fun openFullScreenPermissionSettings() {
        try {
            startActivity(NotificationHelper.fullScreenSettingsIntent(this))
        } catch (e: Exception) {
            Toast.makeText(this, "Open Settings > Apps > Myzaar Vendor and allow full screen notifications", Toast.LENGTH_LONG).show()
            openAppInfo()
        }
    }

    fun openAppInfo() {
        try {
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:$packageName")
            }
            startActivity(intent)
        } catch (e: Exception) {
            Toast.makeText(this, "Could not open app settings", Toast.LENGTH_SHORT).show()
        }
    }
}

@Composable
fun MainVendorApp(
    viewModel: VendorViewModel,
    initialTargetTab: String? = null,
    isUpdateDownloaded: Boolean = false,
    onUpdateNow: () -> Unit = {},
    onStartFlexibleUpdate: () -> Unit = {},
    onCompleteFlexibleUpdate: () -> Unit = {},
    onSendTestAlert: () -> Unit = {},
    onFixAlerts: (Vendor) -> Unit = {},
    onRequestIgnoreBatteryOptimization: () -> Unit = {},
    onDismissAutostartTip: () -> Unit = {},
    onOpenAppInfo: () -> Unit = {},
    modifier: Modifier = Modifier
) {
    // Hotel or shop (and which kind of shop): every screen below reads its words and options from here.
    val vendorLabels by viewModel.vendorLabels.collectAsStateWithLifecycle()
    androidx.compose.runtime.CompositionLocalProvider(com.example.ui.LocalVendorLabels provides vendorLabels) {
        MainVendorAppContent(
            viewModel, initialTargetTab, isUpdateDownloaded, onUpdateNow, onStartFlexibleUpdate, onCompleteFlexibleUpdate,
            onSendTestAlert, onFixAlerts, onRequestIgnoreBatteryOptimization, onDismissAutostartTip, onOpenAppInfo, modifier
        )
    }
}

@Composable
private fun MainVendorAppContent(
    viewModel: VendorViewModel,
    initialTargetTab: String? = null,
    isUpdateDownloaded: Boolean = false,
    onUpdateNow: () -> Unit = {},
    onStartFlexibleUpdate: () -> Unit = {},
    onCompleteFlexibleUpdate: () -> Unit = {},
    onSendTestAlert: () -> Unit = {},
    onFixAlerts: (Vendor) -> Unit = {},
    onRequestIgnoreBatteryOptimization: () -> Unit = {},
    onDismissAutostartTip: () -> Unit = {},
    onOpenAppInfo: () -> Unit = {},
    modifier: Modifier = Modifier
) {
    val authState by viewModel.authState.collectAsStateWithLifecycle()
    val dashboardState by viewModel.dashboardState.collectAsStateWithLifecycle()
    val menuState by viewModel.menuState.collectAsStateWithLifecycle()
    val ordersState by viewModel.ordersState.collectAsStateWithLifecycle()
    val earningsState by viewModel.earningsState.collectAsStateWithLifecycle()
    val reviewsState by viewModel.reviewsState.collectAsStateWithLifecycle()
    val profileState by viewModel.profileState.collectAsStateWithLifecycle()
    val orderAlertNotification by viewModel.orderAlertNotification.collectAsStateWithLifecycle()
    val sessionNotice by viewModel.sessionExpiredNotice.collectAsStateWithLifecycle()
    val targetNav by viewModel.targetNavigation.collectAsStateWithLifecycle()
    val blockingUpdate by viewModel.blockingUpdateState.collectAsStateWithLifecycle()
    val optionalUpdate by viewModel.optionalUpdateState.collectAsStateWithLifecycle()
    val maintenanceBanner by viewModel.maintenanceBannerState.collectAsStateWithLifecycle()

    // 1. Blocking Screen when App Version is below minimum supported version or force update is active
    if (blockingUpdate.isBlocked) {
        BlockingUpdateScreen(
            updateMessage = blockingUpdate.updateMessage,
            currentVersion = blockingUpdate.currentAppVersion,
            minimumVersion = blockingUpdate.minimumSupportedVersion,
            updateUrl = blockingUpdate.updateUrl,
            onCheckAgain = { viewModel.runStartupChecks() },
            onUpdateNow = onUpdateNow,
            modifier = modifier
        )
        return
    }

    // 2. Optional Update Dialog (if current < latest but >= min, not dismissed)
    optionalUpdate?.let { optUpdate ->
        if (optUpdate.isAvailable) {
            OptionalUpdateDialog(
                message = optUpdate.updateMessage,
                latestVersion = optUpdate.latestVersion,
                currentVersion = optUpdate.currentVersion,
                onUpdate = onStartFlexibleUpdate,
                onDismiss = {
                    viewModel.dismissOptionalUpdate(
                        latestCode = optUpdate.latestVersionCode,
                        latestName = optUpdate.latestVersion
                    )
                }
            )
        }
    }

    var currentTab by remember {
        mutableStateOf(
            if (initialTargetTab.equals("orders", ignoreCase = true)) VendorNavTab.ORDERS else VendorNavTab.HOME
        )
    }

    // Requirement C17: Guard navigation from notification taps with isNavGraphReady + try/catch
    var isNavGraphReady by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        isNavGraphReady = true
    }

    LaunchedEffect(targetNav, isNavGraphReady) {
        if (isNavGraphReady && targetNav != null) {
            try {
                currentTab = VendorNavTab.ORDERS
                viewModel.clearTargetNavigation()
            } catch (e: Exception) {
                Log.e("MainActivity", "Error navigating to target order destination", e)
            }
        }
    }
    var showingProfileScreen by remember { mutableStateOf(false) }
    var showingPlansScreen by remember { mutableStateOf(false) }
    var showingQuotesScreen by remember { mutableStateOf(initialTargetTab.equals("quotes", ignoreCase = true)) }
    val quotesList by viewModel.quotes.collectAsState()
    val openQuotesCount by viewModel.openQuotesRequest.collectAsState()
    LaunchedEffect(openQuotesCount) { if (openQuotesCount > 0) showingQuotesScreen = true }
    val quotesError by viewModel.quotesError.collectAsState()
    // The hotel's own website ("My Website")
    var showingWebsiteScreen by remember { mutableStateOf(initialTargetTab.equals("website", ignoreCase = true)) }
    // a guest at a table called: straight to the Tables tab
    val openTablesCount by viewModel.openTablesRequest.collectAsState()
    var tablesFirst by remember { mutableStateOf(false) }
    LaunchedEffect(openTablesCount) { if (openTablesCount > 0) { tablesFirst = true; showingWebsiteScreen = true } }
    val myWebsite by viewModel.myWebsite.collectAsState()
    // one of the three order dashboards (tables, website, app) on its own screen
    var orderDashboard by remember { mutableStateOf<com.example.data.model.DashboardKind?>(null) }
    var openTablesFromDashboard by remember { mutableIntStateOf(0) }
    val websiteError by viewModel.websiteError.collectAsState()
    val websiteLoading by viewModel.websiteLoading.collectAsState()
    val websitePrices by viewModel.websitePrices.collectAsState()
    val websiteCustomers by viewModel.websiteCustomers.collectAsState()
    val websiteCharges by viewModel.websiteCharges.collectAsState()
    val websiteDashboard by viewModel.websiteDashboard.collectAsState()
    val websiteCategories by viewModel.websiteCategories.collectAsState()
    val websiteDesign by viewModel.websiteDesign.collectAsState()
    val websiteDomain by viewModel.websiteDomain.collectAsState()
    var showingPasswordLogin by remember { mutableStateOf(false) }
    var showingForgotScreen by remember { mutableStateOf(false) }

    Box(modifier = modifier.fillMaxSize().globalTapFeedback()) {
        when (val state = authState) {
            is AuthUiState.Loading -> {
                Box(
                    modifier = Modifier.fillMaxSize(),
                    contentAlignment = androidx.compose.ui.Alignment.Center
                ) {
                    CircularProgressIndicator(color = com.example.ui.theme.SprucePrimary)
                }
            }

        is AuthUiState.Unauthenticated -> {
            Column(modifier = modifier.fillMaxSize()) {
                AnimatedVisibility(
                    visible = maintenanceBanner.isEnabled && !maintenanceBanner.isDismissedForSession,
                    enter = slideInVertically() + fadeIn(),
                    exit = slideOutVertically() + fadeOut()
                ) {
                    MaintenanceBanner(
                        message = maintenanceBanner.message,
                        onDismiss = { viewModel.dismissMaintenanceBanner() },
                        modifier = Modifier.statusBarsPadding()
                    )
                }

                Box(modifier = Modifier.weight(1f)) {
                    if (showingForgotScreen) {
                        com.example.ui.auth.ForgotPasswordScreen(
                            onRequestOtp = { phone, onResult -> viewModel.requestPasswordResetOtp(phone, onResult) },
                            onReset = { phone, otp, pass, onResult ->
                                viewModel.resetPassword(phone, otp, pass) { ok, msg ->
                                    if (ok) showingForgotScreen = false
                                    onResult(ok, msg)
                                }
                            },
                            onBack = { showingForgotScreen = false },
                            modifier = Modifier.fillMaxSize()
                        )
                    } else if (showingPasswordLogin) {
                        LoginScreen(
                            onForgotPassword = { showingForgotScreen = true },
                            onUseCode = { showingPasswordLogin = false },
                            onLogin = { email, password, onComplete -> viewModel.login(email, password, onComplete) },
                            sessionNotice = sessionNotice,
                            onClearSessionNotice = { viewModel.clearSessionExpiredNotice() },
                            modifier = Modifier.fillMaxSize()
                        )
                    } else {
                        PhoneLoginScreen(
                            onSendCode = { phone, done -> viewModel.sendLoginCode(phone, done) },
                            onVerify = { phone, code, done -> viewModel.loginWithCode(phone, code, done) },
                            onUsePassword = { showingPasswordLogin = true },
                            sessionNotice = sessionNotice,
                            onClearSessionNotice = { viewModel.clearSessionExpiredNotice() },
                            modifier = Modifier.fillMaxSize().statusBarsPadding()
                        )
                    }
                }
            }
        }

        is AuthUiState.Staff -> {
            com.example.ui.staff.StaffHome(
                me = state.me,
                rpc = { name, body, done -> viewModel.websiteRawRpc(name, body, done) },
                openTables = openTablesCount,
                onLogout = { viewModel.logout() },
                modifier = modifier.statusBarsPadding()
            )
        }

        is AuthUiState.NoShop -> {
            NoShopScreen(
                phone = state.phone, otherLogin = state.otherLogin,
                onRegister = { onResult -> viewModel.startRegistration(onResult) },
                onAccept = { code, onResult -> viewModel.staffAccept(code, onResult) },
                onLogout = { viewModel.logout() },
                modifier = modifier.statusBarsPadding()
            )
        }

        AuthUiState.Registering -> {
            val registration by viewModel.registrationState.collectAsStateWithLifecycle()
            RegisterShopScreen(
                state = registration, form = viewModel.registrationForm, step = viewModel.registrationStep,
                onChange = { change -> viewModel.changeRegistration(change) },
                onStep = { viewModel.goToRegistrationStep(it) },
                onUpload = { license, doc -> viewModel.uploadRegistrationDocument(license, doc) },
                onSubmit = { viewModel.submitRegistration() },
                onLater = { viewModel.leaveRegistration() },
                onReloadLists = { viewModel.loadRegistrationLists() },
                modifier = modifier.statusBarsPadding().navigationBarsPadding()
            )
        }

        is AuthUiState.PendingApproval -> {
            PendingApprovalScreen(
                vendor = state.vendor,
                onRefresh = { viewModel.refreshStatus() },
                onLogout = { viewModel.logout() },
                modifier = modifier
            )
        }

        is AuthUiState.Rejected -> {
            RejectedScreen(
                vendor = state.vendor,
                reason = state.vendor.rejectionReason,
                onCorrect = { onResult -> viewModel.startRegistration(onResult) },
                onRefresh = { viewModel.refreshStatus() },
                onLogout = { viewModel.logout() },
                modifier = modifier
            )
        }

        is AuthUiState.Deactivated -> {
            DeactivatedScreen(
                vendor = state.vendor,
                onRefresh = { viewModel.refreshStatus() },
                onLogout = { viewModel.logout() },
                modifier = modifier
            )
        }

        is AuthUiState.Authenticated -> {
            val vendor = state.vendor
            // remote control (banners, notices, flags from the City Admin): load now, refresh about hourly
            val remoteContext = androidx.compose.ui.platform.LocalContext.current
            LaunchedEffect(vendor.id) {
                com.example.remote.RemoteConfigStore.load(remoteContext)
                while (true) { viewModel.refreshRemoteConfig(remoteContext, vendor.cityId); kotlinx.coroutines.delay(60 * 60_000L) }
            }
            LaunchedEffect(Unit) {
                com.example.remote.RemoteActions.handler = { name ->
                    when (name) {
                        "quotes" -> showingQuotesScreen = true
                        "website" -> showingWebsiteScreen = true
                        "orders" -> currentTab = VendorNavTab.ORDERS
                        "earnings" -> currentTab = VendorNavTab.EARNINGS
                        "menu" -> currentTab = VendorNavTab.MENU
                        "home" -> currentTab = VendorNavTab.HOME
                    }
                }
            }
            // shops: the count of waiting price requests; new ones come with the pulse (VendorViewModel.checkForChanges)
            LaunchedEffect(vendor.id) { if ((vendor.vendorType ?: "hotel") != "hotel") viewModel.refreshQuotes() }

            // every seller (hotel or shop): load the website card's state once; the server says who is eligible
            LaunchedEffect(vendor.id) { viewModel.refreshWebsite() }
            // own delivery or Sndmart delivery, for every kind of shop
            val deliveryMode by viewModel.deliveryMode.collectAsStateWithLifecycle()
            LaunchedEffect(vendor.id) { viewModel.loadDeliveryMode() }

            val websitePlan by viewModel.websitePlan.collectAsStateWithLifecycle()
            val websiteCoupons by viewModel.websiteCoupons.collectAsStateWithLifecycle()
            val websitePayMessage by viewModel.websitePayMessage.collectAsStateWithLifecycle()
            val websiteAutopayStep by viewModel.websiteAutopayStep.collectAsStateWithLifecycle()
            val websiteApprovalUrl by viewModel.websiteApprovalUrl.collectAsStateWithLifecycle()
            val websitePayRequest by viewModel.websitePayRequest.collectAsStateWithLifecycle()
            LaunchedEffect(websitePayRequest) {
                val request = websitePayRequest ?: return@LaunchedEffect
                val opened = (remoteContext as? android.app.Activity)?.let { com.example.util.WebsitePaymentCheckout.open(it, request, vendor.phone) }
                viewModel.websitePayRequestOpened(if (opened?.isSuccess == true) null else "The payment screen did not open. Please try again.")
            }

            val orderDashboards by viewModel.orderDashboards.collectAsStateWithLifecycle()
            // loaded again with the Home numbers whenever an order changes
            LaunchedEffect(vendor.id, orderDashboard, currentTab) { if (orderDashboard == null && currentTab == VendorNavTab.HOME) viewModel.loadOrderDashboards() }

            val planActions = com.example.ui.website.WebsitePlanActions(
                onLoad = { viewModel.loadWebsitePlan() },
                onPayOnline = { kind, n, done -> viewModel.startWebsitePayment(kind, n, done) },
                onPayFromWallet = { kind, n, done -> viewModel.payWebsiteFromWallet(kind, n, done) },
                onAutopay = { tier, n, payNow, done -> viewModel.startWebsiteAutopay(tier, n, payNow, done) },
                onStopAutopay = { done -> viewModel.stopWebsiteAutopay(done) },
                step = websiteAutopayStep, onCloseStep = { viewModel.closeWebsiteAutopayStep() }, approvalUrl = websiteApprovalUrl
            )
            // the plans are for the website: offered to every seller the server lets have one
            val openPlans: (() -> Unit)? = if (myWebsite?.eligible == true) ({ showingPlansScreen = true }) else null

            if (showingWebsiteScreen) {
                com.example.ui.website.MyWebsiteScreen(
                    website = myWebsite, loading = websiteLoading, error = websiteError,
                    dashboard = websiteDashboard, categories = websiteCategories,
                    prices = websitePrices, customers = websiteCustomers, charges = websiteCharges,
                    logoUrl = vendor.logoUrl, bannerUrl = vendor.bannerUrl,
                    onRefresh = { viewModel.refreshWebsite() },
                    onLoadDashboard = { d -> viewModel.loadWebsiteDashboard(d) },
                    onLoadCategories = { viewModel.loadWebsiteCategories() },
                    onCheckSlug = { s -> viewModel.checkWebsiteSlug(s) },
                    onSave = { changes, done -> viewModel.saveWebsite(changes, done) },
                    onLoadPrices = { viewModel.loadWebsitePrices() },
                    onSavePrices = { changes, done -> viewModel.saveWebsitePrices(changes, done) },
                    onLoadCustomers = { viewModel.loadWebsiteCustomers() },
                    onLoadCharges = { viewModel.loadWebsiteCharges() },
                    onOpenProfile = { showingWebsiteScreen = false; orderDashboard = null; showingProfileScreen = true },
                    design = websiteDesign, domain = websiteDomain,
                    designActions = com.example.ui.website.WebsiteDesignActions(
                        onLoad = { viewModel.loadWebsiteDesign() },
                        onSave = { d, done -> viewModel.saveWebsiteDesign(d, done) },
                        onApplyTemplate = { key, keep, done -> viewModel.applyWebsiteTemplate(key, keep, done) },
                        onPublish = { done -> viewModel.publishWebsiteDesign(done) },
                        onRestore = { v, done -> viewModel.restoreWebsiteVersion(v, done) },
                        onDiscard = { done -> viewModel.discardWebsiteDraft(done) },
                        onResetPreviewLink = { done -> viewModel.resetWebsitePreviewLink(done) },
                        onUploadPhoto = { bytes, done -> viewModel.uploadWebsitePhoto(bytes, done) },
                        onLoadDomain = { viewModel.loadWebsiteDomain() },
                        onSetDomain = { d, done -> viewModel.setWebsiteDomain(d, done) },
                        onCheckDomain = { done -> viewModel.checkWebsiteDomain(done) },
                        onRemoveDomain = { done -> viewModel.removeWebsiteDomain(done) }
                    ),
                    deliveryMode = deliveryMode,
                    onSetDeliveryMode = { m, done -> viewModel.setDeliveryMode(m, done) },
                    plan = websitePlan, payMessage = websitePayMessage,
                    planActions = planActions,
                    onAskAi = { body, done -> viewModel.askWebsiteAi(body, done) },
                    coupons = websiteCoupons,
                    offerActions = com.example.ui.website.WebsiteOfferActions(
                        onLoad = { viewModel.loadWebsiteCoupons() },
                        onSave = { v, done -> viewModel.saveWebsiteCoupon(v, done) },
                        onDelete = { id, done -> viewModel.deleteWebsiteCoupon(id, done) },
                        rpc = { name, body, done -> viewModel.websiteRawRpc(name, body, done) }
                    ),
                    openTables = if (tablesFirst) openTablesCount + openTablesFromDashboard else 0,
                    onBack = { showingWebsiteScreen = false; tablesFirst = false }
                )
            } else if (showingPlansScreen) {
                com.example.ui.website.PlansScreen(
                    website = myWebsite, loading = websiteLoading, plan = websitePlan, payMessage = websitePayMessage,
                    actions = planActions,
                    onSave = { changes, done -> viewModel.saveWebsite(changes, done) },
                    onRefresh = { viewModel.refreshWebsite() },
                    onOpenWebsite = { showingPlansScreen = false; showingWebsiteScreen = true },
                    onBack = { showingPlansScreen = false }
                )
            } else if (orderDashboard != null) {
                com.example.ui.dashboard.OrderDashboardScreen(
                    kind = orderDashboard ?: com.example.data.model.DashboardKind.APP,
                    rpc = { name, body, done -> viewModel.websiteRawRpc(name, body, done) },
                    onBack = { orderDashboard = null },
                    onOpenOrder = { id -> orderDashboard = null; currentTab = VendorNavTab.ORDERS; viewModel.openOrder(id) },
                    onOpenTables = if (myWebsite?.storefront != null) ({ openTablesFromDashboard++; tablesFirst = true; showingWebsiteScreen = true }) else null,
                    changed = viewModel.ordersChanged.collectAsStateWithLifecycle().value
                )
            } else if (showingQuotesScreen) {
                com.example.ui.menu.QuotesScreen(
                    quotes = quotesList, error = quotesError, onRefresh = { viewModel.refreshQuotes() },
                    onSend = { id, price, note, done -> viewModel.sendQuote(id, price, note, done) },
                    onDecline = { id, reason, done -> viewModel.declineQuote(id, reason, done) },
                    loadPhotoUrl = { p -> viewModel.customPhotoUrl(p) },
                    onBack = { showingQuotesScreen = false }
                )
            } else if (showingProfileScreen) {
                StoreProfileScreen(
                    state = profileState,
                    onSaveProfile = { name, ownerName, phone, address, lat, lng, openTime, closeTime, bannerUrl, cityId, onComplete ->
                        viewModel.updateVendorProfile(name, ownerName, phone, address, lat, lng, openTime, closeTime, bannerUrl, cityId, onComplete)
                    },
                    onRefreshProfile = {
                        viewModel.loadProfile()
                    },
                    onUploadBanner = { fileName, fileBytes, mimeType, onComplete ->
                        viewModel.uploadStoreBanner(fileName, fileBytes, mimeType, onComplete)
                    },
                    onUploadLogo = { fileName, fileBytes, mimeType, onComplete ->
                        viewModel.uploadStoreLogo(fileName, fileBytes, mimeType, onComplete)
                    },
                    onRemoveLogo = { onComplete -> viewModel.removeStoreLogo(onComplete) },
                    onAddOperatingHour = { start, end, active, closed, day, onComplete ->
                        viewModel.addOperatingHour(start, end, active, closed, day, onComplete)
                    },
                    onUpdateOperatingHour = { id, start, end, active, closed, day, onComplete ->
                        viewModel.updateOperatingHour(id, start, end, active, closed, day, onComplete)
                    },
                    onToggleOperatingHourActive = { hour ->
                        viewModel.toggleOperatingHourActive(hour)
                    },
                    onDeleteOperatingHour = { id, onComplete ->
                        viewModel.deleteOperatingHour(id, onComplete)
                    },
                    onToggleSoundAlert = { enabled ->
                        viewModel.toggleSoundAlert(enabled)
                    },
                    onTestSoundAlert = {
                        viewModel.testSoundAlert()
                    },
                    onLogout = {
                        showingProfileScreen = false
                        viewModel.logout()
                    },
                    onBack = { showingProfileScreen = false },
                    modifier = modifier
                )
            } else {
                Scaffold(
                    topBar = {
                        VendorTopBar(
                            vendor = vendor,
                            onProfileClick = { showingProfileScreen = true },
                            isOpen = dashboardState.isStoreOpen,
                            onToggleOpen = { viewModel.toggleStoreOpen(it) }
                        )
                    },
                    bottomBar = {
                        VendorBottomBar(
                            currentTab = currentTab,
                            onTabSelected = { currentTab = it },
                            confirmedOrdersCount = dashboardState.confirmedOrdersCount
                        )
                    },
                    modifier = modifier.fillMaxSize()
                ) { innerPadding ->
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(innerPadding)
                    ) {
                        // Platform Maintenance Mode Top Banner (dismissible for this session, reappears on next launch)
                        AnimatedVisibility(
                            visible = maintenanceBanner.isEnabled && !maintenanceBanner.isDismissedForSession,
                            enter = slideInVertically() + fadeIn(),
                            exit = slideOutVertically() + fadeOut()
                        ) {
                            MaintenanceBanner(
                                message = maintenanceBanner.message,
                                onDismiss = { viewModel.dismissMaintenanceBanner() }
                            )
                        }

                        // In-App Notification Alert Banner for New Orders
                        AnimatedVisibility(
                            visible = orderAlertNotification != null,
                            enter = slideInVertically() + fadeIn(),
                            exit = slideOutVertically() + fadeOut()
                        ) {
                            orderAlertNotification?.let { msg ->
                                InAppOrderAlertBanner(
                                    message = msg,
                                    onDismiss = { viewModel.clearOrderAlert() },
                                    onViewOrders = {
                                        viewModel.clearOrderAlert()
                                        currentTab = VendorNavTab.ORDERS
                                        viewModel.setOrdersFilter("CONFIRMED")
                                    }
                                )
                            }
                        }

                        // Tab Destination Screens
                        Box(modifier = Modifier.weight(1f)) {
                            when (currentTab) {
                                VendorNavTab.HOME -> {
                                    DashboardScreen(
                                        vendor = vendor,
                                        state = dashboardState,
                                        onToggleStoreOpen = { viewModel.toggleStoreOpen(it) },
                                        onNavigateToEarnings = { currentTab = VendorNavTab.EARNINGS },
                                        onNavigateToOrders = { statusFilter ->
                                            currentTab = VendorNavTab.ORDERS
                                            if (statusFilter != null) {
                                                viewModel.setOrdersFilter(statusFilter)
                                            }
                                        },
                                        onOrderClick = { order ->
                                            currentTab = VendorNavTab.ORDERS
                                            viewModel.selectOrder(order)
                                        },
                                        onRefresh = { viewModel.refreshAll() },
                                        onSendTestAlert = onSendTestAlert,
                                        onFixAlerts = { onFixAlerts(vendor) },
                                        onRequestIgnoreBatteryOptimization = onRequestIgnoreBatteryOptimization,
                                        onDismissAutostartTip = onDismissAutostartTip,
                                        onOpenAppInfo = onOpenAppInfo,
                                        quotesWaiting = quotesList.count { it.status == "requested" },
                                        onOpenQuotes = if ((vendor.vendorType ?: "hotel") != "hotel") ({ showingQuotesScreen = true }) else null,
                                        websiteLive = myWebsite?.storefront?.isLive == true,
                                        websiteUrl = myWebsite?.storefront?.url,
                                        onOpenWebsite = if (myWebsite?.eligible == true) ({ showingWebsiteScreen = true }) else null,
                                        onOpenPlans = openPlans,
                                        planName = websitePlan?.tierName,
                                        onOpenReviews = { currentTab = VendorNavTab.REVIEWS },
                                        deliveryMode = deliveryMode,
                                        onSetDeliveryMode = { m, done -> viewModel.setDeliveryMode(m, done) },
                                        orderDashboards = orderDashboards,
                                        onOpenOrderDashboard = { orderDashboard = it }
                                    )
                                }

                                VendorNavTab.MENU -> {
                                    MenuScreen(
                                        state = menuState,
                                        loadVariants = { id -> viewModel.loadProductVariants(id) },
                                        onBulkImport = { rows, skip, progress, done -> viewModel.importProducts(rows, skip, progress, done) },
                                        onSaveVariants = { id, rows, done -> viewModel.saveProductVariants(id, rows, done) },
                                        onDiscountAll = { pct, done -> viewModel.discountAllItems(pct, done) },
                                        detailsActions = com.example.ui.menu.ProductDetailsActions({ id, done -> viewModel.loadProductDetails(id, done) }, { id, d, done -> viewModel.saveProductDetails(id, d, done) }),
                                        isShop = (vendor.vendorType ?: "hotel") != "hotel",
                                        onAddCategory = { name, imageUrl, onComplete ->
                                            viewModel.addCategory(name, imageUrl, onComplete)
                                        },
                                        onUpdateCategory = { id, name, imageUrl, onComplete ->
                                            viewModel.updateCategory(id, name, imageUrl, onComplete)
                                        },
                                        onDeleteCategory = { id, onComplete ->
                                            viewModel.deleteCategory(id, onComplete)
                                        },
                                        onAddProduct = { catId, name, desc, price, img, active, from, until, stock, isAvail, unit, custom, onComplete ->
                                            viewModel.addProduct(catId, name, desc, price, img, active, from, until, stock, isAvail, unit, custom, onComplete)
                                        },
                                        onUpdateProduct = { prodId, updates, onComplete ->
                                            viewModel.updateProduct(prodId, updates, onComplete)
                                        },
                                        onQuickRestockItem = { prodId, stock ->
                                            viewModel.quickRestockProduct(prodId, stock)
                                        },
                                        onRestockAllZeroStock = { targetStock ->
                                            viewModel.restockZeroStockProducts(targetStock)
                                        },
                                        onToggleProductActive = { product ->
                                            viewModel.toggleProductActive(product)
                                        },
                                        onDeleteProduct = { prodId, onComplete ->
                                            viewModel.deleteProduct(prodId, onComplete)
                                        },
                                        onUploadCategoryImage = { fileName, fileBytes, mimeType, onComplete ->
                                            viewModel.uploadCategoryImage(fileName, fileBytes, mimeType, onComplete)
                                        },
                                        onUploadProductImage = { fileName, fileBytes, mimeType, onComplete ->
                                            viewModel.uploadProductImage(fileName, fileBytes, mimeType, onComplete)
                                        },
                                        onRefresh = { viewModel.refreshAll() },
                                        onLoadMore = { viewModel.loadMoreProducts() },
                                        onSearchQueryChange = { viewModel.setMenuSearchQuery(it) },
                                        onFind = { query, category, soldOut -> viewModel.findProducts(query, category, soldOut) }
                                    )
                                }

                                VendorNavTab.ORDERS -> {
                                    OrdersScreen(
                                        state = ordersState,
                                        loadCustomPhotoUrl = { p -> viewModel.customPhotoUrl(p) },
                                        loadOrderContact = { id -> viewModel.orderContact(id) },
                                        onFilterChange = { filter ->
                                            viewModel.setOrdersFilter(filter)
                                        },
                                        onSelectOrder = { order ->
                                            viewModel.selectOrder(order)
                                        },
                                        onUpdateOrderStatus = { orderId, fromStatus, newStatus, onComplete ->
                                            viewModel.updateOrderStatus(orderId, fromStatus, newStatus, onComplete)
                                        },
                                        onRejectItem = { itemId, reason, onComplete -> viewModel.rejectOrderItem(itemId, reason, onComplete) },
                                        onCompleteOwnDelivery = { orderId, otp, onComplete -> viewModel.completeOwnDelivery(orderId, otp, onComplete) },
                                        onFinishTableOrder = { orderId, onComplete -> viewModel.finishTableOrder(orderId, onComplete) },
                                        onSendOwnDeliveryOtp = { orderId, onResult -> viewModel.sendOwnDeliveryOtp(orderId, onResult) },
                                        onRefresh = { viewModel.refreshAll() },
                                        onLoadMore = { viewModel.loadMoreOrders() },
                                        onSearchQueryChange = { viewModel.setOrdersSearchQuery(it) }
                                    )
                                }

                                VendorNavTab.EARNINGS -> {
                                    EarningsScreen(
                                        state = earningsState,
                                        onRequestWithdrawal = { amount, onComplete ->
                                            viewModel.requestWithdrawal(amount, onComplete)
                                        },
                                        onSaveBankDetails = { method, holder, account, ifsc, bank, upi, onComplete ->
                                            viewModel.saveBankDetails(method, holder, account, ifsc, bank, upi, onComplete)
                                        },
                                        onRefresh = { viewModel.refreshAll() },
                                        onLoadMoreTransactions = { viewModel.loadMoreTransactions() }
                                    )
                                }

                                VendorNavTab.MORE -> {
                                    val site = myWebsite?.storefront
                                    com.example.ui.more.MoreScreen(
                                        vendor = vendor,
                                        planLine = websitePlan?.tierName?.let { "Your plan: $it. See prices and what you get" } ?: "Free, Growth, Pro: prices and what you get",
                                        onOpenPlans = openPlans,
                                        websiteLine = site?.takeIf { it.isLive }?.url,
                                        onOpenWebsite = if (myWebsite?.eligible == true) ({ showingWebsiteScreen = true }) else null,
                                        ratingLine = if (dashboardState.averageRating > 0.0) "${"%.1f".format(dashboardState.averageRating)} ★ from your customers" else "What customers say about you",
                                        onOpenReviews = { currentTab = VendorNavTab.REVIEWS },
                                        quotesWaiting = quotesList.count { it.status == "requested" },
                                        onOpenQuotes = if ((vendor.vendorType ?: "hotel") != "hotel") ({ showingQuotesScreen = true }) else null,
                                        onOpenProfile = { showingProfileScreen = true }
                                    )
                                }

                                VendorNavTab.REVIEWS -> {
                                    androidx.activity.compose.BackHandler { currentTab = VendorNavTab.MORE }
                                    ReviewsScreen(
                                        state = reviewsState,
                                        onRefresh = { viewModel.refreshAll() },
                                        onLoadMore = { viewModel.loadMoreReviews() }
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }

        // Play In-App Updates: Flexible update downloaded, prompt to restart
        if (isUpdateDownloaded) {
            Snackbar(
                action = {
                    Button(
                        onClick = onCompleteFlexibleUpdate,
                        colors = ButtonDefaults.buttonColors(containerColor = com.example.ui.theme.SprucePrimary),
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)
                    ) {
                        Text("RESTART", fontWeight = androidx.compose.ui.text.font.FontWeight.Bold)
                    }
                },
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(16.dp)
            ) {
                Text("Update downloaded. Restart app to finish installing.")
            }
        }
    }
}
