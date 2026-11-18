package dev.rift

import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonNull
import com.google.gson.JsonObject
import com.intellij.icons.AllIcons
import com.intellij.openapi.fileTypes.FileTypeManager
import com.intellij.util.ui.ImageUtil
import java.awt.RenderingHints
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import javax.imageio.ImageIO
import javax.swing.Icon
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * File icons for the web chat: the IDE's own file type icons (the ones in the Project view), drawn
 * to PNG data: URIs at 2x so they stay sharp. A trailing "/" asks for a folder.
 */
internal object FileIcons {
    private val cache = ConcurrentHashMap<String, String>()

    /** Icons are LAF-dependent (light/dark, New UI): drop the cache when the theme changes. */
    fun reset() = cache.clear()

    fun resolve(names: JsonArray): JsonObject {
        val icons = JsonObject()
        for (e in names.take(200)) {
            val n = e.takeIf { it.isJsonPrimitive }?.asString ?: continue
            if (n.isEmpty()) continue
            icons.add(n, icon(n))
        }
        return JsonObject().apply {
            addProperty("t", "fileIcons")
            add("icons", icons)
        }
    }

    private fun icon(n: String): JsonElement {
        val dir = n.endsWith("/")
        val base = n.trimEnd('/').substringAfterLast('/').substringAfterLast('\\')
        if (base.isEmpty()) return JsonNull.INSTANCE
        val key = if (dir) "d:" else "f:${base.lowercase()}"
        val src = try {
            cache.getOrPut(key) {
                val ic = if (dir) AllIcons.Nodes.Folder else FileTypeManager.getInstance().getFileTypeByFileName(base).icon ?: AllIcons.FileTypes.Any_type
                "data:image/png;base64," + Base64.getEncoder().encodeToString(png(ic))
            }
        } catch (_: Exception) {
            return JsonNull.INSTANCE
        }
        return JsonObject().apply {
            addProperty("kind", "img")
            addProperty("src", src)
        }
    }

    private fun png(icon: Icon, scale: Double = 2.0): ByteArray {
        val w = max(1, (icon.iconWidth * scale).roundToInt())
        val h = max(1, (icon.iconHeight * scale).roundToInt())
        val img = ImageUtil.createImage(w, h, BufferedImage.TYPE_INT_ARGB)
        val g = img.createGraphics()
        try {
            g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON)
            g.setRenderingHint(RenderingHints.KEY_RENDERING, RenderingHints.VALUE_RENDER_QUALITY)
            g.scale(scale, scale)
            icon.paintIcon(null, g, 0, 0)
        } finally {
            g.dispose()
        }
        return ByteArrayOutputStream().use { out ->
            ImageIO.write(img, "png", out)
            out.toByteArray()
        }
    }
}
