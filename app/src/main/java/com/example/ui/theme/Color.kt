package com.example.ui.theme

import androidx.compose.ui.graphics.Color

// Myzaar "Hara Bazaar" palette, the same as the customer app: market green, a warm orange, a cream page.
// The names are kept from before so every screen keeps working; only the values changed.
val SprucePrimary = Color(0xFF177A48)
val SprucePrimaryDark = Color(0xFF0E4F30)
val SprucePrimaryLight = Color(0xFF3E9A6A)
val SpruceContainer = Color(0xFFD9ECDD)
val SpruceOnContainer = Color(0xFF0E4F30)
val SpruceContainerLight = Color(0xFFE3F1E6)
val SpruceBorderLight = Color(0xFFBFDCC6)

val Slate900 = Color(0xFF17241C)
val Slate800 = Color(0xFF223027)
val Slate700 = Color(0xFF33433A)
val Slate600 = Color(0xFF45554B)
val Slate500 = Color(0xFF66736A)
val Slate400 = Color(0xFF8A958D)
val Slate300 = Color(0xFFC9C1AE)
val Slate200 = Color(0xFFECE5D5)
val Slate100 = Color(0xFFF4F0E4)

// Accent & Status Colors
val PolishEmerald = Color(0xFF16723F)
val PolishEmeraldLight = Color(0xFFDDEFE0)
val PolishEmeraldDark = Color(0xFF0E4F30)

val PolishRose = Color(0xFFB3261E)
val PolishRoseLight = Color(0xFFFCE6E1)
val PolishRoseDark = Color(0xFF8C1D18)

val PolishAmber = Color(0xFFF0931B)
val PolishAmberLight = Color(0xFFFBE9B7)
val PolishAmberDark = Color(0xFF8A4B00)

val PolishBlue = Color(0xFF1B6670)
val PolishBlueLight = Color(0xFFE1EFF0)

val PolishPurple = Color(0xFF6B4FA0)
val PolishPurpleLight = Color(0xFFEFE8F7)

// Surfaces & Backgrounds
val PolishBackgroundLight = Color(0xFFF7F3E8)
val PolishSurfaceLight = Color(0xFFFFFFFF)
val PolishSurfaceSubtle = Color(0xFFFBF9F3)
val PolishSurfaceVariantLight = Color(0xFFF0EADB)
val PolishBorderLight = Color(0xFFECE5D5)

val PolishBackgroundDark = Color(0xFF111713)
val PolishSurfaceDark = Color(0xFF1A221D)
val PolishSurfaceVariantDark = Color(0xFF2A352E)

// Backward-compatible alias tokens
val SndmartOrange = SprucePrimary
val SndmartOrangeLight = SprucePrimaryLight
val SndmartOrangeDark = SprucePrimaryDark
val SndmartAmber = PolishAmber
val SndmartAmberLight = PolishAmberLight
val SndmartAmberDark = Color(0xFFC68400)
val SndmartGreen = PolishEmerald
val SndmartGreenLight = PolishEmeraldLight
val SndmartRed = PolishRose
val SndmartRedLight = PolishRoseLight
val SndmartBlue = PolishBlue
val SndmartBlueLight = PolishBlueLight

val BackgroundLight = PolishBackgroundLight
val SurfaceLight = PolishSurfaceLight
val SurfaceVariantLight = PolishSurfaceVariantLight
val OnSurfaceLight = Slate900
val OnSurfaceVariantLight = Slate500

val BackgroundDark = PolishBackgroundDark
val SurfaceDark = PolishSurfaceDark
val SurfaceVariantDark = PolishSurfaceVariantDark
val OnSurfaceDark = Color(0xFFF1F5F9)
val OnSurfaceVariantDark = Slate400


/** The second brand colour: offers and small highlights. Use [InkOnOrange] for text on it. */
val BrandOrange = Color(0xFFF57C20)
val BrandOrangeSoft = Color(0xFFFFE3CC)
/** Orange dark enough to read as text on white. */
val BrandOrangeText = Color(0xFFB4530C)
val InkOnOrange = Color(0xFF2A1400)
