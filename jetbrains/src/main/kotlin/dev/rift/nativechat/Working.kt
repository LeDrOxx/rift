package dev.rift.nativechat

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.gson.JsonObject
import kotlinx.coroutines.delay
import org.jetbrains.jewel.foundation.theme.JewelTheme
import org.jetbrains.jewel.ui.component.Text
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

// The line above the composer while Claude works: a liquid blob, what's happening, and for how long.
// Same drawing and wording as the phone app (app/lib/features/chat/working_line.dart) and the
// VS Code chat (vscode/webview/working.ts): change them together.

/** How lively the blob is: waviness, and how many times faster than the loop it moves. */
enum class BlobMotion(val wobble: Float, val speed: Int) { THINK(0.8f, 1), READ(1f, 1), WRITE(1.15f, 2), RUN(1.4f, 2), WAIT(0f, 1) }

data class Activity(val label: String, val motion: BlobMotion)

/** What Claude is doing right now, in a few words, from the latest item in the chat. */
fun activity(state: ChatState): Activity {
    if (state.sessionState == "waiting") return Activity("Waiting for you", BlobMotion.WAIT)
    if (state.sessionState == "starting") return Activity("Starting", BlobMotion.THINK)
    val agents = currentSubagents(state).count { !it.done }
    if (agents > 0) return Activity(if (agents == 1) "A subagent is working" else "$agents subagents are working", BlobMotion.RUN)
    val last = state.items.lastOrNull()
    if (last?.kind == "assistant" && last.streaming) return Activity("Writing", BlobMotion.WRITE)
    if (last?.kind == "tool" && !last.done) return toolActivity(last.text, last.data)
    return Activity("Thinking", BlobMotion.THINK)
}

private fun toolActivity(tool: String, input: JsonObject): Activity {
    fun str(key: String) = input.get(key)?.takeIf { it.isJsonPrimitive }?.asString
    val file = (str("file_path") ?: str("notebook_path")).orEmpty().split('/', '\\').lastOrNull { it.isNotEmpty() } ?: "a file"
    return when (tool) {
        "Read" -> Activity("Reading $file", BlobMotion.READ)
        "Grep", "Glob" -> Activity("Searching the code", BlobMotion.READ)
        "WebSearch" -> Activity("Searching the web", BlobMotion.READ)
        "WebFetch" -> Activity("Reading a web page", BlobMotion.READ)
        "Edit", "MultiEdit", "NotebookEdit" -> Activity("Editing $file", BlobMotion.WRITE)
        "Write" -> Activity("Writing $file", BlobMotion.WRITE)
        "Bash" -> Activity("Running a command", BlobMotion.RUN)
        "TodoWrite" -> Activity("Planning the steps", BlobMotion.RUN)
        else -> {
            val server = if (tool.startsWith("mcp__")) tool.split("__")[1] else null
            val name = if (server == "rift") "Rift" else server?.removePrefix("claude_ai_")?.replace('_', ' ')
            Activity(if (name == null) "Working" else "Using $name", BlobMotion.RUN)
        }
    }
}

private const val CYCLE_MS = 2200

@Composable
fun renderWorking(state: ChatState) {
    val busy = state.isBusy() && Text.claudeProblem(state.claude) == null
    // The last words stay while the line folds away.
    var shown by remember { mutableStateOf(Activity("Thinking", BlobMotion.THINK)) }
    val now = if (busy) activity(state) else shown
    LaunchedEffect(now) { shown = now }
    AnimatedVisibility(
        visible = busy,
        enter = expandVertically(tween(200)) + fadeIn(tween(200)),
        exit = shrinkVertically(tween(200)) + fadeOut(tween(200)),
    ) { WorkingLine(now, state.busySince) }
}

@Composable
private fun WorkingLine(activity: Activity, since: Long?) {
    val waiting = activity.motion == BlobMotion.WAIT
    val color = if (waiting) Color(0xFFCCA700) else if (JewelTheme.isDark) Color(0xFFE2D5EB) else Color(0xFF6E5A82)
    val loop = rememberInfiniteTransition()
    // Read only while drawing, so a frame redraws without recomposing.
    val t = loop.animateFloat(0f, 1f, infiniteRepeatable(tween(CYCLE_MS, easing = LinearEasing)))
    // Orange to purple and back.
    val tint = loop.animateFloat(0f, 1f, infiniteRepeatable(tween(CYCLE_MS, easing = FastOutSlowInEasing), RepeatMode.Reverse))

    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Crossfade(activity.motion, animationSpec = tween(320)) { motion ->
            Canvas(Modifier.size(26.dp)) { blob(motion, t.value, tint.value) }
        }
        Spacer(Modifier.width(10.dp))
        AnimatedContent(
            activity.label,
            modifier = Modifier.weight(1f, fill = false),
            transitionSpec = {
                (fadeIn(tween(260)) + slideInVertically(tween(260)) { it * 2 / 5 }) togetherWith (fadeOut(tween(260)) + slideOutVertically(tween(260)) { it * 2 / 5 })
            },
            contentAlignment = Alignment.CenterStart,
        ) { label ->
            Text(
                "$label…",
                fontSize = 12.5.sp,
                fontWeight = FontWeight.Medium,
                color = color,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                // A soft highlight sweeping across the words (alpha < 1 gives them their own layer).
                modifier = if (waiting) Modifier else Modifier.graphicsLayer { alpha = 0.99f }.drawWithContent {
                    drawContent()
                    val x = size.width * (-0.25f + 2f * t.value)
                    val reach = size.width * 0.35f
                    val dim = color.copy(alpha = 0.55f)
                    drawRect(Brush.horizontalGradient(listOf(dim, color, dim), x - reach, x + reach), blendMode = BlendMode.SrcIn)
                },
            )
        }
        if (since != null && !waiting) {
            var clock by remember { mutableLongStateOf(System.currentTimeMillis()) }
            LaunchedEffect(since) {
                while (true) {
                    clock = System.currentTimeMillis()
                    delay(1000)
                }
            }
            val secs = ((clock - since) / 1000).coerceAtLeast(0)
            Spacer(Modifier.width(8.dp))
            Text(if (secs >= 60) "${secs / 60}m ${secs % 60}s" else "${secs}s", fontSize = 11.5.sp, color = Color.Gray)
        }
    }
}

private const val TURN = 2 * PI.toFloat()
private val WARM = listOf(Color(0xFFFFC08C), Color(0xFFFF8548), Color(0xFFE25A3C))
private val COOL = listOf(Color(0xFFB4AEFF), Color(0xFF7E76E2), Color(0xFF574FC2))
private val WAITING = listOf(Color(0xFFECD18D), Color(0xFFE0B341), Color(0xFFBE9837))

/** A drop of glowing liquid. Every wave repeats a whole number of times per cycle: no seam. */
private fun DrawScope.blob(motion: BlobMotion, t: Float, tint: Float) {
    val still = motion == BlobMotion.WAIT
    val time = TURN * (if (still) 0.15f else t)
    val base = size.minDimension * 0.36f * (1 + if (still) 0f else 0.05f * sin(time))
    val colors = if (still) WAITING else WARM.mapIndexed { i, c -> lerp(c, COOL[i], tint) }
    val path = Path()
    for (i in 0 until 60) {
        val a = TURN * i / 60
        val v = motion.speed * time
        val r = base * (1 + motion.wobble * (0.13f * sin(2 * a + v) + 0.09f * sin(3 * a - v + 1.3f) + 0.04f * sin(4 * a + 2 * v + 0.6f)))
        if (i == 0) path.moveTo(r * cos(a), r * sin(a)) else path.lineTo(r * cos(a), r * sin(a))
    }
    path.close()
    translate(size.width / 2, size.height / 2) {
        val glow = if (still) 0.4f else 0.42f + 0.14f * sin(time)
        val halo = base * 1.9f
        drawCircle(
            Brush.radialGradient(0.35f to colors[1].copy(alpha = glow), 0.65f to colors[1].copy(alpha = glow * 0.35f), 1f to colors[1].copy(alpha = 0f), center = Offset.Zero, radius = halo),
            radius = halo,
            center = Offset.Zero,
        )
        // Lit from a point that drifts inside the drop.
        val reach = base * 1.25f
        val spot = Offset(reach * (-0.35f + 0.25f * cos(time)), reach * (-0.4f + 0.2f * sin(time)))
        drawPath(path, Brush.radialGradient(0f to colors[0], 0.5f to colors[1], 1f to colors[2], center = spot, radius = reach * 1.7f))
    }
}
