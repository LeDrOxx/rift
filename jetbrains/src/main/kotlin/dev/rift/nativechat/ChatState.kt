package dev.rift.nativechat

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import com.google.gson.JsonObject

class Hunk(
    val oldStart: Int,
    val newStart: Int,
    val lines: List<String>
)

class Patch(
    val path: String,
    val added: Int,
    val removed: Int,
    val hunks: List<Hunk>,
    val truncated: Boolean = false,
    val created: Boolean = false,
    val deleted: Boolean = false
)

data class Attachment(
    val path: String,
    val dir: Boolean = false,
    val startLine: Int? = null,
    val endLine: Int? = null
)

data class SentAttachment(
    val ref: String,
    val kind: String, // "image", "pdf", "text"
    val name: String,
    val mediaType: String = "",
    val size: Long = 0L
)

data class PastedImage(
    val mediaType: String,
    val data: String, // base64
    val url: String
)

data class Settings(
    val model: String? = null,
    val activeModel: String? = null,
    val effort: String? = null,
    val permissionMode: String = "auto"
)

data class ModelInfo(
    val value: String,
    val resolvedModel: String? = null,
    val displayName: String,
    val description: String,
    val supportedEffortLevels: List<String> = emptyList()
)

data class Command(
    val name: String,
    val description: String,
    val argumentHint: String = ""
)

data class UsageWindow(
    val key: String,
    val label: String,
    val usedPercent: Double,
    val resetsAt: Long? = null
)

data class UsageData(
    val available: Boolean,
    val windows: List<UsageWindow>,
    val fetchedAt: Long,
    val stale: Boolean = false
)

data class QuotaState(
    val status: String = "ok",
    val limitType: String? = null,
    val resetsAt: Long? = null,
    val reason: String? = null,
    val utilization: Double? = null
)

data class FollowHint(
    val sessionId: String
)

enum class MenuKind {
    NONE, MODE, MODEL, MENTION, SLASH
}

class Item(
    val kind: String,
    val id: String? = null,
    text: String = "",
    val data: JsonObject = JsonObject(),
    initialOutput: String? = null,
    initialIsError: Boolean = false,
    initialDone: Boolean = false,
    initialResolution: String? = null,
    initialStreaming: Boolean = false,
    initialPatch: Patch? = null,
    initialFiles: List<Patch>? = null,
    initialMoreFiles: Int = 0,
    initialShots: List<SentAttachment> = emptyList()
) {
    /** Image files shown in this reply, by path. A later message can reuse a path for another image. */
    val images = mutableStateMapOf<String, ImageBitmap>()
    var text: String by mutableStateOf(text)
    var output: String? by mutableStateOf(initialOutput)
    var isError: Boolean by mutableStateOf(initialIsError)
    var done: Boolean by mutableStateOf(initialDone)
    var resolution: String? by mutableStateOf(initialResolution)
    var streaming: Boolean by mutableStateOf(initialStreaming)
    var patch: Patch? by mutableStateOf(initialPatch)
    var files: List<Patch>? by mutableStateOf(initialFiles)
    var moreFiles: Int by mutableStateOf(initialMoreFiles)
    /** Images the tool returned: a screenshot, an image file Claude read. */
    var shots: List<SentAttachment> by mutableStateOf(initialShots)
    /** Task/Agent: the subagent's own tool calls (live only), and when the call started/ended. */
    val children = mutableStateListOf<Item>()
    val startedAt: Long = System.currentTimeMillis()
    var endedAt: Long? by mutableStateOf(null)
}

class ChatState {
    var project: String? by mutableStateOf(null)
    var projectName: String by mutableStateOf("")
    var conn: String by mutableStateOf("connecting")
    var connError: String? by mutableStateOf(null)
    var sessionId: String? by mutableStateOf(null)
    var title: String by mutableStateOf("")
    var sessionState: String by mutableStateOf("idle")
    /** When the current work started; null when idle, or when it was already going on when we joined. */
    var busySince: Long? by mutableStateOf(null)
    val items = mutableStateListOf<Item>()
    val byId = mutableMapOf<String, Item>()
    /** Subagent steps by id (their parent Task/Agent item holds them in `children`). */
    val childById = mutableMapOf<String, Item>()
    var streaming: Item? by mutableStateOf(null)
    var quota: QuotaState by mutableStateOf(QuotaState())
    var claude: String? by mutableStateOf(null)
    var slash: List<String> by mutableStateOf(emptyList())
    var loading: Boolean by mutableStateOf(false)
    var followHint: FollowHint? by mutableStateOf(null)
    var settings: Settings by mutableStateOf(Settings())
    var models: List<ModelInfo> by mutableStateOf(emptyList())
    val files = mutableStateListOf<Attachment>()
    val images = mutableStateListOf<PastedImage>()
    var editorFile: Attachment? by mutableStateOf(null)
    var editorDismissed: String? by mutableStateOf(null)
    var includeEditor: Boolean by mutableStateOf(true)
    var menu: MenuKind by mutableStateOf(MenuKind.NONE)
    var mentionItems: List<Attachment> by mutableStateOf(emptyList())
    var mentionIndex: Int by mutableStateOf(0)
    var mentionGen: Int = 0
    var commandsForSession: String? = null
    var commandsAll: List<Command> = emptyList()
    var commandItems: List<Command> by mutableStateOf(emptyList())
    var commandIndex: Int by mutableStateOf(0)
    var usage: UsageData? by mutableStateOf(null)
    var notificationsOn: Boolean? by mutableStateOf(null)
    val dismissedQuota = mutableSetOf<String>()
    var input: String by mutableStateOf("")

    fun isBusy(): Boolean = sessionState in listOf("running", "waiting", "starting")
}
