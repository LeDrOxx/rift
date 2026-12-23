package dev.rift.nativechat

import com.google.gson.JsonObject
import kotlin.test.Test
import kotlin.test.assertEquals

class WorkingTest {
    private fun running(vararg items: Item) = ChatState().apply {
        sessionState = "running"
        this.items.addAll(items)
    }

    private fun tool(name: String, path: String? = null, done: Boolean = false) =
        Item(kind = "tool", text = name, data = JsonObject().apply { if (path != null) addProperty("file_path", path) }, initialDone = done)

    @Test
    fun `says what the latest item is doing`() {
        assertEquals(Activity("Thinking", BlobMotion.THINK), activity(running()))
        assertEquals(Activity("Writing", BlobMotion.WRITE), activity(running(Item(kind = "assistant", initialStreaming = true))))
        assertEquals(Activity("Reading a.ts", BlobMotion.READ), activity(running(tool("Read", "/x/a.ts"))))
        assertEquals(Activity("Editing b.kt", BlobMotion.WRITE), activity(running(tool("Edit", "C:\\x\\b.kt"))))
        assertEquals(Activity("Thinking", BlobMotion.THINK), activity(running(tool("Bash", done = true))))
        assertEquals("Using Google Drive", activity(running(tool("mcp__claude_ai_Google_Drive__search"))).label)
        assertEquals("Using Rift", activity(running(tool("mcp__rift__screenshot"))).label)
    }

    @Test
    fun `waiting and subagents come first`() {
        assertEquals("2 subagents are working", activity(running(tool("Agent"), tool("Task"), tool("Read", "a"))).label)
        assertEquals(Activity("Waiting for you", BlobMotion.WAIT), activity(running(tool("Bash")).apply { sessionState = "waiting" }))
    }
}
