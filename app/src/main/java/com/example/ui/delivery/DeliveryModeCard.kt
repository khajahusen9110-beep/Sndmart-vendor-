@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package com.example.ui.delivery

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.DeliveryMode

private val Muted = Color(0xFF64748B)
private val Orange = Color(0xFFEA580C)
private val Teal = Color(0xFF0F766E)

/**
 * Who delivers this shop's orders: Sndmart riders, or the shop itself.
 * With own delivery no order goes to a Sndmart rider, from the app or from the website.
 * A change applies to new orders only; orders already placed keep the way they were placed with.
 * Own delivery needs the City Admin's approval ([DeliveryMode.allowed]); until then that choice is locked.
 * When Sndmart delivery is off in the whole city ([DeliveryMode.cityDelivery]) there is no choice, only the explanation.
 */
@Composable
fun DeliveryModeCard(mode: DeliveryMode?, onSetMode: (String, (String?) -> Unit) -> Unit, modifier: Modifier = Modifier) {
    var confirm by remember { mutableStateOf<String?>(null) }
    var saving by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    val own = mode?.isOwn == true
    Surface(shape = RoundedCornerShape(16.dp), color = if (own) Color(0xFFFFF7ED) else Color(0xFFF0FDFA),
        border = BorderStroke(1.dp, if (own) Orange.copy(alpha = 0.5f) else Teal.copy(alpha = 0.4f)), modifier = modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("Delivery", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            if (mode == null) {
                Text("Loading…", fontSize = 13.sp, color = Muted)
            } else {
                Text(
                    if (!mode.cityDelivery) "Sndmart delivery is off in your city now, so you deliver all your orders yourself, from the app and your website. The delivery fee is yours."
                    else if (own) "You deliver all your orders yourself. No order goes to a Sndmart rider, from the app or your website."
                    else "Sndmart riders deliver all your orders, from the app and your website.",
                    fontSize = 13.sp, color = Muted
                )
                if (mode.cityDelivery) {
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FilterChip(selected = !own, enabled = !saving, onClick = { if (own) confirm = "sndmart" }, label = { Text("🛵 Sndmart delivery") })
                        FilterChip(selected = own, enabled = !saving && mode.canChooseOwn, onClick = { if (!own) confirm = "own" },
                            label = { Text(if (mode.canChooseOwn) "🏠 Own delivery" else "🔒 Own delivery") })
                    }
                    if (!mode.canChooseOwn)
                        Text("Own delivery needs the City Admin's approval. Ask Sndmart to switch it on for your shop.", fontSize = 12.sp, color = Muted)
                } else {
                    Text("Mark each order delivered with the customer's 4-digit OTP. We tell you when Sndmart riders are back.", fontSize = 12.sp, color = Muted)
                }
                if (own && mode.openRiderDeliveries > 0)
                    Text("${mode.openRiderDeliveries} order(s) placed earlier still go with a Sndmart rider.", fontSize = 12.sp, color = Muted)
                if (!own && mode.openOwnDeliveries > 0)
                    Text("${mode.openOwnDeliveries} order(s) placed earlier are still yours to deliver.", fontSize = 12.sp, color = Orange)
            }
            message?.let { Text(it, fontSize = 12.sp, color = MaterialTheme.colorScheme.error) }
        }
    }
    confirm?.let { target ->
        AlertDialog(
            onDismissRequest = { if (!saving) confirm = null },
            title = { Text(if (target == "own") "Deliver all orders yourself?" else "Let Sndmart riders deliver?", fontWeight = FontWeight.Bold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (target == "own") {
                        Text("• No order goes to a Sndmart rider, neither app orders nor website orders.", fontSize = 13.sp)
                        Text("• You see the customer's number and address, and you mark each order out for delivery.", fontSize = 13.sp)
                        Text("• To mark it delivered you type the customer's 4-digit OTP, which they see in their order.", fontSize = 13.sp)
                        Text("• The delivery fee the customer pays on app orders comes to your wallet. Website orders have no Sndmart delivery charge.", fontSize = 13.sp)
                        Text("• On cash orders you keep the cash, so Sndmart's commission and fees come out of your wallet. A minus balance is taken from your next earnings.", fontSize = 13.sp)
                        Text("• This applies to new orders only.", fontSize = 13.sp, color = Muted)
                    } else {
                        Text("• Sndmart riders deliver your new orders, from the app and your website.", fontSize = 13.sp)
                        Text("• The customer's number stays with the rider on app orders.", fontSize = 13.sp)
                        Text("• Orders you already took to deliver yourself stay yours to deliver.", fontSize = 13.sp, color = Muted)
                    }
                }
            },
            confirmButton = {
                Button(enabled = !saving, onClick = {
                    saving = true; message = null
                    onSetMode(target) { err -> saving = false; message = err; confirm = null }
                }) { Text(if (saving) "Saving…" else if (target == "own") "Yes, I deliver" else "Yes, Sndmart delivers") }
            },
            dismissButton = { OutlinedButton(enabled = !saving, onClick = { confirm = null }) { Text("Keep as is") } }
        )
    }
}
