package dev.rift.nativechat

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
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
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.intellij.openapi.project.Project
import kotlinx.coroutines.delay
import org.jetbrains.jewel.foundation.theme.JewelTheme
import org.jetbrains.jewel.ui.component.Text

@Composable
fun copyButton(
    text: () -> String,
    onCopy: ((String) -> Unit)? = null,
    modifier: Modifier = Modifier
) {
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) {
        if (copied) {
            delay(1200)
            copied = false
        }
    }
    Row(
        modifier = modifier
            .clip(RoundedCornerShape(6.dp))
            .clickable {
                val content = text()
                onCopy?.invoke(content)
                copied = true
            }
            .padding(horizontal = 6.dp, vertical = 3.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        MdIcon(if (copied) MdPaths.CHECK else MdPaths.COPY, size = 13.dp, tint = Color.Gray)
        Spacer(Modifier.width(4.dp))
        Text(if (copied) "Copied" else "Copy", fontSize = 11.sp, color = Color.Gray)
    }
}

object MarkdownHelper {
    const val FILE_EXTS = "dart|ts|tsx|mts|cts|js|jsx|mjs|cjs|json|jsonc|yaml|yml|toml|md|mdx|swift|kt|kts|java|gradle|py|rb|go|rs|c|h|cc|cpp|hpp|m|mm|cs|" +
        "css|scss|html|xml|plist|xib|storyboard|sh|zsh|bash|lock|txt|sql|vue|svelte|php|arb|ini|cfg|conf|properties|pbxproj|xcconfig|podspec|lua|ex|exs|proto|graphql|env"

    private val FILE_PATH = """(?:[\w@.\-]+/)*[\w@\-][\w@.\-]*\.(?:$FILE_EXTS)(?::\d+(?:-\d+)?)?"""
    val FILE_WHOLE = Regex("""^$FILE_PATH$""")
    val FILE_IN_TEXT = Regex("""(?<![\w/.:@\-])$FILE_PATH(?![\w/\-])""")

    fun convertGfmTables(md: String): String {
        val lines = md.lines()
        val result = mutableListOf<String>()
        var inCodeBlock = false
        var i = 0

        while (i < lines.size) {
            val line = lines[i]
            val trimmed = line.trim()
            if (trimmed.startsWith("```") || trimmed.startsWith("~~~")) {
                inCodeBlock = !inCodeBlock
                result.add(line)
                i++
                continue
            }
            if (inCodeBlock) {
                result.add(line)
                i++
                continue
            }

            // Check if current line and next line form a table header + delimiter
            if (i + 1 < lines.size && isTableRow(line) && isTableDelimiter(lines[i + 1])) {
                val tableLines = mutableListOf<String>()
                while (i < lines.size && (isTableRow(lines[i]) || isTableDelimiter(lines[i]))) {
                    tableLines.add(lines[i])
                    i++
                }
                result.add("```")
                result.addAll(tableLines)
                result.add("```")
            } else {
                result.add(line)
                i++
            }
        }
        return result.joinToString("\n")
    }

    private fun isTableRow(line: String): Boolean {
        val t = line.trim()
        return t.contains('|') && !t.startsWith("```")
    }

    private fun isTableDelimiter(line: String): Boolean {
        val t = line.trim()
        if (!t.contains('|') || !t.contains('-')) return false
        val parts = t.split('|').map { it.trim() }.filter { it.isNotEmpty() }
        if (parts.isEmpty()) return false
        return parts.all { it.all { ch -> ch == '-' || ch == ':' || ch == ' ' } && it.contains('-') }
    }

    fun linkFiles(md: String): String {
        val lines = md.lines()
        val result = mutableListOf<String>()
        var inCodeBlock = false

        for (line in lines) {
            val trimmed = line.trim()
            if (trimmed.startsWith("```") || trimmed.startsWith("~~~")) {
                inCodeBlock = !inCodeBlock
                result.add(line)
                continue
            }
            if (inCodeBlock) {
                result.add(line)
                continue
            }

            // Outside code blocks, link file names in inline code first: `file.kt` -> [`file.kt`](file://file.kt)
            val transformed = line.replace(Regex("""`([^`]+)`""")) { match ->
                val code = match.groupValues[1]
                if (FILE_WHOLE.matches(code)) {
                    "[`$code`](file://$code)"
                } else {
                    match.value
                }
            }

            // Now handle file names in prose not already part of markdown links [foo](bar)
            val linkRegex = Regex("""\[[^\]]*\]\([^)]*\)""")
            val parts = mutableListOf<String>()
            var lastIdx = 0
            for (m in linkRegex.findAll(transformed)) {
                if (m.range.first > lastIdx) {
                    val prose = transformed.substring(lastIdx, m.range.first)
                    parts.add(linkProseFiles(prose))
                }
                parts.add(m.value)
                lastIdx = m.range.last + 1
            }
            if (lastIdx < transformed.length) {
                parts.add(linkProseFiles(transformed.substring(lastIdx)))
            }

            result.add(parts.joinToString(""))
        }
        return result.joinToString("\n")
    }

    private fun linkProseFiles(prose: String): String {
        return FILE_IN_TEXT.replace(prose) { match ->
            val ref = match.value
            "[$ref](file://$ref)"
        }
    }

    fun prepareMarkdown(raw: String): String {
        return linkFiles(convertGfmTables(raw))
    }

    fun handleLinkClick(url: String, rpc: Rpc) {
        if (url.startsWith("http://") || url.startsWith("https://") || url.startsWith("mailto:")) {
            rpc.postOpenExternal(url)
        } else if (url.startsWith("file://")) {
            val ref = url.removePrefix("file://")
            rpc.postOpenFileRef(ref)
        } else {
            rpc.postOpenFileRef(url)
        }
    }
}

/** Function matching the parity checklist item `md`. */
fun md(text: String): String = MarkdownHelper.prepareMarkdown(text)

// Plain Compose markdown renderer. It doesn't use the Jewel markdown modules, whose API differs between
// PhpStorm 2025.1 and Android Studio 2026.2 (NoSuchMethodError at runtime on 262).

private sealed interface MdBlock {
    data class Para(val text: String) : MdBlock
    data class Heading(val level: Int, val text: String) : MdBlock
    data class Code(val code: String) : MdBlock
    data class Item(val marker: String, val text: String, val depth: Int) : MdBlock
    data class Quote(val text: String) : MdBlock
    object Rule : MdBlock
}

private val HEADING = Regex("""^(#{1,6})\s+(.*)$""")
private val BULLET = Regex("""^(\s*)([-*+])\s+(.*)$""")
private val ORDERED = Regex("""^(\s*)(\d+)[.)]\s+(.*)$""")
private val RULE = Regex("""^\s*([-*_])(\s*\1){2,}\s*$""")
private val QUOTE = Regex("""^\s*>\s?(.*)$""")
private const val URL_TAG = "URL"

private fun isFence(line: String): Boolean {
    val t = line.trimStart()
    return t.startsWith("```") || t.startsWith("~~~")
}

private fun startsBlock(line: String): Boolean =
    isFence(line) || HEADING.matches(line) || RULE.matches(line) || QUOTE.matches(line) ||
        BULLET.matches(line) || ORDERED.matches(line)

private fun parseMarkdown(src: String): List<MdBlock> {
    val lines = src.lines()
    val out = mutableListOf<MdBlock>()
    var i = 0
    while (i < lines.size) {
        val line = lines[i]
        val trimmed = line.trim()
        when {
            trimmed.isEmpty() -> i++
            isFence(line) -> {
                val fence = trimmed.take(3)
                val body = mutableListOf<String>()
                i++
                while (i < lines.size && !lines[i].trim().startsWith(fence)) {
                    body.add(lines[i])
                    i++
                }
                i++ // closing fence (or end of input)
                out.add(MdBlock.Code(body.joinToString("\n")))
            }
            HEADING.matches(line) -> {
                val m = HEADING.find(line)!!
                out.add(MdBlock.Heading(m.groupValues[1].length, m.groupValues[2]))
                i++
            }
            RULE.matches(line) -> {
                out.add(MdBlock.Rule)
                i++
            }
            QUOTE.matches(line) -> {
                val parts = mutableListOf<String>()
                while (i < lines.size && QUOTE.matches(lines[i])) {
                    parts.add(QUOTE.find(lines[i])!!.groupValues[1])
                    i++
                }
                out.add(MdBlock.Quote(parts.joinToString("\n")))
            }
            BULLET.matches(line) -> {
                val m = BULLET.find(line)!!
                out.add(MdBlock.Item("•", m.groupValues[3], m.groupValues[1].length / 2))
                i++
            }
            ORDERED.matches(line) -> {
                val m = ORDERED.find(line)!!
                out.add(MdBlock.Item("${m.groupValues[2]}.", m.groupValues[3], m.groupValues[1].length / 2))
                i++
            }
            else -> {
                val parts = mutableListOf<String>()
                while (i < lines.size && lines[i].isNotBlank() && !startsBlock(lines[i])) {
                    parts.add(lines[i])
                    i++
                }
                out.add(MdBlock.Para(parts.joinToString("\n")))
            }
        }
    }
    return out
}

private val CODE_SPAN = SpanStyle(fontFamily = FontFamily.Monospace, background = Color(0x18888888))
private val LINK_SPAN = SpanStyle(textDecoration = TextDecoration.Underline)

/** Inline markdown: `code`, [text](url), **bold**, *italic*, and bare http(s) URLs. Links carry a URL annotation. */
internal fun inlineText(src: String): AnnotatedString = buildAnnotatedString {
    var i = 0
    val n = src.length
    while (i < n) {
        val c = src[i]
        if (c == '`') {
            val end = src.indexOf('`', i + 1)
            if (end > i) {
                pushStyle(CODE_SPAN); append(src.substring(i + 1, end)); pop()
                i = end + 1
                continue
            }
        }
        if (c == '[') {
            val close = src.indexOf("](", i)
            val end = if (close > i) src.indexOf(')', close) else -1
            if (close > i && end > close) {
                val start = length
                pushStyle(LINK_SPAN); append(inlineText(src.substring(i + 1, close))); pop()
                addStringAnnotation(URL_TAG, src.substring(close + 2, end), start, length)
                i = end + 1
                continue
            }
        }
        if (src.startsWith("**", i) || src.startsWith("__", i)) {
            val end = src.indexOf(src.substring(i, i + 2), i + 2)
            if (end > i + 2) {
                pushStyle(SpanStyle(fontWeight = FontWeight.Bold)); append(inlineText(src.substring(i + 2, end))); pop()
                i = end + 2
                continue
            }
        }
        if ((c == '*' || c == '_') && i + 1 < n && !src[i + 1].isWhitespace()) {
            val end = src.indexOf(c, i + 1)
            if (end > i + 1 && !src[end - 1].isWhitespace()) {
                pushStyle(SpanStyle(fontStyle = FontStyle.Italic)); append(inlineText(src.substring(i + 1, end))); pop()
                i = end + 1
                continue
            }
        }
        if (src.startsWith("http://", i) || src.startsWith("https://", i)) {
            var end = i
            while (end < n && !src[end].isWhitespace() && src[end] !in "<>\"`") end++
            while (end > i && src[end - 1] in ".,;:!?)") end--
            val url = src.substring(i, end)
            val start = length
            pushStyle(LINK_SPAN); append(url); pop()
            addStringAnnotation(URL_TAG, url, start, length)
            i = end
            continue
        }
        append(c)
        i++
    }
}

@Composable
private fun MdText(src: String, rpc: Rpc, size: TextUnit, color: Color, bold: Boolean = false) {
    val annotated = remember(src) { inlineText(src) }
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    BasicText(
        text = annotated,
        style = TextStyle(
            color = color,
            fontSize = size,
            fontWeight = if (bold) FontWeight.Bold else null
        ),
        onTextLayout = { layout = it },
        modifier = Modifier.pointerInput(annotated) {
            detectTapGestures { pos ->
                val l = layout ?: return@detectTapGestures
                val off = l.getOffsetForPosition(pos)
                annotated.getStringAnnotations(URL_TAG, off, off).firstOrNull()?.let {
                    MarkdownHelper.handleLinkClick(it.item, rpc)
                }
            }
        }
    )
}

@Composable
fun MarkdownChat(
    text: String,
    rpc: Rpc,
    project: Project? = null,
    modifier: Modifier = Modifier
) {
    val blocks = remember(text) { parseMarkdown(MarkdownHelper.prepareMarkdown(text)) }
    val textColor = JewelTheme.defaultTextStyle.color

    Column(modifier = modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        blocks.forEach { block ->
            when (block) {
                is MdBlock.Para -> MdText(block.text, rpc, 13.sp, textColor)
                is MdBlock.Heading -> MdText(
                    block.text, rpc, (17 - block.level).coerceAtLeast(12).sp, textColor, bold = true
                )
                is MdBlock.Quote -> Box(modifier = Modifier.padding(start = 8.dp)) {
                    MdText(block.text, rpc, 13.sp, textColor.copy(alpha = 0.7f))
                }
                is MdBlock.Item -> Row(modifier = Modifier.padding(start = (block.depth * 14).dp)) {
                    BasicText(
                        text = block.marker,
                        style = TextStyle(color = textColor, fontSize = 13.sp),
                        modifier = Modifier.padding(end = 6.dp)
                    )
                    MdText(block.text, rpc, 13.sp, textColor)
                }
                is MdBlock.Code -> Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(4.dp))
                        .background(Color(0x18888888))
                ) {
                    BasicText(
                        text = block.code,
                        style = TextStyle(color = textColor, fontSize = 12.sp, fontFamily = FontFamily.Monospace),
                        modifier = Modifier
                            .horizontalScroll(rememberScrollState())
                            .padding(start = 8.dp, top = 8.dp, end = 44.dp, bottom = 8.dp)
                    )
                    Box(modifier = Modifier.align(Alignment.TopEnd).padding(6.dp)) {
                        copyButton(text = { block.code }, onCopy = { rpc.postCopy(it) })
                    }
                }
                MdBlock.Rule -> Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(1.dp)
                        .background(Color(0x33888888))
                )
            }
        }
    }
}
