package com.example.ui.website

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.WebsitePlan
import com.example.data.model.WebsiteTier
import com.example.ui.theme.*
import com.example.util.WebsiteMath

// "Compare all plans": one table, the plans across and what you get down, in groups that open and close.

private val COL = 44.dp

private val groups = listOf(
    "Website" to listOf("website", "templates", "custom_domain", "hide_badge"),
    "Selling" to listOf("products", "orders", "table_ordering", "coupons", "reviews", "wishlist"),
    "Marketing" to listOf("push_offers", "whatsapp_campaigns", "flash_sale", "bundle_offers", "loyalty", "referral", "saved_carts", "marketing_analytics"),
    "AI" to listOf("ai_basic", "ai_advanced", "ai_chatbot", "ai_photos"),
    "Business tools" to listOf("gst_invoice", "advanced_reports", "staff_accounts", "export_data", "integrations", "api_access", "multi_branch", "b2b_pricing")
)

/** The features of all plans in their groups, each feature once. A feature this app does not know yet lands in "More". */
internal fun comparedFeatures(tiers: List<WebsiteTier>): List<Pair<String, List<String>>> {
    val all = tiers.flatMap { it.features }.distinct()
    val known = groups.flatMap { it.second }
    return (groups.map { (name, keys) -> name to keys.filter { it in all } } + ("More" to all.filter { it !in known })).filter { it.second.isNotEmpty() }
}

private fun short(name: String) = if (name.length > 6) name.take(3) + "." else name

@Composable
internal fun PlanCompare(plan: WebsitePlan) {
    val tiers = plan.tiers
    val sections = remember(tiers) { comparedFeatures(tiers) }
    var open by rememberSaveable { mutableStateOf(sections.firstOrNull()?.first ?: "") }
    val current = tiers.indexOfFirst { it.current }
    Surface(shape = RoundedCornerShape(20.dp), color = PolishSurfaceLight, modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(horizontal = 12.dp, vertical = 14.dp)) {
            Text("Compare all plans", fontSize = 18.sp, fontWeight = FontWeight.ExtraBold, modifier = Modifier.padding(horizontal = 4.dp))
            Row(Modifier.fillMaxWidth().padding(top = 10.dp).height(IntrinsicSize.Min), verticalAlignment = Alignment.CenterVertically) {
                Spacer(Modifier.weight(1f))
                tiers.forEachIndexed { i, t ->
                    Cell(i == current) { Text(short(t.name), fontSize = 12.sp, fontWeight = FontWeight.ExtraBold, color = SprucePrimaryDark, maxLines = 1) }
                }
            }
            CompareRow("Price a month", current) { tiers.forEach { t -> value(if (t.tier == "free") "₹0" else t.price?.let { WebsiteMath.rupees(it) } ?: "Ask") } }
            CompareRow("Fee per website order", current) { tiers.forEach { t -> value(WebsiteMath.percent(t.commissionPercent)) } }
            CompareRow("AI credits a month", current) { tiers.forEach { t -> value(if (t.aiCredits > 0) "${t.aiCredits}" else "—") } }
            sections.forEach { (name, keys) ->
                val shown = open == name
                Row(Modifier.fillMaxWidth().padding(top = 10.dp).clip(RoundedCornerShape(12.dp)).background(PolishSurfaceVariantLight).clickable { open = if (shown) "" else name }.padding(horizontal = 12.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("$name (${keys.size})", fontSize = 14.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                    Icon(if (shown) Icons.Filled.ExpandLess else Icons.Filled.ExpandMore, contentDescription = if (shown) "Close" else "Open")
                }
                if (shown) keys.forEach { key ->
                    CompareRow(plan.featureLabels[key] ?: key, current) {
                        tiers.forEach { t ->
                            val has = key in t.features
                            cell {
                                if (has) Icon(Icons.Filled.Check, contentDescription = "Yes, in ${t.name}", tint = SprucePrimary, modifier = Modifier.size(20.dp))
                                else Text("—", fontSize = 13.sp, color = Slate300, modifier = Modifier.semantics { contentDescription = "Not in ${t.name}" })
                            }
                        }
                    }
                }
            }
        }
    }
}

/** Fills the cells of one row, and shades the column of the plan the shop is on. */
private class Cells(val current: Int) {
    var at = 0
    @Composable fun cell(content: @Composable () -> Unit) { val i = at++; Cell(i == current, content) }
    @Composable fun value(text: String) = cell { Text(text, fontSize = 12.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center, maxLines = 1) }
}

@Composable
private fun CompareRow(label: String, current: Int, content: @Composable Cells.() -> Unit) {
    Column {
        Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min).heightIn(min = 40.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(label, fontSize = 13.sp, color = Slate700, modifier = Modifier.weight(1f).padding(horizontal = 4.dp, vertical = 8.dp))
            val cells = Cells(current)
            cells.content()
        }
        HorizontalDivider(color = PlanLine)
    }
}

@Composable
private fun Cell(shaded: Boolean, content: @Composable () -> Unit) {
    Box(Modifier.width(COL).heightIn(min = 36.dp).fillMaxHeight().background(if (shaded) SpruceContainerLight else Color.Transparent), contentAlignment = Alignment.Center) { content() }
}
