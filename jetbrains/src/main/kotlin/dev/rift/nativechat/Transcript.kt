package dev.rift.nativechat

import androidx.compose.foundation.background
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.clickable
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.intellij.openapi.project.Project
import kotlinx.coroutines.launch
import com.intellij.icons.AllIcons
import org.jetbrains.jewel.ui.component.IconButton
import org.jetbrains.jewel.ui.component.Text

fun nearBottom(listState: LazyListState): Boolean {
    val total = listState.layoutInfo.totalItemsCount
    if (total == 0) return true
    val last = listState.layoutInfo.visibleItemsInfo.lastOrNull() ?: return true
    if (last.index < total - 1) return false
    return last.offset + last.size <= listState.layoutInfo.viewportEndOffset + 80
}

fun scrollToBottom(listState: LazyListState, totalCount: Int, force: Boolean = false, scope: kotlinx.coroutines.CoroutineScope) {
    if (totalCount <= 0) return
    scope.launch {
        if (force) {
            listState.scrollToItem(totalCount - 1)
        } else {
            listState.animateScrollToItem(totalCount - 1)
        }
    }
}

@Composable
fun Transcript(
    state: ChatState,
    reducer: Reducer,
    project: Project? = null,
    onSelectStarter: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val listState = rememberLazyListState()
    val scope = rememberCoroutineScope()
    var stick by remember { mutableStateOf(true) }

    val isNearBottom by remember {
        derivedStateOf { nearBottom(listState) }
    }

    LaunchedEffect(isNearBottom) {
        if (isNearBottom) {
            stick = true
        }
    }

    // Set callback in reducer so send/load can force scroll
    LaunchedEffect(reducer) {
        reducer.onScrollToBottom = { force ->
            if (force) stick = true
            if (stick && state.items.isNotEmpty()) {
                scrollToBottom(listState, state.items.size, force = force, scope = scope)
            }
        }
    }

    // Auto-scroll when items change or streaming delta arrives
    LaunchedEffect(state.items.size, state.streaming?.text) {
        if (stick && state.items.isNotEmpty()) {
            scrollToBottom(listState, state.items.size, force = false, scope = scope)
        }
    }

    Box(modifier = modifier.fillMaxSize()) {
        if (renderNoClaude(state, reducer.rpc, reducer)) {
            // No Claude Code view displayed
        } else if (state.sessionId != null && !state.loading && state.items.isEmpty()) {
            renderWelcome(state, onSelectStarter)
        } else {
            // SelectionContainer makes the transcript text selectable and copyable with the mouse.
            SelectionContainer {
                LazyColumn(
                    state = listState,
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp)
                ) {
                    items(state.items, key = { it.id ?: it.hashCode().toString() }) { item ->
                        renderItem(item = item, state = state, reducer = reducer, project = project)
                    }
                }
            }
        }

        // Jump to latest button
        val showJump = updateJump(state, isNearBottom)
        if (showJump) {
            Box(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .padding(bottom = 12.dp)
            ) {
                Row(
                    modifier = Modifier
                        .clip(RoundedCornerShape(16.dp))
                        .background(Color(0xFF2B3A5C))
                        .border(1.dp, Color(0xFF4A6BA8), RoundedCornerShape(16.dp))
                        .clickable {
                            stick = true
                            scrollToBottom(listState, state.items.size, force = true, scope = scope)
                        }
                        .padding(start = 14.dp, end = 8.dp, top = 6.dp, bottom = 6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("Scroll to bottom", fontSize = 12.5.sp, color = Color(0xFFDCE6FA))
                    MdIcon(MdPaths.CHEVRON_DOWN, size = 16.dp, tint = Color(0xFFDCE6FA))
                }
            }
        }
    }
}
