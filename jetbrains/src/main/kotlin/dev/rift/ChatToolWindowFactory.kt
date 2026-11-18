package dev.rift

import com.intellij.ide.BrowserUtil
import com.intellij.openapi.actionSystem.ActionManager
import com.intellij.openapi.actionSystem.ActionPlaces
import com.intellij.openapi.actionSystem.ex.ActionUtil
import com.intellij.openapi.diagnostic.logger
import com.intellij.openapi.project.DumbAware
import com.intellij.openapi.project.Project
import com.intellij.openapi.wm.ToolWindow
import com.intellij.openapi.wm.ToolWindowFactory
import com.intellij.ui.content.ContentFactory
import com.intellij.util.ui.JBUI
import dev.rift.nativechat.NativeChat
import java.awt.FlowLayout
import java.awt.GridBagLayout
import javax.swing.BoxLayout
import javax.swing.JButton
import javax.swing.JLabel
import javax.swing.JPanel
import javax.swing.SwingConstants

class ChatToolWindowFactory : ToolWindowFactory, DumbAware {
    private val log = logger<ChatToolWindowFactory>()

    override fun createToolWindowContent(project: Project, toolWindow: ToolWindow) {
        val forceNative = System.getProperty("rift.chat.native") == "true"
        if (!forceNative && jcefAvailable()) {
            log.info("Rift chat view: jcef")
            ChatBrowser.install(project, toolWindow)
            return
        }

        try {
            NativeChat.install(project, toolWindow)
            log.info("Rift chat view: native")
            return
        } catch (e: LinkageError) {
            log.warn("Native chat unavailable: $e")
        }

        log.info("Rift chat view: none")
        val content = ContentFactory.getInstance().createContent(noJcefPanel(project), "", false)
        toolWindow.contentManager.addContent(content)
    }

    // Android Studio's default runtime ships without JCEF, and then the JCEF classes aren't even on the classpath.
    private fun jcefAvailable(): Boolean = try {
        ChatBrowser.isSupported()
    } catch (e: LinkageError) {
        log.info("JCEF unavailable: $e")
        false
    }

    private fun noJcefPanel(project: Project): JPanel {
        val text = JLabel(
            "<html><div style='text-align:center;width:260px'><b>Rift chat needs JCEF</b><br><br>" +
                "This IDE runs on a Java runtime without JCEF (the embedded browser the chat uses). " +
                "Android Studio ships that way by default.<br><br>" +
                "To fix it, switch the IDE to a JetBrains Runtime <b>with JCEF</b> and restart:<br>" +
                "Help › Find Action › <i>Choose Boot Java Runtime for the IDE</i></div></html>",
            SwingConstants.CENTER,
        )
        val buttons = JPanel(FlowLayout(FlowLayout.CENTER))
        val chooseRuntime = ActionManager.getInstance().getAction(CHOOSE_RUNTIME_ACTION)
        if (chooseRuntime != null) {
            buttons.add(JButton("Choose Runtime with JCEF…").apply {
                addActionListener { ActionUtil.invokeAction(chooseRuntime, this, ActionPlaces.TOOLWINDOW_CONTENT, null, null) }
            })
        }
        buttons.add(JButton("Learn more").apply {
            addActionListener { BrowserUtil.browse(HELP_URL) }
        })
        val column = JPanel().apply {
            layout = BoxLayout(this, BoxLayout.Y_AXIS)
            text.alignmentX = 0.5f
            buttons.alignmentX = 0.5f
            add(text)
            add(buttons)
        }
        return JPanel(GridBagLayout()).apply {
            border = JBUI.Borders.empty(12)
            add(column)
        }
    }

    private companion object {
        const val CHOOSE_RUNTIME_ACTION = "ChooseRuntime"
        const val HELP_URL = "https://www.jetbrains.com/help/idea/switching-boot-jdk.html"
    }
}
