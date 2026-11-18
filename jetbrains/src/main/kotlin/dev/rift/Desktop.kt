package dev.rift

import com.intellij.execution.configurations.GeneralCommandLine
import com.intellij.notification.NotificationGroupManager
import com.intellij.notification.NotificationType
import com.intellij.openapi.ide.CopyPasteManager
import com.intellij.openapi.project.Project
import com.intellij.openapi.util.SystemInfo
import java.awt.datatransfer.StringSelection
import java.io.File
import java.nio.file.Paths

object Desktop {
    fun desktopApp(): String? {
        val candidates = when {
            SystemInfo.isMac -> listOf(
                "/Applications/Rift.app",
                Paths.get(System.getProperty("user.home"), "Applications", "Rift.app").toString()
            )
            SystemInfo.isWindows -> listOf(
                Paths.get(
                    System.getenv("LOCALAPPDATA") ?: Paths.get(System.getProperty("user.home"), "AppData", "Local").toString(),
                    "Programs", "Rift", "Rift.exe"
                ).toString()
            )
            else -> emptyList()
        }
        return candidates.firstOrNull { File(it).exists() }
    }

    fun openDesktop(project: Project? = null) {
        val app = desktopApp()
        if (app == null) {
            notify(project, "Install the Rift desktop app on this computer. It sets up the Rift agent and connects your phone; then reconnect here.", NotificationType.INFORMATION)
            return
        }
        try {
            if (SystemInfo.isMac) {
                GeneralCommandLine("/usr/bin/open", "-a", app).createProcess()
            } else {
                GeneralCommandLine(app).createProcess()
            }
        } catch (e: Exception) {
            notify(project, "Failed to open Rift desktop app: ${e.message}", NotificationType.ERROR)
        }
    }

    fun installClaude(project: Project) {
        val cmd = if (SystemInfo.isWindows) {
            "irm https://claude.ai/install.ps1 | iex"
        } else {
            "curl -fsSL https://claude.ai/install.sh | bash"
        }

        var typedInTerminal = false
        if (isTerminalAvailable()) {
            try {
                typedInTerminal = tryTypeInTerminal(project, "Install Claude Code", cmd)
            } catch (_: Throwable) {
                typedInTerminal = false
            }
        }

        if (!typedInTerminal) {
            CopyPasteManager.getInstance().setContents(StringSelection(cmd))
            notify(project, "Claude Code install command copied to clipboard. Paste and run it in the terminal, then click \"Sign in\".", NotificationType.INFORMATION)
        } else {
            notify(project, "Press Enter in the terminal to install Claude Code, then click \"Sign in\".", NotificationType.INFORMATION)
        }
    }

    fun claudeLogin(project: Project) {
        var launchedInTerminal = false
        if (isTerminalAvailable()) {
            try {
                launchedInTerminal = tryExecuteInTerminal(project, "Claude Code", "claude")
            } catch (_: Throwable) {
                launchedInTerminal = false
            }
        }

        if (!launchedInTerminal) {
            CopyPasteManager.getInstance().setContents(StringSelection("claude"))
            notify(project, "In your terminal, run claude, then type /login and sign in with your Claude subscription (not an API key).", NotificationType.INFORMATION)
        } else {
            notify(project, "In the Claude Code terminal, type /login and sign in with your Claude subscription (not an API key).", NotificationType.INFORMATION)
        }
    }

    private fun isTerminalAvailable(): Boolean {
        return try {
            Class.forName("org.jetbrains.plugins.terminal.TerminalToolWindowManager")
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun tryTypeInTerminal(project: Project, title: String, text: String): Boolean {
        try {
            val managerClass = Class.forName("org.jetbrains.plugins.terminal.TerminalToolWindowManager")
            val getInstanceMethod = managerClass.getMethod("getInstance", Project::class.java)
            val manager = getInstanceMethod.invoke(null, project) ?: return false

            val createShellWidgetMethod = managerClass.methods.firstOrNull {
                it.name == "createShellWidget" && it.parameterTypes.isNotEmpty() && it.parameterTypes[0] == String::class.java
            } ?: return false

            val params = when (createShellWidgetMethod.parameterCount) {
                2 -> arrayOf(project.basePath, title)
                3 -> arrayOf(project.basePath, title, true)
                4 -> arrayOf(project.basePath, title, true, true)
                else -> return false
            }

            val widget = createShellWidgetMethod.invoke(manager, *params) ?: return false

            // Try to find sendText/sendString without newline
            val sendStringMethod = widget.javaClass.methods.firstOrNull {
                it.name == "sendString" && it.parameterCount >= 1
            }
            if (sendStringMethod != null) {
                if (sendStringMethod.parameterCount == 1) {
                    sendStringMethod.invoke(widget, text)
                    return true
                } else if (sendStringMethod.parameterCount == 2 && sendStringMethod.parameterTypes[1] == Boolean::class.javaPrimitiveType) {
                    sendStringMethod.invoke(widget, text, false)
                    return true
                }
            }

            val terminalStarterMethod = widget.javaClass.methods.firstOrNull { it.name == "getTerminalStarter" }
            val starter = terminalStarterMethod?.invoke(widget)
            if (starter != null) {
                val starterSendString = starter.javaClass.methods.firstOrNull {
                    it.name == "sendString" && it.parameterCount >= 1
                }
                if (starterSendString != null) {
                    if (starterSendString.parameterCount == 1) {
                        starterSendString.invoke(starter, text)
                        return true
                    } else if (starterSendString.parameterCount == 2 && starterSendString.parameterTypes[1] == Boolean::class.javaPrimitiveType) {
                        starterSendString.invoke(starter, text, false)
                        return true
                    }
                }
            }
        } catch (_: Throwable) {}
        return false
    }

    private fun tryExecuteInTerminal(project: Project, title: String, command: String): Boolean {
        try {
            val managerClass = Class.forName("org.jetbrains.plugins.terminal.TerminalToolWindowManager")
            val getInstanceMethod = managerClass.getMethod("getInstance", Project::class.java)
            val manager = getInstanceMethod.invoke(null, project) ?: return false

            val createShellWidgetMethod = managerClass.methods.firstOrNull {
                it.name == "createShellWidget" && it.parameterTypes.isNotEmpty() && it.parameterTypes[0] == String::class.java
            } ?: return false

            val params = when (createShellWidgetMethod.parameterCount) {
                2 -> arrayOf(project.basePath, title)
                3 -> arrayOf(project.basePath, title, true)
                4 -> arrayOf(project.basePath, title, true, true)
                else -> return false
            }

            val widget = createShellWidgetMethod.invoke(manager, *params) ?: return false

            val executeCommandMethod = widget.javaClass.methods.firstOrNull {
                (it.name == "executeCommand" || it.name == "sendCommandToExecute") &&
                        it.parameterCount == 1 && it.parameterTypes[0] == String::class.java
            }
            if (executeCommandMethod != null) {
                executeCommandMethod.invoke(widget, command)
                return true
            }
        } catch (_: Throwable) {}
        return false
    }

    fun notify(project: Project?, text: String, type: NotificationType) {
        try {
            NotificationGroupManager.getInstance()
                .getNotificationGroup("Rift")
                .createNotification(text, type)
                .notify(project)
        } catch (_: Throwable) {
            // Notification group might not be initialized yet
        }
    }
}
