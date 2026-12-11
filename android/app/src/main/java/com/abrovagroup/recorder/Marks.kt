package com.abrovagroup.recorder

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AttachMoney
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material.icons.filled.Lightbulb
import androidx.compose.material.icons.filled.SmartToy
import androidx.compose.material.icons.filled.Star
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/** Barevné kroužky mají barvu (jako v iPhonu), ikonky jsou v barvě textu. */
val Mark.color: Color?
    get() = when (this) {
        Mark.RED -> Color(0xFFFF453A)
        Mark.YELLOW -> Color(0xFFFFD60A)
        Mark.GREEN -> Color(0xFF30D158)
        Mark.BLUE -> Color(0xFF0A84FF)
        Mark.PURPLE -> Color(0xFFBF5AF2)
        else -> null
    }

val Mark.icon: ImageVector?
    get() = when (this) {
        Mark.STAR -> Icons.Filled.Star
        Mark.DOLLAR -> Icons.Filled.AttachMoney
        Mark.IDEA -> Icons.Filled.Lightbulb
        Mark.COMPUTER -> Icons.Filled.Computer
        Mark.ROBOT -> Icons.Filled.SmartToy
        else -> null
    }

/** Ikona značky v seznamu a v detailu. */
@Composable
fun MarkIcon(mark: Mark, size: Dp = 14.dp, tint: Color = Palette.text) {
    Box(Modifier.size(size * 1.25f).semantics { contentDescription = mark.label }, contentAlignment = Alignment.Center) {
        val color = mark.color
        val icon = mark.icon
        if (color != null) {
            Box(Modifier.size(size * 0.78f).background(color, CircleShape))
        } else if (icon != null) {
            Icon(icon, null, tint = tint, modifier = Modifier.size(size * 1.2f))
        }
    }
}

/** Značky nahrávky vedle sebe. */
@Composable
fun MarkRow(marks: List<Mark>, size: Dp = 12.dp, tint: Color = Palette.secondary) {
    Row(horizontalArrangement = Arrangement.spacedBy(size * 0.3f), verticalAlignment = Alignment.CenterVertically) {
        marks.forEach { MarkIcon(it, size, tint) }
    }
}

/** Deset značek ve dvou řadách; klepnutí značku přidá nebo odebere, výběr zůstane otevřený. */
@Composable
fun MarkPicker(chosen: List<Mark>, onToggle: (Mark) -> Unit) {
    Column(Modifier.padding(horizontal = 12.dp, vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Mark.entries.chunked(5).forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                row.forEach { mark ->
                    val on = mark in chosen
                    Box(
                        Modifier
                            .size(48.dp)
                            .clip(CircleShape)
                            .background(if (on) Color.White.copy(alpha = 0.14f) else Color.Transparent)
                            .border(1.5.dp, if (on) Palette.text else Color.Transparent, CircleShape)
                            .clickable { onToggle(mark) }
                            .semantics {
                                contentDescription = mark.label
                                selected = on
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        MarkIcon(mark, 19.dp, if (on) Palette.text else Palette.secondary)
                    }
                }
            }
        }
    }
}
