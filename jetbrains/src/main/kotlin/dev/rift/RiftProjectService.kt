package dev.rift

import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.intellij.ide.BrowserUtil
import com.intellij.ide.plugins.PluginManagerCore
import com.intellij.notification.NotificationType
import com.intellij.openapi.Disposable
import com.intellij.openapi.application.ApplicationManager
import com.intellij.openapi.application.ReadAction
import com.intellij.openapi.components.Service
import com.intellij.openapi.components.service
import com.intellij.openapi.editor.EditorFactory
import com.intellij.openapi.editor.event.SelectionEvent
import com.intellij.openapi.editor.event.SelectionListener
import com.intellij.openapi.extensions.PluginId
import com.intellij.openapi.fileChooser.FileChooser
import com.intellij.openapi.fileChooser.FileChooserDescriptor
import com.intellij.openapi.fileEditor.FileDocumentManager
import com.intellij.openapi.fileEditor.FileEditorManager
import com.intellij.openapi.fileEditor.FileEditorManagerEvent
import com.intellij.openapi.fileEditor.FileEditorManagerListener
import com.intellij.openapi.fileEditor.OpenFileDescriptor
import com.intellij.openapi.ide.CopyPasteManager
import com.intellij.openapi.project.Project
import com.intellij.openapi.ui.popup.JBPopupFactory
import com.intellij.openapi.vcs.changes.ChangeListManager
import com.intellij.openapi.vcs.changes.actions.diff.ShowDiffAction
import com.intellij.openapi.vfs.LocalFileSystem
import com.intellij.openapi.vfs.VfsUtil
import com.intellij.openapi.vfs.VirtualFile
import com.intellij.testFramework.LightVirtualFile
import com.intellij.openapi.wm.ToolWindowManager
import com.intellij.psi.search.FilenameIndex
import com.intellij.psi.search.GlobalSearchScope
import com.intellij.ui.components.JBList
import com.intellij.util.Alarm
import com.intellij.util.ui.TextTransferable
import java.awt.Component
import java.awt.datatransfer.StringSelection
import dev.rift.nativechat.FilePath
import java.io.File
import java.nio.file.Files
import java.nio.file.Paths
import java.util.ArrayDeque
import java.util.Base64
import javax.swing.DefaultListCellRenderer
import javax.swing.JList

/** Documents the IDE can't show: they open in the system's app. */
private val EXTERNAL_FILES = setOf("pdf", "docx", "xlsx", "pptx", "heic", "mov", "mp4", "webm", "mp3", "wav", "m4a")

@Service(Service.Level.PROJECT)
class RiftProjectService(val project: Project) : Disposable {
    private val client = RiftClient.getInstance()
    var view: ChatView? = null
    var isPageReady = false
    private val pendingPosts = ArrayDeque<String>()
    private val editorAlarm = Alarm(Alarm.ThreadToUse.SWING_THREAD, this)
    var sessionState: String = "idle"
        private set

    private val stateListener: (String) -> Unit = { s ->
        if (s == "connected") {
            allowWorkspace()
        }
        sendInit()
        updateStatusWidget()
    }

    private val eventListener: (JsonObject) -> Unit = { ev ->
        val evProject = ev.get("project")?.asString
        val type = ev.get("type")?.asString
        if (type == "session.state" && evProject == project()) {
            sessionState = ev.getAsJsonObject("data")?.get("state")?.asString ?: "idle"
            updateStatusWidget()
        }
        post(JsonObject().apply {
            addProperty("t", "event")
            add("ev", ev)
        })
    }

    init {
        client.addStateListener(stateListener)
        client.addEventListener(eventListener)

        val bus = project.messageBus.connect(this)
        bus.subscribe(FileEditorManagerListener.FILE_EDITOR_MANAGER, object : FileEditorManagerListener {
            override fun selectionChanged(event: FileEditorManagerEvent) {
                sendEditor()
            }
        })

        EditorFactory.getInstance().eventMulticaster.addSelectionListener(object : SelectionListener {
            override fun selectionChanged(e: SelectionEvent) {
                sendEditorSoon()
            }
        }, this)

        allowWorkspace()
    }

    fun project(): String? = project.basePath

    fun allowWorkspace() {
        val path = project() ?: return
        AppExecutorUtil_execute {
            try {
                AgentLocal.adminRequest("/roots/add", mapOf("path" to path))
            } catch (_: Exception) {}
        }
    }

    private fun AppExecutorUtil_execute(runnable: () -> Unit) {
        ApplicationManager.getApplication().executeOnPooledThread {
            runnable()
        }
    }

    fun rel(file: VirtualFile): String? {
        val basePath = project() ?: return null
        val baseFile = LocalFileSystem.getInstance().findFileByPath(basePath) ?: return null
        if (!VfsUtil.isAncestor(baseFile, file, false)) return null
        val r = VfsUtil.getRelativePath(file, baseFile)
        return r?.replace('\\', '/')
    }

    fun editorContext(): JsonObject? {
        val editor = FileEditorManager.getInstance(project).selectedTextEditor ?: return null
        val vf = FileDocumentManager.getInstance().getFile(editor.document) ?: return null
        val path = rel(vf) ?: return null

        val obj = JsonObject()
        obj.addProperty("path", path)

        val sel = editor.selectionModel
        if (!sel.hasSelection()) {
            return obj
        }

        val startLine = editor.document.getLineNumber(sel.selectionStart) + 1
        val endLineNum = editor.document.getLineNumber(sel.selectionEnd)
        val endLineStartOffset = editor.document.getLineStartOffset(endLineNum)
        val endCol = sel.selectionEnd - endLineStartOffset

        val endLine = if (endCol == 0 && endLineNum > (startLine - 1)) {
            endLineNum
        } else {
            endLineNum + 1
        }

        obj.addProperty("startLine", startLine)
        obj.addProperty("endLine", endLine)
        return obj
    }

    fun sendEditor() {
        val editor = FileEditorManager.getInstance(project).selectedTextEditor
        val tw = ToolWindowManager.getInstance(project).getToolWindow("Rift")
        if (editor == null && tw?.isActive == true) {
            return
        }
        val fileContext = editorContext()
        post(JsonObject().apply {
            addProperty("t", "editor")
            if (fileContext != null) {
                add("file", fileContext)
            } else {
                add("file", null)
            }
        })
    }

    fun sendEditorSoon() {
        editorAlarm.cancelAllRequests()
        editorAlarm.addRequest({ sendEditor() }, 150)
    }

    fun sendInit() {
        val p = project()
        val initObj = JsonObject().apply {
            addProperty("t", "init")
            addProperty("project", p)
            addProperty("projectName", if (p != null) project.name else null)
            addProperty("state", client.state)
            addProperty("error", client.lastError)
            add("hello", client.hello)
        }
        post(initObj)
    }

    fun post(msg: Any) {
        val json = if (msg is String) msg else Gson().toJson(msg)
        synchronized(pendingPosts) {
            if (!isPageReady || view == null) {
                pendingPosts.add(json)
                return
            }
        }
        executePost(json)
    }

    private fun executePost(json: String) {
        view?.deliver(json)
    }

    fun onPageReady() {
        isPageReady = true
        synchronized(pendingPosts) {
            while (pendingPosts.isNotEmpty()) {
                executePost(pendingPosts.removeFirst())
            }
        }
        sendInit()
        sendEditor()
    }

    fun openChat() {
        ApplicationManager.getApplication().invokeLater {
            val tw = ToolWindowManager.getInstance(project).getToolWindow("Rift")
            tw?.show()
        }
    }

    fun mentionActive() {
        openChat()
        val file = editorContext()
        if (file != null) {
            post(JsonObject().apply {
                addProperty("t", "attach")
                val filesArr = JsonArray()
                filesArr.add(file)
                add("files", filesArr)
            })
        }
    }

    fun attachFiles(files: List<VirtualFile>) {
        val list = JsonArray()
        for (f in files) {
            val r = rel(f) ?: continue
            val item = JsonObject().apply {
                addProperty("path", r)
                addProperty("dir", f.isDirectory)
            }
            list.add(item)
        }
        if (list.size() == 0) {
            Desktop.notify(project, "Rift can only attach files inside the open folder.", NotificationType.WARNING)
            return
        }
        openChat()
        post(JsonObject().apply {
            addProperty("t", "attach")
            add("files", list)
        })
    }

    /** Opens a file of the project, or any other on the computer (`/tmp/shot.png`, `~/notes.md`), at [line] (from 1). */
    fun openFile(path: String, line: Int = 0) {
        val basePath = project() ?: return
        val file = File(FilePath.outside(path, basePath) ?: path).let { if (it.isAbsolute) it else File(basePath, path) }
        ApplicationManager.getApplication().executeOnPooledThread {
            // Refreshes: a file Claude has just written may not be known to the IDE yet.
            val vf = LocalFileSystem.getInstance().refreshAndFindFileByIoFile(file)
            ApplicationManager.getApplication().invokeLater {
                if (project.isDisposed) return@invokeLater
                if (vf == null || !vf.isValid) {
                    Desktop.notify(project, "Couldn't open $path. It may have been moved or deleted.", NotificationType.INFORMATION)
                } else if (vf.extension?.lowercase() in EXTERNAL_FILES) {
                    BrowserUtil.browse(file)
                } else {
                    OpenFileDescriptor(project, vf, if (line > 0) line - 1 else 0, 0).navigate(true)
                }
            }
        }
    }

    private fun depth(vf: VirtualFile): Int = (rel(vf) ?: vf.path).count { it == '/' }

    /** The match nearest the project root, or null when the nearest depth is shared by several files. */
    private fun closest(hits: List<VirtualFile>): VirtualFile? {
        val minDepth = hits.minOf { depth(it) }
        return hits.filter { depth(it) == minDepth }.singleOrNull()
    }

    fun openFileRef(ref: String) {
        val regex = Regex("""^(.*?)(?::(\d+)(?:[-:]\d+)?|#L(\d+)(?:-L?\d+)?)?$""")
        val match = regex.find(ref.trim())
        val rawPath = (match?.groupValues?.getOrNull(1)?.ifBlank { null } ?: ref.trim()).removePrefix("./")
        val lineStr = match?.groupValues?.getOrNull(2)?.ifBlank { null } ?: match?.groupValues?.getOrNull(3)?.ifBlank { null }
        val line = lineStr?.toIntOrNull() ?: 0

        val basePath = project() ?: return
        val projectDir = LocalFileSystem.getInstance().findFileByPath(basePath) ?: return

        if (rawPath.contains('/') || rawPath.contains('\\')) {
            openFile(rawPath, line)
        } else {
            ReadAction.run<Throwable> {
                val scope = GlobalSearchScope.projectScope(project)
                val excludeDirs = setOf("node_modules", ".git", "build", "dist", ".dart_tool", "Pods")
                val hits = FilenameIndex.getVirtualFilesByName(rawPath, scope).filter { vf ->
                    var p: VirtualFile? = vf.parent
                    var excluded = false
                    while (p != null) {
                        // Hidden directories (.symlinks, .dart_tool, .gradle, ...) hold copies, not project files.
                        if (p.name in excludeDirs || (p.name.startsWith(".") && p.name.length > 1)) {
                            excluded = true
                            break
                        }
                        p = p.parent
                    }
                    !excluded && VfsUtil.isAncestor(projectDir, vf, false)
                }
                ApplicationManager.getApplication().invokeLater {
                    if (hits.isEmpty()) {
                        Desktop.notify(project, "$rawPath is not in this project.", NotificationType.INFORMATION)
                    } else if (hits.size == 1) {
                        OpenFileDescriptor(project, hits[0], if (line > 0) line - 1 else 0, 0).navigate(true)
                    } else if (closest(hits) != null) {
                        // One match is clearly nearest the project root (e.g. the root pubspec.yaml): open it.
                        OpenFileDescriptor(project, closest(hits)!!, if (line > 0) line - 1 else 0, 0).navigate(true)
                    } else {
                        val list = hits.sortedWith(compareBy({ depth(it) }, { rel(it) ?: it.name }))
                        JBPopupFactory.getInstance()
                            .createPopupChooserBuilder(list)
                            .setTitle("Open which $rawPath?")
                            .setItemChosenCallback { chosen ->
                                OpenFileDescriptor(project, chosen, if (line > 0) line - 1 else 0, 0).navigate(true)
                            }
                            .setRenderer(object : DefaultListCellRenderer() {
                                override fun getListCellRendererComponent(
                                    l: JList<*>?,
                                    value: Any?,
                                    index: Int,
                                    isSelected: Boolean,
                                    cellHasFocus: Boolean
                                ): Component {
                                    val c = super.getListCellRendererComponent(l, value, index, isSelected, cellHasFocus)
                                    if (value is VirtualFile) {
                                        text = rel(value) ?: value.path
                                    }
                                    return c
                                }
                            })
                            .createPopup()
                            .showInFocusCenter()
                    }
                }
            }
        }
    }

    fun openChange(path: String) {
        val basePath = project() ?: return
        val projectDir = LocalFileSystem.getInstance().findFileByPath(basePath) ?: return
        val vf = projectDir.findFileByRelativePath(path.replace('\\', '/')) ?: return

        ApplicationManager.getApplication().invokeLater {
            var diffShown = false
            try {
                if (PluginManagerCore.isPluginInstalled(PluginId.getId("Git4Idea"))) {
                    val changeListManager = ChangeListManager.getInstance(project)
                    val change = changeListManager.getChange(vf)
                    if (change != null) {
                        ShowDiffAction.showDiffForChange(project, listOf(change))
                        diffShown = true
                    }
                }
            } catch (_: Throwable) {
                diffShown = false
            }
            if (!diffShown) {
                OpenFileDescriptor(project, vf).navigate(true)
            }
        }
    }

    fun pickFiles() {
        ApplicationManager.getApplication().invokeLater {
            val basePath = project()
            val baseDir = if (basePath != null) LocalFileSystem.getInstance().findFileByPath(basePath) else null
            val descriptor = FileChooserDescriptor(true, true, true, true, false, true).apply {
                title = "Attach"
            }
            val chosen = FileChooser.chooseFiles(descriptor, project, baseDir)
            if (chosen.isNotEmpty()) {
                attachFiles(chosen.toList())
            }
        }
    }

    fun openAttachment(session: String, ref: String, name: String, kind: String) {
        if (!Regex("^[0-9a-f]{8,64}$").matches(ref)) {
            Desktop.notify(project, "Could not open $name: bad reference", NotificationType.ERROR)
            return
        }
        val params = JsonObject().apply {
            addProperty("id", session)
            addProperty("ref", ref)
        }
        client.call("session.attachment", params).whenComplete { res, ex ->
            if (ex != null) {
                ApplicationManager.getApplication().invokeLater {
                    Desktop.notify(project, "Could not open $name: ${ex.message}", NotificationType.ERROR)
                }
                return@whenComplete
            }
            try {
                val r = res.asJsonObject
                val rName = if (r.has("name") && !r.get("name").isJsonNull) r.get("name").asString else name
                val safeName = File(rName).name.replace(Regex("[\\u0000-\\u001f:\\\\/]"), "_").ifBlank { "attachment" }
                val dir = Paths.get(System.getProperty("java.io.tmpdir"), "rift-attachments", ref)
                Files.createDirectories(dir)
                val file = dir.resolve(safeName)
                val dataBase64 = r.get("data").asString
                val bytes = Base64.getDecoder().decode(dataBase64)
                Files.write(file, bytes)

                ApplicationManager.getApplication().invokeLater {
                    if (kind == "pdf") {
                        BrowserUtil.browse(file.toFile())
                    } else {
                        val vf = LocalFileSystem.getInstance().refreshAndFindFileByPath(file.toString())
                        if (vf != null) {
                            OpenFileDescriptor(project, vf).navigate(true)
                        }
                    }
                }
            } catch (e: Exception) {
                ApplicationManager.getApplication().invokeLater {
                    Desktop.notify(project, "Could not open $name: ${e.message}", NotificationType.ERROR)
                }
            }
        }
    }

    private sealed class SessionPickItem {
        object NewSession : SessionPickItem() {
            override fun toString(): String = "+ New session"
        }
        data class Existing(val session: JsonObject, val label: String, val description: String) : SessionPickItem() {
            override fun toString(): String = "$label ($description)"
        }
    }

    fun pickSession() {
        openChat()
        val p = project()
        if (p == null) {
            Desktop.notify(project, "Open a folder to use Rift.", NotificationType.WARNING)
            return
        }

        client.call("session.list", mapOf("project" to p)).whenComplete { res, ex ->
            if (ex != null) {
                ApplicationManager.getApplication().invokeLater {
                    val msg = if (client.state == "connected") {
                        ex.message ?: "Unknown error"
                    } else {
                        "Rift isn't connected — make sure the Rift desktop app is running and its setup is complete."
                    }
                    Desktop.notify(project, "Rift: couldn't load sessions. $msg", NotificationType.ERROR)
                }
                return@whenComplete
            }

            val list = res.asJsonArray
            val ago = { ms: Long ->
                val m = Math.round((System.currentTimeMillis() - ms) / 60000.0)
                when {
                    m < 1 -> "just now"
                    m < 60 -> "${m}m"
                    m < 1440 -> "${Math.round(m / 60.0)}h"
                    else -> "${Math.round(m / 1440.0)}d"
                }
            }

            val items = mutableListOf<SessionPickItem>()
            items.add(SessionPickItem.NewSession)
            for (elem in list) {
                val s = elem.asJsonObject
                val origin = s.get("origin")?.asString ?: "desk"
                val title = s.get("title")?.asString ?: "Untitled"
                val state = s.get("state")?.asString ?: "idle"
                val updatedAt = s.get("updatedAt")?.asLong ?: System.currentTimeMillis()

                val originPrefix = if (origin == "desk") "[Desktop]" else "[Mobile]"
                val label = "$originPrefix $title"
                val isBusy = state == "running" || state == "waiting"
                val desc = "${ago(updatedAt)}${if (isBusy) " · running" else ""}"
                items.add(SessionPickItem.Existing(s, label, desc))
            }

            ApplicationManager.getApplication().invokeLater {
                JBPopupFactory.getInstance()
                    .createPopupChooserBuilder(items)
                    .setTitle("Claude Code sessions in this folder (shared with your phone)")
                    .setItemChosenCallback { chosen ->
                        when (chosen) {
                            is SessionPickItem.NewSession -> {
                                post(JsonObject().apply {
                                    addProperty("t", "action")
                                    addProperty("name", "newSession")
                                })
                            }
                            is SessionPickItem.Existing -> {
                                post(JsonObject().apply {
                                    addProperty("t", "action")
                                    addProperty("name", "openSession")
                                    add("session", chosen.session)
                                })
                            }
                        }
                    }
                    .setRenderer(object : DefaultListCellRenderer() {
                        override fun getListCellRendererComponent(
                            l: JList<*>?,
                            value: Any?,
                            index: Int,
                            isSelected: Boolean,
                            cellHasFocus: Boolean
                        ): Component {
                            val c = super.getListCellRendererComponent(l, value, index, isSelected, cellHasFocus)
                            when (value) {
                                is SessionPickItem.NewSession -> text = "+ New session"
                                is SessionPickItem.Existing -> text = "${value.label} — ${value.description}"
                            }
                            return c
                        }
                    })
                    .createPopup()
                    .showInFocusCenter()
            }
        }
    }

    fun onMessage(jsonString: String) {
        val m = try {
            Gson().fromJson(jsonString, JsonObject::class.java)
        } catch (_: Exception) {
            return
        }
        val t = m.get("t")?.asString ?: return
        when (t) {
            "ready" -> {
                onPageReady()
            }
            "rpc" -> {
                val id = m.get("id").asLong
                val method = m.get("method").asString
                val params = m.get("params") ?: JsonObject()
                val timeout = if (method == "session.send") 30_000L else 120_000L
                client.call(method, params, timeout).whenComplete { result, error ->
                    if (error != null) {
                        val realError = if (error is java.util.concurrent.CompletionException) error.cause ?: error else error
                        val errObj = JsonObject()
                        if (realError is RpcError) {
                            errObj.addProperty("code", realError.code)
                            errObj.addProperty("message", realError.message)
                            if (realError.data != null) errObj.add("data", realError.data)
                        } else {
                            errObj.addProperty("code", "ERROR")
                            errObj.addProperty("message", realError.message ?: "Unknown error")
                        }
                        post(JsonObject().apply {
                            addProperty("t", "rpcResult")
                            addProperty("id", id)
                            add("error", errObj)
                        })
                    } else {
                        post(JsonObject().apply {
                            addProperty("t", "rpcResult")
                            addProperty("id", id)
                            add("result", result)
                        })
                    }
                }
            }
            "copy" -> {
                val text = m.get("text")?.asString ?: ""
                val html = m.get("html")?.asString
                CopyPasteManager.getInstance().setContents(if (html == null) StringSelection(text) else TextTransferable(html, text))
            }
            "command" -> {
                val cmdId = m.get("id")?.asString ?: ""
                when (cmdId) {
                    "rift.setup.installClaude" -> Desktop.installClaude(project)
                    "rift.setup.claudeLogin" -> Desktop.claudeLogin(project)
                    "rift.openDesktop" -> Desktop.openDesktop(project)
                    "rift.reconnect" -> client.reconnectNow()
                }
            }
            "openPlan" -> {
                // The plan in an editor tab (rendered by the Markdown plugin when it's installed).
                val markdown = m.get("markdown")?.asString ?: return
                ApplicationManager.getApplication().invokeLater {
                    if (project.isDisposed) return@invokeLater
                    val name = if (m.get("title")?.asString == "Email") "Email.md" else "Plan.md"
                val file = LightVirtualFile(name, markdown)
                    FileEditorManager.getInstance(project).openFile(file, true)
                }
            }
            "openFile" -> {
                val path = m.get("path")?.asString ?: ""
                openFile(path)
            }
            "openFileRef" -> {
                val ref = m.get("ref")?.asString ?: ""
                openFileRef(ref)
            }
            "openChange" -> {
                val path = m.get("path")?.asString ?: ""
                openChange(path)
            }
            "pickFiles" -> {
                pickFiles()
            }
            "openAttachment" -> {
                val session = m.get("session")?.asString ?: ""
                val ref = m.get("ref")?.asString ?: ""
                val name = m.get("name")?.asString ?: ""
                val kind = m.get("kind")?.asString ?: ""
                openAttachment(session, ref, name, kind)
            }
            "notify" -> {
                val level = m.get("level")?.asString ?: "info"
                val text = m.get("text")?.asString ?: ""
                Desktop.notify(project, text, if (level == "error") NotificationType.ERROR else NotificationType.INFORMATION)
            }
            "fileIcons" -> {
                val names = m.get("names")?.takeIf { it.isJsonArray }?.asJsonArray ?: return
                ApplicationManager.getApplication().executeOnPooledThread { post(FileIcons.resolve(names)) }
            }
            "openExternal" -> {
                val url = m.get("url")?.asString ?: ""
                if (url.startsWith("http://") || url.startsWith("https://") || url.startsWith("mailto:")) {
                    BrowserUtil.browse(url)
                }
            }
        }
    }

    private fun updateStatusWidget() {
        ApplicationManager.getApplication().invokeLater {
            if (project.isDisposed) return@invokeLater
            StatusWidgetFactory.update(project)
        }
    }

    override fun dispose() {
        client.removeStateListener(stateListener)
        client.removeEventListener(eventListener)
        isPageReady = false
        view = null
        editorAlarm.cancelAllRequests()
    }
}
