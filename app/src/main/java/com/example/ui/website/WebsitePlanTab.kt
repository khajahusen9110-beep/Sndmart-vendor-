@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package com.example.ui.website

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.Storefront
import com.example.data.model.WebsitePlan
import com.example.data.model.WebsiteTier
import com.example.util.WebsiteMath

/** What the paid parts of the website can ask for. Each callback reports an error message, or null when it worked. */
data class WebsitePlanActions(
    val onLoad: () -> Unit,
    /** opens Razorpay: kind "plan" (months), "ai_credits" / "wa_credits" (a pack) or "ai_amount" / "wa_amount" (rupees) */
    val onPayOnline: (String, Int, (String?) -> Unit) -> Unit,
    val onPayFromWallet: (String, Int, (String?) -> Unit) -> Unit
)

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val OkGreen = Color(0xFF16A34A)

@Composable
fun WebsitePlanTab(store: Storefront, plan: WebsitePlan?, payMessage: String?, actions: WebsitePlanActions, onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit) {
    LaunchedEffect(Unit) { actions.onLoad() }
    var months by rememberSaveable { mutableIntStateOf(1) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var askWallet by remember { mutableStateOf(false) }
    // which plan the wallet dialog pays for: "plan" (Growth) or "plan:pro" / "plan:enterprise"
    var walletKind by remember { mutableStateOf("plan") }
    var walletPrice by remember { mutableStateOf(0.0) }
    if (plan == null) { Box(Modifier.fillMaxSize()) { CircularProgressIndicator(Modifier.align(Alignment.Center)) }; return }
    val total = plan.price * months

    if (askWallet) AlertDialog(
        onDismissRequest = { askWallet = false },
        title = { Text("Pay ${WebsiteMath.rupees(walletPrice * months)} from the wallet?") },
        text = { Text("${WebsiteMath.rupees(walletPrice * months)} will be taken from your wallet and the plan starts for $months ${if (months == 1) "month" else "months"}.") },
        confirmButton = {
            TextButton(onClick = {
                askWallet = false; busy = true; message = null
                actions.onPayFromWallet(walletKind, months) { err -> busy = false; message = err ?: "Payment done. The plan is on." }
            }) { Text("Yes, pay") }
        },
        dismissButton = { TextButton(onClick = { askWallet = false }) { Text("No") } }
    )

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Surface(shape = RoundedCornerShape(16.dp), color = if (plan.active) Color(0xFFDCFCE7) else Color(0xFFF1F5F9), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        when {
                            plan.freeAccess -> "Monthly plan: free"
                            plan.active && plan.tierName != null -> "${plan.tierName} plan is on"
                            plan.active -> "Monthly plan is on"
                            plan.ended -> "The plan has ended"
                            else -> "Free plan: ${WebsiteMath.percent(plan.commissionPercent)} per website order"
                        }, fontWeight = FontWeight.ExtraBold, fontSize = 18.sp
                    )
                    Text(
                        when {
                            plan.freeAccess -> "Sndmart gave you this plan for free."
                            plan.active -> "Until ${WebsiteMath.niceDate(plan.endsOn)} (${plan.daysLeft ?: 0} days left). ${WebsiteMath.percent(plan.commissionPercent)} per website order."
                            plan.ended -> "The website is still on, but every order now costs ${WebsiteMath.percent(plan.commissionPercent)} and your own domain does not open."
                            else -> "No monthly cost."
                        }, fontSize = 13.sp
                    )
                }
            }
        }
        if (plan.tiers.isNotEmpty() && !plan.freeAccess) {
            item {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    plan.months.forEach { m -> FilterChip(selected = months == m, onClick = { months = m }, label = { Text(if (m == 1) "1 month" else "$m months") }) }
                }
            }
            plan.tiers.forEachIndexed { i, t ->
                item(key = "tier-${t.tier}") {
                    TierCard(t, WebsiteTier.added(plan.tiers, i).map { plan.featureLabels[it] ?: it }, i > 0, months, plan.active, plan.daysLeft, plan.walletAvailable, busy,
                        onPay = { kind -> busy = true; message = null; actions.onPayOnline(kind, months) { err -> busy = false; message = err } },
                        onWallet = { kind, price -> walletKind = kind; walletPrice = price; askWallet = true })
                }
            }
            if (plan.onSale) item {
                PlanCard("Which plan is cheapest for you?") {
                    Text("Last 30 days: ${plan.orders30d} website orders, ${WebsiteMath.rupees(plan.sales30d)} sales. At these sales, one month costs you:", fontSize = 14.sp)
                    plan.tiers.filter { it.onSale && it.price != null }.forEach { t ->
                        val best = t == plan.cheapest
                        Row(Modifier.fillMaxWidth()) {
                            Text(t.name + if (best) "  ✓ cheapest" else "", fontWeight = if (best) FontWeight.Bold else FontWeight.Normal, fontSize = 14.sp, color = if (best) OkGreen else Color.Unspecified, modifier = Modifier.weight(1f))
                            Text(WebsiteMath.rupees(plan.monthCost(t)), fontWeight = if (best) FontWeight.Bold else FontWeight.Normal, fontSize = 14.sp)
                        }
                    }
                }
            }
            item { FeeNote(plan) }
        } else if (plan.onSale) {
            item {
                PlanCard(if (plan.active) "Extend the plan" else "Take a monthly plan") {
                    listOf("Lower fee on website orders", "Your own domain, for example biryanihouse.in", "You can remove \"Powered by Sndmart\"").forEach { Text("✓  $it", fontSize = 14.sp) }
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 6.dp)) {
                        plan.months.forEach { m -> FilterChip(selected = months == m, onClick = { months = m }, label = { Text(if (m == 1) "1 month" else "$m months") }) }
                    }
                    Text(WebsiteMath.rupees(total), fontWeight = FontWeight.ExtraBold, fontSize = 26.sp)
                    if (plan.active) Text("Your remaining ${plan.daysLeft ?: 0} days are added.", fontSize = 13.sp, color = Muted)
                    Button(enabled = !busy, modifier = Modifier.fillMaxWidth(), onClick = {
                        busy = true; message = null
                        actions.onPayOnline("plan", months) { err -> busy = false; message = err }
                    }) { Text(if (busy) "Please wait…" else "Pay ${WebsiteMath.rupees(total)} by UPI") }
                    OutlinedButton(enabled = !busy && plan.walletAvailable >= total, modifier = Modifier.fillMaxWidth(), onClick = { walletKind = "plan"; walletPrice = plan.price; askWallet = true }) {
                        Text("From wallet (${WebsiteMath.rupees(plan.walletAvailable.coerceAtLeast(0.0))})")
                    }
                }
            }
            if (!plan.active) item {
                PlanCard("Which plan is cheapest for you?") {
                    Text("Last 30 days: ${plan.orders30d} website orders, ${WebsiteMath.rupees(plan.sales30d)} sales.", fontSize = 14.sp)
                    Text("${WebsiteMath.percent(plan.normalCommissionPercent)} commission: ${WebsiteMath.rupees(plan.commissionWouldBe30d)}. Monthly plan: ${WebsiteMath.rupees(plan.price)}.", fontSize = 14.sp)
                    Text(if (plan.commissionWouldBe30d > plan.price) "The monthly plan is cheaper for you." else "The plan with a fee per order is cheaper for you now.", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                }
            }
        } else if (!plan.active) item { Text("The monthly plan is coming soon in your city.", color = Muted) }
        if (plan.active) item {
            PlanCard("\"Powered by Sndmart\"") {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Show it at the bottom of the website", modifier = Modifier.weight(1f))
                    Switch(checked = store.badgeEnabled, enabled = !busy, onCheckedChange = { on ->
                        busy = true; message = null
                        onSave(mapOf("badge_enabled" to on)) { err -> busy = false; message = err ?: "Saved" }
                    })
                }
            }
        }
        if (plan.ai != null) item { WebsiteAiCredits(plan, actions) }
        if (plan.wa != null) item { WebsiteWaCredits(plan, actions) }
        (message ?: payMessage)?.let { m -> item { Text(m, fontSize = 14.sp, color = if (m == "Saved" || m.startsWith("Paid")) OkGreen else MaterialTheme.colorScheme.error) } }
        if (plan.payments.isNotEmpty()) {
            item { Text("Payments", fontWeight = FontWeight.Bold) }
            items(plan.payments, key = { it.id }) { p ->
                Row(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                    Column(Modifier.weight(1f)) {
                        Text(p.label, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                        Text(listOfNotNull(WebsiteMath.niceDate(p.paidOn), when (p.method) { "wallet" -> "Wallet"; "admin" -> "Given by Sndmart"; else -> "UPI" },
                            if (p.status == "refunded") "refunded" else null).joinToString(" • "), fontSize = 12.sp, color = Muted)
                    }
                    Text(WebsiteMath.rupees(p.amount), fontWeight = FontWeight.Bold)
                }
                HorizontalDivider(color = Line)
            }
        }
    }
}

@Composable
private fun PlanCard(title: String, content: @Composable ColumnScope.() -> Unit) {
    Surface(shape = RoundedCornerShape(16.dp), color = Color.White, border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(title, fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            content()
        }
    }
}

/** What Sndmart takes, in plain words, so no order comes as a surprise. */
@Composable
private fun FeeNote(plan: WebsitePlan) {
    Text((if (plan.paymentFeePercent > 0) "Website orders paid online also have a ${WebsiteMath.percent(plan.paymentFeePercent)} payment gateway fee (on every plan). Cash orders do not. " else "") +
        "No plan changes the commission on Sndmart app orders.", fontSize = 12.sp, color = Muted)
}

/** One of the four plans: what it adds, its price, and the buttons to take it. */
@Composable
private fun TierCard(t: WebsiteTier, adds: List<String>, more: Boolean, months: Int, active: Boolean, daysLeft: Int?, wallet: Double, busy: Boolean,
                     onPay: (String) -> Unit, onWallet: (String, Double) -> Unit) {
    val kind = if (t.tier == "growth") "plan" else "plan:${t.tier}"
    Surface(shape = RoundedCornerShape(16.dp), color = if (t.current) Color(0xFFF0FDF4) else Color.White,
        border = BorderStroke(if (t.current) 2.dp else 1.dp, if (t.current) OkGreen else Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(t.name, fontWeight = FontWeight.ExtraBold, fontSize = 18.sp, modifier = Modifier.weight(1f))
                Text(when { t.tier == "free" -> "₹0"; t.price != null -> "${WebsiteMath.rupees(t.price)}/month"; t.tier == "enterprise" -> "Talk to Sndmart"; else -> "Coming soon" },
                    fontWeight = FontWeight.Bold, color = if (t.price == null && t.tier != "free") Muted else Color.Unspecified)
            }
            t.blurb?.let { Text(it, fontSize = 13.sp, color = Muted) }
            if (t.price != null) {
                Text(if (t.commissionPercent == 0.0) "0% fee on website orders" else "${WebsiteMath.percent(t.commissionPercent)} per website order", fontSize = 14.sp, fontWeight = FontWeight.Bold)
                if (t.aiCredits > 0) Text("${t.aiCredits} AI credits every month", fontSize = 14.sp)
                else if (t.welcomeCredits > 0) Text("${t.welcomeCredits} AI credits to start, then recharge", fontSize = 14.sp)
            }
            if (t.current) Text("Your plan now", fontSize = 12.sp, fontWeight = FontWeight.Bold, color = OkGreen)
            if (more) Text("Everything in the plan before, and:", fontSize = 12.sp, color = Muted)
            adds.forEach { Text("✓  $it", fontSize = 14.sp) }
            if (t.tier != "free" && t.onSale && t.price != null) {
                val total = t.price * months
                if (t.current && active) Text("Your remaining ${daysLeft ?: 0} days are added.", fontSize = 13.sp, color = Muted)
                else if (active) Text("The days left on your plan now become days of this plan (by price).", fontSize = 13.sp, color = Muted)
                Button(enabled = !busy, modifier = Modifier.fillMaxWidth(), onClick = { onPay(kind) }) {
                    Text(if (busy) "Please wait…" else "${if (t.current) "Extend" else "Buy"}: ${WebsiteMath.rupees(total)} by UPI")
                }
                OutlinedButton(enabled = !busy && wallet >= total, modifier = Modifier.fillMaxWidth(), onClick = { onWallet(kind, t.price) }) {
                    Text("From wallet (${WebsiteMath.rupees(wallet.coerceAtLeast(0.0))})")
                }
            }
        }
    }
}
