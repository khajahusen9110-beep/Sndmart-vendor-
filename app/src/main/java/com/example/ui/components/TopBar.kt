package com.example.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.data.model.Vendor
import com.example.ui.theme.*

/** The shop's name on the left and, on every tab, the big Open / Closed switch on the right. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun VendorTopBar(
    vendor: Vendor?,
    onProfileClick: () -> Unit,
    modifier: Modifier = Modifier,
    isOpen: Boolean = vendor?.isOpen == true,
    onToggleOpen: ((Boolean) -> Unit)? = null
) {
    // the switch is on every tab, so closing asks once: one stray tap must not stop the orders
    var askClose by remember { mutableStateOf(false) }
    if (askClose) ConfirmationDialog(
        title = "Close the shop?",
        message = "Customers cannot order until you open it again.",
        confirmText = "Close shop",
        dismissText = "Keep open",
        isDestructive = true,
        onConfirm = { askClose = false; onToggleOpen?.invoke(false) },
        onDismiss = { askClose = false }
    )
    TopAppBar(
        title = {
            Row(
                modifier = Modifier.clip(RoundedCornerShape(14.dp)).clickable { onProfileClick() },
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                val initial = remember(vendor?.name) { vendor?.name?.trim()?.firstOrNull()?.uppercase() ?: "S" }
                Box(Modifier.size(40.dp).clip(RoundedCornerShape(14.dp)).background(SprucePrimary), contentAlignment = Alignment.Center) {
                    Text(initial, color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.ExtraBold)
                }
                Column {
                    Text(
                        text = vendor?.name?.ifBlank { "Your Store" } ?: "Your Store",
                        fontSize = 17.sp,
                        fontWeight = FontWeight.ExtraBold,
                        color = Slate900,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    Text(
                        text = if (isOpen) "Taking orders" else "Not taking orders",
                        fontSize = 12.sp,
                        color = if (isOpen) PolishEmeraldDark else PolishRose,
                        maxLines = 1
                    )
                }
            }
        },
        actions = { OpenSwitch(isOpen, onToggleOpen?.let { toggle -> { open: Boolean -> if (open) toggle(true) else askClose = true } }) },
        colors = TopAppBarDefaults.topAppBarColors(containerColor = PolishSurfaceLight, titleContentColor = Slate900),
        modifier = modifier
    )
}

/** A pill that says the state in words; tapping it opens or closes the shop. */
@Composable
private fun OpenSwitch(isOpen: Boolean, onToggle: ((Boolean) -> Unit)?) {
    Surface(
        color = if (isOpen) SprucePrimary else PolishRose,
        shape = RoundedCornerShape(50),
        modifier = Modifier
            .padding(end = 12.dp, start = 6.dp)
            .then(if (onToggle != null) Modifier.clip(RoundedCornerShape(50)).toggleable(value = isOpen, role = Role.Switch) { onToggle(it) } else Modifier)
    ) {
        Row(Modifier.padding(horizontal = 6.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            if (!isOpen) Box(Modifier.size(20.dp).clip(CircleShape).background(Color.White))
            Text(if (isOpen) "OPEN" else "CLOSED", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.ExtraBold, modifier = Modifier.padding(horizontal = 4.dp))
            if (isOpen) Box(Modifier.size(20.dp).clip(CircleShape).background(Color.White))
        }
    }
}
