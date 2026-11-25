package dev.rift.nativechat

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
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
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import org.jetbrains.jewel.ui.component.Text

// Subagents: steps under the Task/Agent row, and a strip above the composer that opens a list.

fun isSubagentTool(name: String): Boolean = name == "Agent" || name == "Task"

private val accent = Color(0xFF6E72BD)
private val okColor = Color(0xFF3FB950)
private val errColor = Color(0xFFF85149)

/** Task/Agent calls since the user's last message: the current turn's subagents. */
fun currentSubagents(state: ChatState): List<Item> {
    val out = ArrayList<Item>()
    for (i in state.items.indices.reversed()) {
        val it = state.items[i]
        if (it.kind == "user") break
        if (it.kind == "tool" && isSubagentTool(it.text)) out.add(0, it)
    }
    return out
}

private fun str(item: Item, key: String): String =
    item.data.get(key)?.let { if (it.isJsonPrimitive) it.asString else null } ?: ""

private fun base(p: String): String = p.split('/', '\\').lastOrNull { it.isNotEmpty() } ?: p

fun stepLabel(c: Item): String {
    val p = c.patch?.path ?: str(c, "file_path").ifEmpty { str(c, "notebook_path") }
    return when (c.text) {
        "Read" -> "Read ${base(p)}"
        "Edit", "MultiEdit", "Write", "NotebookEdit" -> "${c.text} ${base(p)}" + (c.patch?.let { "  +${it.added} −${it.removed}" } ?: "")
        "Grep", "Glob" -> "${c.text} ${str(c, "pattern")}"
        "Bash" -> "$ " + str(c, "description").ifEmpty { str(c, "command") }.lineSequence().firstOrNull().orEmpty()
        else -> "${if (c.text.startsWith("mcp__")) "Rift" else c.text} ${Text.toolSummary(c.text, c.data)}"
    }
}

private fun elapsed(s: Item, now: Long): String {
    if (s.done && s.endedAt == null) return ""
    val secs = (((s.endedAt ?: now) - s.startedAt) / 1000).toInt()
    return if (secs >= 60) "${secs / 60}m ${secs % 60}s" else "${secs}s"
}

private val dim = Color.Gray

/** Last steps while running, a count summary once done. */
@Composable
fun SubagentSteps(item: Item) {
    val steps = item.children.toList()
    Column(Modifier.padding(start = 22.dp, top = 2.dp)) {
        if (item.done) {
            val reads = steps.count { it.text == "Read" }
            val searches = steps.count { it.text == "Grep" || it.text == "Glob" }
            val edits = steps.count { it.text in setOf("Edit", "MultiEdit", "Write", "NotebookEdit") }
            val other = steps.size - reads - searches - edits
            val parts = listOfNotNull(
                if (reads > 0) "Read $reads file${if (reads == 1) "" else "s"}" else null,
                if (searches > 0) "$searches search${if (searches == 1) "" else "es"}" else null,
                if (edits > 0) "$edits edit${if (edits == 1) "" else "s"}" else null,
                if (other > 0) "$other other step${if (other == 1) "" else "s"}" else null,
            )
            Text("└ ${parts.joinToString(" · ")}", fontSize = 11.5.sp, fontFamily = FontFamily.Monospace, color = dim)
            return@Column
        }
        val recent = steps.takeLast(6)
        if (steps.size > recent.size) Text("… ${steps.size - recent.size} earlier steps", fontSize = 11.5.sp, fontFamily = FontFamily.Monospace, color = dim)
        for (c in recent) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(6.dp).background(if (!c.done) accent else if (c.isError) errColor else dim, CircleShape))
                Spacer(Modifier.width(6.dp))
                Text(
                    stepLabel(c), fontSize = 11.5.sp, fontFamily = FontFamily.Monospace,
                    color = if (c.done) dim else Color.Unspecified, maxLines = 1, overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

/** "3 subagents · 2 running"; click to show one card per subagent. */
@Composable
fun SubagentsStrip(state: ChatState) {
    val all = currentSubagents(state)
    if (all.isEmpty()) return
    val running = all.count { !it.done }
    var open by remember { mutableStateOf(false) }
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(open, running > 0) {
        while (open && running > 0) {
            delay(1000)
            now = System.currentTimeMillis()
        }
    }
    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().clickable { open = !open }.padding(horizontal = 16.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(Modifier.size(7.dp).background(if (running > 0) accent else okColor, CircleShape))
            Spacer(Modifier.width(8.dp))
            Text("${all.size} subagent${if (all.size == 1) "" else "s"}", fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
            Text(if (running > 0) "  ·  $running running" else "  ·  all done", fontSize = 12.5.sp, color = dim)
            Spacer(Modifier.weight(1f))
            Text(if (open) "Hide" else "View", fontSize = 12.sp, color = accent)
        }
        if (open) {
            Column(
                Modifier.fillMaxWidth().heightIn(max = 320.dp).verticalScroll(rememberScrollState()).padding(horizontal = 12.dp)
            ) {
                for (s in all.filter { !it.done } + all.filter { it.done }) SubagentCard(s, now)
            }
        }
    }
}

@Composable
private fun SubagentCard(s: Item, now: Long) {
    val type = str(s, "subagent_type").ifEmpty { "general-purpose" }
    val desc = str(s, "description").ifEmpty { str(s, "prompt") }.lineSequence().firstOrNull().orEmpty().ifEmpty { "Subagent" }
    val model = str(s, "_runModel").ifEmpty { str(s, "model") }
    val steps = s.children.size
    val color = if (!s.done) accent else if (s.isError) errColor else okColor
    Column(
        Modifier.fillMaxWidth().padding(vertical = 3.dp)
            .border(1.dp, Color(0x40808080), RoundedCornerShape(6.dp)).padding(8.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(7.dp).background(color, CircleShape))
            Spacer(Modifier.width(6.dp))
            Text(type, fontSize = 11.sp, modifier = Modifier.background(Color(0x2E808080), RoundedCornerShape(4.dp)).padding(horizontal = 5.dp, vertical = 1.dp))
            if (model.isNotEmpty()) {
                Spacer(Modifier.width(6.dp))
                Text(prettyModel(model), fontSize = 11.sp, color = dim, maxLines = 1)
            }
            Spacer(Modifier.weight(1f))
            Text(listOf(elapsed(s, now), "$steps step${if (steps == 1) "" else "s"}").filter { it.isNotEmpty() }.joinToString(" · "), fontSize = 11.sp, color = dim)
        }
        Text(desc, fontSize = 13.sp, modifier = Modifier.padding(top = 4.dp))
        val last = s.children.lastOrNull()
        if (!s.done && last != null) {
            Text("▸ ${stepLabel(last)}", fontSize = 11.5.sp, fontFamily = FontFamily.Monospace, color = dim, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (s.done) {
            val summary = (s.output ?: "").trim().lines().filter { it.isNotBlank() }.take(3).joinToString("\n")
            if (summary.isNotEmpty()) Text(summary, fontSize = 11.5.sp, color = dim, maxLines = 3, overflow = TextOverflow.Ellipsis)
        }
    }
}
