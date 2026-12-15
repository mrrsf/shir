package com.metrolist.shared.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.metrolist.shared.model.PlaylistItem

private val mixGradients =
    listOf(
        Color(0xFF2E5BBA) to Color(0xFF1E3F8A),
        Color(0xFFC0443A) to Color(0xFF8E2A24),
        Color(0xFFA23E7A) to Color(0xFF6E2453),
        Color(0xFF2F8F6B) to Color(0xFF1C5E45),
        Color(0xFFC77A22) to Color(0xFF8A5212),
        Color(0xFF6A4BC2) to Color(0xFF45308A),
        Color(0xFF2B8FA8) to Color(0xFF1A5E70),
    )

/** Zemer-style coloured tiles for Shir's themed mixes. Tapping a tile plays that mix shuffled. */
@Composable
internal fun ShirMixesShelf(
    shelf: HomeShelf,
    isWide: Boolean,
    onPlayMix: (String) -> Unit,
) {
    val tile = if (isWide) 180.dp else 150.dp
    LazyRow(
        contentPadding = PaddingValues(horizontal = if (isWide) 24.dp else 16.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        itemsIndexed(shelf.items, key = { _, item -> item.id }) { index, item ->
            val (top, bottom) = mixGradients[index % mixGradients.size]
            Box(
                Modifier
                    .size(tile)
                    .clip(RoundedCornerShape(16.dp))
                    .background(Brush.linearGradient(listOf(top, bottom)))
                    .clickable { onPlayMix(item.id) },
            ) {
                Box(
                    Modifier
                        .size(tile * 0.7f)
                        .align(Alignment.TopEnd)
                        .offset(x = tile * 0.2f, y = -tile * 0.15f)
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.12f)),
                )
                Column(
                    Modifier.align(Alignment.Center).padding(12.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(
                        item.title,
                        color = Color.White,
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.Bold,
                        textAlign = TextAlign.Center,
                        maxLines = 2,
                    )
                    (item as? PlaylistItem)?.songCount?.let {
                        Text(
                            it,
                            color = Color.White.copy(alpha = 0.8f),
                            style = MaterialTheme.typography.labelMedium,
                        )
                    }
                }
            }
        }
    }
}
