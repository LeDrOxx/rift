package dev.rift.nativechat

import com.google.gson.Gson
import com.google.gson.JsonElement
import com.google.gson.JsonNull
import com.google.gson.JsonObject
import kotlinx.coroutines.CompletableDeferred
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

class RpcException(
    val code: String?,
    override val message: String,
    val data: JsonElement? = null
) : Exception(message)

class Rpc(private val sender: (String) -> Unit) {
    private val rpcId = AtomicLong(0)
    private val waiting = ConcurrentHashMap<Long, CompletableDeferred<JsonElement>>()

    fun postToHost(msg: Any) {
        val json = if (msg is String) msg else Gson().toJson(msg)
        sender(json)
    }

    suspend fun rpc(method: String, params: JsonObject = JsonObject()): JsonElement {
        val id = rpcId.incrementAndGet()
        val deferred = CompletableDeferred<JsonElement>()
        waiting[id] = deferred
        val msg = JsonObject().apply {
            addProperty("t", "rpc")
            addProperty("id", id)
            addProperty("method", method)
            add("params", params)
        }
        postToHost(msg)
        return try {
            deferred.await()
        } finally {
            waiting.remove(id)
        }
    }

    fun handleRpcResult(m: JsonObject) {
        val id = m.get("id")?.asLong ?: return
        val deferred = waiting.remove(id) ?: return
        val err = m.getAsJsonObject("error")
        if (err != null) {
            val code = err.get("code")?.asString
            val message = err.get("message")?.asString ?: "Unknown error"
            val data = err.get("data")
            deferred.completeExceptionally(RpcException(code, message, data))
        } else {
            deferred.complete(m.get("result") ?: JsonNull.INSTANCE)
        }
    }

    fun postReady() {
        postToHost(JsonObject().apply { addProperty("t", "ready") })
    }

    fun postCopy(text: String, html: String? = null) {
        postToHost(JsonObject().apply {
            addProperty("t", "copy")
            addProperty("text", text)
            if (html != null) addProperty("html", html)
        })
    }

    fun postCommand(id: String) {
        postToHost(JsonObject().apply {
            addProperty("t", "command")
            addProperty("id", id)
        })
    }

    fun postOpenFile(path: String) {
        postToHost(JsonObject().apply {
            addProperty("t", "openFile")
            addProperty("path", path)
        })
    }

    fun postOpenFileRef(ref: String) {
        postToHost(JsonObject().apply {
            addProperty("t", "openFileRef")
            addProperty("ref", ref)
        })
    }

    fun postOpenChange(path: String) {
        postToHost(JsonObject().apply {
            addProperty("t", "openChange")
            addProperty("path", path)
        })
    }

    fun postPickFiles() {
        postToHost(JsonObject().apply { addProperty("t", "pickFiles") })
    }

    fun postOpenAttachment(session: String, ref: String, name: String, kind: String) {
        postToHost(JsonObject().apply {
            addProperty("t", "openAttachment")
            addProperty("session", session)
            addProperty("ref", ref)
            addProperty("name", name)
            addProperty("kind", kind)
        })
    }

    fun postNotify(text: String, level: String = "error") {
        postToHost(JsonObject().apply {
            addProperty("t", "notify")
            addProperty("level", level)
            addProperty("text", text)
        })
    }

    fun postOpenExternal(url: String) {
        postToHost(JsonObject().apply {
            addProperty("t", "openExternal")
            addProperty("url", url)
        })
    }
}
