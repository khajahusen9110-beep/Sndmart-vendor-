package com.example.ui.components

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.ui.theme.*

enum class VendorNavTab(
    val title: String,
    val selectedIcon: ImageVector,
    val unselectedIcon: ImageVector
) {
    HOME("Home", Icons.Filled.Home, Icons.Outlined.Home),
    ORDERS("Orders", Icons.Filled.ReceiptLong, Icons.Outlined.ReceiptLong),
    MENU("Menu", Icons.Filled.RestaurantMenu, Icons.Outlined.RestaurantMenu),
    EARNINGS("Money", Icons.Filled.AccountBalanceWallet, Icons.Outlined.AccountBalanceWallet),
    MORE("More", Icons.Filled.GridView, Icons.Outlined.GridView),
    /** Opened from More (and from Home), so it has no button of its own in the bar. */
    REVIEWS("Reviews", Icons.Filled.Star, Icons.Outlined.StarOutline)
}

@Composable
fun VendorBottomBar(
    currentTab: VendorNavTab,
    onTabSelected: (VendorNavTab) -> Unit,
    confirmedOrdersCount: Int = 0,
    modifier: Modifier = Modifier
) {
    NavigationBar(
        modifier = modifier,
        containerColor = MaterialTheme.colorScheme.surface,
        tonalElevation = 0.dp
    ) {
        VendorNavTab.values().filter { it != VendorNavTab.REVIEWS }.forEach { tab ->
            val selected = currentTab == tab || (tab == VendorNavTab.MORE && currentTab == VendorNavTab.REVIEWS)

            NavigationBarItem(
                selected = selected,
                onClick = { onTabSelected(tab) },
                icon = {
                    if (tab == VendorNavTab.ORDERS && confirmedOrdersCount > 0) {
                        BadgedBox(
                            badge = {
                                Badge(
                                    containerColor = BrandOrange,
                                    contentColor = InkOnOrange
                                ) {
                                    Text(text = confirmedOrdersCount.toString(), fontWeight = androidx.compose.ui.text.font.FontWeight.Bold)
                                }
                            }
                        ) {
                            Icon(
                                imageVector = if (selected) tab.selectedIcon else tab.unselectedIcon,
                                contentDescription = tab.title
                            )
                        }
                    } else {
                        Icon(
                            imageVector = if (tab == VendorNavTab.MENU && com.example.ui.LocalVendorLabels.current.isShop) (if (selected) Icons.Filled.Inventory2 else Icons.Outlined.Inventory2) else if (selected) tab.selectedIcon else tab.unselectedIcon,
                            contentDescription = tab.title
                        )
                    }
                },
                label = {
                    Text(
                        text = if (tab == VendorNavTab.MENU) com.example.ui.LocalVendorLabels.current.navMenu else tab.title,
                        fontSize = 12.sp,
                        fontWeight = if (selected) androidx.compose.ui.text.font.FontWeight.Bold else androidx.compose.ui.text.font.FontWeight.Medium
                    )
                },
                colors = NavigationBarItemDefaults.colors(
                    selectedIconColor = SpruceOnContainer,
                    selectedTextColor = SprucePrimary,
                    indicatorColor = SpruceContainer,
                    unselectedIconColor = Slate500,
                    unselectedTextColor = Slate500
                )
            )
        }
    }
}
