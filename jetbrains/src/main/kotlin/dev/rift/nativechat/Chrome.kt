@file:OptIn(
    org.jetbrains.jewel.foundation.ExperimentalJewelApi::class,
    androidx.compose.foundation.ExperimentalFoundationApi::class
)

package dev.rift.nativechat

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.gson.JsonObject
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.jetbrains.jewel.foundation.ExperimentalJewelApi
import org.jetbrains.jewel.foundation.theme.JewelTheme
import org.jetbrains.jewel.ui.component.DefaultButton
import com.intellij.icons.AllIcons
import org.jetbrains.jewel.ui.component.IconButton
import org.jetbrains.jewel.ui.component.OutlinedButton
import org.jetbrains.jewel.ui.component.Text
import org.jetbrains.jewel.ui.component.Tooltip
import kotlin.math.roundToInt

// Parity checklist functions implemented here:
// currentModel, modelLabel, prettyModel, ensureModels, usageRing, renderUsage,
// acceptUsage, renderMute, loadUsage, renderConn, renderQuota, renderNoClaude,
// renderWelcome, renderWorking, renderChrome, renderToolbar, updateJump

fun currentModel(state: ChatState): ModelInfo? {
    val want = state.settings.model ?: "default"
    return state.models.find { it.value == want }
        ?: state.models.find { state.settings.activeModel != null && it.resolvedModel == state.settings.activeModel }
}

fun modelLabel(state: ChatState): String {
    val m = currentModel(state)
    if (m != null) return m.displayName.replace(" (recommended)", "")
    return Text.prettyModel(state.settings.model ?: state.settings.activeModel)
}

fun prettyModel(id: String?): String = Text.prettyModel(id)

fun ensureModels(reducer: Reducer) {
    reducer.ensureModels()
}

fun acceptUsage(reducer: Reducer, u: JsonObject) {
    reducer.acceptUsage(u)
}

fun loadUsage(reducer: Reducer, force: Boolean = false) {
    reducer.loadUsage(force)
}

fun renderMute(state: ChatState, rpc: Rpc, scope: kotlinx.coroutines.CoroutineScope) {
    scope.launch {
        try {
            val nextState = state.notificationsOn == false
            val res = rpc.rpc("settings.set", JsonObject().apply { addProperty("notifications", nextState) }).asJsonObject
            if (res.has("notifications")) {
                state.notificationsOn = res.get("notifications").asBoolean
            }
        } catch (e: Exception) {
            val code = if (e is RpcException) e.code else null
            rpc.postNotify(Text.friendly(code, e.message))
        }
    }
}

@Composable
fun usageRing(usedPercent: Double, modifier: Modifier = Modifier) {
    val used = usedPercent.coerceIn(0.0, 100.0)
    val ringColor = when {
        used >= 90.0 -> Color(0xFFE5534B)
        used >= 70.0 -> Color(0xFFCCA700)
        else -> Color(0xFF6E72BD)
    }

    Canvas(modifier = modifier.size(16.dp)) {
        val strokeWidth = 2.2f * density
        // Track
        drawCircle(
            color = ringColor.copy(alpha = 0.25f),
            radius = (size.minDimension - strokeWidth) / 2,
            style = Stroke(width = strokeWidth)
        )
        // Arc starting at 12 o'clock (-90 degrees)
        drawArc(
            color = ringColor,
            startAngle = -90f,
            sweepAngle = (used / 100.0 * 360.0).toFloat(),
            useCenter = false,
            style = Stroke(width = strokeWidth, cap = StrokeCap.Round)
        )
    }
}

@OptIn(ExperimentalJewelApi::class)
@Composable
fun renderUsage(state: ChatState, reducer: Reducer) {
    val u = state.usage
    if (u?.available != true) return

    val w = u.windows.find { it.key == "five_hour" }
    val now = System.currentTimeMillis()
    val live = if (w != null && w.resetsAt != null && w.resetsAt > now) w else null
    val used = if (state.quota.status == "exhausted") 100.0 else (live?.usedPercent ?: 0.0)

    val tooltipText = buildString {
        append("Plan usage (5-hour window): ${used.roundToInt()}% used")
        if (live?.resetsAt != null) {
            val time = java.time.Instant.ofEpochMilli(live.resetsAt)
                .atZone(java.time.ZoneId.systemDefault())
                .format(java.time.format.DateTimeFormatter.ofPattern("h:mm a", java.util.Locale.US))
            append(" · resets $time")
        }
        if (u.stale) append(" · may be out of date")
        append(". Click to refresh.")
    }

    Tooltip(tooltip = { Text(tooltipText) }) {
        IconButton(
            onClick = { reducer.loadUsage(force = true) },
            modifier = Modifier.size(28.dp)
        ) {
            usageRing(usedPercent = used)
        }
    }
}

@Composable
fun renderConn(state: ChatState, rpc: Rpc) {
    if (state.conn == "connected") return

    val notRunning = state.connError != null &&
        Regex("not running|ECONNREFUSED|ENOENT", RegexOption.IGNORE_CASE).containsMatchIn(state.connError!!)

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .background(Color(0x206E72BD))
            .padding(horizontal = 14.dp, vertical = 7.dp)
    ) {
        Column {
            if (state.conn == "connecting") {
                Text("Connecting to Rift…", fontSize = 12.sp)
            } else if (notRunning) {
                Text("Rift isn't running on this computer. ${Text.SETUP_HINT} This panel reconnects by itself.", fontSize = 12.sp)
                Spacer(Modifier.height(4.dp))
                Row {
                    Text(
                        "Open Rift Desktop",
                        color = Color(0xFF6E72BD),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                        modifier = Modifier.clickable { rpc.postCommand("rift.openDesktop") }
                    )
                    Spacer(Modifier.width(12.dp))
                    Text(
                        "Retry now",
                        color = Color(0xFF6E72BD),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                        modifier = Modifier.clickable { rpc.postCommand("rift.reconnect") }
                    )
                }
            } else {
                val errText = if (state.connError != null) " (${Text.friendly(null, state.connError)})" else ""
                Text("Can't connect to Rift$errText. Retrying…", fontSize = 12.sp)
                Spacer(Modifier.height(4.dp))
                Text(
                    "Retry now",
                    color = Color(0xFF6E72BD),
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    modifier = Modifier.clickable { rpc.postCommand("rift.reconnect") }
                )
            }
        }
    }
}

@Composable
fun renderQuota(state: ChatState) {
    val st = state.quota
    val key = "${st.status}:${st.limitType ?: ""}:${st.resetsAt ?: ""}"
    if (st.status == "ok" || key in state.dismissedQuota) return

    val exhausted = st.status == "exhausted"
    val weekly = st.limitType?.startsWith("seven_day") == true
    val name = Text.limitName(st.limitType)
    val pct = st.utilization?.let { it.roundToInt() }

    val title: String
    val detail: String
    if (exhausted && st.reason == "extra_usage") {
        title = "Plan limit used up — Rift stopped before paid extra usage"
        detail = "${Text.resetPhrase(st.resetsAt)}. Previews and devices keep working."
    } else if (exhausted) {
        title = "${name.replaceFirstChar { it.uppercase() }} reached — prompting paused"
        detail = "${Text.resetPhrase(st.resetsAt).ifEmpty { "Resumes when the limit resets" }}. Previews and devices keep working."
    } else {
        title = if (pct != null) "$pct% of your $name used" else "Your $name is running low"
        detail = if (weekly) {
            "${Text.resetPhrase(st.resetsAt).ifEmpty { "Resets weekly" }}. The weekly limit is shared by Claude apps and Claude Code, so plan bigger tasks around it."
        } else {
            "${Text.resetPhrase(st.resetsAt).ifEmpty { "Resets within 5 hours" }}. Shorter, focused prompts stretch what's left."
        }
    }

    val bannerBg = if (exhausted) Color(0x20E5534B) else Color(0x20CCA700)
    val borderColor = if (exhausted) Color(0xFFE5534B) else Color(0xFFCCA700)

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .background(bannerBg)
            .padding(10.dp)
    ) {
        Row(verticalAlignment = Alignment.Top) {
            IdeIcon(if (exhausted) AllIcons.Actions.Pause else AllIcons.General.Information)
            Spacer(Modifier.width(8.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(title, fontWeight = FontWeight.SemiBold, fontSize = 12.sp)
                Text(detail, fontSize = 11.sp, color = Color.Gray)
                if (pct != null && !exhausted) {
                    Spacer(Modifier.height(4.dp))
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(3.dp)
                            .clip(RoundedCornerShape(2.dp))
                            .background(Color(0x40CCA700))
                    ) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth(pct / 100f)
                                .height(3.dp)
                                .background(Color(0xFFCCA700))
                        )
                    }
                }
            }
            Spacer(Modifier.width(8.dp))
            IdeIcon(
                icon = AllIcons.Actions.Close,
                size = 12.dp,
                modifier = Modifier
                    .clickable { state.dismissedQuota.add(key) }
                    .padding(horizontal = 4.dp)
            )
        }
    }
}

@Composable
fun renderNoClaude(state: ChatState, rpc: Rpc, reducer: Reducer): Boolean {
    val problem = if (state.conn == "connected") Text.claudeProblem(state.claude) else null
    if (problem == null) return false

    val missing = problem == "missing"
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(24.dp),
        contentAlignment = Alignment.Center
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(
                if (missing) "Claude Code isn't installed" else "Sign in to Claude Code",
                fontWeight = FontWeight.Bold,
                fontSize = 16.sp
            )
            Spacer(Modifier.height(8.dp))
            Text(
                if (missing) "Rift chats through your own Claude Code and Claude subscription. Install it on this computer, then sign in."
                else "Claude Code is installed but not signed in to a Claude subscription (Pro or Max). Rift never uses an API key.",
                fontSize = 12.5.sp,
                lineHeight = 18.sp,
                color = Color.Gray
            )
            Spacer(Modifier.height(16.dp))
            Column(modifier = Modifier.fillMaxWidth(0.9f)) {
                if (missing) {
                    DefaultButton(
                        onClick = { rpc.postCommand("rift.setup.installClaude") },
                        modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp)
                    ) {
                        Text("Install Claude Code")
                    }
                }
                DefaultButton(
                    onClick = { rpc.postCommand("rift.setup.claudeLogin") },
                    modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp)
                ) {
                    Text(if (missing) "Sign in (after installing)" else "Sign in")
                }
                OutlinedButton(
                    onClick = { reducer.checkClaude(true) },
                    modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp)
                ) {
                    Text("Check again")
                }
            }
            Spacer(Modifier.height(12.dp))
            Text(
                "Your phone can still use device and web previews and see changes without Claude Code.",
                fontSize = 11.5.sp,
                color = Color.Gray
            )
        }
    }
    return true
}

private val STARTERS = listOf(
    "Give me a quick tour of this project",
    "Review my uncommitted changes",
    "Find and fix a bug in the file I have open"
)

@Composable
fun renderWelcome(state: ChatState, onSelectPrompt: (String) -> Unit) {
    if (state.sessionId == null || state.loading || state.items.isNotEmpty()) return

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(24.dp),
        contentAlignment = Alignment.Center
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(
                if (state.projectName.isNotEmpty()) "What should we build in ${state.projectName}?"
                else "What should we build?",
                fontWeight = FontWeight.Bold,
                fontSize = 16.sp
            )
            Spacer(Modifier.height(16.dp))
            Column(modifier = Modifier.fillMaxWidth(0.9f)) {
                for (starter in STARTERS) {
                    OutlinedButton(
                        onClick = { onSelectPrompt(starter) },
                        modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp)
                    ) {
                        Text(starter, fontSize = 12.5.sp)
                    }
                }
            }
            Spacer(Modifier.height(14.dp))
            Row {
                Text("@ attach files", fontSize = 11.5.sp, color = Color.Gray)
                Spacer(Modifier.width(12.dp))
                Text("/ commands", fontSize = 11.5.sp, color = Color.Gray)
                Spacer(Modifier.width(12.dp))
                Text("⇧Tab switch mode", fontSize = 11.5.sp, color = Color.Gray)
            }
        }
    }
}

@Composable
fun renderWorking(state: ChatState) {
    val busy = state.isBusy() && Text.claudeProblem(state.claude) == null
    if (!busy) return

    var busySince by remember { mutableStateOf<Long?>(null) }
    LaunchedEffect(busy) {
        if (busy) {
            if (busySince == null) busySince = System.currentTimeMillis()
            while (true) {
                delay(1000)
            }
        } else {
            busySince = null
        }
    }

    val waitingForUser = state.sessionState == "waiting"
    val secs = busySince?.let { ((System.currentTimeMillis() - it) / 1000).toInt() } ?: 0
    val durationText = if (secs >= 60) "${secs / 60}m ${secs % 60}s" else "${secs}s"
    val text = if (waitingForUser) "Waiting for you…" else "Working… $durationText"

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        IdeIcon(AllIcons.Actions.Refresh)
        Spacer(Modifier.width(6.dp))
        Text(text, fontSize = 12.5.sp, color = if (waitingForUser) Color(0xFFCCA700) else Color(0xFF6E5A82))
    }
}

@Composable
fun renderChrome(
    state: ChatState,
    reducer: Reducer
) {
    Column(modifier = Modifier.fillMaxWidth()) {
        renderConn(state, reducer.rpc)
        renderQuota(state)

        val hint = state.followHint
        if (hint != null) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(Color(0x206E72BD))
                    .padding(horizontal = 14.dp, vertical = 7.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Your phone switched to another session. ", fontSize = 12.sp)
                    Text(
                        "Follow",
                        color = Color(0xFF6E72BD),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                        modifier = Modifier.clickable {
                            val sessObj = JsonObject().apply { addProperty("id", hint.sessionId) }
                            reducer.openSession(sessObj)
                            state.followHint = null
                        }
                    )
                }
            }
        }

        // Header
        val headerTitle = if (!state.project.isNullOrEmpty()) {
            state.projectName + if (state.title.isNotEmpty()) " — ${state.title}" else ""
        } else {
            "Open a folder to use Rift"
        }
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 8.dp)
        ) {
            Text(headerTitle, fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
        }
        Box(modifier = Modifier.fillMaxWidth().height(1.dp).background(Color.Gray.copy(alpha = 0.2f)))
    }
}

@OptIn(ExperimentalJewelApi::class)
@Composable
fun renderToolbar(
    state: ChatState,
    reducer: Reducer,
    scope: kotlinx.coroutines.CoroutineScope
) {
    LaunchedEffect(state.sessionId, state.conn) {
        reducer.ensureModels()
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 8.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        val ready = state.sessionId != null && state.conn == "connected"

        // Attach files button
        IconButton(
            onClick = { reducer.rpc.postPickFiles() },
            modifier = Modifier.size(28.dp),
            enabled = ready
        ) {
            IdeIcon(AllIcons.General.Add)
        }

        Spacer(Modifier.width(2.dp))

        // Mode button
        val mode = state.settings.permissionMode
        val modeIcon = MODE_ICON[mode] ?: MODE_ICON.getValue("default")
        val modeLabelText = when (mode) {
            "acceptEdits" -> "Edit automatically"
            "auto" -> "Auto mode"
            "plan" -> "Plan mode"
            else -> "Ask before edits"
        }
        Tooltip(tooltip = { Text("$modeLabelText (Shift+Tab to cycle)") }) {
            IconButton(
                onClick = {
                    state.menu = if (state.menu == MenuKind.MODE) MenuKind.NONE else MenuKind.MODE
                },
                modifier = Modifier.size(28.dp),
                enabled = ready
            ) {
                IdeIcon(modeIcon)
            }
        }

        Spacer(Modifier.width(2.dp))

        // Slash command button
        IconButton(
            onClick = {
                if (!state.input.startsWith('/')) {
                    state.input = "/${state.input}"
                }
                reducer.updateSlash(state.input)
            },
            modifier = Modifier.size(28.dp),
            enabled = ready
        ) {
            Text("/", fontSize = 14.sp)
        }

        Spacer(Modifier.weight(1f))

        // Usage ring
        renderUsage(state, reducer)

        Spacer(Modifier.width(4.dp))

        // Mute toggle
        if (state.notificationsOn != null) {
            val muted = state.notificationsOn == false
            Tooltip(tooltip = { Text(if (muted) "Phone notifications muted (click to unmute)" else "Mute phone notifications") }) {
                IconButton(
                    onClick = { renderMute(state, reducer.rpc, scope) },
                    modifier = Modifier.size(28.dp),
                    enabled = state.conn == "connected"
                ) {
                    MdIcon(
                        if (muted) MdPaths.NOTIFICATIONS_OFF else MdPaths.NOTIFICATIONS,
                        tint = if (muted) Color.Gray else JewelTheme.defaultTextStyle.color
                    )
                }
            }
            Spacer(Modifier.width(4.dp))
        }

        // Model and effort, as a flat chip with a chevron
        val mLabel = modelLabel(state)
        val eLabel = when (val e = state.settings.effort) {
            null, "" -> "Auto"
            "xhigh" -> "Extra high"
            else -> e.replaceFirstChar { it.uppercase() }
        }
        Row(
            modifier = Modifier
                .clip(RoundedCornerShape(6.dp))
                .clickable(enabled = ready) {
                    state.menu = if (state.menu == MenuKind.MODEL) MenuKind.NONE else MenuKind.MODEL
                }
                .padding(start = 8.dp, end = 2.dp, top = 4.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("$mLabel · $eLabel", fontSize = 12.sp, color = Color.Gray, maxLines = 1)
            MdIcon(MdPaths.CHEVRON_DOWN, size = 16.dp, tint = Color.Gray)
        }
    }
}

fun updateJump(state: ChatState, isNearBottom: Boolean): Boolean {
    return !isNearBottom && state.items.isNotEmpty()
}
