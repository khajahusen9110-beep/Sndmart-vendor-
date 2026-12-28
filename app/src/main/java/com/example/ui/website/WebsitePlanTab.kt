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
    /** opens Razorpay: kind "plan" (months) or "ai_credits" (credits) */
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
        title = { Text("Wallet se ${WebsiteMath.rupees(walletPrice * months)} payment?") },
        text = { Text("Aapke wallet se ${WebsiteMath.rupees(walletPrice * months)} katenge aur plan $months mahine ke liye chalu hoga.") },
        confirmButton = {
            TextButton(onClick = {
                askWallet = false; busy = true; message = null
                actions.onPayFromWallet(walletKind, months) { err -> busy = false; message = err ?: "Payment ho gaya. Plan chalu hai." }
            }) { Text("Haan, payment karein") }
        },
        dismissButton = { TextButton(onClick = { askWallet = false }) { Text("Nahi") } }
    )

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Surface(shape = RoundedCornerShape(16.dp), color = if (plan.active) Color(0xFFDCFCE7) else Color(0xFFF1F5F9), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        when {
                            plan.freeAccess -> "Monthly plan: free"
                            plan.active && plan.tierName != null -> "${plan.tierName} plan chalu hai"
                            plan.active -> "Monthly plan chalu hai"
                            plan.ended -> "Plan khatam ho gaya"
                            else -> "Abhi: har website order par ${WebsiteMath.percent(plan.commissionPercent)}"
                        }, fontWeight = FontWeight.ExtraBold, fontSize = 18.sp
                    )
                    Text(
                        when {
                            plan.freeAccess -> "Sndmart ne aapko ye plan free diya hai."
                            plan.active -> "${WebsiteMath.niceDate(plan.endsOn)} tak (${plan.daysLeft ?: 0} din baaki). Website orders par 0% commission."
                            plan.ended -> "Website chalu hai, par ab har order par ${WebsiteMath.percent(plan.commissionPercent)} lagta hai aur apna domain nahi khulta."
                            else -> "Koi mahine ka kharch nahi."
                        }, fontSize = 13.sp
                    )
                }
            }
        }
        if (plan.tiers.isNotEmpty() && !plan.freeAccess) {
            item {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    plan.months.forEach { m -> FilterChip(selected = months == m, onClick = { months = m }, label = { Text(if (m == 1) "1 mahina" else "$m mahine") }) }
                }
            }
            plan.tiers.forEachIndexed { i, t ->
                item(key = "tier-${t.tier}") {
                    TierCard(t, WebsiteTier.added(plan.tiers, i).map { plan.featureLabels[it] ?: it }, i > 0, months, plan.active, plan.daysLeft, plan.walletAvailable, busy,
                        onPay = { kind -> busy = true; message = null; actions.onPayOnline(kind, months) { err -> busy = false; message = err } },
                        onWallet = { kind, price -> walletKind = kind; walletPrice = price; askWallet = true })
                }
            }
            if (!plan.active && plan.onSale) item {
                PlanCard("Aapke liye kaunsa sasta hai?") {
                    Text("Pichhle 30 din: ${plan.orders30d} website order, ${WebsiteMath.rupees(plan.sales30d)} ki bikri.", fontSize = 14.sp)
                    Text("${WebsiteMath.percent(plan.normalCommissionPercent)} commission: ${WebsiteMath.rupees(plan.commissionWouldBe30d)}. Growth plan: ${WebsiteMath.rupees(plan.price)}.", fontSize = 14.sp)
                    Text(if (plan.commissionWouldBe30d > plan.price) "Growth plan aapko sasta padega." else "Abhi Free plan (commission wala) aapko sasta padega.", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                }
            }
        } else if (plan.onSale) {
            item {
                PlanCard(if (plan.active) "Plan aage badhayein" else "Monthly plan lein") {
                    listOf("Website orders par 0% commission", "Apna domain, jaise biryanihouse.in", "\"Powered by Sndmart\" hata sakte hain").forEach { Text("✓  $it", fontSize = 14.sp) }
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 6.dp)) {
                        plan.months.forEach { m -> FilterChip(selected = months == m, onClick = { months = m }, label = { Text(if (m == 1) "1 mahina" else "$m mahine") }) }
                    }
                    Text(WebsiteMath.rupees(total), fontWeight = FontWeight.ExtraBold, fontSize = 26.sp)
                    if (plan.active) Text("Bache hue ${plan.daysLeft ?: 0} din jud jayenge.", fontSize = 13.sp, color = Muted)
                    Button(enabled = !busy, modifier = Modifier.fillMaxWidth(), onClick = {
                        busy = true; message = null
                        actions.onPayOnline("plan", months) { err -> busy = false; message = err }
                    }) { Text(if (busy) "Ruko…" else "UPI se ${WebsiteMath.rupees(total)} payment karein") }
                    OutlinedButton(enabled = !busy && plan.walletAvailable >= total, modifier = Modifier.fillMaxWidth(), onClick = { walletKind = "plan"; walletPrice = plan.price; askWallet = true }) {
                        Text("Wallet se (${WebsiteMath.rupees(plan.walletAvailable.coerceAtLeast(0.0))} hai)")
                    }
                }
            }
            if (!plan.active) item {
                PlanCard("Aapke liye kaunsa sasta hai?") {
                    Text("Pichhle 30 din: ${plan.orders30d} website order, ${WebsiteMath.rupees(plan.sales30d)} ki bikri.", fontSize = 14.sp)
                    Text("${WebsiteMath.percent(plan.normalCommissionPercent)} commission: ${WebsiteMath.rupees(plan.commissionWouldBe30d)}. Monthly plan: ${WebsiteMath.rupees(plan.price)}.", fontSize = 14.sp)
                    Text(if (plan.commissionWouldBe30d > plan.price) "Monthly plan aapko sasta padega." else "Abhi commission wala plan aapko sasta padega.", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                }
            }
        } else if (!plan.active) item { Text("Monthly plan aapke sheher mein jaldi aa raha hai.", color = Muted) }
        if (plan.active) item {
            PlanCard("\"Powered by Sndmart\"") {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Website ke neeche dikhayein", modifier = Modifier.weight(1f))
                    Switch(checked = store.badgeEnabled, enabled = !busy, onCheckedChange = { on ->
                        busy = true; message = null
                        onSave(mapOf("badge_enabled" to on)) { err -> busy = false; message = err ?: "Saved" }
                    })
                }
            }
        }
        plan.ai?.let { a -> item { WebsiteAiCredits(a, plan.walletAvailable, actions) } }
        (message ?: payMessage)?.let { m -> item { Text(m, fontSize = 14.sp, color = if (m == "Saved" || m.startsWith("Payment ho gaya")) OkGreen else MaterialTheme.colorScheme.error) } }
        if (plan.payments.isNotEmpty()) {
            item { Text("Payments", fontWeight = FontWeight.Bold) }
            items(plan.payments, key = { it.id }) { p ->
                Row(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                    Column(Modifier.weight(1f)) {
                        Text(if (p.kind == "plan") "${p.tierName ?: ""} Plan, ${p.quantity} ${if (p.quantity == 1) "mahina" else "mahine"}".trim() else "${p.quantity} AI credits", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                        Text(listOfNotNull(WebsiteMath.niceDate(p.paidOn), when (p.method) { "wallet" -> "Wallet"; "admin" -> "Sndmart ne diya"; else -> "UPI" },
                            if (p.status == "refunded") "wapas mila" else null).joinToString(" • "), fontSize = 12.sp, color = Muted)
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
                Text(when { t.tier == "free" -> "₹0"; t.price != null -> "${WebsiteMath.rupees(t.price)}/mahina"; else -> "Jaldi aa raha hai" },
                    fontWeight = FontWeight.Bold, color = if (t.price == null && t.tier != "free") Muted else Color.Unspecified)
            }
            t.blurb?.let { Text(it, fontSize = 13.sp, color = Muted) }
            if (t.current) Text("Aapka plan abhi", fontSize = 12.sp, fontWeight = FontWeight.Bold, color = OkGreen)
            if (more) Text("Pichle plan ka sab kuch, aur:", fontSize = 12.sp, color = Muted)
            adds.forEach { Text("✓  $it", fontSize = 14.sp) }
            if (t.tier != "free" && t.onSale && t.price != null) {
                val total = t.price * months
                if (t.current && active) Text("Bache hue ${daysLeft ?: 0} din jud jayenge.", fontSize = 13.sp, color = Muted)
                else if (active) Text("Abhi ke plan ke bache din is plan ke din ban jayenge (keemat ke hisaab se).", fontSize = 13.sp, color = Muted)
                Button(enabled = !busy, modifier = Modifier.fillMaxWidth(), onClick = { onPay(kind) }) {
                    Text(if (busy) "Ruko…" else "${if (t.current) "Badhayein" else "Lein"}: UPI se ${WebsiteMath.rupees(total)}")
                }
                OutlinedButton(enabled = !busy && wallet >= total, modifier = Modifier.fillMaxWidth(), onClick = { onWallet(kind, t.price) }) {
                    Text("Wallet se (${WebsiteMath.rupees(wallet.coerceAtLeast(0.0))} hai)")
                }
            }
        }
    }
}
