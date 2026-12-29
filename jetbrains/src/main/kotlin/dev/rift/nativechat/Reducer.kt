package dev.rift.nativechat

import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.launch
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import javax.imageio.IIOImage
import javax.imageio.ImageIO
import javax.imageio.ImageWriteParam
import kotlin.math.roundToInt

class Reducer(
    val state: ChatState,
    val rpc: Rpc,
    val scope: CoroutineScope,
    var onScrollToBottom: ((force: Boolean) -> Unit)? = null,
    var onRestoreInput: ((text: String) -> Unit)? = null
) {
    private val sentImageCache = ConcurrentHashMap<String, String>()

    fun onHostMessage(m: JsonObject) {
        val t = m.get("t")?.asString ?: return
        when (t) {
            "rpcResult" -> rpc.handleRpcResult(m)
            "init" -> handleInit(m)
            "event" -> handleEvent(m.getAsJsonObject("ev") ?: JsonObject())
            "editor" -> handleEditor(m)
            "attach" -> handleAttach(m)
            "action" -> handleAction(m)
        }
    }

    private fun handleInit(m: JsonObject) {
        val newProject = m.get("project")?.let { if (it.isJsonPrimitive) it.asString else null }
        val projectChanged = newProject != state.project
        val newState = m.get("state")?.asString ?: "connecting"
        val reconnected = newState == "connected" && state.conn != "connected"

        state.project = newProject
        state.projectName = m.get("projectName")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
        state.conn = newState
        state.connError = m.get("error")?.let { if (it.isJsonPrimitive) it.asString else null }

        val hello = m.getAsJsonObject("hello")
        if (hello != null) {
            val q = hello.getAsJsonObject("quota")
            if (q != null) state.quota = parseQuota(q)
            if (hello.has("claude")) state.claude = hello.get("claude")?.let { if (it.isJsonPrimitive) it.asString else null }
            val sets = hello.getAsJsonObject("settings")
            if (state.notificationsOn == null && sets?.has("notifications") == true) {
                state.notificationsOn = sets.get("notifications").asBoolean
            }
        }

        if (state.conn == "connected" && (Text.claudeProblem(state.claude) != null || state.claude == "unknown")) {
            checkClaude()
        }

        if (state.conn == "connected" && (projectChanged || reconnected || state.sessionId == null)) {
            openProject()
        }

        if (reconnected) {
            state.models = emptyList()
            loadUsage()
            scope.launch {
                try {
                    val st = rpc.rpc("settings.get").asJsonObject
                    if (st.has("notifications")) state.notificationsOn = st.get("notifications").asBoolean
                } catch (_: Exception) {}
            }
        }
    }

    private fun handleEvent(ev: JsonObject) {
        val type = ev.get("type")?.asString ?: return
        val d = ev.getAsJsonObject("data") ?: JsonObject()

        if (type == "quota.state") {
            state.quota = parseQuota(d)
            return
        }
        if (type == "settings.changed") {
            if (d.has("notifications")) state.notificationsOn = d.get("notifications").asBoolean
            return
        }
        if (type == "usage.updated") {
            acceptUsage(d)
            return
        }
        if (type == "session.focus" && ev.get("project")?.asString == state.project) {
            val sessId = d.get("sessionId")?.asString
            if (sessId != null && sessId != state.sessionId) {
                if (!state.isBusy()) {
                    openSession(d)
                } else {
                    state.followHint = FollowHint(sessId)
                }
            }
            return
        }

        val evSessionId = ev.get("sessionId")?.asString
        if (evSessionId != null && evSessionId == state.sessionId) {
            apply(ev)
        }
    }

    private fun handleEditor(m: JsonObject) {
        val fObj = m.getAsJsonObject("file")
        state.editorFile = if (fObj != null) parseAttachment(fObj) else null
        if (state.editorFile?.path != state.editorDismissed) {
            state.editorDismissed = null
        }
    }

    private fun handleAttach(m: JsonObject) {
        val filesArr = m.getAsJsonArray("files") ?: return
        addFiles(parseAttachments(filesArr))
    }

    private fun handleAction(m: JsonObject) {
        val name = m.get("name")?.asString ?: return
        if (name == "newSession") newSession()
        if (name == "openSession") {
            val sess = m.getAsJsonObject("session") ?: JsonObject()
            openSession(sess)
        }
    }

    fun apply(ev: JsonObject) {
        val type = ev.get("type")?.asString ?: return
        val d = ev.getAsJsonObject("data") ?: JsonObject()

        when (type) {
            "session.state" -> {
                val st = d.get("state")?.asString ?: "idle"
                val wasBusy = state.isBusy()
                state.sessionState = st
                if (!state.isBusy()) state.busySince = null
                else if (!wasBusy) state.busySince = System.currentTimeMillis()
                if (st == "idle" && state.streaming != null) {
                    state.streaming?.streaming = false
                    state.streaming = null
                }
            }
            "session.init" -> {
                val sc = d.getAsJsonArray("slashCommands")
                state.slash = sc?.map { it.asString } ?: emptyList()
            }
            "session.settings" -> {
                state.settings = parseSettings(d)
            }
            "user.message" -> {
                add(Item(kind = "user", text = d.get("text")?.asString ?: "", data = d))
                onScrollToBottom?.invoke(true)
            }
            "assistant.delta" -> {
                if (state.streaming == null) {
                    val streamItem = Item(kind = "assistant", text = "", data = JsonObject(), initialStreaming = true)
                    state.streaming = streamItem
                    state.items.add(streamItem)
                }
                state.streaming?.let {
                    it.text += (d.get("text")?.asString ?: "")
                }
            }
            "assistant.message" -> {
                if (d.get("subagent")?.asBoolean == true) return
                if (state.streaming != null) {
                    state.streaming?.text = d.get("text")?.asString ?: ""
                    state.streaming?.streaming = false
                    state.streaming = null
                } else {
                    add(Item(kind = "assistant", text = d.get("text")?.asString ?: "", data = JsonObject()))
                }
            }
            "tool.start" -> {
                if (d.get("subagent")?.asBoolean == true) {
                    // A subagent's step: kept under its Task/Agent row (dropped if that row isn't here).
                    val parent = d.get("parentId")?.asString?.let { state.byId[it] } ?: return
                    val cid = d.get("id")?.asString ?: return
                    if (state.childById.containsKey(cid)) return
                    val child = Item(
                        kind = "tool",
                        id = cid,
                        text = d.get("name")?.asString ?: "tool",
                        data = d.getAsJsonObject("input") ?: JsonObject(),
                        initialPatch = d.getAsJsonObject("patch")?.let { parsePatch(it) }
                    )
                    state.childById[cid] = child
                    d.get("model")?.takeIf { it.isJsonPrimitive }?.asString?.let { parent.data.addProperty("_runModel", it) }
                    parent.children.add(child)
                    return
                }
                state.streaming = null
                add(
                    Item(
                        kind = "tool",
                        id = d.get("id")?.asString,
                        text = d.get("name")?.asString ?: "tool",
                        data = d.getAsJsonObject("input") ?: JsonObject(),
                        initialPatch = d.getAsJsonObject("patch")?.let { parsePatch(it) }
                    )
                )
            }
            "tool.result" -> {
                val id = d.get("id")?.asString
                val it = if (id != null) state.byId[id] ?: state.childById[id] else null
                if (it != null) {
                    it.endedAt = System.currentTimeMillis()
                    it.output = d.get("output")?.asString
                    it.isError = d.get("isError")?.asBoolean ?: false
                    it.shots = parseSent(d.getAsJsonArray("attachments"))
                    it.done = true
                    if (d.has("patch")) it.patch = d.getAsJsonObject("patch")?.let { parsePatch(it) }
                }
            }
            "tool.files" -> {
                val id = d.get("id")?.asString
                val it = if (id != null) state.byId[id] ?: state.childById[id] else null
                if (it != null) {
                    it.files = parsePatches(d.getAsJsonArray("files"))
                    it.moreFiles = d.get("more")?.asInt ?: 0
                }
            }
            "permission.request" -> {
                add(
                    Item(
                        kind = "permission",
                        id = d.get("id")?.asString,
                        text = d.get("toolName")?.asString ?: "",
                        data = d
                    )
                )
            }
            "question.request" -> {
                add(
                    Item(
                        kind = "question",
                        id = d.get("id")?.asString,
                        text = "",
                        data = d
                    )
                )
            }
            "permission.resolved" -> {
                val id = d.get("id")?.asString
                val it = if (id != null) state.byId[id] else null
                if (it != null && it.resolution == null) {
                    it.resolution = d.get("behavior")?.asString
                }
            }
            "turn.result" -> {
                state.streaming = null
                add(Item(kind = "result", text = "", data = d))
            }
            "turn.changes" -> {
                val f = d.getAsJsonArray("files")
                if (f != null && f.size() > 0) {
                    add(Item(kind = "changes", text = "", data = d))
                }
            }
            "session.error" -> {
                add(Item(kind = "error", text = d.get("message")?.asString ?: "Error", data = JsonObject()))
            }
        }
        onScrollToBottom?.invoke(false)
    }

    fun add(it: Item) {
        if (it.id != null) {
            if (state.byId.containsKey(it.id)) return
            state.byId[it.id] = it
        }
        state.items.add(it)
    }

    fun resetChat() {
        state.items.clear()
        state.byId.clear()
        state.childById.clear()
        state.streaming = null
    }

    // Only one session load may run at a time. Overlapping loads (e.g. two init messages before the
    // session id is set) would each append the transcript and show every message twice.
    private var loadJob: Job? = null

    fun loadSession(summary: JsonObject) {
        loadJob?.cancel()
        resetChat()
        state.sessionId = summary.get("id")?.asString
        state.title = summary.get("title")?.asString ?: ""
        state.sessionState = summary.get("state")?.asString ?: "idle"
        state.busySince = null
        val sets = summary.getAsJsonObject("settings")
        if (sets != null) state.settings = parseSettings(sets)
        state.followHint = null
        state.loading = true

        loadJob = scope.launch {
            val me = currentCoroutineContext()[Job]
            try {
                val sessId = summary.get("id")?.asString ?: return@launch
                val tRes = rpc.rpc("session.transcript", JsonObject().apply { addProperty("id", sessId) })
                val tArr = if (tRes.isJsonArray) tRes.asJsonArray else JsonArray()
                if (tArr.size() > 0) {
                    for (elem in tArr) {
                        val m = elem.asJsonObject
                        val kind = m.get("kind")?.asString ?: "user"
                        if (kind == "tool") {
                            add(
                                Item(
                                    kind = "tool",
                                    id = m.get("id")?.asString,
                                    text = m.get("name")?.asString ?: "tool",
                                    data = m.getAsJsonObject("input") ?: JsonObject(),
                                    initialOutput = m.get("output")?.asString,
                                    initialIsError = m.get("isError")?.asBoolean ?: false,
                                    initialDone = true,
                                    initialPatch = m.getAsJsonObject("patch")?.let { parsePatch(it) },
                                    initialFiles = parsePatches(m.getAsJsonArray("changed")),
                                    initialMoreFiles = m.get("more")?.asInt ?: 0,
                                    initialShots = parseSent(m.getAsJsonArray("attachments"))
                                )
                            )
                        } else {
                            add(Item(kind = kind, text = m.get("text")?.asString ?: "", data = m))
                        }
                    }
                } else {
                    val hRes = rpc.rpc("session.history", JsonObject().apply { addProperty("id", sessId); addProperty("limit", 300) })
                    val hArr = if (hRes.isJsonArray) hRes.asJsonArray else JsonArray()
                    for (elem in hArr) {
                        apply(elem.asJsonObject)
                    }
                }
                val pendingArr = summary.getAsJsonArray("pending")
                if (pendingArr != null) {
                    for (p in pendingArr) {
                        val pObj = p.asJsonObject
                        apply(JsonObject().apply {
                            addProperty("type", pObj.get("type")?.asString)
                            add("data", pObj)
                        })
                    }
                }
            } catch (e: Exception) {
                rpc.postNotify("Rift: ${Text.friendly(null, e.message)}")
            } finally {
                // A cancelled load must not clear the loading state of the load that replaced it.
                if (loadJob == me) {
                    state.loading = false
                    onScrollToBottom?.invoke(true)
                }
            }
        }
    }

    fun openProject() {
        val proj = state.project ?: return
        if (state.conn != "connected") return
        scope.launch {
            try {
                rpc.rpc("projects.open", JsonObject().apply { addProperty("path", proj) })
                val s = rpc.rpc("session.resumeLast", JsonObject().apply { addProperty("project", proj) }).asJsonObject
                loadSession(s)
            } catch (e: Exception) {
                resetChat()
                val code = if (e is RpcException) e.code else null
                val msg = if (code == "FORBIDDEN") {
                    "Rift isn't allowed to open this folder. Add it (or a parent folder) to the allowed folders in the Rift desktop app, or to \"allowedRoots\" in ~/.rift/config.json."
                } else {
                    Text.friendly(code, e.message)
                }
                add(Item(kind = "error", text = msg, data = JsonObject()))
            }
        }
    }

    fun openSession(s: JsonObject) {
        scope.launch {
            try {
                val id = s.get("id")?.asString ?: return@launch
                val summary = if (id.startsWith("desk:")) {
                    rpc.rpc(
                        "session.start",
                        JsonObject().apply {
                            addProperty("project", state.project)
                            addProperty("resumeSdkId", s.get("sdkSessionId")?.asString)
                        }
                    ).asJsonObject
                } else {
                    rpc.rpc("session.open", JsonObject().apply { addProperty("id", id) }).asJsonObject
                }
                if (s.has("title") && !summary.has("title")) {
                    summary.addProperty("title", s.get("title").asString)
                }
                loadSession(summary)
            } catch (e: Exception) {
                val code = if (e is RpcException) e.code else null
                rpc.postNotify(Text.friendly(code, e.message))
            }
        }
    }

    fun newSession() {
        val proj = state.project ?: return
        scope.launch {
            try {
                val s = rpc.rpc("session.start", JsonObject().apply { addProperty("project", proj) }).asJsonObject
                loadSession(s)
            } catch (e: Exception) {
                val code = if (e is RpcException) e.code else null
                rpc.postNotify(Text.friendly(code, e.message))
            }
        }
    }

    fun interrupt() {
        val sessId = state.sessionId ?: return
        scope.launch {
            try {
                rpc.rpc("session.interrupt", JsonObject().apply { addProperty("id", sessId) })
            } catch (e: Exception) {
                val code = if (e is RpcException) e.code else null
                rpc.postNotify(Text.friendly(code, e.message))
            }
        }
    }

    fun configure(p: JsonObject) {
        val sessId = state.sessionId ?: return
        scope.launch {
            try {
                val params = JsonObject().apply {
                    addProperty("id", sessId)
                    p.entrySet().forEach { (k, v) -> add(k, v) }
                }
                val res = rpc.rpc("session.configure", params).asJsonObject
                state.settings = parseSettings(res)
            } catch (e: Exception) {
                val code = if (e is RpcException) e.code else null
                rpc.postNotify(Text.friendly(code, e.message))
            }
        }
    }

    fun checkClaude(clicked: Boolean = false) {
        if (state.conn != "connected") return
        scope.launch {
            try {
                val st = rpc.rpc("status.get").asJsonObject
                if (st.has("claude")) {
                    state.claude = st.get("claude").asString
                }
            } catch (_: Exception) {}

            val problem = Text.claudeProblem(state.claude)
            if (clicked && problem != null) {
                rpc.postNotify(
                    if (problem == "missing") "Claude Code is still not found on this computer."
                    else "Claude Code is still not signed in.",
                    level = "info"
                )
            }
        }
    }

    fun ensureModels() {
        val sessId = state.sessionId ?: return
        if (state.models.isNotEmpty() || state.conn != "connected") return
        scope.launch {
            try {
                val res = rpc.rpc("session.models", JsonObject().apply { addProperty("id", sessId) })
                val arr = if (res.isJsonArray) res.asJsonArray else JsonArray()
                state.models = arr.map { parseModelInfo(it.asJsonObject) }
            } catch (_: Exception) {}
        }
    }

    fun loadUsage(force: Boolean = false) {
        scope.launch {
            try {
                val res = rpc.rpc("usage.get", JsonObject().apply { addProperty("force", force) }).asJsonObject
                acceptUsage(res)
            } catch (_: Exception) {}
        }
    }

    fun acceptUsage(u: JsonObject) {
        val fetchedAt = u.get("fetchedAt")?.asLong ?: 0L
        if (state.usage != null && fetchedAt < (state.usage?.fetchedAt ?: 0L)) return
        val available = u.get("available")?.asBoolean ?: false
        val stale = u.get("stale")?.asBoolean ?: false
        val windowsArr = u.getAsJsonArray("windows") ?: JsonArray()
        val windows = windowsArr.map { parseUsageWindow(it.asJsonObject) }
        state.usage = UsageData(available, windows, fetchedAt, stale)
    }

    fun addFiles(files: List<Attachment>) {
        for (f in files) {
            if (!state.files.any { sameFile(it, f) } && state.files.size < 10) {
                state.files.add(f)
            }
        }
    }

    fun outgoingFiles(): List<Attachment> {
        val out = state.files.toMutableList()
        val ed = state.editorFile
        if (state.includeEditor && ed != null && ed.path != state.editorDismissed && !out.any { sameFile(it, ed) }) {
            out.add(0, ed)
        }
        return out.map { Attachment(path = it.path, startLine = it.startLine, endLine = it.endLine) }
    }

    fun sameFile(a: Attachment, b: Attachment): Boolean =
        a.path == b.path && a.startLine == b.startLine && a.endLine == b.endLine

    fun encodeImage(image: BufferedImage): PastedImage {
        val maxEdge = 2000
        val maxB64 = 3_500_000
        val w = image.width
        val h = image.height
        val scale = minOf(1.0, maxEdge.toDouble() / maxOf(w, h))

        val targetW = (w * scale).roundToInt().coerceAtLeast(1)
        val targetH = (h * scale).roundToInt().coerceAtLeast(1)
        val scaled = if (scale < 1.0) {
            val resized = BufferedImage(targetW, targetH, BufferedImage.TYPE_INT_ARGB)
            val g = resized.createGraphics()
            g.drawImage(image.getScaledInstance(targetW, targetH, java.awt.Image.SCALE_SMOOTH), 0, 0, null)
            g.dispose()
            resized
        } else {
            image
        }

        val pngBaos = ByteArrayOutputStream()
        ImageIO.write(scaled, "png", pngBaos)
        var bytes = pngBaos.toByteArray()
        var b64 = Base64.getEncoder().encodeToString(bytes)
        var mediaType = "image/png"

        if (b64.length > maxB64) {
            val jpegBaos = ByteArrayOutputStream()
            val writers = ImageIO.getImageWritersByFormatName("jpeg")
            if (writers.hasNext()) {
                val writer = writers.next()
                val param = writer.defaultWriteParam
                param.compressionMode = ImageWriteParam.MODE_EXPLICIT
                param.compressionQuality = 0.85f
                val ios = ImageIO.createImageOutputStream(jpegBaos)
                writer.output = ios
                val rgbImg = BufferedImage(targetW, targetH, BufferedImage.TYPE_INT_RGB)
                val g = rgbImg.createGraphics()
                g.color = java.awt.Color.WHITE
                g.fillRect(0, 0, targetW, targetH)
                g.drawImage(scaled, 0, 0, null)
                g.dispose()
                writer.write(null, IIOImage(rgbImg, null, null), param)
                writer.dispose()
                ios.close()
                bytes = jpegBaos.toByteArray()
                b64 = Base64.getEncoder().encodeToString(bytes)
                mediaType = "image/jpeg"
            }
        }

        if (b64.length > maxB64) {
            throw IllegalStateException("Image is too large to send")
        }
        return PastedImage(mediaType, b64, "data:$mediaType;base64,$b64")
    }

    fun addImages(images: List<BufferedImage>) {
        for (img in images) {
            if (state.images.size >= 8) {
                rpc.postNotify("Up to 8 images per message")
                return
            }
            try {
                state.images.add(encodeImage(img))
            } catch (e: Exception) {
                rpc.postNotify(Text.friendly(null, e.message))
            }
        }
    }

    suspend fun sentImageUrl(a: SentAttachment): String {
        val key = "${state.sessionId}:${a.ref}"
        sentImageCache[key]?.let { return it }
        val res = rpc.rpc(
            "session.attachment",
            JsonObject().apply {
                addProperty("id", state.sessionId)
                addProperty("ref", a.ref)
            }
        ).asJsonObject
        val mediaType = res.get("mediaType")?.asString ?: "image/png"
        val data = res.get("data")?.asString ?: ""
        val url = "data:$mediaType;base64,$data"
        sentImageCache[key] = url
        if (sentImageCache.size > 40) {
            sentImageCache.keys.firstOrNull()?.let { sentImageCache.remove(it) }
        }
        return url
    }

    /** An image file named in a reply, from the agent. */
    suspend fun fileBytes(path: String): ByteArray {
        val outside = FilePath.outside(path, state.project ?: "")
        val res = rpc.rpc(
            if (outside != null) "host.raw" else "fs.raw",
            JsonObject().apply {
                if (outside == null) addProperty("project", state.project)
                addProperty("path", outside ?: path)
            }
        ).asJsonObject
        return Base64.getDecoder().decode(res.get("data").asString)
    }

    fun mentionAt(text: String, cursor: Int): Pair<Int, String>? {
        val upto = text.substring(0, minOf(cursor, text.length))
        val m = Regex("(^|\\s)@([^\\s@]*)$").find(upto) ?: return null
        val start = m.range.first + m.groupValues[1].length
        return Pair(start, m.groupValues[2])
    }

    fun updateMention(text: String, cursor: Int) {
        val at = mentionAt(text, cursor)
        if (at == null || state.project == null) {
            if (state.menu == MenuKind.MENTION) state.menu = MenuKind.NONE
            return
        }
        val gen = ++state.mentionGen
        scope.launch {
            try {
                val res = rpc.rpc(
                    "fs.search",
                    JsonObject().apply {
                        addProperty("project", state.project)
                        addProperty("query", at.second)
                        addProperty("limit", 12)
                    }
                )
                if (gen != state.mentionGen) return@launch
                val arr = if (res.isJsonArray) res.asJsonArray else JsonArray()
                state.mentionItems = parseAttachments(arr)
                state.mentionIndex = 0
                state.menu = MenuKind.MENTION
            } catch (_: Exception) {}
        }
    }

    fun pickMention(a: Attachment, text: String, cursor: Int): Pair<String, Int> {
        val at = mentionAt(text, cursor)
        val newText = if (at != null) {
            val end = minOf(cursor, text.length)
            text.substring(0, at.first) + text.substring(end)
        } else {
            text
        }
        val newCursor = at?.first ?: cursor
        state.menu = MenuKind.NONE
        addFiles(listOf(a))
        return Pair(newText, newCursor)
    }

    fun updateSlash(text: String) {
        if (!text.startsWith('/') || text.contains(Regex("\\s")) || state.sessionId == null) {
            if (state.menu == MenuKind.SLASH) state.menu = MenuKind.NONE
            return
        }
        val sessId = state.sessionId ?: return
        scope.launch {
            if (state.commandsForSession != sessId || state.commandsAll.isEmpty()) {
                try {
                    val res = rpc.rpc("session.commands", JsonObject().apply { addProperty("id", sessId) })
                    val arr = if (res.isJsonArray) res.asJsonArray else JsonArray()
                    state.commandsAll = arr.map { parseCommand(it.asJsonObject) }
                    state.commandsForSession = sessId
                } catch (_: Exception) {
                    state.commandsAll = state.slash.map { Command(it, "", "") }
                }
            }
            val q = text.substring(1).lowercase()
            val starts = state.commandsAll.filter {
                it.name.lowercase().startsWith(q) || it.name.lowercase().substringAfterLast(':').startsWith(q)
            }
            val contains = state.commandsAll.filter {
                !starts.contains(it) && it.name.lowercase().contains(q)
            }
            state.commandItems = (starts + contains).take(60)
            state.commandIndex = 0
            state.menu = MenuKind.SLASH
        }
    }

    fun pickSlash(c: Command): String {
        state.menu = MenuKind.NONE
        return "/${c.name} "
    }

    fun permissionRespond(itemId: String?, decision: String, message: String? = null) {
        scope.launch {
            try {
                rpc.rpc(
                    "permission.respond",
                    JsonObject().apply {
                        addProperty("sessionId", state.sessionId)
                        addProperty("id", itemId)
                        addProperty("decision", decision)
                        if (message != null) addProperty("message", message)
                    }
                )
                val it = if (itemId != null) state.byId[itemId] else null
                it?.resolution = if (decision == "deny") "deny" else "allow"
            } catch (e: Exception) {
                val code = if (e is RpcException) e.code else null
                rpc.postNotify(Text.friendly(code, e.message))
            }
        }
    }

    fun questionAnswer(itemId: String?, answers: Map<String, String>) {
        scope.launch {
            try {
                val ansObj = JsonObject()
                answers.forEach { (k, v) -> ansObj.addProperty(k, v) }
                rpc.rpc(
                    "question.answer",
                    JsonObject().apply {
                        addProperty("sessionId", state.sessionId)
                        addProperty("id", itemId)
                        add("answers", ansObj)
                    }
                )
                val it = if (itemId != null) state.byId[itemId] else null
                it?.resolution = "allow"
                // store answers in it.data
                it?.data?.add("answers", ansObj)
            } catch (e: Exception) {
                val code = if (e is RpcException) e.code else null
                rpc.postNotify(Text.friendly(code, e.message))
            }
        }
    }

    fun send(text: String) {
        val trimmed = text.trim()
        if ((trimmed.isEmpty() && state.images.isEmpty()) || state.sessionId == null) return
        val files = outgoingFiles()
        val keptFiles = state.files.toList()
        val keptImages = state.images.toList()
        val imagesToSend = state.images.map { mapOf("mediaType" to it.mediaType, "data" to it.data) }

        state.files.clear()
        state.images.clear()
        state.menu = MenuKind.NONE
        onScrollToBottom?.invoke(true)

        scope.launch {
            try {
                val params = JsonObject().apply {
                    addProperty("id", state.sessionId)
                    addProperty("text", trimmed)
                    if (imagesToSend.isNotEmpty()) {
                        val arr = JsonArray()
                        imagesToSend.forEach { img ->
                            arr.add(JsonObject().apply {
                                addProperty("mediaType", img["mediaType"])
                                addProperty("data", img["data"])
                            })
                        }
                        add("images", arr)
                    }
                    if (files.isNotEmpty()) {
                        val arr = JsonArray()
                        files.forEach { f ->
                            arr.add(JsonObject().apply {
                                addProperty("path", f.path)
                                if (f.startLine != null) addProperty("startLine", f.startLine)
                                if (f.endLine != null) addProperty("endLine", f.endLine)
                            })
                        }
                        add("files", arr)
                    }
                }
                rpc.rpc("session.send", params)
            } catch (e: Exception) {
                state.files.addAll(keptFiles)
                state.images.addAll(keptImages)
                onRestoreInput?.invoke(trimmed)
                val code = if (e is RpcException) e.code else null
                if (code == "NO_CLAUDE") {
                    state.claude = "missing"
                    checkClaude()
                } else {
                    rpc.postNotify(Text.friendly(code, e.message))
                }
            }
        }
    }

    private fun parseQuota(q: JsonObject): QuotaState =
        QuotaState(
            status = q.get("status")?.asString ?: "ok",
            limitType = q.get("limitType")?.asString,
            resetsAt = q.get("resetsAt")?.asLong,
            reason = q.get("reason")?.asString,
            utilization = q.get("utilization")?.asDouble
        )

    private fun parseSettings(s: JsonObject): Settings =
        Settings(
            model = s.get("model")?.asString,
            activeModel = s.get("activeModel")?.asString,
            effort = s.get("effort")?.asString,
            permissionMode = s.get("permissionMode")?.asString ?: "auto"
        )

    private fun parseModelInfo(m: JsonObject): ModelInfo {
        val efforts = m.getAsJsonArray("supportedEffortLevels")?.map { it.asString } ?: emptyList()
        return ModelInfo(
            value = m.get("value")?.asString ?: "",
            resolvedModel = m.get("resolvedModel")?.asString,
            displayName = m.get("displayName")?.asString ?: "",
            description = m.get("description")?.asString ?: "",
            supportedEffortLevels = efforts
        )
    }

    private fun parseCommand(c: JsonObject): Command =
        Command(
            name = c.get("name")?.asString ?: "",
            description = c.get("description")?.asString ?: "",
            argumentHint = c.get("argumentHint")?.asString ?: ""
        )

    private fun parseUsageWindow(w: JsonObject): UsageWindow =
        UsageWindow(
            key = w.get("key")?.asString ?: "",
            label = w.get("label")?.asString ?: "",
            usedPercent = w.get("usedPercent")?.asDouble ?: 0.0,
            resetsAt = w.get("resetsAt")?.asLong
        )

    /** Attachment refs of a tool result; the bytes come from `session.attachment`. */
    private fun parseSent(arr: JsonArray?): List<SentAttachment> =
        arr?.mapNotNull { e ->
            val a = e.takeIf { it.isJsonObject }?.asJsonObject ?: return@mapNotNull null
            SentAttachment(
                ref = a.get("ref")?.asString ?: return@mapNotNull null,
                kind = a.get("kind")?.asString ?: "image",
                name = a.get("name")?.asString ?: "Image",
                mediaType = a.get("mediaType")?.asString ?: "",
                size = a.get("size")?.asLong ?: 0L
            )
        } ?: emptyList()

    private fun parseAttachment(a: JsonObject): Attachment =
        Attachment(
            path = a.get("path")?.asString ?: "",
            dir = a.get("dir")?.asBoolean ?: false,
            startLine = a.get("startLine")?.asInt,
            endLine = a.get("endLine")?.asInt
        )

    private fun parseAttachments(arr: JsonArray): List<Attachment> =
        arr.mapNotNull { if (it.isJsonObject) parseAttachment(it.asJsonObject) else null }

    private fun parsePatch(p: JsonObject): Patch {
        val hunksArr = p.getAsJsonArray("hunks") ?: JsonArray()
        val hunks = hunksArr.map { hElem ->
            val hObj = hElem.asJsonObject
            val linesArr = hObj.getAsJsonArray("lines") ?: JsonArray()
            Hunk(
                oldStart = hObj.get("oldStart")?.asInt ?: 0,
                newStart = hObj.get("newStart")?.asInt ?: 0,
                lines = linesArr.map { it.asString }
            )
        }
        return Patch(
            path = p.get("path")?.asString ?: "",
            added = p.get("added")?.asInt ?: 0,
            removed = p.get("removed")?.asInt ?: 0,
            hunks = hunks,
            truncated = p.get("truncated")?.asBoolean ?: false,
            created = p.get("created")?.asBoolean ?: false,
            deleted = p.get("deleted")?.asBoolean ?: false
        )
    }

    private fun parsePatches(arr: JsonArray?): List<Patch>? =
        arr?.mapNotNull { if (it.isJsonObject) parsePatch(it.asJsonObject) else null }
}
