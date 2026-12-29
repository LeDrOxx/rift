@file:OptIn(androidx.compose.ui.text.ExperimentalTextApi::class)

package dev.rift.nativechat

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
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
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.loadImageBitmap
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.gson.JsonArray
import com.google.gson.JsonObject
import com.intellij.openapi.editor.colors.EditorColorsManager
import com.intellij.openapi.project.Project
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayInputStream
import java.util.Base64
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.ui.text.TextStyle
import com.intellij.icons.AllIcons
import org.jetbrains.jewel.foundation.theme.JewelTheme
import org.jetbrains.jewel.ui.component.DefaultButton
import org.jetbrains.jewel.ui.component.IconButton
import org.jetbrains.jewel.ui.component.OutlinedButton
import org.jetbrains.jewel.ui.component.Text

// Parity checklist functions implemented here:
// fileLabel, fileChip, sentImageUrl, sentThumb, uploadChip, fileChips,
// changedFiles, patchCounts, patchView, questionAnswers, toolCard, bashCard,
// permissionCard, questionCard, choice, button, renderItem, buildItem,
// bulleted, fileLink

@Composable
fun bulleted(
    dotColor: Color,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit
) {
    Row(modifier = modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
        Box(
            modifier = Modifier
                .padding(top = 7.dp, end = 10.dp)
                .size(7.dp)
                .clip(CircleShape)
                .background(dotColor)
        )
        Box(modifier = Modifier.weight(1f)) {
            content()
        }
    }
}

@Composable
fun fileChip(
    a: Attachment,
    onRemove: (() -> Unit)? = null,
    onToggle: (() -> Unit)? = null,
    off: Boolean = false,
    title: String? = null,
    onClickFile: (() -> Unit)? = null
) {
    val chipBg = if (off) Color.Transparent else Color(0x206E72BD)
    val chipBorder = if (off) Color.Gray else Color(0x606E72BD)
    val textColor = if (off) Color.Gray else Color(0xFF6E5A82)

    Row(
        modifier = Modifier
            .clip(RoundedCornerShape(6.dp))
            .border(1.dp, chipBorder, RoundedCornerShape(6.dp))
            .background(chipBg)
            .clickable {
                if (onToggle != null) onToggle()
                else onClickFile?.invoke()
            }
            .padding(horizontal = 7.dp, vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        IdeIcon(
            if (a.dir) AllIcons.Nodes.Folder else fileTypeIcon(a.path.substringAfterLast('/').ifEmpty { a.path }),
            tint = Color.Unspecified,
            size = 14.dp
        )
        Spacer(Modifier.width(4.dp))
        Text(
            Text.fileLabel(a),
            fontSize = 11.5.sp,
            color = textColor,
            textDecoration = if (off) TextDecoration.LineThrough else TextDecoration.None
        )
        if (onRemove != null) {
            Spacer(Modifier.width(4.dp))
            IdeIcon(
                icon = AllIcons.Actions.Close,
                size = 12.dp,
                modifier = Modifier.clickable { onRemove() }
            )
        }
    }
}

@Composable
fun sentThumb(
    a: SentAttachment,
    onOpen: () -> Unit,
    reducer: Reducer
) {
    var bitmap by remember(a.ref) { mutableStateOf<ImageBitmap?>(null) }
    var broken by remember(a.ref) { mutableStateOf(false) }

    LaunchedEffect(a.ref) {
        try {
            val data = reducer.sentImageUrl(a).substringAfter("base64,")
            bitmap = withContext(Dispatchers.IO) { loadImageBitmap(ByteArrayInputStream(Base64.getDecoder().decode(data))) }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            broken = true
        }
    }

    Box(
        modifier = Modifier
            .size(64.dp)
            .clip(RoundedCornerShape(6.dp))
            .border(1.dp, Color.Gray.copy(alpha = 0.3f), RoundedCornerShape(6.dp))
            .background(Color(0x206E72BD))
            .clickable { onOpen() },
        contentAlignment = Alignment.Center
    ) {
        val shown = bitmap
        if (shown != null) {
            Image(
                bitmap = shown,
                contentDescription = a.name,
                contentScale = ContentScale.Crop,
                filterQuality = FilterQuality.Medium,
                modifier = Modifier.size(64.dp)
            )
        } else if (broken) {
            IdeIcon(AllIcons.FileTypes.Image, tint = Color.Gray, size = 16.dp)
        } else {
            Text("...", fontSize = 10.sp, color = Color.Gray)
        }
    }
}

/** Small thumbnails of the images a tool returned, under its row; click to enlarge. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun toolShots(item: Item, reducer: Reducer, project: Project?) {
    if (item.shots.isEmpty()) return
    val path = item.data.get("file_path")?.takeIf { it.isJsonPrimitive }?.asString
    val shots = if (item.shots.size == 1 && !path.isNullOrEmpty()) {
        listOf(item.shots[0].copy(name = path.substringAfterLast('/').substringAfterLast('\\')))
    } else item.shots
    FlowRow(
        modifier = Modifier.padding(top = 2.dp, bottom = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        shots.forEachIndexed { i, shot ->
            sentThumb(shot, onOpen = {
                openLightbox(project, shots, i, reducer.scope) { reducer.sentImageUrl(it) }
            }, reducer = reducer)
        }
    }
}

@Composable
fun uploadChip(
    a: SentAttachment,
    rpc: Rpc,
    sessionId: String?
) {
    Row(
        modifier = Modifier
            .clip(RoundedCornerShape(6.dp))
            .border(1.dp, Color.Gray.copy(alpha = 0.3f), RoundedCornerShape(6.dp))
            .clickable {
                rpc.postOpenAttachment(sessionId ?: "", a.ref, a.name, a.kind)
            }
            .padding(horizontal = 7.dp, vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        IdeIcon(fileTypeIcon(a.name), tint = Color.Unspecified, size = 14.dp)
        Spacer(Modifier.width(4.dp))
        Text(a.name, fontSize = 11.5.sp)
    }
}

@Composable
fun fileLink(ref: String, rpc: Rpc) {
    Text(
        ref,
        color = Color(0xFF4F539E),
        textDecoration = TextDecoration.Underline,
        fontSize = 11.5.sp,
        modifier = Modifier.clickable { rpc.postOpenFileRef(ref) }
    )
}

@Composable
fun fileChips(files: List<String>, rpc: Rpc) {
    var expanded by remember { mutableStateOf(false) }
    val shown = 5

    Column(modifier = Modifier.padding(start = 17.dp, top = 5.dp)) {
        if (!expanded) {
            Row(modifier = Modifier.fillMaxWidth()) {
                for (f in files.take(shown)) {
                    val name = f.substringAfterLast('/')
                    Box(
                        modifier = Modifier
                            .padding(end = 6.dp)
                            .clip(RoundedCornerShape(6.dp))
                            .background(Color(0x186E72BD))
                            .clickable { rpc.postOpenFile(f) }
                            .padding(horizontal = 6.dp, vertical = 2.dp)
                    ) {
                        Text(name, fontSize = 11.5.sp, color = Color(0xFF6E5A82))
                    }
                }
                if (files.size > shown) {
                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(6.dp))
                            .clickable { expanded = true }
                            .padding(horizontal = 6.dp, vertical = 2.dp)
                    ) {
                        Text("+${files.size - shown} more", fontSize = 11.5.sp, color = Color.Gray)
                    }
                }
            }
        } else {
            Column {
                for (f in files) {
                    Text(
                        f,
                        color = Color(0xFF6E5A82),
                        fontSize = 12.sp,
                        textDecoration = TextDecoration.Underline,
                        modifier = Modifier
                            .clickable { rpc.postOpenFile(f) }
                            .padding(vertical = 2.dp)
                    )
                }
            }
        }
    }
}

@Composable
fun patchCounts(p: Patch) {
    Row {
        if (p.added > 0 || p.removed == 0) {
            Text("+${p.added}", color = Color(0xFF2CBE4E), fontSize = 11.sp)
        }
        if (p.removed > 0) {
            Text(" -${p.removed}", color = Color(0xFFCB2431), fontSize = 11.sp)
        }
    }
}

@Composable
fun patchView(p: Patch) {
    val editorFont = remember {
        try {
            FontFamily(EditorColorsManager.getInstance().globalScheme.editorFontName)
        } catch (_: Throwable) {
            FontFamily.Monospace
        }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(Color(0x10000000))
            .padding(8.dp)
    ) {
        val hasLineNumbers = p.hunks.any { it.oldStart > 0 || it.newStart > 0 }
        p.hunks.forEachIndexed { i, hunk ->
            if (i > 0) {
                Text(
                    if (hasLineNumbers) "@@ -${hunk.oldStart} +${hunk.newStart} @@" else "⋯",
                    fontFamily = editorFont,
                    fontSize = 11.sp,
                    color = Color.Gray,
                    modifier = Modifier.padding(vertical = 2.dp)
                )
            }
            var oldLine = hunk.oldStart
            var newLine = hunk.newStart
            for (line in hunk.lines) {
                val isAdd = line.startsWith('+')
                val isDel = line.startsWith('-')
                val bg = when {
                    isAdd -> Color(0x3020AA20)
                    isDel -> Color(0x30AA2020)
                    else -> Color.Transparent
                }
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(bg)
                ) {
                    if (hasLineNumbers) {
                        Text(
                            text = if (isAdd) "" else "${oldLine++}".padStart(4),
                            fontFamily = editorFont,
                            fontSize = 11.sp,
                            color = Color.Gray.copy(alpha = 0.6f),
                            modifier = Modifier.width(36.dp)
                        )
                        Text(
                            text = if (isDel) "" else "${newLine++}".padStart(4),
                            fontFamily = editorFont,
                            fontSize = 11.sp,
                            color = Color.Gray.copy(alpha = 0.6f),
                            modifier = Modifier.width(36.dp)
                        )
                    }
                    Text(
                        text = if (line.isNotEmpty()) line.substring(0, 1) else " ",
                        fontFamily = editorFont,
                        fontSize = 11.sp,
                        modifier = Modifier.width(14.dp)
                    )
                    Text(
                        text = if (line.isNotEmpty()) line.substring(1) else "",
                        fontFamily = editorFont,
                        fontSize = 11.sp
                    )
                }
            }
        }
        if (p.truncated) {
            Text("Diff shortened. Open the file to see everything.", fontSize = 11.sp, color = Color.Gray)
        }
    }
}

@Composable
fun changedFiles(files: List<Patch>, more: Int, rpc: Rpc) {
    Column(modifier = Modifier.padding(start = 17.dp, top = 4.dp)) {
        for (f in files) {
            var open by remember { mutableStateOf(false) }
            val kindIcon = if (f.created) AllIcons.General.Add else if (f.deleted) AllIcons.General.Remove else AllIcons.Actions.Edit
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .border(1.dp, Color.Gray.copy(alpha = 0.2f), RoundedCornerShape(4.dp))
                    .padding(vertical = 2.dp)
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable {
                            if (!f.deleted) rpc.postOpenChange(f.path)
                            else open = !open
                        }
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    IdeIcon(kindIcon)
                    Spacer(Modifier.width(6.dp))
                    val slash = f.path.lastIndexOf('/')
                    val fname = if (slash >= 0) f.path.substring(slash + 1) else f.path
                    IdeIcon(fileTypeIcon(fname), tint = Color.Unspecified, size = 14.dp)
                    Spacer(Modifier.width(4.dp))
                    val fdir = if (slash > 0) f.path.substring(0, slash) else ""
                    Text(fname, fontWeight = FontWeight.Bold, fontSize = 12.sp)
                    if (fdir.isNotEmpty()) {
                        Spacer(Modifier.width(6.dp))
                        Text(fdir, fontSize = 11.sp, color = Color.Gray)
                    }
                    Spacer(Modifier.weight(1f))
                    patchCounts(f)
                    Spacer(Modifier.width(6.dp))
                    MdIcon(if (open) MdPaths.CHEVRON_DOWN else MdPaths.CHEVRON_RIGHT, size = 16.dp, tint = Color.Gray)
                }
                if (open) {
                    patchView(f)
                }
            }
        }
        if (more > 0) {
            Text("+$more more files", fontSize = 11.5.sp, color = Color.Gray, modifier = Modifier.padding(top = 2.dp))
        }
    }
}

@Composable
fun choice(
    n: Int,
    label: String,
    primary: Boolean = false,
    onClick: () -> Unit
) {
    val bg = if (primary) Color(0xFF6E72BD) else Color(0x186E72BD)
    val fg = if (primary) Color.White else Color.Unspecified
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(6.dp))
            .background(bg)
            .border(1.dp, if (primary) Color(0xFF6E72BD) else Color.Gray.copy(alpha = 0.3f), RoundedCornerShape(6.dp))
            .clickable { onClick() }
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text("$n", fontSize = 11.5.sp, color = if (primary) Color.White.copy(alpha = 0.75f) else Color.Gray)
        Spacer(Modifier.width(12.dp))
        Text(label, fontSize = 13.sp, color = fg, fontWeight = if (primary) FontWeight.SemiBold else FontWeight.Normal)
    }
}

@Composable
fun button(
    label: String,
    secondary: Boolean = false,
    onClick: () -> Unit
) {
    if (secondary) {
        OutlinedButton(onClick = onClick) {
            Text(label)
        }
    } else {
        DefaultButton(onClick = onClick) {
            Text(label)
        }
    }
}

@Composable
fun bashCard(item: Item, rpc: Rpc) {
    val edited = !item.files.isNullOrEmpty()
    val cmdText = item.data.get("command")?.asString ?: ""
    val named = Text.commandFiles(cmdText).filter { f -> item.files?.none { it.path == f } != false }
    val label = if (edited || (named.isNotEmpty() && Text.writesFiles(cmdText))) "Edit"
    else if (named.isNotEmpty()) "Read" else "Bash"

    var open by remember(item) { mutableStateOf(!item.done && label == "Bash") }
    val iconTint = if (!item.done) Color(0xFF8E8BD8) else if (item.isError) Color(0xFFE5534B) else Color.Gray

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 4.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clickable { open = !open }
                .padding(vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IdeIcon(toolIcon(if (label == "Bash") "Bash" else label), tint = iconTint)
            Spacer(Modifier.width(8.dp))
            Text(label, fontSize = 12.5.sp, color = Color.Gray)
            Spacer(Modifier.width(8.dp))
            val desc = item.data.get("description")?.asString ?: ""
            val sumText = desc.ifEmpty { if (edited) Text.editSummary(item.files?.size ?: 0, item.moreFiles, cmdText) else cmdText }
            Text(sumText, fontSize = 12.5.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            if (item.data.get("run_in_background")?.asBoolean == true) {
                Text(
                    "background",
                    fontSize = 10.sp,
                    color = Color.Gray,
                    modifier = Modifier.border(1.dp, Color.Gray.copy(alpha = 0.3f), RoundedCornerShape(8.dp)).padding(horizontal = 6.dp)
                )
                Spacer(Modifier.width(6.dp))
            }
            MdIcon(if (open) MdPaths.CHEVRON_DOWN else MdPaths.CHEVRON_RIGHT, size = 16.dp, tint = Color.Gray)
        }

        if (open) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 17.dp, top = 4.dp)
                    .border(1.dp, Color.Gray.copy(alpha = 0.25f), RoundedCornerShape(8.dp))
                    .background(Color(0x0C000000))
                    .padding(8.dp)
            ) {
                // IN row
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("IN", fontSize = 10.sp, fontWeight = FontWeight.Bold, color = Color.Gray)
                    Spacer(Modifier.width(8.dp))
                    Text("$ $cmdText", fontSize = 11.5.sp, fontFamily = FontFamily.Monospace, modifier = Modifier.weight(1f))
                    copyButton(text = { cmdText })
                }
                Spacer(Modifier.height(6.dp))
                // OUT row
                Row(verticalAlignment = Alignment.Top) {
                    Text("OUT", fontSize = 10.sp, fontWeight = FontWeight.Bold, color = Color.Gray)
                    Spacer(Modifier.width(8.dp))
                    val outText = if (!item.done) "Running…"
                    else (item.output?.replace(Regex("\u001B\\[[;?0-9]*[a-zA-Z]"), "")?.trimEnd() ?: "(no output)")
                    Text(outText, fontSize = 11.5.sp, fontFamily = FontFamily.Monospace)
                }
            }
        }

        if (!item.files.isNullOrEmpty()) {
            changedFiles(item.files!!, item.moreFiles, rpc)
        }
        if (named.isNotEmpty() && !edited) {
            fileChips(named, rpc)
        }
    }
}

@Composable
fun toolCard(item: Item, rpc: Rpc) {
    if (item.text == "Bash") {
        bashCard(item, rpc)
        return
    }

    var open by remember { mutableStateOf(item.patch != null && !item.isError) }
    val iconTint = if (!item.done) Color(0xFF8E8BD8) else if (item.isError) Color(0xFFE5534B) else Color.Gray
    val name = if (item.text.startsWith("mcp__")) "Rift" else item.text

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 4.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clickable { open = !open }
                .padding(vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            val hasFile = (item.data.get("file_path")?.takeIf { it.isJsonPrimitive } ?: item.data.get("notebook_path")?.takeIf { it.isJsonPrimitive }) != null
            // A row that shows a file icon doesn't also need the tool icon; the state shows on the name instead.
            if (!hasFile) {
                IdeIcon(toolIcon(item.text), tint = iconTint)
                Spacer(Modifier.width(8.dp))
            }
            Text(name, fontSize = 12.5.sp, color = if (hasFile) iconTint else Color.Gray)
            Spacer(Modifier.width(8.dp))
            val filePath = item.data.get("file_path")?.takeIf { it.isJsonPrimitive }?.asString
                ?: item.data.get("notebook_path")?.takeIf { it.isJsonPrimitive }?.asString
            if (filePath != null) {
                val fname = filePath.substringAfterLast('/').substringAfterLast('\\').ifEmpty { filePath }
                val off = item.data.get("offset")?.takeIf { it.isJsonPrimitive }?.asInt
                val lim = item.data.get("limit")?.takeIf { it.isJsonPrimitive }?.asInt
                val range = if (item.text == "Read" && lim != null) "lines ${off ?: 1}-${(off ?: 1) + lim - 1}" else null
                Row(modifier = Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                    IdeIcon(fileTypeIcon(fname), tint = Color.Unspecified, size = 16.dp)
                    Spacer(Modifier.width(5.dp))
                    Text(fname, fontSize = 12.5.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                    if (range != null) {
                        Spacer(Modifier.width(6.dp))
                        Text(range, fontSize = 11.5.sp, color = Color.Gray, maxLines = 1)
                    }
                }
            } else {
                Text(
                    Text.toolSummary(item.text, item.data),
                    fontSize = 12.5.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
            }
            val path = item.data.get("file_path")?.asString
            if (path != null) {
                Text(
                    "open",
                    color = Color(0xFF4F539E),
                    fontSize = 11.sp,
                    modifier = Modifier.clickable {
                        if (item.text == "Read") rpc.postOpenFile(path) else rpc.postOpenChange(path)
                    }
                )
                Spacer(Modifier.width(6.dp))
            }
            if (item.patch != null) {
                patchCounts(item.patch!!)
                Spacer(Modifier.width(6.dp))
            }
            MdIcon(if (open) MdPaths.CHEVRON_DOWN else MdPaths.CHEVRON_RIGHT, size = 16.dp, tint = Color.Gray)
        }

        if (open) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 17.dp, top = 4.dp)
                    .border(1.dp, Color.Gray.copy(alpha = 0.25f), RoundedCornerShape(8.dp))
                    .padding(8.dp)
            ) {
                if (item.text == "TodoWrite" && item.data.getAsJsonArray("todos") != null) {
                    for (elem in item.data.getAsJsonArray("todos")) {
                        val todo = elem.asJsonObject
                        val status = todo.get("status")?.asString ?: "pending"
                        val content = todo.get("content")?.asString ?: ""
                        Row(modifier = Modifier.padding(vertical = 2.dp)) {
                            IdeIcon(if (status == "completed") AllIcons.Actions.Checked else if (status == "in_progress") AllIcons.Actions.Refresh else AllIcons.Actions.Unselectall)
                            Spacer(Modifier.width(6.dp))
                            Text(
                                content,
                                fontSize = 12.sp,
                                textDecoration = if (status == "completed") TextDecoration.LineThrough else TextDecoration.None
                            )
                        }
                    }
                } else if (item.text == "AskUserQuestion" && item.data.getAsJsonArray("questions") != null) {
                    val answers = Text.questionAnswers(item.data, item.output)
                    val qs = item.data.getAsJsonArray("questions")
                    qs.forEachIndexed { i, qElem ->
                        val q = qElem.asJsonObject
                        val qHeader = q.get("header")?.asString ?: ""
                        val qText = q.get("question")?.asString ?: ""
                        val ans = if (i in answers.indices && answers[i].isNotEmpty()) answers[i]
                        else if (item.done) "(no answer)" else "Waiting for your answer…"
                        Column(modifier = Modifier.padding(vertical = 4.dp)) {
                            if (qHeader.isNotEmpty()) Text(qHeader, fontSize = 10.5.sp, fontWeight = FontWeight.Bold, color = Color(0xFF6E72BD))
                            Text(qText, fontWeight = FontWeight.Medium, fontSize = 12.sp)
                            Text("→ $ans", color = Color(0xFF3FA266), fontSize = 12.sp)
                        }
                    }
                } else if (item.patch != null) {
                    patchView(item.patch!!)
                } else {
                    Text(item.data.toString(), fontFamily = FontFamily.Monospace, fontSize = 11.sp)
                }

                if (item.output != null) {
                    Spacer(Modifier.height(6.dp))
                    Text(item.output!!, fontFamily = FontFamily.Monospace, fontSize = 11.sp, color = if (item.isError) Color(0xFFE5534B) else Color.Unspecified)
                }
            }
        }
    }
}

@Composable
fun permissionCard(item: Item, reducer: Reducer) {
    val d = item.data
    val isPlan = d.get("kind")?.asString == "plan"
    val isResolved = item.resolution != null
    var feedbackText by remember { mutableStateOf("") }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 6.dp)
            .border(
                if (isResolved) 1.dp else 1.5.dp,
                if (isResolved) Color.Gray.copy(alpha = 0.3f) else Color(0xFF6E72BD),
                RoundedCornerShape(10.dp)
            )
            .padding(14.dp)
    ) {
        Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            val headText = if (isPlan) "Plan ready for review" else "Allow ${if (item.text.startsWith("mcp__")) Text.toolSummary(item.text, JsonObject()) else item.text}?"
            Text(headText, fontWeight = FontWeight.Bold, fontSize = 13.5.sp)
            Spacer(Modifier.weight(1f))
            if (isResolved) {
                val allow = item.resolution != "deny"
                Text(
                    if (allow) "Allowed" else "Denied",
                    color = if (allow) Color(0xFF2CBE4E) else Color(0xFFE5534B),
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 11.sp,
                    modifier = Modifier
                        .clip(RoundedCornerShape(10.dp))
                        .background(if (allow) Color(0x202CBE4E) else Color(0x20E5534B))
                        .padding(horizontal = 8.dp, vertical = 2.dp)
                )
            }
        }

        Spacer(Modifier.height(8.dp))

        if (isPlan) {
            val planText = d.getAsJsonObject("input")?.get("plan")?.asString ?: ""
            Text(planText, fontSize = 12.5.sp)
        } else {
            val inputObj = d.getAsJsonObject("input")
            Text(Text.toolSummary(item.text, inputObj).ifEmpty { inputObj?.toString() ?: "" }, fontSize = 12.sp, fontFamily = FontFamily.Monospace)
            val reason = d.get("decisionReason")?.asString
            if (!reason.isNullOrEmpty()) {
                Text(reason, fontSize = 11.5.sp, color = Color.Gray, modifier = Modifier.padding(top = 4.dp))
            }
        }

        if (!isResolved) {
            Spacer(Modifier.height(12.dp))
            if (isPlan) {
                SimpleInputField(
                    value = feedbackText,
                    onValueChange = { feedbackText = it },
                    placeholder = "What should change? (for option 2)",
                    modifier = Modifier.fillMaxWidth().padding(bottom = 8.dp)
                )
                choice(1, "Approve plan", primary = true) {
                    reducer.permissionRespond(item.id, "allow")
                }
                Spacer(Modifier.height(6.dp))
                choice(2, "No, keep planning…", primary = false) {
                    val msg = feedbackText.trim().ifEmpty { "Please revise the plan." }
                    reducer.permissionRespond(item.id, "deny", msg)
                }
            } else {
                choice(1, "Yes", primary = true) {
                    reducer.permissionRespond(item.id, "allow")
                }
                if (d.get("canAlways")?.asBoolean == true) {
                    Spacer(Modifier.height(6.dp))
                    choice(2, "Yes, and don't ask again", primary = false) {
                        reducer.permissionRespond(item.id, "always")
                    }
                }
                Spacer(Modifier.height(6.dp))
                choice(if (d.get("canAlways")?.asBoolean == true) 3 else 2, "No", primary = false) {
                    reducer.permissionRespond(item.id, "deny")
                }
            }
        }
    }
}

@Composable
fun questionCard(item: Item, reducer: Reducer) {
    val qs = item.data.getAsJsonArray("questions") ?: JsonArray()
    val isResolved = item.resolution != null

    if (isResolved) {
        val answersObj = item.data.getAsJsonObject("answers")
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(vertical = 6.dp)
                .border(1.dp, Color.Gray.copy(alpha = 0.3f), RoundedCornerShape(10.dp))
                .padding(14.dp)
        ) {
            for (elem in qs) {
                val q = elem.asJsonObject
                val qHeader = q.get("header")?.asString ?: ""
                val qText = q.get("question")?.asString ?: ""
                val ans = answersObj?.get(qText)?.asString ?: "(no answer)"
                Column(modifier = Modifier.padding(vertical = 4.dp)) {
                    if (qHeader.isNotEmpty()) Text(qHeader.uppercase(), fontSize = 10.5.sp, fontWeight = FontWeight.Bold, color = Color(0xFF6E72BD))
                    Text(qText, fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
                    Text("→ $ans", color = Color(0xFF2CBE4E), fontSize = 12.sp)
                }
            }
        }
        return
    }

    var currentTab by remember { mutableStateOf(0) }
    val chosenMap = remember { mutableStateMapOf<Int, MutableSet<String>>() }
    val otherMap = remember { mutableStateMapOf<Int, String>() }

    fun answerOf(i: Int): String {
        val other = otherMap[i]?.trim() ?: ""
        if (other.isNotEmpty()) return other
        return chosenMap[i]?.joinToString(", ") ?: ""
    }

    fun isAnswered(i: Int): Boolean = answerOf(i).isNotEmpty()
    fun allAnswered(): Boolean = (0 until qs.size()).all { isAnswered(it) }

    val single = qs.size() == 1
    val submitTab = if (single) -1 else qs.size()

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 6.dp)
            .border(1.5.dp, Color(0xFF6E72BD), RoundedCornerShape(10.dp))
            .padding(14.dp)
    ) {
        // Tab header if multiple questions
        if (!single) {
            Row(modifier = Modifier.fillMaxWidth().padding(bottom = 12.dp)) {
                qs.forEachIndexed { i, qElem ->
                    val q = qElem.asJsonObject
                    val h = q.get("header")?.asString ?: "Question ${i + 1}"
                    val done = isAnswered(i)
                    OutlinedButton(
                        onClick = { currentTab = i },
                        modifier = Modifier.padding(end = 4.dp)
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            if (done) {
                                IdeIcon(AllIcons.Actions.Checked)
                                Spacer(Modifier.width(4.dp))
                            }
                            Text(if (done) h else "${i + 1}. $h", fontWeight = if (currentTab == i) FontWeight.Bold else FontWeight.Normal)
                        }
                    }
                }
                Spacer(Modifier.weight(1f))
                DefaultButton(onClick = { currentTab = submitTab }) {
                    Text("Submit")
                }
            }
        }

        if (currentTab == submitTab) {
            Text("Review your answers", fontWeight = FontWeight.Bold, fontSize = 14.sp)
            Spacer(Modifier.height(8.dp))
            qs.forEachIndexed { i, qElem ->
                val q = qElem.asJsonObject
                val ans = answerOf(i)
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { currentTab = i }
                        .padding(vertical = 4.dp)
                ) {
                    Text(q.get("question")?.asString ?: "", fontSize = 12.5.sp)
                    Text(if (ans.isNotEmpty()) "→ $ans" else "Not answered yet", color = if (ans.isNotEmpty()) Color(0xFF2CBE4E) else Color(0xFFCCA700), fontSize = 12.sp)
                }
            }
            Spacer(Modifier.height(12.dp))
            Row {
                OutlinedButton(onClick = { currentTab = qs.size() - 1 }) { Text("Back") }
                Spacer(Modifier.width(8.dp))
                DefaultButton(
                    onClick = {
                        val map = mutableMapOf<String, String>()
                        qs.forEachIndexed { i, elem ->
                            val qText = elem.asJsonObject.get("question")?.asString ?: ""
                            map[qText] = answerOf(i)
                        }
                        reducer.questionAnswer(item.id, map)
                    },
                    enabled = allAnswered()
                ) {
                    Text("Submit answers")
                }
            }
        } else {
            val q = qs.get(currentTab).asJsonObject
            val qHeader = q.get("header")?.asString ?: ""
            val qText = q.get("question")?.asString ?: ""
            val multi = q.get("multiSelect")?.asBoolean ?: false
            val options = q.getAsJsonArray("options") ?: JsonArray()

            if (qHeader.isNotEmpty()) {
                Text(qHeader.uppercase(), fontSize = 10.5.sp, fontWeight = FontWeight.Bold, color = Color(0xFF6E72BD))
            }
            Text(qText, fontWeight = FontWeight.Bold, fontSize = 14.sp)
            Spacer(Modifier.height(8.dp))

            options.forEachIndexed { idx, optElem ->
                val opt = optElem.asJsonObject
                val label = opt.get("label")?.asString ?: ""
                val desc = opt.get("description")?.asString
                val set = chosenMap.getOrPut(currentTab) { mutableSetOf() }
                val on = label in set

                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(6.dp))
                        .background(if (on) Color(0x306E72BD) else Color(0x106E72BD))
                        .border(1.dp, if (on) Color(0xFF6E72BD) else Color.Gray.copy(alpha = 0.3f), RoundedCornerShape(6.dp))
                        .clickable {
                            if (multi) {
                                if (on) set.remove(label) else set.add(label)
                            } else {
                                set.clear()
                                set.add(label)
                                if (!single) {
                                    currentTab = minOf(submitTab, currentTab + 1)
                                }
                            }
                        }
                        .padding(10.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (multi) {
                        IdeIcon(if (on) AllIcons.Actions.Checked else AllIcons.Actions.Unselectall, modifier = Modifier.width(20.dp))
                    } else {
                        Text("${idx + 1}", fontSize = 12.sp, modifier = Modifier.width(20.dp))
                    }
                    Column {
                        Text(label, fontWeight = FontWeight.Medium, fontSize = 13.sp)
                        if (!desc.isNullOrEmpty()) {
                            Text(desc, fontSize = 11.5.sp, color = Color.Gray)
                        }
                    }
                }
                Spacer(Modifier.height(4.dp))
            }

            // Other field
            var otherVal by remember(currentTab) { mutableStateOf(otherMap[currentTab] ?: "") }
            SimpleInputField(
                value = otherVal,
                onValueChange = {
                    otherVal = it
                    otherMap[currentTab] = it
                    if (it.isNotBlank()) chosenMap[currentTab]?.clear()
                },
                placeholder = "Other… (type your own answer)",
                modifier = Modifier.fillMaxWidth().padding(top = 6.dp)
            )

            Spacer(Modifier.height(10.dp))
            Row {
                if (!single && currentTab > 0) {
                    OutlinedButton(onClick = { currentTab-- }) { Text("Back") }
                    Spacer(Modifier.width(8.dp))
                }
                if (single) {
                    DefaultButton(
                        onClick = {
                            val map = mapOf(qText to answerOf(0))
                            reducer.questionAnswer(item.id, map)
                        },
                        enabled = isAnswered(0)
                    ) {
                        Text("Submit")
                    }
                } else {
                    DefaultButton(
                        onClick = { currentTab++ },
                        enabled = isAnswered(currentTab)
                    ) {
                        Text("Next")
                    }
                }
            }
        }
    }
}

@Composable
fun SimpleInputField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier
) {
    Box(
        modifier = modifier
            .clip(RoundedCornerShape(4.dp))
            .background(Color(0x18888888))
            .padding(horizontal = 8.dp, vertical = 6.dp)
    ) {
        if (value.isEmpty()) {
            Text(placeholder, color = Color.Gray, fontSize = 12.sp)
        }
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            textStyle = TextStyle(fontSize = 12.sp, color = JewelTheme.defaultTextStyle.color),
            modifier = Modifier.fillMaxWidth()
        )
    }
}

@Composable
fun buildItem(
    item: Item,
    state: ChatState,
    reducer: Reducer,
    project: Project? = null
) {
    when (item.kind) {
        "user" -> {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 40.dp, top = 6.dp, bottom = 6.dp),
                contentAlignment = Alignment.CenterEnd
            ) {
                Column(
                    modifier = Modifier
                        .clip(RoundedCornerShape(16.dp))
                        .background(JewelTheme.defaultTextStyle.color.copy(alpha = 0.12f))
                        .padding(horizontal = 14.dp, vertical = 10.dp)
                ) {
                    val files = item.data.getAsJsonArray("files")
                    val atts = item.data.getAsJsonArray("attachments")
                    if ((files != null && files.size() > 0) || (atts != null && atts.size() > 0)) {
                        Row(modifier = Modifier.padding(bottom = 6.dp)) {
                            atts?.forEach { elem ->
                                val a = elem.asJsonObject
                                val kind = a.get("kind")?.asString ?: "text"
                                val sent = SentAttachment(
                                    ref = a.get("ref")?.asString ?: "",
                                    kind = kind,
                                    name = a.get("name")?.asString ?: "",
                                    mediaType = a.get("mediaType")?.asString ?: "",
                                    size = a.get("size")?.asLong ?: 0L
                                )
                                if (kind == "image") {
                                    sentThumb(sent, onOpen = {
                                        openLightbox(project, listOf(sent), 0, reducer.scope) { s ->
                                            reducer.sentImageUrl(s)
                                        }
                                    }, reducer = reducer)
                                } else {
                                    uploadChip(sent, reducer.rpc, state.sessionId)
                                }
                                Spacer(Modifier.width(4.dp))
                            }
                            files?.forEach { elem ->
                                val fStr = elem.asString
                                fileChip(Attachment(path = fStr)) { reducer.rpc.postOpenFile(fStr) }
                                Spacer(Modifier.width(4.dp))
                            }
                        }
                    }
                    Text(item.text, fontSize = 13.sp)
                }
            }
        }
        "assistant" -> {
            Row(modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                ClaudeMark(modifier = Modifier.padding(top = 2.dp, end = 9.dp))
                Column(modifier = Modifier.weight(1f)) {
                    MarkdownChat(item = item, reducer = reducer, project = project)
                    if (item.streaming) {
                        Text("▍", color = Color(0xFF6E72BD), fontWeight = FontWeight.Bold)
                    } else if (item.text.isNotBlank()) {
                        Row(modifier = Modifier.fillMaxWidth().padding(top = 4.dp)) {
                            Spacer(Modifier.weight(1f))
                            copyButton(text = { item.text }, onCopy = { reducer.rpc.postCopy(it) })
                        }
                    }
                }
            }
        }
        "tool" -> {
            Column {
                toolCard(item, reducer.rpc)
                toolShots(item, reducer, project)
                if (isSubagentTool(item.text) && item.children.isNotEmpty()) SubagentSteps(item)
            }
        }
        "permission" -> {
            permissionCard(item, reducer)
        }
        "question" -> {
            questionCard(item, reducer)
        }
        "result" -> {
            val stopped = item.data.get("stopped")?.asBoolean == true // by the user: not an error
            val isError = item.data.get("isError")?.asBoolean == true && !stopped
            val durationMs = item.data.get("durationMs")?.asLong ?: 0L
            val resultText = if (stopped) "Stopped" else if (isError) "Stopped: ${item.data.get("error")?.asString ?: item.data.get("subtype")?.asString ?: ""}"
            else "Done in ${durationMs / 1000}s"
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 8.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(resultText, fontSize = 11.5.sp, color = if (isError) Color(0xFFE5534B) else Color.Gray)
            }
        }
        "changes" -> {
            val filesArr = item.data.getAsJsonArray("files") ?: JsonArray()
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 6.dp)
                    .border(1.dp, Color.Gray.copy(alpha = 0.3f), RoundedCornerShape(10.dp))
                    .padding(12.dp)
            ) {
                Text("${filesArr.size()} file${if (filesArr.size() == 1) "" else "s"} changed", fontWeight = FontWeight.Bold, fontSize = 13.sp)
                Spacer(Modifier.height(6.dp))
                for (fElem in filesArr) {
                    val f = fElem.asJsonObject
                    val path = f.get("path")?.asString ?: ""
                    val status = f.get("status")?.asString ?: "M"
                    val added = f.get("added")?.asInt
                    val removed = f.get("removed")?.asInt
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { reducer.rpc.postOpenChange(path) }
                            .padding(vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(status, fontWeight = FontWeight.Bold, fontSize = 11.sp, color = Color(0xFF005CC5))
                        Spacer(Modifier.width(8.dp))
                        Text(path, fontSize = 12.sp, modifier = Modifier.weight(1f))
                        if (added != null) Text("+$added", color = Color(0xFF2CBE4E), fontSize = 11.sp)
                        if (removed != null) Text(" -$removed", color = Color(0xFFCB2431), fontSize = 11.sp)
                    }
                }
            }
        }
        "error" -> {
            bulleted(dotColor = Color(0xFFE5534B)) {
                Text(item.text, color = Color(0xFFE5534B), fontSize = 13.sp)
            }
        }
    }
}

@Composable
fun renderItem(
    item: Item,
    state: ChatState,
    reducer: Reducer,
    project: Project? = null
) {
    buildItem(item, state, reducer, project)
}
