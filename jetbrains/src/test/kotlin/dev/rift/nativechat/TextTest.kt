package dev.rift.nativechat

import com.google.gson.JsonObject
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class TextTest {

    @Test
    fun testFriendlyErrorCodes() {
        assertEquals("Can't reach Rift on this computer. Make sure the Rift desktop app is installed, running, and its setup is complete.", Text.friendly("OFFLINE"))
        assertEquals("Lost the connection to Rift. Reconnecting — try again in a moment.", Text.friendly("DISCONNECTED"))
        assertEquals("Rift took too long to answer. Try again; if it keeps happening, restart Rift from the desktop app.", Text.friendly("TIMEOUT"))
        assertEquals("Claude Code isn't installed or signed in on this computer. Finish setup in the Rift desktop app to chat; devices and previews work without it.", Text.friendly("NO_CLAUDE"))
        assertEquals("Claude Code couldn't start. Open the Rift desktop app and run Setup to check it.", Text.friendly("CLAUDE_FAILED"))
        assertEquals("This IDE is no longer paired with Rift. Use Tools › Rift › Re-pair.", Text.friendly("UNAUTHENTICATED"))
        assertEquals("This IDE is no longer paired with Rift. Use Tools › Rift › Re-pair.", Text.friendly("BAD_TOKEN"))
        assertEquals("This extension and the Rift desktop app are different versions. Update both to the latest.", Text.friendly("PROTOCOL"))
        assertEquals("This session has ended. Start a new one or pick one from history.", Text.friendly("SESSION_CLOSED"))
        assertEquals("Too many attempts. Wait a minute and try again.", Text.friendly("RATE_LIMITED"))
        assertEquals("Web previews need Google Chrome. Install it on this computer and try again.", Text.friendly("NO_CHROME"))
        assertEquals("Something went wrong inside Rift. Try again; if it keeps happening, restart Rift from the desktop app.", Text.friendly("INTERNAL"))

        // QUOTA_EXHAUSTED
        assertEquals("Your Claude plan limit is used up — prompting is paused.", Text.friendly("QUOTA_EXHAUSTED"))
        assertEquals("Your Claude 5-hour session limit is used up — prompting is paused.", Text.friendly("QUOTA_EXHAUSTED", limitType = "five_hour"))

        // Fallbacks
        assertEquals("Rift isn't running on this computer. Make sure the Rift desktop app is installed, running, and its setup is complete.", Text.friendly("OTHER", rawMessage = "connect ECONNREFUSED 127.0.0.1:4512"))
        assertEquals("Custom unexpected error", Text.friendly("UNKNOWN", rawMessage = "Custom unexpected error"))
    }

    @Test
    fun testToolSummary() {
        // Bash
        val bashObj = JsonObject().apply { addProperty("command", "npm run build") }
        assertEquals("npm run build", Text.toolSummary("Bash", bashObj))

        // Edit
        val editObj = JsonObject().apply { addProperty("file_path", "src/index.ts") }
        assertEquals("src/index.ts", Text.toolSummary("Edit", editObj))

        // Read
        val readObj = JsonObject().apply { addProperty("file_path", "README.md") }
        assertEquals("README.md", Text.toolSummary("Read", readObj))

        // Grep with path
        val grepObj1 = JsonObject().apply {
            addProperty("pattern", "TODO")
            addProperty("path", "src/")
        }
        assertEquals("TODO  in src/", Text.toolSummary("Grep", grepObj1))

        // Grep without path
        val grepObj2 = JsonObject().apply { addProperty("pattern", "FIXME") }
        assertEquals("FIXME", Text.toolSummary("Grep", grepObj2))

        // WebFetch
        val webObj = JsonObject().apply { addProperty("url", "https://example.com/api") }
        assertEquals("https://example.com/api", Text.toolSummary("WebFetch", webObj))
    }

    @Test
    fun testResetPhrase() {
        val now = 1000000000000L
        assertEquals("", Text.resetPhrase(null, nowMs = now))
        assertEquals("", Text.resetPhrase(0L, nowMs = now))
        assertEquals("Resets any moment now", Text.resetPhrase(now - 1000, nowMs = now))

        val future = now + 15 * 60 * 1000 // 15 mins in future
        val phrase = Text.resetPhrase(future, nowMs = now)
        assertTrue(phrase.startsWith("Resets "), "Phrase should start with 'Resets ': $phrase")
        assertTrue(phrase.endsWith("(in 15m)"), "Phrase should end with '(in 15m)': $phrase")
    }

    @Test
    fun testPrettyModel() {
        assertEquals("Default", Text.prettyModel(null))
        assertEquals("Default", Text.prettyModel(""))
        assertEquals("Sonnet 3.5", Text.prettyModel("claude-sonnet-3-5-20241022"))
        assertEquals("Sonnet 4", Text.prettyModel("claude-sonnet-4"))
        assertEquals("Opus 4 (1M)", Text.prettyModel("claude-opus-4[1m]"))
        assertEquals("custom-model-id", Text.prettyModel("custom-model-id"))
    }

    @Test
    fun testCommandFiles() {
        val cmd = "git diff src/foo.kt and lib/bar.ts"
        val files = Text.commandFiles(cmd)
        assertEquals(listOf("src/foo.kt", "lib/bar.ts"), files)

        val cdCmd = "cd app && cat config.json"
        val cdFiles = Text.commandFiles(cdCmd)
        assertEquals(listOf("app/config.json"), cdFiles)
    }
}
