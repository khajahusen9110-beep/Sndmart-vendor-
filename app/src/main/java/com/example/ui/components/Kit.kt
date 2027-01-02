package com.example.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.ui.theme.*

// The few parts every screen is built from: a white card, a section title, a row you can tap and a square shortcut.

/** A white card with round corners on the cream page. */
@Composable
fun AppCard(modifier: Modifier = Modifier, color: Color = PolishSurfaceLight, onClick: (() -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    val shape = RoundedCornerShape(20.dp)
    val border = if (color == PolishSurfaceLight) BorderStroke(1.dp, PolishBorderLight) else null
    if (onClick != null) Surface(onClick = onClick, modifier = modifier.fillMaxWidth(), shape = shape, color = color, border = border) { Column(content = content) }
    else Surface(modifier = modifier.fillMaxWidth(), shape = shape, color = color, border = border) { Column(content = content) }
}

@Composable
fun SectionTitle(text: String, modifier: Modifier = Modifier, action: String? = null, onAction: () -> Unit = {}) {
    Row(modifier.fillMaxWidth().heightIn(min = 36.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(text, fontSize = 18.sp, fontWeight = FontWeight.ExtraBold, color = Slate900, modifier = Modifier.weight(1f))
        if (action != null) TextButton(onClick = onAction, contentPadding = PaddingValues(horizontal = 8.dp)) {
            Text(action, fontWeight = FontWeight.Bold, fontSize = 14.sp, color = SprucePrimary)
        }
    }
}

/** An icon in a soft square. */
@Composable
fun IconTile(icon: ImageVector, tint: Color = SprucePrimary, background: Color = SpruceContainerLight, size: Int = 44) {
    Box(Modifier.size(size.dp).clip(RoundedCornerShape(14.dp)).background(background), contentAlignment = Alignment.Center) {
        Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.size((size / 2).dp))
    }
}

/** One line of a menu: icon, name, a few words, and an arrow. */
@Composable
fun ActionRow(icon: ImageVector, title: String, subtitle: String?, onClick: () -> Unit, tint: Color = SprucePrimary, background: Color = SpruceContainerLight, badge: String? = null) {
    Surface(onClick = onClick, color = Color.Transparent, modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            IconTile(icon, tint, background)
            Column(Modifier.weight(1f)) {
                Text(title, fontSize = 16.sp, fontWeight = FontWeight.Bold, color = Slate900)
                if (subtitle != null) Text(subtitle, fontSize = 13.sp, color = Slate500, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            if (badge != null) Surface(color = BrandOrange, shape = RoundedCornerShape(50)) {
                Text(badge, color = InkOnOrange, fontSize = 12.sp, fontWeight = FontWeight.ExtraBold, modifier = Modifier.padding(horizontal = 9.dp, vertical = 2.dp))
            }
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = Slate400)
        }
    }
}

/** A square shortcut: icon on top, one or two words under it. */
@Composable
fun ShortcutTile(icon: ImageVector, label: String, note: String, onClick: () -> Unit, modifier: Modifier = Modifier, tint: Color = SprucePrimary, background: Color = SpruceContainerLight, alert: Boolean = false) {
    Surface(onClick = onClick, modifier = modifier, shape = RoundedCornerShape(20.dp), color = PolishSurfaceLight,
        border = BorderStroke(if (alert) 2.dp else 1.dp, if (alert) BrandOrange else PolishBorderLight)) {
        Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            IconTile(icon, tint, background, 40)
            Spacer(Modifier.height(6.dp))
            Text(label, fontSize = 15.sp, fontWeight = FontWeight.ExtraBold, color = Slate900, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(note, fontSize = 12.sp, color = if (alert) BrandOrangeText else Slate500, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}
