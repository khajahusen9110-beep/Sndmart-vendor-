@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package com.example.ui.website

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.WebsiteAutopay
import com.example.data.model.WebsitePlan
import com.example.data.model.WebsitePlanOffer
import com.example.data.model.WebsiteTier
import com.example.ui.theme.*
import com.example.util.WebsiteMath
import kotlinx.coroutines.delay

// The cards of the Plan page: one plan with its price, offer and countdown, and auto pay.

private val rs = WebsiteMath::rupees

/** One of the four plans: its price today, the fee per order, the ways to take it and what it adds. */
@Composable
internal fun TierCard(t: WebsiteTier, adds: List<String>, before: String?, months: Int, plan: WebsitePlan, busy: Boolean, best: Boolean,
                      onPay: (String) -> Unit, onWallet: (String, Double) -> Unit, onAutopay: (Boolean) -> Unit, onOfferOver: () -> Unit) {
    val sold = t.tier != "free" && t.onSale && t.price != null
    val offer = t.offer.takeIf { sold }
    var all by rememberSaveable(t.tier) { mutableStateOf(false) }
    val edge = when { offer != null -> BrandOrange; t.current -> PlanGreen; best -> BrandOrange; else -> PlanLine }
    Surface(shape = RoundedCornerShape(24.dp), color = Color.White, border = BorderStroke(if (edge == PlanLine) 1.dp else 2.dp, edge), modifier = Modifier.fillMaxWidth()) {
        Column {
            if (offer != null) OfferRibbon(offer, plan.clockSkew, onOfferOver)
            Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    val mid = Modifier.align(Alignment.CenterVertically)
                    Text(t.name, fontWeight = FontWeight.ExtraBold, fontSize = 22.sp, modifier = mid)
                    if (t.current) Box(mid) { Tag("Your plan now", PlanGreen) }
                    if (best && !t.current) Box(mid) { Tag("Costs you least", BrandOrangeText) }
                }
                t.blurb?.let { Text(it, fontSize = 14.sp, color = PlanMuted) }
                PriceLine(t, offer)
                if (t.price != null) Surface(color = SpruceContainerLight, shape = RoundedCornerShape(14.dp), modifier = Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) {
                        Text(if (t.commissionPercent == 0.0) "0% fee on website orders" else "${WebsiteMath.percent(t.commissionPercent)} fee on each website order",
                            fontSize = 15.sp, fontWeight = FontWeight.ExtraBold, color = SprucePrimaryDark)
                        if (t.aiCredits > 0) Text("${t.aiCredits} AI credits every month", fontSize = 13.sp, color = SprucePrimaryDark)
                        else if (t.welcomeCredits > 0) Text("${t.welcomeCredits} AI credits to start, then recharge", fontSize = 13.sp, color = SprucePrimaryDark)
                    }
                }
                if (sold) TierPay(t, months, plan, busy, onPay, onWallet, onAutopay)
                HorizontalDivider(Modifier.padding(vertical = 6.dp), color = PlanLine)
                Text(if (before != null) "Everything in $before, plus:" else "What you get:", fontSize = 14.sp, fontWeight = FontWeight.ExtraBold)
                (if (all) adds else adds.take(SHOWN)).forEach { a ->
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Icon(Icons.Filled.Check, contentDescription = null, tint = PlanGreen, modifier = Modifier.size(18.dp))
                        Text(a, fontSize = 14.sp, modifier = Modifier.weight(1f))
                    }
                }
                if (adds.size > SHOWN) TextButton(onClick = { all = !all }, contentPadding = PaddingValues(0.dp)) {
                    Text(if (all) "Show less" else "Show ${adds.size - SHOWN} more", fontWeight = FontWeight.Bold)
                }
            }
        }
    }
}

private const val SHOWN = 5

/** Equal cells next to each other, one of them chosen: a word and a small line under it. */
@Composable
internal fun ChoiceRow(cells: List<Pair<String, String>>, chosen: Int, onChoose: (Int) -> Unit) {
    val main = MaterialTheme.colorScheme.primary
    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min).selectableGroup(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        cells.forEachIndexed { i, (title, line) ->
            val on = i == chosen
            Surface(shape = RoundedCornerShape(14.dp), color = if (on) main.copy(alpha = 0.10f) else Color.White, border = BorderStroke(if (on) 2.dp else 1.dp, if (on) main else Color(0xFFDBD3C1)),
                modifier = Modifier.weight(1f).fillMaxHeight().selectable(selected = on, role = Role.RadioButton) { onChoose(i) }) {
                Column(Modifier.padding(horizontal = 6.dp, vertical = 9.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                    Text(title, fontSize = 15.sp, fontWeight = FontWeight.ExtraBold, color = if (on) main else Color(0xFF17241C), textAlign = TextAlign.Center)
                    Text(line, fontSize = 11.sp, lineHeight = 14.sp, color = PlanMuted, textAlign = TextAlign.Center)
                }
            }
        }
    }
}

@Composable
private fun OfferRibbon(offer: WebsitePlanOffer, skew: Long, onOver: () -> Unit) {
    Row(Modifier.fillMaxWidth().background(Brush.horizontalGradient(listOf(Color(0xFFD9660F), Color(0xFFB3261E)))).padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(offer.label, color = Color.White, fontWeight = FontWeight.ExtraBold, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        if (offer.endsAt != null) {
            var left by remember(offer.id, offer.endsAt) { mutableLongStateOf(offer.endsAt - System.currentTimeMillis() - skew) }
            LaunchedEffect(offer.id, offer.endsAt) {
                while (left > 0) { delay(1000); left = offer.endsAt - System.currentTimeMillis() - skew }
                onOver() // the normal price is back
            }
            Surface(color = Color(0x33000000), shape = RoundedCornerShape(8.dp)) {
                Text(if (left > 0) "ends in ${WebsiteMath.countdown(left)}" else "over", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 12.sp,
                    style = TextStyle(fontFeatureSettings = "tnum"), modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp))
            }
        }
    }
}

@Composable
private fun Tag(text: String, color: Color) {
    Surface(color = color, shape = RoundedCornerShape(50)) { Text(text, color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)) }
}

/** "₹799 ₹299 /month 62% OFF" and for how long */
@Composable
private fun PriceLine(t: WebsiteTier, offer: WebsitePlanOffer?) {
    val price = offer?.price ?: if (t.tier == "free") 0.0 else t.price
    if (price == null) { Text(if (t.tier == "enterprise") "Talk to Myzaar" else "Coming soon", fontWeight = FontWeight.Bold, color = PlanMuted); return }
    val strike = t.strikePrice?.takeIf { it > price }
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        val mid = Modifier.align(Alignment.CenterVertically)
        if (strike != null) Text(rs(strike), fontSize = 17.sp, color = PlanMuted, textDecoration = TextDecoration.LineThrough, modifier = mid)
        Text(rs(price), fontSize = 34.sp, fontWeight = FontWeight.ExtraBold, modifier = mid)
        if (t.tier != "free") Text("/month", fontSize = 14.sp, color = PlanMuted, modifier = mid)
        if (strike != null) Box(mid) { Tag("${offer?.offPercent ?: WebsiteMath.offPercent(price, strike)}% OFF", PlanGreen) }
    }
    if (offer != null && t.price != null) Text(when (offer.monthsLeft) {
        null -> "This price every month."
        1 -> "For your first month at this price, then ${rs(t.price)}/month."
        else -> "For ${offer.monthsLeft} months, then ${rs(t.price)}/month."
    }, fontSize = 13.sp, color = Color(0xFFB4530C), fontWeight = FontWeight.SemiBold)
}

/** Auto pay or pay once, what it costs today and later, and the button. */
@Composable
private fun TierPay(t: WebsiteTier, months: Int, plan: WebsitePlan, busy: Boolean, onPay: (String) -> Unit, onWallet: (String, Double) -> Unit, onAutopay: (Boolean) -> Unit) {
    val kind = if (t.tier == "growth") "plan" else "plan:${t.tier}"
    val q = t.quote(months)
    val auto = plan.autopay
    if (auto?.tier == t.tier) { Text("Auto pay renews this plan. There is nothing to do.", fontSize = 13.sp, color = PlanGreen, fontWeight = FontWeight.SemiBold); return }
    val extend = t.current && plan.active
    val canAuto = plan.autopayAvailable && q.autopay
    var once by rememberSaveable(t.tier) { mutableStateOf(false) }
    val period = if (months == 1) "1 month" else "$months months"
    val every = WebsiteAutopay.every(months)

    Spacer(Modifier.height(4.dp))
    if (canAuto) ChoiceRow(listOf("Auto pay" to "${rs(q.renew)} $every", "Pay once" to "${rs(q.amount)} for $period"), if (once) 1 else 0) { once = it == 1 }
    if (canAuto && !once) {
        val stepTwo = q.renew > q.amount
        Text(when {
            extend -> "Nothing to pay today. Your bank pays ${rs(q.renew)} $every, first on ${WebsiteMath.niceDate(plan.endsOn)}."
            stepTwo -> "Today ${rs(q.amount)} for $period. Then approve auto pay: ${rs(q.renew)} $every."
            else -> "${rs(q.amount)} today, then ${rs(q.renew)} $every."
        } + " You approve once in your UPI app and can turn it off at any time.", fontSize = 13.sp)
        OtherPlanNote(t, plan)
        PayButton(busy, if (extend) "Turn on auto pay" else if (stepTwo) "Pay ${rs(q.amount)} by UPI" else "Start auto pay: ${rs(q.amount)}") { onAutopay(!extend) }
        return
    }
    if (months > 1 || q.saved > 0) FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        val mid = Modifier.align(Alignment.CenterVertically)
        Text("$period:", fontSize = 14.sp, modifier = mid)
        if (q.saved > 0) Text(rs(q.regular), fontSize = 14.sp, color = PlanMuted, textDecoration = TextDecoration.LineThrough, modifier = mid)
        Text(rs(q.amount), fontSize = 16.sp, fontWeight = FontWeight.ExtraBold, modifier = mid)
        if (q.saved > 0) Text("you save ${rs(q.saved)}", fontSize = 13.sp, color = PlanGreen, fontWeight = FontWeight.Bold, modifier = mid)
    }
    if (extend) Text("Your remaining ${plan.daysLeft ?: 0} days are added.", fontSize = 13.sp, color = PlanMuted) else OtherPlanNote(t, plan)
    PayButton(busy, "${if (t.current) "Extend" else "Buy"}: ${rs(q.amount)} by UPI") { onPay(kind) }
    OutlinedButton(enabled = !busy && plan.walletAvailable >= q.amount, modifier = Modifier.fillMaxWidth(), onClick = { onWallet(kind, q.amount) }) {
        Text("From wallet (${rs(plan.walletAvailable.coerceAtLeast(0.0))})")
    }
}

/** Taking another plan while one runs: what happens to its days and its auto pay. */
@Composable
private fun OtherPlanNote(t: WebsiteTier, plan: WebsitePlan) {
    if (!plan.active || t.current) return
    Text("The days left on your plan now become days of this plan (by price)." + (plan.autopay?.let { " Auto pay for ${it.tierName} stops." } ?: ""), fontSize = 13.sp, color = PlanMuted)
}

@Composable
private fun PayButton(busy: Boolean, text: String, onClick: () -> Unit) =
    Button(enabled = !busy, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp), shape = RoundedCornerShape(14.dp), onClick = onClick) { Text(if (busy) "Please wait…" else text, fontWeight = FontWeight.Bold, fontSize = 15.sp) }

@Composable
internal fun AutopayCard(a: WebsiteAutopay, busy: Boolean, onStop: () -> Unit) {
    val waiting = a.status == "pending" || a.status == "paused"
    Surface(shape = RoundedCornerShape(20.dp), color = if (waiting) Color(0xFFFFF7E6) else Color(0xFFE1EFF0), border = BorderStroke(1.dp, if (waiting) Color(0xFFEBC765) else Color(0xFFBFDFE2)), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Auto pay", fontWeight = FontWeight.ExtraBold, fontSize = 18.sp, modifier = Modifier.weight(1f))
                when (a.status) { "pending" -> Tag("Bank tries again", Color(0xFF8A4B00)); "paused" -> Tag("Paused", Color(0xFF8A4B00)); else -> Tag("On", PlanGreen) }
            }
            Text("${rs(a.amount)} ${a.every} for ${a.tierName}", fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Text(when {
                a.status == "pending" -> "Your bank could not pay. It tries again in the next days, so please keep ${rs(a.amount)} in the account. Your plan stays on until then."
                a.status == "paused" -> "Auto pay is paused in your UPI app. Turn it on again there, or your plan ends on its last day."
                a.nextOn != null -> "Next payment: ${WebsiteMath.niceDate(a.nextOn)}"
                else -> "Your bank pays by itself."
            }, fontSize = 13.sp)
            TextButton(enabled = !busy, contentPadding = PaddingValues(0.dp), onClick = onStop) { Text("Turn auto pay off") }
        }
    }
}

@Composable
internal fun AutopayFailedCard(a: WebsiteAutopay) {
    Surface(shape = RoundedCornerShape(20.dp), color = Color(0xFFFCE6E1), border = BorderStroke(1.dp, Color(0xFFF5C9C0)), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("Auto pay stopped", fontWeight = FontWeight.ExtraBold, fontSize = 18.sp, color = Color(0xFFB3261E))
            Text("Your bank could not pay ${rs(a.amount)} for ${a.tierName}. Pay below to keep the plan, and turn auto pay on again if you like.", fontSize = 13.sp)
        }
    }
}

/** What happened with the last tap: green when it worked, red when not. */
@Composable
internal fun PlanMessage(text: String, approvalUrl: String?) {
    val good = text == "Saved" || text.startsWith("Payment done") || text.startsWith("Auto pay is o")
    val context = LocalContext.current
    Surface(shape = RoundedCornerShape(14.dp), color = if (good) Color(0xFFDDEFE0) else Color(0xFFFCE6E1), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) {
            Text(text, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = if (good) Color(0xFF0E4F30) else Color(0xFFB3261E))
            if (!good && approvalUrl?.startsWith("https://") == true) TextButton(contentPadding = PaddingValues(0.dp), onClick = {
                try { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(approvalUrl)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) } catch (_: Exception) { }
            }) { Text("Approve on the Razorpay page") }
        }
    }
}
