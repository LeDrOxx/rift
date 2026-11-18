package dev.rift.nativechat

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.gson.JsonObject
import com.intellij.icons.AllIcons
import javax.swing.Icon
import org.jetbrains.jewel.foundation.theme.JewelTheme
import org.jetbrains.jewel.ui.component.DefaultButton
import org.jetbrains.jewel.ui.component.IconButton
import org.jetbrains.jewel.ui.component.OutlinedButton
import org.jetbrains.jewel.ui.component.Text
import java.awt.Toolkit
import java.awt.datatransfer.DataFlavor
import java.awt.image.BufferedImage

// Parity checklist functions implemented here:
// openSlash, renderAttachments, closeMenu, openMenu, menuRow, showModeMenu,
// showModelMenu, renderModelMenu, renderMentionMenu, updateSlash, renderSlashMenu,
// updateSend, autosize

val MODES = listOf("default", "acceptEdits", "auto", "plan")

val MODE_LABEL = mapOf(
    "default" to "Ask before edits",
    "acceptEdits" to "Edit automatically",
    "auto" to "Auto mode",
    "plan" to "Plan mode"
)

val MODE_DESC = mapOf(
    "default" to "Claude asks before editing files or running commands.",
    "acceptEdits" to "Claude edits files without asking. Commands still need approval.",
    "auto" to "Claude runs actions a safety check approves and pauses for your OK on anything risky.",
    "plan" to "Claude explores and proposes a plan without changing anything."
)

fun openSlash(state: ChatState, reducer: Reducer) {
    if (!state.input.startsWith('/')) {
        state.input = "/${state.input}"
    }
    reducer.updateSlash(state.input)
}

fun closeMenu(state: ChatState) {
    state.menu = MenuKind.NONE
}

fun openMenu(state: ChatState, kind: MenuKind) {
    state.menu = kind
}

fun showModeMenu(state: ChatState) {
    state.menu = if (state.menu == MenuKind.MODE) MenuKind.NONE else MenuKind.MODE
}

fun showModelMenu(state: ChatState, reducer: Reducer) {
    state.menu = if (state.menu == MenuKind.MODEL) MenuKind.NONE else MenuKind.MODEL
    reducer.ensureModels()
}

fun updateSend(state: ChatState): Boolean {
    val empty = state.input.trim().isEmpty() && state.images.isEmpty()
    val blocked = state.quota.status == "exhausted" || state.conn != "connected" || state.sessionId == null
    return !empty && !blocked
}

fun autosize(heightDp: Int): Int = heightDp.coerceAtMost(240)

@Composable
fun menuRow(
    title: String,
    desc: String,
    selected: Boolean,
    icon: Icon? = null,
    onPick: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(6.dp))
            .background(if (selected) Color(0x206E72BD) else Color.Transparent)
            .clickable { onPick() }
            .padding(horizontal = 10.dp, vertical = 7.dp),
        verticalAlignment = Alignment.Top
    ) {
        if (icon != null) {
            IdeIcon(icon)
            Spacer(Modifier.width(8.dp))
        }
        Column(modifier = Modifier.weight(1f)) {
            Text(title, fontWeight = FontWeight.SemiBold, fontSize = 12.5.sp)
            if (desc.isNotEmpty()) {
                Text(desc, fontSize = 11.5.sp, color = Color.Gray)
            }
        }
        if (selected) {
            Spacer(Modifier.width(8.dp))
            IdeIcon(AllIcons.Actions.Checked)
        }
    }
}

@Composable
fun renderModelMenu(state: ChatState, reducer: Reducer) {
    val cur = currentModel(state)
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(Color(0xFF2B2D30))
            .border(1.dp, Color.Gray.copy(alpha = 0.4f), RoundedCornerShape(10.dp))
            .padding(4.dp)
    ) {
        Text("MODEL", fontSize = 10.5.sp, fontWeight = FontWeight.Bold, color = Color.Gray, modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp))
        Column(modifier = Modifier.heightIn(max = 200.dp).verticalScroll(rememberScrollState())) {
            for (mi in state.models) {
                menuRow(
                    title = mi.displayName.replace(" (recommended)", ""),
                    desc = mi.description,
                    selected = mi.value == (cur?.value ?: state.settings.model),
                    onPick = {
                        closeMenu(state)
                        reducer.configure(JsonObject().apply { addProperty("model", mi.value) })
                    }
                )
            }
        }

        val efforts = cur?.supportedEffortLevels ?: emptyList()
        if (efforts.isNotEmpty()) {
            Spacer(Modifier.height(4.dp))
            Text("EFFORT", fontSize = 10.5.sp, fontWeight = FontWeight.Bold, color = Color.Gray, modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp))
            Row(modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)) {
                val allEfforts = listOf<String?>(null) + efforts
                for (e in allEfforts) {
                    val label = when (e) {
                        null -> "Auto"
                        "xhigh" -> "Extra high"
                        else -> e.replaceFirstChar { it.uppercase() }
                    }
                    val isSelected = state.settings.effort == e
                    Box(
                        modifier = Modifier
                            .padding(end = 4.dp)
                            .clip(RoundedCornerShape(6.dp))
                            .background(if (isSelected) Color(0xFF6E72BD) else Color(0x206E72BD))
                            .clickable {
                                closeMenu(state)
                                val param = JsonObject().apply {
                                    if (e == null) add("effort", com.google.gson.JsonNull.INSTANCE)
                                    else addProperty("effort", e)
                                }
                                reducer.configure(param)
                            }
                            .padding(horizontal = 8.dp, vertical = 4.dp)
                    ) {
                        Text(label, fontSize = 11.5.sp, color = if (isSelected) Color.White else Color.Unspecified)
                    }
                }
            }
            Text("Higher effort thinks longer and uses more of your plan. Auto uses the model default.", fontSize = 11.sp, color = Color.Gray, modifier = Modifier.padding(6.dp))
        }
    }
}

@Composable
fun renderMentionMenu(state: ChatState, onPick: (Attachment) -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(Color(0xFF2B2D30))
            .border(1.dp, Color.Gray.copy(alpha = 0.4f), RoundedCornerShape(10.dp))
            .padding(4.dp)
            .heightIn(max = 240.dp)
            .verticalScroll(rememberScrollState())
    ) {
        if (state.mentionItems.isEmpty()) {
            Text("No matching files", fontSize = 12.sp, color = Color.Gray, modifier = Modifier.padding(8.dp))
        } else {
            state.mentionItems.forEachIndexed { i, a ->
                val slash = a.path.lastIndexOf('/')
                val fname = if (slash >= 0) a.path.substring(slash + 1) else a.path
                val fdir = if (slash > 0) a.path.substring(0, slash) else ""
                val isSel = i == state.mentionIndex
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(6.dp))
                        .background(if (isSel) Color(0x306E72BD) else Color.Transparent)
                        .clickable { onPick(a) }
                        .padding(horizontal = 8.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(if (a.dir) "📁" else "📄", fontSize = 11.sp)
                    Spacer(Modifier.width(6.dp))
                    Text(fname, fontWeight = FontWeight.SemiBold, fontSize = 12.sp)
                    if (fdir.isNotEmpty()) {
                        Spacer(Modifier.width(6.dp))
                        Text(fdir, fontSize = 11.sp, color = Color.Gray, modifier = Modifier.weight(1f))
                    }
                }
            }
        }
    }
}

@Composable
fun renderSlashMenu(state: ChatState, onPick: (Command) -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(Color(0xFF2B2D30))
            .border(1.dp, Color.Gray.copy(alpha = 0.4f), RoundedCornerShape(10.dp))
            .padding(4.dp)
            .heightIn(max = 240.dp)
            .verticalScroll(rememberScrollState())
    ) {
        if (state.commandItems.isEmpty()) {
            Text("No matching commands", fontSize = 12.sp, color = Color.Gray, modifier = Modifier.padding(8.dp))
        } else {
            state.commandItems.forEachIndexed { i, c ->
                val isSel = i == state.commandIndex
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(6.dp))
                        .background(if (isSel) Color(0x306E72BD) else Color.Transparent)
                        .clickable { onPick(c) }
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    // Name and argument hint on one line (hint truncated), description below it.
                    Column(modifier = Modifier.weight(1f)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text("/${c.name}", fontWeight = FontWeight.Bold, color = Color(0xFF8E8BD8), fontSize = 12.5.sp, maxLines = 1)
                            if (c.argumentHint.isNotEmpty()) {
                                Spacer(Modifier.width(6.dp))
                                Text(
                                    c.argumentHint,
                                    fontSize = 11.5.sp,
                                    color = Color.Gray,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f, fill = false)
                                )
                            }
                        }
                        if (c.description.isNotEmpty()) {
                            Text(
                                c.description,
                                fontSize = 11.5.sp,
                                color = Color.Gray,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun renderAttachments(state: ChatState, reducer: Reducer) {
    val ed = state.editorFile
    val hasEditor = ed != null && ed.path != state.editorDismissed && state.files.none { reducer.sameFile(it, ed) }
    if (!hasEditor && state.files.isEmpty() && state.images.isEmpty()) return

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (hasEditor) {
            fileChip(
                a = ed!!,
                off = !state.includeEditor,
                onToggle = { state.includeEditor = !state.includeEditor },
                onRemove = { state.editorDismissed = ed.path }
            )
            Spacer(Modifier.width(6.dp))
        }

        for (f in state.files.toList()) {
            fileChip(
                a = f,
                onRemove = { state.files.remove(f) }
            )
            Spacer(Modifier.width(6.dp))
        }

        for (img in state.images.toList()) {
            Box(
                modifier = Modifier
                    .size(44.dp)
                    .clip(RoundedCornerShape(6.dp))
                    .border(1.dp, Color.Gray.copy(alpha = 0.3f), RoundedCornerShape(6.dp))
                    .background(Color(0x206E72BD))
            ) {
                IdeIcon(AllIcons.FileTypes.Image, modifier = Modifier.align(Alignment.Center))
                IdeIcon(
                    icon = AllIcons.Actions.Close,
                    size = 10.dp,
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .clip(CircleShape)
                        .background(Color(0xAA000000))
                        .clickable { state.images.remove(img) }
                        .padding(horizontal = 3.dp)
                )
            }
            Spacer(Modifier.width(6.dp))
        }
    }
}

@Composable
fun Composer(
    state: ChatState,
    reducer: Reducer,
    scope: kotlinx.coroutines.CoroutineScope,
    modifier: Modifier = Modifier
) {
    val canSend = updateSend(state)
    val isBusy = state.isBusy()

    fun tryPasteImage(): Boolean {
        try {
            val clip = Toolkit.getDefaultToolkit().systemClipboard
            if (clip.isDataFlavorAvailable(DataFlavor.imageFlavor)) {
                val awtImg = clip.getData(DataFlavor.imageFlavor) as? java.awt.Image
                if (awtImg != null) {
                    val w = awtImg.getWidth(null)
                    val h = awtImg.getHeight(null)
                    if (w > 0 && h > 0) {
                        val buf = BufferedImage(w, h, BufferedImage.TYPE_INT_ARGB)
                        val g = buf.createGraphics()
                        g.drawImage(awtImg, 0, 0, null)
                        g.dispose()
                        reducer.addImages(listOf(buf))
                        return true
                    }
                }
            }
        } catch (_: Exception) {}
        return false
    }

    Box(modifier = modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp)) {
        Column {
            // Popup menus above the composer box
            when (state.menu) {
                MenuKind.MODE -> {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth(0.9f)
                            .clip(RoundedCornerShape(10.dp))
                            .background(Color(0xFF2B2D30))
                            .border(1.dp, Color.Gray.copy(alpha = 0.4f), RoundedCornerShape(10.dp))
                            .padding(4.dp)
                    ) {
                        Text("MODE", fontSize = 10.5.sp, fontWeight = FontWeight.Bold, color = Color.Gray, modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp))
                        for (mode in MODES) {
                            menuRow(
                                title = MODE_LABEL[mode] ?: mode,
                                desc = MODE_DESC[mode] ?: "",
                                selected = state.settings.permissionMode == mode,
                                icon = MODE_ICON[mode],
                                onPick = {
                                    closeMenu(state)
                                    reducer.configure(JsonObject().apply { addProperty("permissionMode", mode) })
                                }
                            )
                        }
                        Text("Shift+Tab cycles modes", fontSize = 11.sp, color = Color.Gray, modifier = Modifier.padding(6.dp))
                    }
                    Spacer(Modifier.height(4.dp))
                }
                MenuKind.MODEL -> {
                    renderModelMenu(state, reducer)
                    Spacer(Modifier.height(4.dp))
                }
                MenuKind.MENTION -> {
                    renderMentionMenu(state) { a ->
                        val (newText, newCursor) = reducer.pickMention(a, state.input, state.input.length)
                        state.input = newText
                    }
                    Spacer(Modifier.height(4.dp))
                }
                MenuKind.SLASH -> {
                    renderSlashMenu(state) { c ->
                        state.input = reducer.pickSlash(c)
                    }
                    Spacer(Modifier.height(4.dp))
                }
                MenuKind.NONE -> {}
            }

            // Composer container
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(10.dp))
                    .border(1.dp, Color.Gray.copy(alpha = 0.35f), RoundedCornerShape(10.dp))
                    .background(Color(0x0C000000))
            ) {
                renderAttachments(state, reducer)

                // Input box
                BasicTextField(
                    value = state.input,
                    onValueChange = { newVal ->
                        state.input = newVal
                        reducer.updateMention(newVal, newVal.length)
                        reducer.updateSlash(newVal)
                    },
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 42.dp, max = 240.dp)
                        .padding(horizontal = 14.dp, vertical = 10.dp)
                        .onPreviewKeyEvent { event ->
                            if (event.type == KeyEventType.KeyDown) {
                                if (event.key == Key.V && !event.isShiftPressed) {
                                    if (tryPasteImage()) return@onPreviewKeyEvent true
                                }
                                if (state.menu == MenuKind.SLASH && state.commandItems.isNotEmpty()) {
                                    if (event.key == Key.DirectionDown) {
                                        state.commandIndex = (state.commandIndex + 1) % state.commandItems.size
                                        return@onPreviewKeyEvent true
                                    }
                                    if (event.key == Key.DirectionUp) {
                                        state.commandIndex = (state.commandIndex + state.commandItems.size - 1) % state.commandItems.size
                                        return@onPreviewKeyEvent true
                                    }
                                    if ((event.key == Key.Enter && !event.isShiftPressed) || event.key == Key.Tab) {
                                        state.input = reducer.pickSlash(state.commandItems[state.commandIndex])
                                        return@onPreviewKeyEvent true
                                    }
                                }
                                if (state.menu == MenuKind.MENTION && state.mentionItems.isNotEmpty()) {
                                    if (event.key == Key.DirectionDown) {
                                        state.mentionIndex = (state.mentionIndex + 1) % state.mentionItems.size
                                        return@onPreviewKeyEvent true
                                    }
                                    if (event.key == Key.DirectionUp) {
                                        state.mentionIndex = (state.mentionIndex + state.mentionItems.size - 1) % state.mentionItems.size
                                        return@onPreviewKeyEvent true
                                    }
                                    if (event.key == Key.Enter || event.key == Key.Tab) {
                                        val (newText, _) = reducer.pickMention(state.mentionItems[state.mentionIndex], state.input, state.input.length)
                                        state.input = newText
                                        return@onPreviewKeyEvent true
                                    }
                                }
                                if (event.key == Key.Escape && state.menu != MenuKind.NONE) {
                                    closeMenu(state)
                                    return@onPreviewKeyEvent true
                                }
                                if (event.key == Key.Tab && event.isShiftPressed) {
                                    val idx = MODES.indexOf(state.settings.permissionMode)
                                    val nextMode = MODES[(idx + 1) % MODES.size]
                                    reducer.configure(JsonObject().apply { addProperty("permissionMode", nextMode) })
                                    return@onPreviewKeyEvent true
                                }
                                if (event.key == Key.Backspace && state.input.isEmpty()) {
                                    if (state.images.isNotEmpty()) {
                                        state.images.removeAt(state.images.size - 1)
                                        return@onPreviewKeyEvent true
                                    } else if (state.files.isNotEmpty()) {
                                        state.files.removeAt(state.files.size - 1)
                                        return@onPreviewKeyEvent true
                                    }
                                }
                                if (event.key == Key.Enter && !event.isShiftPressed) {
                                    reducer.send(state.input)
                                    state.input = ""
                                    return@onPreviewKeyEvent true
                                }
                            }
                            false
                        },
                    textStyle = TextStyle(fontSize = 13.5.sp, color = JewelTheme.defaultTextStyle.color),
                    cursorBrush = SolidColor(Color(0xFF6E72BD)),
                    decorationBox = @Composable { innerTextField ->
                        if (state.input.isEmpty()) {
                            Text(
                                "Ask Claude, @ to mention, / for commands",
                                fontSize = 13.5.sp,
                                color = Color.Gray
                            )
                        }
                        innerTextField()
                    }
                )

                // Toolbar
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    // The toolbar fills its own row, so give it only the space left of the send button.
                    Box(modifier = Modifier.weight(1f)) {
                        renderToolbar(state, reducer, scope)
                    }

                    // Send or Stop button
                    if (isBusy && state.input.trim().isEmpty() && state.images.isEmpty()) {
                        IconButton(
                            onClick = { reducer.interrupt() },
                            modifier = Modifier
                                .size(width = 42.dp, height = 28.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .background(Color.White.copy(alpha = 0.16f))
                        ) {
                            MdIcon(MdPaths.STOP, size = 14.dp, tint = JewelTheme.defaultTextStyle.color)
                        }
                    } else {
                        IconButton(
                            onClick = {
                                reducer.send(state.input)
                                state.input = ""
                            },
                            enabled = canSend,
                            modifier = Modifier
                                .size(width = 42.dp, height = 28.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .border(1.dp, if (canSend) Color.Transparent else Color.Gray.copy(alpha = 0.5f), RoundedCornerShape(8.dp))
                                .background(if (canSend) Color(0xFF6E72BD) else Color.Transparent)
                        ) {
                            MdIcon(MdPaths.SEND, size = 15.dp, tint = if (canSend) Color.White else Color.Gray)
                        }
                    }
                }
            }

            if (state.quota.status == "exhausted") {
                Text(
                    "${Text.limitName(state.quota.limitType).replaceFirstChar { it.uppercase() }} reached — prompting paused${Text.resetPhrase(state.quota.resetsAt, " · resets")}",
                    fontSize = 11.sp,
                    color = Color(0xFFCCA700),
                    modifier = Modifier.padding(top = 4.dp, start = 4.dp)
                )
            }
        }
    }
}
