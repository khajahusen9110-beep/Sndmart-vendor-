package com.example.ui.website

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.*
import com.example.util.WebsiteMath

private val Muted = Color(0xFF64748B)
private val Line = Color(0xFFE2E8F0)
private val OkGreen = Color(0xFF16A34A)

@Composable
private fun RechargeCard(title: String, content: @Composable ColumnScope.() -> Unit) {
    Surface(shape = RoundedCornerShape(16.dp), color = Color.White, border = BorderStroke(1.dp, Line), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(title, fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            content()
        }
    }
}

/**
 * Packs, or any amount in rupees, paid by UPI or from the wallet. [kind] is "ai" or "wa": the server gets ai_credits / wa_credits
 * with a pack, ai_amount / wa_amount with the rupees. The server decides what an amount buys; the number here is the same rule.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Recharge(kind: String, unit: String, packs: List<CreditPack>, min: Int, max: Int, wallet: Double, actions: WebsitePlanActions) {
    if (packs.isEmpty()) return
    var picked by rememberSaveable(kind) { mutableIntStateOf(0) }
    var own by rememberSaveable(kind) { mutableStateOf(false) }
    var amount by rememberSaveable(kind) { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<Pair<String, Boolean>?>(null) }
    var askWallet by remember { mutableStateOf(false) }
    val pack = packs.firstOrNull { it.n == picked } ?: packs.first()
    val rupees = if (own) amount.toIntOrNull() ?: 0 else pack.price
    val units = if (own) CreditPack.creditsFor(packs, rupees) else pack.n
    val ok = !own || rupees in min..max
    val payKind = if (own) "${kind}_amount" else "${kind}_credits"
    val quantity = if (own) rupees else pack.n

    if (askWallet) AlertDialog(
        onDismissRequest = { askWallet = false },
        title = { Text("Pay ${WebsiteMath.rupees(rupees.toDouble())} from the wallet?") },
        text = { Text("You get $units $unit.") },
        confirmButton = {
            TextButton(onClick = {
                askWallet = false; busy = true; message = null
                actions.onPayFromWallet(payKind, quantity) { err -> busy = false; message = if (err != null) err to false else "$units $unit added." to true }
            }) { Text("Yes, pay") }
        },
        dismissButton = { TextButton(onClick = { askWallet = false }) { Text("No") } }
    )
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        packs.forEach { p -> FilterChip(selected = !own && p == pack, onClick = { own = false; picked = p.n }, label = { Text("${p.n} • ${WebsiteMath.rupees(p.price.toDouble())}") }) }
        if (max > 0) FilterChip(selected = own, onClick = { own = true }, label = { Text("Own amount") })
    }
    if (own) OutlinedTextField(value = amount, onValueChange = { v -> amount = v.filter { it in '0'..'9' }.take(5) }, singleLine = true, modifier = Modifier.fillMaxWidth(),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), prefix = { Text("₹") }, label = { Text("Recharge amount") },
        isError = amount.isNotEmpty() && !ok,
        supportingText = { Text(if (ok) "= $units $unit" else "Enter ₹$min to ₹$max. A larger amount gets a lower rate.") })
    Button(enabled = !busy && ok, modifier = Modifier.fillMaxWidth(), onClick = { busy = true; message = null; actions.onPayOnline(payKind, quantity) { err -> busy = false; message = err?.let { it to false } } }) {
        Text(if (busy) "Please wait…" else if (ok) "Pay ${WebsiteMath.rupees(rupees.toDouble())} by UPI" else "Pay by UPI")
    }
    OutlinedButton(enabled = !busy && ok && wallet >= rupees, modifier = Modifier.fillMaxWidth(), onClick = { askWallet = true }) { Text("From wallet (${WebsiteMath.rupees(wallet.coerceAtLeast(0.0))})") }
    message?.let { (m, good) -> Text(m, fontSize = 13.sp, color = if (good) OkGreen else MaterialTheme.colorScheme.error) }
}

/** Plan tab: the AI credits left, what each AI work costs, and the recharge. */
@Composable
fun WebsiteAiCredits(plan: WebsitePlan, actions: WebsitePlanActions) {
    val left = plan.ai ?: return
    RechargeCard("✨ AI credits: ${left.left}") {
        Text(if (left.monthLimit > 0) "From the plan: ${left.monthLeft} / ${left.monthLimit} this month. From recharges: ${left.credits}." else "The Free plan has no monthly credits. Recharge to keep using AI.", fontSize = 14.sp)
        if (left.costs.isNotEmpty()) Text("Write a text ${left.cost("write")} • Change the design ${left.cost("edit")} • 3 new designs ${left.cost("design")} • Business tips ${left.cost("insights")} • " +
            "Kannada names ${left.cost("translate")} • Photo ${left.cost("photo")} • 1 answer to a customer ${left.cost("chat")}", fontSize = 12.sp, color = Muted)
        Text("Recharged credits never expire. If AI fails, you get the credits back.", fontSize = 12.sp, color = Muted)
        Recharge("ai", "credits", left.packs, plan.rechargeMin, plan.rechargeMax, plan.walletAvailable, actions)
    }
}

/** Plan tab: WhatsApp messages for offers to the shop's own customers. Sold only once WhatsApp has approved the message. */
@Composable
fun WebsiteWaCredits(plan: WebsitePlan, actions: WebsitePlanActions) {
    val wa = plan.wa ?: return
    RechargeCard("💬 WhatsApp messages: ${wa.credits}") {
        when {
            !wa.allowed -> Text("🔒 WhatsApp offers are in the ${wa.planName} plan.", fontSize = 14.sp, color = Muted)
            !wa.ready -> Text("WhatsApp offers start soon. After that you can recharge messages here.", fontSize = 14.sp, color = Muted)
            else -> {
                Text("1 offer to 1 customer = 1 message. A message that is not delivered comes back to you. Messages never expire.", fontSize = 12.sp, color = Muted)
                Recharge("wa", "messages", wa.packs, plan.rechargeMin, plan.rechargeMax, plan.walletAvailable, actions)
            }
        }
    }
}
