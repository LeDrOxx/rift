package dev.rift.nativechat

/** Files named in a chat, in the project or anywhere else on the computer (as `shared/filePath.ts`). */
object FilePath {
    /** The absolute path of a file that isn't in [project], or null for a project file. `~/` paths always count as outside. */
    fun outside(path: String, project: String, home: String = System.getProperty("user.home")): String? {
        if (path.startsWith("~/")) return home + path.drop(1)
        val drive = Regex("""^[A-Za-z]:[\\/]""").containsMatchIn(path)
        if (!drive && !path.startsWith("/") && !path.startsWith("\\\\")) return null
        // Windows paths mix separators and ignore case.
        fun norm(p: String) = if (drive) p.replace('\\', '/').lowercase() else p
        return if (norm(path).startsWith(norm(project).trimEnd('/') + "/")) null else path
    }
}
