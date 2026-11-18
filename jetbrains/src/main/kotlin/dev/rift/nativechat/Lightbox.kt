package dev.rift.nativechat

import com.intellij.icons.AllIcons
import com.intellij.openapi.project.Project
import com.intellij.openapi.ui.DialogWrapper
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.awt.BorderLayout
import java.awt.Dimension
import java.awt.FlowLayout
import java.awt.Graphics
import java.awt.Image
import java.awt.event.KeyAdapter
import java.awt.event.KeyEvent
import java.awt.image.BufferedImage
import java.io.ByteArrayInputStream
import java.util.Base64
import javax.imageio.ImageIO
import javax.swing.BorderFactory
import javax.swing.Box
import javax.swing.JButton
import javax.swing.JComponent
import javax.swing.JLabel
import javax.swing.JPanel
import javax.swing.SwingConstants

class LightboxDialog(
    project: Project?,
    private val images: List<SentAttachment>,
    private var currentIndex: Int,
    private val scope: CoroutineScope,
    private val fetchImageUrl: suspend (SentAttachment) -> String
) : DialogWrapper(project, true) {

    private val imagePanel = ScaledImagePanel()
    private val captionLabel = JLabel("", SwingConstants.CENTER)
    private val prevButton = JButton(AllIcons.Actions.Back)
    private val nextButton = JButton(AllIcons.Actions.Forward)

    init {
        title = "Image Preview"
        setUndecorated(false)
        init()
        updateImage()
    }

    override fun createCenterPanel(): JComponent {
        val root = JPanel(BorderLayout(8, 8))
        root.preferredSize = Dimension(700, 520)
        root.border = BorderFactory.createEmptyBorder(12, 12, 12, 12)

        val navPanel = JPanel(BorderLayout())
        val buttonsPanel = JPanel(FlowLayout(FlowLayout.CENTER, 8, 0))
        prevButton.addActionListener {
            if (currentIndex > 0) {
                currentIndex--
                updateImage()
            }
        }
        nextButton.addActionListener {
            if (currentIndex < images.size - 1) {
                currentIndex++
                updateImage()
            }
        }
        buttonsPanel.add(prevButton)
        buttonsPanel.add(nextButton)

        navPanel.add(captionLabel, BorderLayout.CENTER)
        navPanel.add(buttonsPanel, BorderLayout.EAST)

        root.add(imagePanel, BorderLayout.CENTER)
        root.add(navPanel, BorderLayout.SOUTH)

        root.isFocusable = true
        root.addKeyListener(object : KeyAdapter() {
            override fun keyPressed(e: KeyEvent) {
                if (e.keyCode == KeyEvent.VK_LEFT && currentIndex > 0) {
                    currentIndex--
                    updateImage()
                } else if (e.keyCode == KeyEvent.VK_RIGHT && currentIndex < images.size - 1) {
                    currentIndex++
                    updateImage()
                }
            }
        })

        return root
    }

    override fun createActions(): Array<javax.swing.Action> = arrayOf(okAction)

    private fun updateImage() {
        if (images.isEmpty() || currentIndex !in images.indices) return
        val current = images[currentIndex]
        val total = images.size
        captionLabel.text = if (total > 1) "${current.name} · ${currentIndex + 1} of $total" else current.name
        prevButton.isEnabled = currentIndex > 0
        nextButton.isEnabled = currentIndex < images.size - 1

        val wantIndex = currentIndex
        scope.launch {
            try {
                val dataUrl = fetchImageUrl(current)
                if (currentIndex != wantIndex) return@launch
                val b64 = dataUrl.substringAfter("base64,")
                val bytes = Base64.getDecoder().decode(b64)
                val img = withContext(Dispatchers.IO) {
                    ImageIO.read(ByteArrayInputStream(bytes))
                }
                if (currentIndex == wantIndex && img != null) {
                    imagePanel.setImage(img)
                }
            } catch (_: Exception) {
                if (currentIndex == wantIndex) {
                    captionLabel.text = "${current.name} (unavailable)"
                }
            }
        }
    }

    private class ScaledImagePanel : JPanel() {
        private var image: BufferedImage? = null

        fun setImage(img: BufferedImage) {
            image = img
            repaint()
        }

        override fun paintComponent(g: Graphics) {
            super.paintComponent(g)
            val img = image ?: return
            val panelW = width
            val panelH = height
            if (panelW <= 0 || panelH <= 0) return

            val imgW = img.width
            val imgH = img.height
            val scale = minOf(panelW.toDouble() / imgW, panelH.toDouble() / imgH, 1.0)
            val drawW = (imgW * scale).toInt()
            val drawH = (imgH * scale).toInt()
            val x = (panelW - drawW) / 2
            val y = (panelH - drawH) / 2
            g.drawImage(img, x, y, drawW, drawH, null)
        }
    }
}

fun openLightbox(
    project: Project?,
    images: List<SentAttachment>,
    start: Int,
    scope: CoroutineScope,
    fetchImageUrl: suspend (SentAttachment) -> String
) {
    val dialog = LightboxDialog(project, images, start, scope, fetchImageUrl)
    dialog.show()
}
