package com.example.ui.auth

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.ui.theme.*
import kotlinx.coroutines.delay

/**
 * Login and registration in one: mobile number, then the 6-digit code. No password.
 * The same number works in the Sndmart customer app and the delivery partner app too.
 */
@Composable
fun PhoneLoginScreen(
    onSendCode: (phone: String, onResult: (String?) -> Unit) -> Unit,
    onVerify: (phone: String, code: String, onResult: (String?) -> Unit) -> Unit,
    onUsePassword: () -> Unit,
    sessionNotice: String? = null,
    onClearSessionNotice: () -> Unit = {},
    modifier: Modifier = Modifier
) {
    var phone by rememberSaveable { mutableStateOf("") }
    var code by rememberSaveable { mutableStateOf("") }
    var codeSent by rememberSaveable { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var resendIn by rememberSaveable { mutableIntStateOf(0) }
    val focus = LocalFocusManager.current
    val codeFocus = remember { FocusRequester() }

    LaunchedEffect(resendIn) { if (resendIn > 0) { delay(1000); resendIn -= 1 } }
    LaunchedEffect(codeSent) { if (codeSent) runCatching { codeFocus.requestFocus() } }
    BackHandler(enabled = codeSent && !busy) { codeSent = false; code = ""; error = null }

    fun send() {
        if (busy) return
        if (!Regex("^[6-9]\\d{9}$").matches(phone)) { error = "Enter your 10-digit mobile number."; return }
        busy = true; error = null; onClearSessionNotice(); focus.clearFocus()
        onSendCode(phone) { problem ->
            busy = false
            if (problem == null) { codeSent = true; code = ""; resendIn = 45 } else error = problem
        }
    }
    fun verify() {
        if (busy) return
        if (code.length != 6) { error = "Enter the 6-digit code."; return }
        busy = true; error = null; focus.clearFocus()
        onVerify(phone, code) { problem -> busy = false; if (problem != null) { error = problem; code = "" } }
    }

    Box(modifier.fillMaxSize().background(PolishBackgroundLight)) {
        Column(
            Modifier.fillMaxSize().imePadding().verticalScroll(rememberScrollState()).padding(24.dp),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center
        ) {
            Box(Modifier.size(72.dp).clip(RoundedCornerShape(20.dp)).background(SpruceContainerLight), contentAlignment = Alignment.Center) {
                Icon(Icons.Default.Storefront, contentDescription = null, tint = SprucePrimary, modifier = Modifier.size(40.dp))
            }
            Spacer(Modifier.height(14.dp))
            Text("Sndmart Vendor", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.ExtraBold, color = Slate900)
            Text("For hotels, shops and their staff", style = MaterialTheme.typography.bodyMedium, color = Slate500, textAlign = TextAlign.Center)
            Spacer(Modifier.height(28.dp))

            Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(24.dp), color = PolishSurfaceLight, border = BorderStroke(1.dp, PolishBorderLight), shadowElevation = 2.dp) {
                Column(Modifier.padding(22.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Text(if (codeSent) "Enter the code" else "Log in or register", fontSize = 19.sp, fontWeight = FontWeight.Bold, color = Slate900)
                    Text(
                        if (codeSent) "We sent a 6-digit code to +91 $phone on WhatsApp. If WhatsApp does not work, it comes as an SMS."
                        else "Enter your mobile number. No password needed. New here? The same number registers your shop.",
                        fontSize = 14.sp, color = Slate600
                    )
                    (error ?: sessionNotice)?.let {
                        val notice = error == null
                        Surface(shape = RoundedCornerShape(12.dp), color = if (notice) Color(0xFFFFF3E0) else PolishRoseLight, modifier = Modifier.fillMaxWidth()) {
                            Text(it, color = if (notice) Color(0xFFB45309) else PolishRose, fontSize = 13.sp, fontWeight = FontWeight.Medium, modifier = Modifier.padding(12.dp))
                        }
                    }
                    if (!codeSent) {
                        OutlinedTextField(
                            value = phone, onValueChange = { v -> phone = cleanMobile(v); error = null },
                            label = { Text("Mobile number") }, singleLine = true, enabled = !busy, colors = polishTextFieldColors(), shape = RoundedCornerShape(14.dp),
                            leadingIcon = { Text("+91", fontWeight = FontWeight.SemiBold, color = Slate700, modifier = Modifier.padding(start = 14.dp, end = 4.dp)) },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone, imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { send() }),
                            modifier = Modifier.fillMaxWidth()
                        )
                        BigButton("Get the code", busy, phone.length == 10) { send() }
                    } else {
                        OutlinedTextField(
                            value = code, onValueChange = { v -> code = v.filter(Char::isDigit).take(6); error = null; if (code.length == 6) verify() },
                            label = { Text("6-digit code") }, singleLine = true, enabled = !busy, colors = polishTextFieldColors(), shape = RoundedCornerShape(14.dp),
                            textStyle = TextStyle(fontSize = 24.sp, fontWeight = FontWeight.Bold, letterSpacing = 8.sp, textAlign = TextAlign.Center),
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword, imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { verify() }),
                            modifier = Modifier.fillMaxWidth().focusRequester(codeFocus)
                        )
                        BigButton("Continue", busy, code.length == 6) { verify() }
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                            TextButton(onClick = { codeSent = false; code = ""; error = null }, enabled = !busy, contentPadding = PaddingValues(4.dp)) { Text("Change number", color = SprucePrimary) }
                            TextButton(onClick = { send() }, enabled = !busy && resendIn == 0, contentPadding = PaddingValues(4.dp)) {
                                Text(if (resendIn > 0) "New code in ${resendIn}s" else "Send a new code", color = if (resendIn > 0) Slate400 else SprucePrimary)
                            }
                        }
                    }
                }
            }
            Spacer(Modifier.height(18.dp))
            Text("Your registration is saved. If you stop in between, log in with the same number and go on from there.", fontSize = 13.sp, color = Slate500, textAlign = TextAlign.Center)
            TextButton(onClick = onUsePassword, enabled = !busy) { Text("Log in with a password", fontSize = 13.sp, color = Slate500) }
        }
    }
}

@Composable
internal fun BigButton(label: String, busy: Boolean, enabled: Boolean = true, onClick: () -> Unit) {
    Button(onClick = onClick, enabled = enabled && !busy, modifier = Modifier.fillMaxWidth().height(52.dp), shape = RoundedCornerShape(14.dp), colors = ButtonDefaults.buttonColors(containerColor = SprucePrimary)) {
        if (busy) CircularProgressIndicator(Modifier.size(22.dp), color = Color.White, strokeWidth = 2.5.dp) else Text(label, fontWeight = FontWeight.Bold, fontSize = 16.sp)
    }
}

/** What people type or paste ("+91 98765 43210", "098765 43210") as the 10 digits. */
internal fun cleanMobile(v: String): String {
    val d = v.filter(Char::isDigit)
    return (if (d.length > 10) d.removePrefix("0").let { if (it.length > 10) it.removePrefix("91") else it } else d).take(10)
}

/** Signed in, but this number has no shop yet: open one, or join a shop as staff. */
@Composable
fun NoShopScreen(
    phone: String?,
    otherLogin: String?,
    onRegister: (onResult: (String?) -> Unit) -> Unit,
    onAccept: (code: String, onResult: (String?) -> Unit) -> Unit,
    onLogout: () -> Unit,
    modifier: Modifier = Modifier
) {
    var staff by rememberSaveable { mutableStateOf(false) }
    var code by rememberSaveable { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    Column(modifier.fillMaxSize().background(PolishBackgroundLight).imePadding().verticalScroll(rememberScrollState()).padding(24.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Spacer(Modifier.height(12.dp))
        Text("Welcome to Sndmart Vendor", fontWeight = FontWeight.ExtraBold, fontSize = 23.sp, color = Slate900)
        Text(if (phone != null) "$phone is verified. What do you want to do?" else "What do you want to do?", fontSize = 15.sp, color = Slate600)
        otherLogin?.let {
            Surface(shape = RoundedCornerShape(14.dp), color = Color(0xFFFFF3E0), modifier = Modifier.fillMaxWidth()) {
                Text("A shop with this contact number is already there. It logs in with the number ending in $it. Log out and use that number.", fontSize = 14.sp, color = Color(0xFF92400E), modifier = Modifier.padding(14.dp))
            }
        }
        error?.let { Surface(shape = RoundedCornerShape(12.dp), color = PolishRoseLight, modifier = Modifier.fillMaxWidth()) { Text(it, color = PolishRose, fontSize = 14.sp, modifier = Modifier.padding(12.dp)) } }

        Surface(shape = RoundedCornerShape(20.dp), color = PolishSurfaceLight, border = BorderStroke(1.dp, PolishBorderLight), modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.Storefront, contentDescription = null, tint = SprucePrimary); Spacer(Modifier.width(10.dp))
                    Text("I own a hotel or shop", fontWeight = FontWeight.Bold, fontSize = 17.sp, color = Slate900)
                }
                Text("Three short steps: details, location, documents. Everything you fill in is saved.", fontSize = 14.sp, color = Slate600)
                BigButton("Register my hotel or shop", busy && !staff) { busy = true; staff = false; error = null; onRegister { p -> busy = false; error = p } }
            }
        }
        Surface(shape = RoundedCornerShape(20.dp), color = PolishSurfaceLight, border = BorderStroke(1.dp, PolishBorderLight), modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.Badge, contentDescription = null, tint = SprucePrimary); Spacer(Modifier.width(10.dp))
                    Text("I work in a hotel or shop", fontWeight = FontWeight.Bold, fontSize = 17.sp, color = Slate900)
                }
                Text("The owner adds this number in their app and gets a 6-digit code for you.", fontSize = 14.sp, color = Slate600)
                if (staff) {
                    OutlinedTextField(value = code, onValueChange = { code = it.filter(Char::isDigit).take(6); error = null }, singleLine = true, label = { Text("Code from the owner") },
                        colors = polishTextFieldColors(), shape = RoundedCornerShape(14.dp), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword), modifier = Modifier.fillMaxWidth())
                    BigButton("Join the shop", busy, code.length == 6) { busy = true; error = null; onAccept(code) { p -> busy = false; error = p } }
                } else OutlinedButton(onClick = { staff = true; error = null }, enabled = !busy, modifier = Modifier.fillMaxWidth().height(50.dp), shape = RoundedCornerShape(14.dp), border = BorderStroke(1.5.dp, SprucePrimary)) {
                    Text("Join with a code", fontWeight = FontWeight.Bold, color = SprucePrimary)
                }
            }
        }
        TextButton(onClick = onLogout, enabled = !busy, modifier = Modifier.align(Alignment.CenterHorizontally)) { Text("Log out / use another number", color = Slate600) }
    }
}
