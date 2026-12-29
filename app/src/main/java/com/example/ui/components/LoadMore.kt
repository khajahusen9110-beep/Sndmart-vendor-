package com.example.ui.components

import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.withFrameNanos

/**
 * Loads the next page a little before the end of the list, so that scrolling never stops, and goes on while the end stays in sight
 * (a filter can leave only a few of the [rows]). A page that adds nothing to the list ends it; the button is still there.
 */
@Composable
fun LoadMoreNearEnd(list: LazyListState, rows: Int, canLoad: Boolean, onLoadMore: () -> Unit, ahead: Int = 6) {
    val nearEnd by remember(list) {
        derivedStateOf { list.layoutInfo.let { i -> i.totalItemsCount > 0 && (i.visibleItemsInfo.lastOrNull()?.index ?: 0) >= i.totalItemsCount - ahead } }
    }
    val can by rememberUpdatedState(canLoad)
    val load by rememberUpdatedState(onLoadMore)
    LaunchedEffect(nearEnd, rows) {
        withFrameNanos { } // the new rows are measured first
        if (nearEnd && can) load()
    }
}
