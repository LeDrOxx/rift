package dev.rift

import com.google.gson.JsonObject
import com.intellij.credentialStore.CredentialAttributes
import com.intellij.credentialStore.generateServiceName
import com.intellij.icons.AllIcons
import com.intellij.ide.passwordSafe.PasswordSafe
import com.intellij.openapi.actionSystem.AnAction
import com.intellij.openapi.actionSystem.AnActionEvent
import com.intellij.openapi.actionSystem.CommonDataKeys
import com.intellij.openapi.components.service
import com.intellij.openapi.project.DumbAware

class RiftOpenChatAction : AnAction("Open Chat", "Open Rift chat", null), DumbAware {
    override fun actionPerformed(e: AnActionEvent) {
        val project = e.project ?: return
        project.service<RiftProjectService>().openChat()
    }
}

class RiftNewSessionAction : AnAction("New Session", "Start a new Claude session", AllIcons.General.Add), DumbAware {
    override fun actionPerformed(e: AnActionEvent) {
        val project = e.project ?: return
        val service = project.service<RiftProjectService>()
        service.openChat()
        service.post(JsonObject().apply {
            addProperty("t", "action")
            addProperty("name", "newSession")
        })
    }
}

class RiftPickSessionAction : AnAction("Switch Session", "Switch to another session", AllIcons.Actions.ListChanges), DumbAware {
    override fun actionPerformed(e: AnActionEvent) {
        val project = e.project ?: return
        project.service<RiftProjectService>().pickSession()
    }
}

class RiftReconnectAction : AnAction("Reconnect", "Reconnect to Rift agent", null), DumbAware {
    override fun actionPerformed(e: AnActionEvent) {
        RiftClient.getInstance().reconnectNow()
    }
}

class RiftRepairAction : AnAction("Re-pair", "Clear device token and pair with agent again", null), DumbAware {
    override fun actionPerformed(e: AnActionEvent) {
        val attributes = CredentialAttributes(generateServiceName("Rift", "deviceToken"))
        PasswordSafe.instance.setPassword(attributes, null)
        RiftClient.getInstance().reconnectNow()
    }
}

class RiftMentionActiveAction : AnAction("Add File or Selection to Chat", "Add current file or selection to Rift chat", null), DumbAware {
    override fun actionPerformed(e: AnActionEvent) {
        val project = e.project ?: return
        project.service<RiftProjectService>().mentionActive()
    }
}

class RiftAttachFilesAction : AnAction("Add to Chat", "Add selected files to Rift chat", null), DumbAware {
    override fun actionPerformed(e: AnActionEvent) {
        val project = e.project ?: return
        val files = e.getData(CommonDataKeys.VIRTUAL_FILE_ARRAY) ?: return
        project.service<RiftProjectService>().attachFiles(files.toList())
    }

    override fun update(e: AnActionEvent) {
        val files = e.getData(CommonDataKeys.VIRTUAL_FILE_ARRAY)
        e.presentation.isEnabledAndVisible = e.project != null && !files.isNullOrEmpty()
    }
}

class RiftOpenDesktopAction : AnAction("Open Rift Desktop", "Open Rift desktop application", null), DumbAware {
    override fun actionPerformed(e: AnActionEvent) {
        Desktop.openDesktop(e.project)
    }
}
