package dev.rift.nativechat

import com.google.gson.JsonParser
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test

class ReducerTest {

    private lateinit var state: ChatState
    private lateinit var rpc: Rpc
    private lateinit var reducer: Reducer

    @BeforeEach
    fun setUp() {
        state = ChatState()
        state.sessionId = "sess-1"
        rpc = Rpc(sender = {})
        reducer = Reducer(state, rpc, CoroutineScope(Dispatchers.Unconfined))
    }

    private fun postEvent(type: String, sessionId: String, dataJson: String) {
        val json = """
            {
                "t": "event",
                "ev": {
                    "type": "$type",
                    "sessionId": "$sessionId",
                    "data": $dataJson
                }
            }
        """.trimIndent()
        reducer.onHostMessage(JsonParser.parseString(json).asJsonObject)
    }

    @Test
    fun testToolResultImages() {
        postEvent("tool.start", "sess-1", """{"id": "t1", "name": "Read", "input": {"file_path": "/tmp/shot.png"}}""")
        postEvent("tool.result", "sess-1", """{"id": "t1", "output": "", "attachments": [{"ref": "abc", "kind": "image", "name": "Image 1", "mediaType": "image/png", "size": 4}]}""")
        assertEquals(listOf("abc"), state.items[0].shots.map { it.ref })

        postEvent("tool.start", "sess-1", """{"id": "t2", "name": "Bash", "input": {}}""")
        postEvent("tool.result", "sess-1", """{"id": "t2", "output": "ok"}""")
        assertTrue(state.items[1].shots.isEmpty())
    }

    @Test
    fun testAssistantDeltaAndMessage() {
        // assistant.delta x3
        postEvent("assistant.delta", "sess-1", """{"text": "Hello "}""")
        postEvent("assistant.delta", "sess-1", """{"text": "world"}""")
        postEvent("assistant.delta", "sess-1", """{"text": "!"}""")

        assertEquals(1, state.items.size)
        val streamItem = state.items[0]
        assertEquals("assistant", streamItem.kind)
        assertTrue(streamItem.streaming)
        assertEquals("Hello world!", streamItem.text)
        assertNotNull(state.streaming)

        // assistant.message finalizes it
        postEvent("assistant.message", "sess-1", """{"text": "Hello world!"}""")

        assertEquals(1, state.items.size)
        assertFalse(streamItem.streaming)
        assertEquals("Hello world!", streamItem.text)
        assertNull(state.streaming)
    }

    @Test
    fun testToolStartResultAndFiles() {
        // tool.start
        postEvent("tool.start", "sess-1", """{"id": "call-1", "name": "Bash", "input": {"command": "ls"}}""")

        assertEquals(1, state.items.size)
        val toolItem = state.items[0]
        assertEquals("tool", toolItem.kind)
        assertEquals("call-1", toolItem.id)
        assertFalse(toolItem.done)
        assertNull(toolItem.output)

        // tool.result
        postEvent("tool.result", "sess-1", """{"id": "call-1", "output": "file1.txt\nfile2.txt", "isError": false}""")

        assertEquals(1, state.items.size)
        assertTrue(toolItem.done)
        assertFalse(toolItem.isError)
        assertEquals("file1.txt\nfile2.txt", toolItem.output)

        // tool.files
        postEvent("tool.files", "sess-1", """{"id": "call-1", "files": [{"path": "file1.txt", "hunks": []}], "more": 0}""")

        assertEquals(1, state.items.size)
        val files = toolItem.files
        assertNotNull(files)
        assertEquals(1, files!!.size)
        assertEquals("file1.txt", files[0].path)
        assertEquals(0, toolItem.moreFiles)
    }

    @Test
    fun testPermissionRequestAndResolved() {
        // permission.request
        postEvent("permission.request", "sess-1", """{"id": "perm-1", "toolName": "Bash", "input": {"command": "rm -rf /"}}""")

        assertEquals(1, state.items.size)
        val permItem = state.items[0]
        assertEquals("permission", permItem.kind)
        assertEquals("perm-1", permItem.id)
        assertEquals("Bash", permItem.text)
        assertNull(permItem.resolution)

        // permission.resolved
        postEvent("permission.resolved", "sess-1", """{"id": "perm-1", "behavior": "allow"}""")

        assertEquals(1, state.items.size)
        assertEquals("allow", permItem.resolution)
    }

    @Test
    fun testSessionStateIdleEndsStreamingAndTurnResult() {
        // Start streaming
        postEvent("assistant.delta", "sess-1", """{"text": "Generating..."}""")
        assertEquals(1, state.items.size)
        assertNotNull(state.streaming)
        assertTrue(state.streaming?.streaming == true)

        // session.state idle
        postEvent("session.state", "sess-1", """{"state": "idle"}""")
        assertEquals("idle", state.sessionState)
        assertNull(state.streaming)
        assertFalse(state.items[0].streaming)

        // turn.result
        postEvent("turn.result", "sess-1", """{"cost": 0.05}""")
        assertEquals(2, state.items.size)
        val resultItem = state.items[1]
        assertEquals("result", resultItem.kind)
    }

    @Test
    fun testEventsForAnotherSessionIgnored() {
        postEvent("assistant.delta", "sess-other", """{"text": "Ignore me"}""")
        postEvent("tool.start", "sess-other", """{"id": "call-other", "name": "Bash", "input": {}}""")
        postEvent("permission.request", "sess-other", """{"id": "perm-other", "toolName": "Bash"}""")
        postEvent("turn.result", "sess-other", """{}""")

        assertTrue(state.items.isEmpty())
        assertNull(state.streaming)
    }
}
