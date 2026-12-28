package com.example.ui.orders

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.ui.theme.PolishEmeraldDark
import com.example.ui.theme.Slate500
import com.example.ui.theme.Slate900

private val Orange = Color(0xFFEA580C)

/** Only digits, at most 4: what the OTP box keeps from whatever was typed or pasted. */
internal fun cleanOtpInput(raw: String): String = raw.filter { it.isDigit() }.take(4)

/**
 * Own delivery: the shop types the customer's 4-digit delivery OTP to mark the order delivered.
 * The customer sees the OTP in their Sndmart order (app or website); "Send OTP again" pushes it to them once more.
 * A wrong OTP keeps the dialog open with the reason (tries left / locked) from the server.
 */
@Composable
fun OwnDeliveryOtpDialog(
    orderLabel: String,
    cashToCollect: Boolean,
    busy: Boolean,
    pickup: Boolean = false,
    onConfirm: (otp: String, onResult: (Boolean, String?) -> Unit) -> Unit,
    onSendOtp: (onResult: (String) -> Unit) -> Unit,
    onDismiss: () -> Unit
) {
    var otp by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var info by remember { mutableStateOf<String?>(null) }
    var sending by remember { mutableStateOf(false) }
    AlertDialog(
        modifier = Modifier.then(com.example.util.TapFeedbackModifier),
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text(if (pickup) "Give order #$orderLabel" else "Deliver order #$orderLabel", fontWeight = FontWeight.Bold, color = Slate900) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    "Ask the customer for their 4-digit ${if (pickup) "pickup" else "delivery"} OTP. They see it in this order in the Sndmart app or website.",
                    style = MaterialTheme.typography.bodySmall, color = Slate500
                )
                OutlinedTextField(
                    value = otp,
                    onValueChange = { otp = cleanOtpInput(it); error = null },
                    label = { Text("Customer's OTP") },
                    singleLine = true,
                    enabled = !busy,
                    isError = error != null,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
                    textStyle = TextStyle(fontSize = 24.sp, letterSpacing = 8.sp, textAlign = TextAlign.Center, fontWeight = FontWeight.Bold),
                    modifier = Modifier.fillMaxWidth().testTag("own_delivery_otp_input")
                )
                error?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error) }
                if (cashToCollect) {
                    Text(
                        "Collect the cash first. You keep it, so Sndmart's commission and fees for this order come out of your wallet.",
                        style = MaterialTheme.typography.bodySmall, color = Orange
                    )
                }
                TextButton(
                    enabled = !sending && !busy,
                    onClick = {
                        sending = true; info = null
                        onSendOtp { msg -> sending = false; info = msg }
                    }
                ) { Text(if (sending) "Sending…" else "Customer can't find it? Send OTP again", fontSize = 13.sp) }
                info?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Slate500) }
                Text(
                    "No OTP at all (no phone)? Call Sndmart support. The City Admin can close the order.",
                    style = MaterialTheme.typography.labelSmall, color = Slate500
                )
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    error = null
                    onConfirm(otp) { success, err -> if (!success) error = err ?: "Could not mark it delivered. Please try again." }
                },
                enabled = !busy && otp.length == 4,
                shape = RoundedCornerShape(12.dp),
                colors = ButtonDefaults.buttonColors(containerColor = PolishEmeraldDark),
                modifier = Modifier.testTag("own_delivery_confirm")
            ) { Text(if (busy) "Checking…" else "Delivered", fontWeight = FontWeight.Bold) }
        },
        dismissButton = {
            OutlinedButton(onClick = onDismiss, enabled = !busy, shape = RoundedCornerShape(12.dp)) { Text("Not yet") }
        },
        shape = RoundedCornerShape(24.dp)
    )
}
