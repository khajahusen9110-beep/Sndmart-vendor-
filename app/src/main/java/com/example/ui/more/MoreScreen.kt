package com.example.ui.more

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.Vendor
import com.example.ui.components.ActionRow
import com.example.ui.components.AppCard
import com.example.ui.components.SectionTitle
import com.example.ui.theme.*

/** Everything that is not used many times a day, each with its name and one line about it. A null action hides its row. */
@Composable
fun MoreScreen(
    vendor: Vendor,
    planLine: String?,
    onOpenPlans: (() -> Unit)?,
    websiteLine: String?,
    onOpenWebsite: (() -> Unit)?,
    ratingLine: String,
    onOpenReviews: () -> Unit,
    quotesWaiting: Int,
    onOpenQuotes: (() -> Unit)?,
    onOpenProfile: () -> Unit,
    modifier: Modifier = Modifier
) {
    LazyColumn(modifier.fillMaxSize().background(PolishBackgroundLight), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (onOpenPlans != null) item {
            AppCard(color = BrandOrangeSoft) {
                ActionRow(Icons.Filled.WorkspacePremium, "Plans", planLine ?: "Your plan, prices and what you get", onOpenPlans, InkOnOrange, BrandOrange)
            }
        }
        if (onOpenWebsite != null || onOpenQuotes != null) {
            item { SectionTitle("Grow your business") }
            item {
                AppCard {
                    if (onOpenWebsite != null) ActionRow(Icons.Filled.Language, "My website", websiteLine ?: "Take orders on your own website", onOpenWebsite)
                    if (onOpenQuotes != null) ActionRow(Icons.Filled.RequestQuote, "Price requests", "Customers ask a price for custom work", onOpenQuotes,
                        badge = quotesWaiting.takeIf { it > 0 }?.toString())
                }
            }
        }
        item { SectionTitle("Your shop") }
        item {
            AppCard {
                ActionRow(Icons.Filled.Star, "Reviews", ratingLine, onOpenReviews)
                ActionRow(Icons.Filled.Storefront, "Shop profile and timings", "Name, photo, address, opening hours", onOpenProfile)
                ActionRow(Icons.Filled.NotificationsActive, "Order alert sound", "Turn on, test and log out", onOpenProfile)
            }
        }
    }
}
