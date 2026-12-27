package dev.rift.nativechat

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.res.loadImageBitmap
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.intellij.icons.AllIcons
import com.intellij.openapi.fileTypes.FileTypeManager
import com.intellij.util.ui.UIUtil
import org.jetbrains.jewel.foundation.theme.JewelTheme
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import javax.imageio.ImageIO
import javax.swing.Icon
import kotlin.math.max
import kotlin.math.roundToInt

// Icons come from the IDE's own set (com.intellij.icons.AllIcons), so nothing is packaged with the plugin.
// They are drawn once per density and theme, then shown as Compose images.

/** Permission-mode icons, shown on the mode button and in the mode menu. */
val MODE_ICON: Map<String, Icon> = mapOf(
    "default" to AllIcons.Nodes.Padlock,
    "acceptEdits" to AllIcons.Actions.Edit,
    "auto" to AllIcons.Actions.Lightning,
    "plan" to AllIcons.Actions.ListFiles
)

/**
 * Shows an IDE icon as a single-colour silhouette (the chat's text colour by default), so the
 * IDE's coloured icons match the chat's greys instead of clashing with it.
 */
@Composable
fun IdeIcon(
    icon: Icon,
    modifier: Modifier = Modifier,
    size: Dp = 16.dp,
    tint: Color = JewelTheme.defaultTextStyle.color,
    contentDescription: String? = null
) {
    val density = LocalDensity.current.density
    val darkKey = UIUtil.isUnderDarcula()
    val bitmap: ImageBitmap = remember(icon, density, darkKey) { rasterize(icon, density) }
    Image(
        bitmap = bitmap,
        contentDescription = contentDescription,
        colorFilter = if (tint == Color.Unspecified) null else ColorFilter.tint(tint),
        modifier = modifier.size(size)
    )
}

private fun rasterize(icon: Icon, scale: Float): ImageBitmap {
    val w = max(1, (icon.iconWidth * scale).roundToInt())
    val h = max(1, (icon.iconHeight * scale).roundToInt())
    val img = BufferedImage(w, h, BufferedImage.TYPE_INT_ARGB)
    val g = img.createGraphics()
    try {
        g.scale(scale.toDouble(), scale.toDouble())
        icon.paintIcon(null, g, 0, 0)
    } finally {
        g.dispose()
    }
    // Encode to PNG and decode with Skiko, which Compose Desktop uses for bitmaps.
    val png = ByteArrayOutputStream()
    ImageIO.write(img, "png", png)
    return loadImageBitmap(java.io.ByteArrayInputStream(png.toByteArray()))
}

// Material Design icon shapes (Apache 2.0), 24x24 paths drawn directly, so no icon library is packaged.
object MdPaths {
    const val SEND = "M2.01 21L23 12 2.01 3 2 10l15 2-15 2z"
    const val STOP = "M6 6h12v12H6z"
    const val COPY = "M16 1H4c-1.1 0-2 .9-2 2v14h2V3h12V1zm3 4H8c-1.1 0-2 .9-2 2v14c0 1.1.9 2 2 2h11c1.1 0 2-.9 2-2V7c0-1.1-.9-2-2-2zm0 16H8V7h11v14z"
    /** A clipboard with a crossed-out T: copy without formatting. */
    const val PASTE_PLAIN =
        "M12 22H5c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h4.18C9.6.84 10.7 0 12 0s2.4.84 2.82 2H19c1.1 0 2 .9 2 2v5h-2V4h-2v3H7V4H5v16h7z" +
            "M12 2c-.55 0-1 .45-1 1s.45 1 1 1 1-.45 1-1-.45-1-1-1z" +
            "M13 11h8.5v2h-3.3l-1.5 9h-2.03l1.5-9H13zM12.3 9.5L22.8 20l-1.1 1.1L11.2 10.6z"
    const val CHECK = "M9 16.17L4.83 12l-1.42 1.41L9 19 21 7l-1.41-1.41z"
    const val CHEVRON_RIGHT = "M10 6L8.59 7.41 13.17 12l-4.58 4.59L10 18l6-6z"
    const val CHEVRON_DOWN = "M16.59 8.59L12 13.17 7.41 8.59 6 10l6 6 6-6z"
    const val NOTIFICATIONS =
        "M12 22c1.1 0 2-.9 2-2h-4c0 1.1.89 2 2 2zm6-6v-5c0-3.07-1.64-5.64-4.5-6.32V4c0-.83-.67-1.5-1.5-1.5" +
            "s-1.5.67-1.5 1.5v.68C7.63 5.36 6 7.92 6 11v5l-2 2v1h16v-1l-2-2z"
    const val NOTIFICATIONS_OFF =
        "M20 18.69L7.84 6.14 5.27 3.49 4 4.76l2.8 2.8v.01c-.52.99-.8 2.16-.8 3.42v5l-2 2v1h13.73l2 2L21 19.72" +
            "l-1-1.03zM12 22c1.11 0 2-.89 2-2h-4c0 1.11.89 2 2 2zm6-7.32V11c0-3.08-1.64-5.64-4.5-6.32V4" +
            "c0-.83-.67-1.5-1.5-1.5s-1.5.67-1.5 1.5v.68c-.15.03-.29.08-.42.12-.1.03-.2.07-.3.11h-.01" +
            "c-.01 0-.01 0-.02.01-.23.09-.46.2-.68.31 0 0-.01 0-.01.01L18 14.68z"
}

@Composable
fun MdIcon(
    path: String,
    modifier: Modifier = Modifier,
    size: Dp = 18.dp,
    tint: Color = JewelTheme.defaultTextStyle.color
) {
    val parsed = remember(path) { PathParser().parsePathString(path).toPath() }
    Canvas(modifier = modifier.size(size)) {
        val s = this.size.minDimension / 24f
        scale(s, s, pivot = Offset.Zero) { drawPath(parsed, tint) }
    }
}

/** Leading icon for a tool row, like Android Studio's Agent panel. */
fun toolIcon(tool: String): Icon = when (tool) {
    "Read" -> AllIcons.Actions.Preview
    "Grep", "Glob", "WebSearch" -> AllIcons.Actions.Find
    "Edit", "Write", "MultiEdit", "NotebookEdit" -> AllIcons.Actions.Edit
    "Bash" -> AllIcons.Actions.Execute
    else -> AllIcons.General.Gear
}

/** The IDE's own icon for a file name's type (Dart, Kotlin, YAML, ...). Draw it with tint = Color.Unspecified to keep its colours. */
fun fileTypeIcon(fileName: String): Icon =
    FileTypeManager.getInstance().getFileTypeByFileName(fileName).icon ?: AllIcons.FileTypes.Any_type

private const val CLAUDE_PATH =
    "M20.998 10.949H24v3.102h-3v3.028h-1.487V20H18v-2.921h-1.487V20H15v-2.921H9V20H7.488v-2.921H6V20H4.487v-2.921H3V14.05H0V10.95h3V5h17.998v5.949z" +
        "M6 10.949h1.488V8.102H6v2.847zm10.51 0H18V8.102h-1.49v2.847z"

/** Claude Code's mark, shown before each of Claude's messages (same as the web chat). */
@Composable
fun ClaudeMark(modifier: Modifier = Modifier, size: Dp = 16.dp) {
    val parsed = remember { PathParser().parsePathString(CLAUDE_PATH).toPath().apply { fillType = PathFillType.EvenOdd } }
    Canvas(modifier = modifier.size(size)) {
        val s = this.size.minDimension / 24f
        scale(s, s, pivot = Offset.Zero) { drawPath(parsed, Color(0xFFD97757)) }
    }
}
