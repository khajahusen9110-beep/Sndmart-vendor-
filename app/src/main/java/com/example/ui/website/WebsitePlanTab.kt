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
import com.example.data.model.WebsiteAutopay
import com.example.data.model.WebsiteAutopayStep
import com.example.data.model.WebsitePlan
import com.example.data.model.WebsiteTier
import com.example.util.WebsiteMath

/** What the paid parts of the website can ask for. Each callback reports an error message, or null when it worked. */
data class WebsitePlanActions(
    val onLoad: () -> Unit,
    /** opens Razorpay: kind "plan" (months), "ai_credits" / "wa_credits" (a pack) or "ai_amount" / "wa_amount" (rupees) */
    val onPayOnline: (String, Int, (String?) -> Unit) -> Unit,
    val onPayFromWallet: (String, Int, (String?) -> Unit) -> Unit,
    /** plan, months, and true = the first payment is today (false = the plan is paid already, only approve) */
    val onAutopay: (String, Int, Boolean, (String?) -> Unit) -> Unit = { _, _, _, done -> done(null) },
    val onStopAutopay: ((String?) -> Unit) -> Unit = { it(null) },
    /** set = the offer price is paid and auto pay is still to be approved */
    val step: WebsiteAutopayStep? = null,
    val onCloseStep: () -> Unit = {},
    /** Razorpay's own page to approve auto pay, when the payment screen did not finish it */
    val approvalUrl: String? = null
)

internal val PlanMuted = Color(0xFF64748B)
internal val PlanLine = Color(0xFFE2E8F0)
internal val PlanGreen = Color(0xFF16A34A)

@Composable
fun WebsitePlanTab(store: Storefront, plan: WebsitePlan?, payMessage: String?, actions: WebsitePlanActions, onSave: (Map<String, Any?>, (String?) -> Unit) -> Unit) {
    // also when the shop comes back from its UPI app or the browser
    androidx.lifecycle.compose.LifecycleResumeEffect(Unit) { actions.onLoad(); onPauseOrDispose { } }
    var months by rememberSaveable { mutableIntStateOf(1) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var askWallet by remember { mutableStateOf(false) }
    // which plan the wallet dialog pays for: "plan" (Growth) or "plan:pro" / "plan:enterprise"
    var walletKind by remember { mutableStateOf("plan") }
    var walletTotal by remember { mutableStateOf(0.0) }
    var askStop by remember { mutableStateOf(false) }
    if (plan == null) { Box(Modifier.fillMaxSize()) { CircularProgressIndicator(Modifier.align(Alignment.Center)) }; return }
    val total = plan.price * months

    if (askWallet) AlertDialog(
        onDismissRequest = { askWallet = false },
        title = { Text("Pay ${WebsiteMath.rupees(walletTotal)} from the wallet?") },
        text = { Text("${WebsiteMath.rupees(walletTotal)} will be taken from your wallet and the plan starts for $months ${if (months == 1) "month" else "months"}.") },
        confirmButton = {
            TextButton(onClick = {
                askWallet = false; busy = true; message = null
                actions.onPayFromWallet(walletKind, months) { err -> busy = false; message = err ?: "Payment done. The plan is on." }
            }) { Text("Yes, pay") }
        },
        dismissButton = { TextButton(onClick = { askWallet = false }) { Text("No") } }
    )

    val auto = plan.autopay
    if (askStop && auto != null) AlertDialog(
        onDismissRequest = { askStop = false },
        title = { Text("Turn auto pay off?") },
        text = { Text("Your bank takes no more money. The ${auto.tierName} plan stays${plan.endsOn?.let { " until ${WebsiteMath.niceDate(it)}" } ?: ""}, then you pay it yourself.") },
        confirmButton = {
            TextButton(onClick = { askStop = false; busy = true; message = null; actions.onStopAutopay { err -> busy = false; message = err } }) { Text("Turn off", color = MaterialTheme.colorScheme.error) }
        },
        dismissButton = { TextButton(onClick = { askStop = false }) { Text("Keep it") } }
    )
    actions.step?.let { step ->
        AlertDialog(
            onDismissRequest = actions.onCloseStep,
            title = { Text("Paid. One more step") },
            text = { Text("Approve auto pay in your UPI app. Nothing more to pay today: ${WebsiteMath.rupees(step.amount)} ${WebsiteAutopay.every(step.months)} for ${step.tierName} starts when the days you paid for end. You can turn it off at any time.") },
            confirmButton = { TextButton(onClick = { busy = true; message = null; actions.onAutopay(step.tier, step.months, false) { err -> busy = false; message = err } }) { Text("Approve auto pay") } },
            dismissButton = { TextButton(onClick = actions.onCloseStep) { Text("Not now") } }
        )
    }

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
        if (auto != null) item(key = "autopay") { AutopayCard(auto, busy) { askStop = true } }
        else plan.autopayFailed?.let { f -> item(key = "autopay-failed") { AutopayFailedCard(f) } }
        // next to the plans, where the shop looks after a payment
        (message ?: payMessage)?.let { m -> item(key = "message") { PlanMessage(m, actions.approvalUrl) } }
        if (plan.tiers.isNotEmpty() && !plan.freeAccess) {
            item {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Pay for", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                    ChoiceRow(plan.months.map { m -> "$m" to if (m == 1) "month" else "months" }, plan.months.indexOf(months)) { months = plan.months[it] }
                }
            }
            plan.tiers.forEachIndexed { i, t ->
                item(key = "tier-${t.tier}") {
                    TierCard(t, WebsiteTier.added(plan.tiers, i).map { plan.featureLabels[it] ?: it }, i > 0, months, plan, busy,
                        onPay = { kind -> busy = true; message = null; actions.onPayOnline(kind, months) { err -> busy = false; message = err } },
                        onWallet = { kind, sum -> walletKind = kind; walletTotal = sum; askWallet = true },
                        onAutopay = { payNow -> busy = true; message = null; actions.onAutopay(t.tier, months, payNow) { err -> busy = false; message = err } },
                        onOfferOver = actions.onLoad)
                }
            }
            if (plan.onSale) item {
                PlanCard("Which plan is cheapest for you?") {
                    Text("Last 30 days: ${plan.orders30d} website orders, ${WebsiteMath.rupees(plan.sales30d)} sales. At these sales, one month costs you:", fontSize = 14.sp)
                    plan.tiers.filter { it.onSale && it.price != null }.forEach { t ->
                        val best = t == plan.cheapest
                        Row(Modifier.fillMaxWidth()) {
                            Text(t.name + if (best) "  ✓ cheapest" else "", fontWeight = if (best) FontWeight.Bold else FontWeight.Normal, fontSize = 14.sp, color = if (best) PlanGreen else Color.Unspecified, modifier = Modifier.weight(1f))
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
                    if (plan.active) Text("Your remaining ${plan.daysLeft ?: 0} days are added.", fontSize = 13.sp, color = PlanMuted)
                    Button(enabled = !busy, modifier = Modifier.fillMaxWidth(), onClick = {
                        busy = true; message = null
                        actions.onPayOnline("plan", months) { err -> busy = false; message = err }
                    }) { Text(if (busy) "Please wait…" else "Pay ${WebsiteMath.rupees(total)} by UPI") }
                    OutlinedButton(enabled = !busy && plan.walletAvailable >= total, modifier = Modifier.fillMaxWidth(), onClick = { walletKind = "plan"; walletTotal = total; askWallet = true }) {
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
        } else if (!plan.active) item { Text("The monthly plan is coming soon in your city.", color = PlanMuted) }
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
        if (plan.payments.isNotEmpty()) {
            item { Text("Payments", fontWeight = FontWeight.Bold) }
            items(plan.payments, key = { it.id }) { p ->
                Row(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                    Column(Modifier.weight(1f)) {
                        Text(p.label, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                        Text(listOfNotNull(WebsiteMath.niceDate(p.paidOn), when (p.method) { "wallet" -> "Wallet"; "autopay" -> "Auto pay"; "admin" -> "Given by Sndmart"; else -> "UPI" },
                            if (p.status == "refunded") "refunded" else null).joinToString(" • "), fontSize = 12.sp, color = PlanMuted)
                    }
                    Text(WebsiteMath.rupees(p.amount), fontWeight = FontWeight.Bold)
                }
                HorizontalDivider(color = PlanLine)
            }
        }
    }
}

@Composable
private fun PlanCard(title: String, content: @Composable ColumnScope.() -> Unit) {
    Surface(shape = RoundedCornerShape(16.dp), color = Color.White, border = BorderStroke(1.dp, PlanLine), modifier = Modifier.fillMaxWidth()) {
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
        "No plan changes the commission on Sndmart app orders.", fontSize = 12.sp, color = PlanMuted)
}
