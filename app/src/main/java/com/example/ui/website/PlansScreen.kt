package com.example.ui.website

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.MyWebsite
import com.example.data.model.WebsitePlan
import com.example.ui.theme.*

/** The plans on a page of their own: the same content as the website's Plan tab, without the other tabs around it. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlansScreen(
    website: MyWebsite?,
    loading: Boolean,
    plan: WebsitePlan?,
    payMessage: String?,
    actions: WebsitePlanActions,
    onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit,
    onRefresh: () -> Unit,
    onOpenWebsite: () -> Unit,
    onBack: () -> Unit
) {
    BackHandler(onBack = onBack)
    LaunchedEffect(Unit) { onRefresh() }
    Scaffold(
        containerColor = PolishBackgroundLight,
        topBar = {
            TopAppBar(
                title = { Text("Plans", fontWeight = FontWeight.ExtraBold) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = PolishSurfaceLight)
            )
        }
    ) { pad ->
        Box(Modifier.padding(pad).fillMaxSize()) {
            val store = website?.storefront
            when {
                store != null && store.status != "draft" -> WebsitePlanTab(store, plan, payMessage, actions, onSave)
                website == null && loading -> CircularProgressIndicator(Modifier.align(Alignment.Center))
                else -> Column(Modifier.align(Alignment.Center).padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(if (website == null) "Could not load your plans" else "Plans are for your website", fontSize = 18.sp, fontWeight = FontWeight.ExtraBold, textAlign = TextAlign.Center)
                    Text(if (website == null) "Check your internet and try again." else "Finish setting up your website first. It is free to start.", color = Slate500, textAlign = TextAlign.Center)
                    Button(onClick = if (website == null) onRefresh else onOpenWebsite, modifier = Modifier.heightIn(min = 48.dp)) {
                        Text(if (website == null) "Try again" else "Set up my website", fontWeight = FontWeight.Bold)
                    }
                }
            }
        }
    }
}
