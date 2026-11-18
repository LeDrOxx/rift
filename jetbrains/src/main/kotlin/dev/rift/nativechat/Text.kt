package dev.rift.nativechat

import com.google.gson.JsonObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

object Text {
    const val SETUP_HINT = "Make sure the Rift desktop app is installed, running, and its setup is complete."

    fun friendly(
        code: String?,
        rawMessage: String? = null,
        limitType: String? = null,
        resetsAt: Long? = null
    ): String {
        val raw = rawMessage ?: "Something went wrong"
        return when (code) {
            "OFFLINE" -> "Can't reach Rift on this computer. $SETUP_HINT"
            "DISCONNECTED" -> "Lost the connection to Rift. Reconnecting — try again in a moment."
            "TIMEOUT" -> "Rift took too long to answer. Try again; if it keeps happening, restart Rift from the desktop app."
            "NO_CLAUDE" -> "Claude Code isn't installed or signed in on this computer. Finish setup in the Rift desktop app to chat; devices and previews work without it."
            "CLAUDE_FAILED" -> "Claude Code couldn't start. Open the Rift desktop app and run Setup to check it."
            "UNAUTHENTICATED", "BAD_TOKEN" -> "This IDE is no longer paired with Rift. Use Tools › Rift › Re-pair."
            "PROTOCOL" -> "This extension and the Rift desktop app are different versions. Update both to the latest."
            "QUOTA_EXHAUSTED" -> "Your Claude ${limitName(limitType)} is used up — prompting is paused${resetPhrase(resetsAt, " until it resets")}."
            "SESSION_CLOSED" -> "This session has ended. Start a new one or pick one from history."
            "RATE_LIMITED" -> "Too many attempts. Wait a minute and try again."
            "NO_CHROME" -> "Web previews need Google Chrome. Install it on this computer and try again."
            "INTERNAL" -> "Something went wrong inside Rift. Try again; if it keeps happening, restart Rift from the desktop app."
            else -> if (Regex("not running|ECONNREFUSED|ENOENT|socket hang up", RegexOption.IGNORE_CASE).containsMatchIn(raw)) {
                "Rift isn't running on this computer. $SETUP_HINT"
            } else {
                raw
            }
        }
    }

    fun limitName(t: String?): String = when (t) {
        "five_hour" -> "5-hour session limit"
        "seven_day" -> "weekly limit"
        "seven_day_opus" -> "weekly Opus limit"
        "seven_day_sonnet" -> "weekly Sonnet limit"
        else -> "plan limit"
    }

    fun resetPhrase(at: Long?, lead: String = "Resets", nowMs: Long = System.currentTimeMillis()): String {
        if (at == null || at == 0L) return ""
        val left = at - nowMs
        if (left <= 0) return "$lead any moment now"

        val zdt = Instant.ofEpochMilli(at).atZone(ZoneId.systemDefault())
        val nowZdt = Instant.ofEpochMilli(nowMs).atZone(ZoneId.systemDefault())
        val sameDay = zdt.toLocalDate() == nowZdt.toLocalDate()
        val timeFormatter = DateTimeFormatter.ofPattern("h:mm a", Locale.US)
        val time = zdt.format(timeFormatter)
        val dateFormatter = DateTimeFormatter.ofPattern("EEE", Locale.US)
        val whenStr = if (sameDay) time else "${zdt.format(dateFormatter)} $time"

        val mins = Math.ceil(left / 60000.0).toLong()
        val dur = when {
            mins >= 1440 -> "${mins / 1440}d ${(mins % 1440) / 60}h"
            mins >= 60 -> "${mins / 60}h ${mins % 60}m"
            else -> "${mins}m"
        }
        return "$lead $whenStr (in $dur)"
    }

    fun prettyModel(id: String?): String {
        if (id.isNullOrEmpty()) return "Default"
        val regex = Regex("^(?:claude-)?([a-z]+)(?:-(\\d+(?:-\\d{1,2})*))?(?:-\\d{8})?(\\[1m\\])?$", RegexOption.IGNORE_CASE)
        val m = regex.matchEntire(id) ?: return id
        val name = m.groupValues[1].replaceFirstChar { it.uppercase() }
        val version = m.groupValues.getOrNull(2)?.ifEmpty { null }?.replace('-', '.')
        val oneM = if (m.groupValues.getOrNull(3)?.isNotEmpty() == true) "(1M)" else null
        return listOfNotNull(name, version, oneM).joinToString(" ")
    }

    fun modelLabel(model: String?, activeModel: String?, models: List<ModelInfo>): String {
        val want = model ?: "default"
        val m = models.find { it.value == want } ?: models.find { activeModel != null && it.resolvedModel == activeModel }
        if (m != null) return m.displayName.replace(" (recommended)", "")
        return prettyModel(model ?: activeModel)
    }

    fun toolSummary(name: String, input: JsonObject?): String {
        fun s(k: String): String = input?.get(k)?.let { if (it.isJsonPrimitive) it.asString else it.toString() } ?: ""
        return when (name) {
            "Bash" -> s("command")
            "Edit", "MultiEdit", "Write", "Read", "NotebookEdit" -> s("file_path")
            "Grep" -> {
                val p = s("pattern")
                val path = input?.get("path")?.let { if (it.isJsonPrimitive) it.asString else null }
                if (!path.isNullOrEmpty()) "$p  in $path" else p
            }
            "Glob" -> s("pattern")
            "WebFetch" -> s("url")
            "WebSearch" -> s("query")
            "Task", "Agent" -> s("description")
            "TodoWrite" -> {
                val n = input?.getAsJsonArray("todos")?.size() ?: 0
                "$n todos"
            }
            "AskUserQuestion" -> {
                val n = input?.getAsJsonArray("questions")?.size() ?: 0
                "$n question${if (n == 1) "" else "s"}"
            }
            "ExitPlanMode" -> "plan"
            else -> if (name.startsWith("mcp__")) name.split("__").drop(1).joinToString(" › ") else ""
        }
    }

    fun program(cmd: String): String {
        for (seg in cmd.split(Regex("&&|\\|\\||;|\\n"))) {
            val words = seg.trim().split(Regex("\\s+")).filter { it.isNotEmpty() && !Regex("^\\w+=").containsMatchIn(it) }
            if (words.isEmpty() || words[0] in listOf("cd", "set", "export")) continue
            val w = words[0]
            return w.substringAfterLast('/')
        }
        return "shell"
    }

    fun editSummary(filesCount: Int, moreFiles: Int, cmd: String): String {
        val n = filesCount + moreFiles
        return "$n file${if (n == 1) "" else "s"} · via ${program(cmd)}"
    }

    fun relToProject(path: String, project: String?): String {
        val root = if (!project.isNullOrEmpty()) {
            if (project.endsWith('/')) project else "$project/"
        } else ""
        return if (root.isNotEmpty() && path.startsWith(root)) path.substring(root.length) else path
    }

    private val CMD_FILE = Regex("(?<![\\w/.@-])((?:/|\\.{1,2}/)?(?:[\\w@.-]+/)*[\\w@-][\\w@.-]*\\.(?:dart|ts|tsx|mts|js|jsx|mjs|cjs|json|yaml|yml|toml|md|swift|kt|kts|java|gradle|py|rb|go|rs|c|h|cc|cpp|m|mm|css|scss|html|xml|plist|sh|lock|txt|sql|arb|proto|env))(?![\\w/-])")
    private val CD_REGEX = Regex("^\\s*cd\\s+([^\\s&;|]+)\\s*(?:&&|;|\\n)")
    private val WRITE_CMD = Regex("(?:^|[;&|(]\\s*|\\s)(?:sed\\s+(?:-\\w*\\s+)*-i|perl\\s+(?:-\\w*\\s+)*-\\w*i|tee\\b|mv\\b|cp\\b|rm\\b|touch\\b|patch\\b|git\\s+(?:apply|checkout|restore|mv|rm)\\b|dart\\s+format\\b|prettier\\b.*--write)|[^<>&2]>{1,2}\\s*[\\w./]")

    fun writesFiles(cmd: String): Boolean =
        WRITE_CMD.containsMatchIn(cmd.replace(Regex("[12]?>\\s*/dev/null|2>&1"), ""))

    fun commandFiles(cmd: String, project: String? = null): List<String> {
        val cd = CD_REGEX.find(cmd)?.groupValues?.getOrNull(1)
        val out = linkedSetOf<String>()
        for (m in CMD_FILE.findAll(cmd)) {
            var p = m.groupValues[1]
            if (p.startsWith("./")) p = p.substring(2)
            if (!cd.isNullOrEmpty() && !p.startsWith('/') && !p.startsWith("..")) {
                val cleanCd = cd.trimEnd('/')
                p = "$cleanCd/$p"
            }
            p = relToProject(p, project)
            if (p.startsWith('/') || p.startsWith("..") || p.startsWith('~')) continue
            out.add(p)
        }
        return out.toList()
    }

    fun questionAnswers(input: JsonObject?, output: String?): List<String> {
        val qs = input?.getAsJsonArray("questions") ?: return emptyList()
        val answersObj = input.getAsJsonObject("answers")
        val outList = mutableListOf<String>()
        for (elem in qs) {
            val qObj = elem.asJsonObject
            val qText = qObj.get("question")?.asString ?: ""
            val direct = answersObj?.get(qText)?.let { if (it.isJsonPrimitive) it.asString else null }
            if (direct != null) {
                outList.add(direct)
                continue
            }
            if (output.isNullOrEmpty()) {
                outList.add("")
                continue
            }
            val key = "\"$qText\"=\""
            val i = output.indexOf(key)
            if (i < 0) {
                outList.add("")
                continue
            }
            val start = i + key.length
            var found = false
            var j = output.indexOf('"', start)
            while (j >= 0) {
                val rest = output.substring(j + 1)
                if (rest.isEmpty() || rest.startsWith(", \"") || rest.startsWith('.')) {
                    outList.add(output.substring(start, j))
                    found = true
                    break
                }
                j = output.indexOf('"', j + 1)
            }
            if (!found) {
                outList.add(output.substring(start))
            }
        }
        return outList
    }

    fun fileLabel(path: String, startLine: Int? = null, endLine: Int? = null): String {
        val name = path.substringAfterLast('/').ifEmpty { path }
        return if (startLine != null && startLine > 0) {
            if (endLine != null && endLine != startLine) "$name:$startLine-$endLine" else "$name:$startLine"
        } else {
            name
        }
    }

    fun fileLabel(a: Attachment): String = fileLabel(a.path, a.startLine, a.endLine)

    fun claudeProblem(claude: String?): String? =
        if (claude == "missing" || claude == "signed-out") claude else null
}
