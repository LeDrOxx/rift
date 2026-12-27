@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)

package dev.rift.nativechat

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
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
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.loadImageBitmap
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
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.jetbrains.jewel.foundation.theme.JewelTheme
import org.jetbrains.jewel.ui.component.Text
import org.jetbrains.jewel.ui.component.Tooltip
import java.io.ByteArrayInputStream
import java.net.URLDecoder
import java.util.Base64

@Composable
fun copyButton(
    text: () -> String,
    onCopy: ((String) -> Unit)? = null,
    modifier: Modifier = Modifier,
    iconOnly: Boolean = false,
    icon: String = MdPaths.COPY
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
        MdIcon(if (copied) MdPaths.CHECK else icon, size = 13.dp, tint = Color.Gray)
        if (!iconOnly) {
            Spacer(Modifier.width(4.dp))
            Text(if (copied) "Copied" else "Copy", fontSize = 11.sp, color = Color.Gray)
        }
    }
}

object MarkdownHelper {
    const val FILE_EXTS = "dart|ts|tsx|mts|cts|js|jsx|mjs|cjs|json|jsonc|yaml|yml|toml|md|mdx|swift|kt|kts|java|gradle|py|rb|go|rs|c|h|cc|cpp|hpp|m|mm|cs|" +
        "css|scss|html|xml|plist|xib|storyboard|sh|zsh|bash|lock|txt|sql|vue|svelte|php|arb|ini|cfg|conf|properties|pbxproj|xcconfig|podspec|lua|ex|exs|proto|graphql|env|" +
        "png|jpg|jpeg|gif|webp|bmp|heic|svg|pdf|csv|tsv|mp4|mov|webm|mp3|wav|m4a|docx|xlsx|pptx"

    /** Relative, absolute (`/tmp/shot.png`) or under the home folder (`~/notes.md`). */
    private val FILE_PATH = """(?:~?/)?(?:[\w@.\-]+/)*[\w@\-][\w@.\-]*\.(?:$FILE_EXTS)(?::\d+(?:-\d+)?)?"""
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
    /** An image file on the computer; [path] is as Claude wrote it. */
    data class Image(val alt: String, val path: String) : MdBlock
}

private val IMAGE = Regex("""!\[([^\]]*)]\(\s*<?([^)>]+?)>?(?:\s+"[^"]*")?\s*\)""")

/** The path in an image's target: percent-encoded, maybe a `file://` URL. */
internal fun imagePath(target: String): String {
    val raw = if (target.startsWith("file://", ignoreCase = true)) target.drop(7) else target
    val path = try {
        URLDecoder.decode(raw.replace("+", "%2B"), Charsets.UTF_8)
    } catch (_: IllegalArgumentException) {
        raw // a literal % in the name
    }
    return if (Regex("^/[A-Za-z]:/").containsMatchIn(path)) path.drop(1) else path
}

/** A paragraph's text and image files, in order. Web images stay in the text, as links. */
private fun splitImages(text: String): List<MdBlock> {
    val out = mutableListOf<MdBlock>()
    var at = 0
    fun prose(end: Int) {
        val s = text.substring(at, end).trim()
        if (s.isNotEmpty()) out.add(MdBlock.Para(s))
    }
    for (m in IMAGE.findAll(text)) {
        val target = m.groupValues[2]
        if (Regex("^(?:https?|data):", RegexOption.IGNORE_CASE).containsMatchIn(target)) continue
        prose(m.range.first)
        out.add(MdBlock.Image(m.groupValues[1], imagePath(target)))
        at = m.range.last + 1
    }
    prose(text.length)
    return out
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
                out.addAll(splitImages(parts.joinToString("\n")))
            }
        }
    }
    return out
}

private val QUOTE_LINE = Color(0xFF6E72BD)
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
        // An image inside other text is a link with its name.
        if (c == '!' && IMAGE.matchesAt(src, i)) {
            i++
            continue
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
        // An underscore inside a word (snake_case) is just a character.
        if (c == '_' && i > 0 && (src[i - 1].isLetterOrDigit() || src[i - 1] == '_')) {
            append(c)
            i++
            continue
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

/** A quote's markdown as plain text to paste into another app: markers and line breaks stay, `**` and backticks go. */
internal fun plainMessage(src: String): String {
    val out = mutableListOf<String>()
    val prose = mutableListOf<String>()
    fun flush() {
        if (prose.isEmpty()) return
        val styled = inlineText(prose.joinToString("\n"))
        val sb = StringBuilder(styled.text)
        // From the end, so earlier positions stay valid.
        styled.getStringAnnotations(URL_TAG, 0, styled.length).sortedByDescending { it.end }.forEach {
            val label = styled.text.substring(it.start, it.end)
            if (it.item.startsWith("http") && it.item.substringAfter("://") != label.substringAfter("://")) {
                sb.insert(it.end, " (${it.item})")
            }
        }
        out.add(sb.toString())
        prose.clear()
    }
    var inCode = false
    for (line in src.lines()) {
        if (isFence(line)) {
            flush()
            inCode = !inCode
        } else if (inCode) {
            out.add(line)
        } else {
            prose.add(HEADING.find(line)?.groupValues?.get(2) ?: line)
        }
    }
    flush()
    return out.joinToString("\n").trim()
}

private fun escapeHtml(s: String) = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")

private fun inlineHtml(src: String): String {
    val t = inlineText(src)
    val links = t.getStringAnnotations(URL_TAG, 0, t.length)
    val cuts = (t.spanStyles.flatMap { listOf(it.start, it.end) } + links.flatMap { listOf(it.start, it.end) } + listOf(0, t.length)).toSortedSet()
    return cuts.zipWithNext().joinToString("") { (from, to) ->
        val styles = t.spanStyles.filter { it.start <= from && it.end >= to }.map { it.item }
        var html = escapeHtml(t.text.substring(from, to)).replace("\n", "<br>")
        if (styles.any { it.fontFamily == FontFamily.Monospace }) html = "<code>$html</code>"
        if (styles.any { it.fontStyle == FontStyle.Italic }) html = "<em>$html</em>"
        if (styles.any { it.fontWeight == FontWeight.Bold }) html = "<strong>$html</strong>"
        links.firstOrNull { it.start <= from && it.end >= to && it.item.startsWith("http") }
            ?.let { html = "<a href=\"${escapeHtml(it.item)}\">$html</a>" }
        html
    }
}

/** A quote's markdown as HTML, for apps that take formatted text. */
internal fun htmlMessage(src: String): String {
    val out = StringBuilder()
    val lists = ArrayDeque<String>() // open list tags, outermost first
    for (block in parseMarkdown(src)) {
        val depth = if (block is MdBlock.Item) block.depth + 1 else 0
        while (lists.size > depth) out.append("</${lists.removeLast()}>")
        when (block) {
            is MdBlock.Item -> {
                val number = block.marker.removeSuffix(".").toIntOrNull()
                val tag = if (number == null) "ul" else "ol"
                if (lists.size == depth && lists.last() != tag) out.append("</${lists.removeLast()}>")
                while (lists.size < depth) {
                    out.append(if (number != null && number != 1) "<ol start=\"$number\">" else "<$tag>")
                    lists.addLast(tag)
                }
                out.append("<li>${inlineHtml(block.text)}</li>")
            }
            is MdBlock.Para -> out.append("<p>${inlineHtml(block.text)}</p>")
            is MdBlock.Heading -> out.append("<h${block.level}>${inlineHtml(block.text)}</h${block.level}>")
            is MdBlock.Code -> out.append("<pre><code>${escapeHtml(block.code)}</code></pre>")
            is MdBlock.Quote -> out.append("<blockquote>${htmlMessage(block.text)}</blockquote>")
            is MdBlock.Image -> out.append("<p>${escapeHtml(block.alt)}</p>")
            MdBlock.Rule -> out.append("<hr>")
        }
    }
    while (lists.isNotEmpty()) out.append("</${lists.removeLast()}>")
    return out.toString()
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

/** An image file in a reply; click to enlarge. One that can't be shown becomes a file link. */
@Composable
private fun FileImage(image: MdBlock.Image, item: Item, reducer: Reducer, project: Project?, color: Color) {
    val name = image.alt.ifEmpty { image.path.substringAfterLast('/').substringAfterLast('\\') }
    var failed by remember(image.path) { mutableStateOf(false) }
    LaunchedEffect(image.path) {
        if (item.images[image.path] != null) return@LaunchedEffect
        try {
            val bytes = reducer.fileBytes(image.path)
            item.images[image.path] = withContext(Dispatchers.IO) { loadImageBitmap(ByteArrayInputStream(bytes)) }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    val bitmap = item.images[image.path]
    when {
        bitmap != null -> Image(
            bitmap = bitmap,
            contentDescription = image.alt,
            modifier = Modifier
                .heightIn(max = 360.dp)
                .widthIn(max = bitmap.width.dp)
                .aspectRatio(bitmap.width.toFloat() / bitmap.height)
                .clip(RoundedCornerShape(8.dp))
                .clickable {
                    val sent = SentAttachment(ref = image.path, kind = "image", name = name, mediaType = "", size = 0L)
                    openLightbox(project, listOf(sent), 0, reducer.scope) {
                        "base64," + Base64.getEncoder().encodeToString(reducer.fileBytes(it.ref))
                    }
                }
        )
        failed -> BasicText(
            text = name,
            style = TextStyle(color = color, fontSize = 13.sp, textDecoration = TextDecoration.Underline),
            modifier = Modifier.clickable { reducer.rpc.postOpenFileRef(image.path) }
        )
        else -> Box(Modifier.width(160.dp).height(120.dp).clip(RoundedCornerShape(8.dp)).background(Color(0x18888888)))
    }
}

@Composable
fun MarkdownChat(
    item: Item,
    reducer: Reducer,
    project: Project? = null,
    modifier: Modifier = Modifier
) {
    val text = item.text
    val rpc = reducer.rpc
    val blocks = remember(text) { parseMarkdown(MarkdownHelper.prepareMarkdown(text)) }
    val textColor = JewelTheme.defaultTextStyle.color

    Column(modifier = modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        blocks.forEachIndexed { index, block ->
            when (block) {
                is MdBlock.Para -> MdText(block.text, rpc, 13.sp, textColor)
                is MdBlock.Heading -> MdText(
                    block.text, rpc, (17 - block.level).coerceAtLeast(12).sp, textColor, bold = true
                )
                // Claude writes messages to send as quotes, so each has icons to copy it plain or formatted.
                // They sit left of its line, in the space under the Claude mark (below it when the quote comes first).
                is MdBlock.Quote -> Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(top = if (index == 0) 22.dp else 0.dp)
                        .heightIn(min = 40.dp)
                ) {
                    Box(
                        modifier = Modifier
                            .drawBehind { drawRect(QUOTE_LINE, size = size.copy(width = 3.dp.toPx())) }
                            .padding(start = 13.dp)
                    ) {
                        MdText(block.text, rpc, 13.sp, textColor.copy(alpha = 0.7f))
                    }
                    Column(modifier = Modifier.offset(x = (-31).dp)) {
                        Tooltip(tooltip = { Text("Copy with formatting") }) {
                            copyButton(
                                text = { plainMessage(block.text) },
                                onCopy = { rpc.postCopy(it, htmlMessage(block.text)) },
                                iconOnly = true
                            )
                        }
                        Tooltip(tooltip = { Text("Copy plain text") }) {
                            copyButton(
                                text = { plainMessage(block.text) },
                                onCopy = { rpc.postCopy(it) },
                                iconOnly = true,
                                icon = MdPaths.PASTE_PLAIN
                            )
                        }
                    }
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
                is MdBlock.Image -> FileImage(block, item, reducer, project, textColor)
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
