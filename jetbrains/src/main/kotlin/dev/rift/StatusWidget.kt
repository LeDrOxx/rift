package dev.rift

import com.intellij.openapi.components.service
import com.intellij.openapi.project.Project
import com.intellij.openapi.util.Disposer
import com.intellij.openapi.wm.CustomStatusBarWidget
import com.intellij.openapi.wm.StatusBar
import com.intellij.openapi.wm.StatusBarWidget
import com.intellij.openapi.wm.StatusBarWidgetFactory
import com.intellij.openapi.wm.WindowManager
import com.intellij.ui.JBColor
import com.intellij.util.ui.JBUI
import com.intellij.util.ui.UIUtil
import java.awt.Cursor
import java.awt.event.MouseAdapter
import java.awt.event.MouseEvent
import javax.swing.JComponent
import javax.swing.JLabel

class StatusWidgetFactory : StatusBarWidgetFactory {
    companion object {
        const val ID = "dev.rift.StatusWidget"

        fun update(project: Project) {
            val statusBar = WindowManager.getInstance().getStatusBar(project) ?: return
            val widget = statusBar.getWidget(ID)
            if (widget is StatusWidget) {
                widget.update()
            }
            statusBar.updateWidget(ID)
        }
    }

    override fun getId(): String = ID
    override fun getDisplayName(): String = "Rift"
    override fun isAvailable(project: Project): Boolean = true
    override fun createWidget(project: Project): StatusBarWidget = StatusWidget(project)
    override fun disposeWidget(widget: StatusBarWidget) {
        Disposer.dispose(widget)
    }
    override fun canBeEnabledOn(statusBar: StatusBar): Boolean = true
}

class StatusWidget(private val project: Project) : CustomStatusBarWidget {
    private var statusBar: StatusBar? = null
    private val label = JLabel("Rift").apply {
        border = JBUI.Borders.empty(0, 4)
        cursor = Cursor.getPredefinedCursor(Cursor.HAND_CURSOR)
        addMouseListener(object : MouseAdapter() {
            override fun mouseClicked(e: MouseEvent) {
                val client = RiftClient.getInstance()
                if (client.state == "offline" && client.lastError?.startsWith(AgentLocal.NOT_RUNNING) == true) {
                    Desktop.openDesktop(project)
                } else {
                    project.service<RiftProjectService>().openChat()
                }
            }
        })
    }

    override fun ID(): String = StatusWidgetFactory.ID

    override fun getComponent(): JComponent = label

    override fun install(statusBar: StatusBar) {
        this.statusBar = statusBar
        update()
    }

    fun update() {
        if (project.isDisposed) return
        val client = RiftClient.getInstance()
        val s = client.state
        val service = project.service<RiftProjectService>()
        val sessionState = service.sessionState

        if (s == "offline" && client.lastError?.startsWith(AgentLocal.NOT_RUNNING) == true) {
            label.text = "Rift: Start agent"
            label.toolTipText = "Rift isn't running on this computer. Click to open the Rift desktop app — make sure it's installed and its setup is complete."
            label.foreground = JBColor(0xB27B00, 0xE9A700)
            return
        }

        val busy = sessionState == "running" || sessionState == "starting"
        val waiting = sessionState == "waiting"

        label.text = when (s) {
            "connected" -> when {
                busy -> "Rift [busy]"
                waiting -> "Rift [waiting]"
                else -> "Rift"
            }
            "connecting" -> "Rift (connecting…)"
            else -> "Rift (offline)"
        }

        label.toolTipText = when (s) {
            "connected" -> "Rift — ${if (busy) "Claude is working" else if (waiting) "Claude is waiting for you" else "connected"} (shared live with your phone). Click to open."
            "connecting" -> "Rift — connecting…"
            else -> "Rift — can't connect (${client.lastError ?: "unknown error"}). Make sure the Rift desktop app is running and its setup is complete. Click to open."
        }

        label.foreground = when {
            waiting -> JBColor(0xB27B00, 0xE9A700)
            s == "offline" -> JBColor.RED
            else -> UIUtil.getLabelForeground()
        }
    }

    override fun dispose() {
        statusBar = null
    }
}
