package dev.rift

import com.google.gson.Gson
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import com.intellij.credentialStore.CredentialAttributes
import com.intellij.credentialStore.generateServiceName
import com.intellij.ide.passwordSafe.PasswordSafe
import com.intellij.openapi.Disposable
import com.intellij.openapi.application.ApplicationManager
import com.intellij.openapi.application.ApplicationNamesInfo
import com.intellij.openapi.components.Service
import com.intellij.openapi.components.service
import com.intellij.util.concurrency.AppExecutorUtil
import java.io.IOException
import java.net.InetAddress
import java.net.URI
import java.net.http.HttpClient
import java.net.http.WebSocket
import java.nio.ByteBuffer
import java.time.Duration
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

const val PROTOCOL_VERSION = 1

class RpcError(val code: String, message: String, val data: JsonElement? = null) : Exception(message)

@Service(Service.Level.APP)
class RiftClient : Disposable {
    var state: String = "connecting"
        private set
    var lastError: String? = null
        private set
    var hello: JsonObject = JsonObject()
        private set

    private var ws: WebSocket? = null
    private val nextId = AtomicLong(0)
    private val calls = ConcurrentHashMap<Long, PendingCall>()
    private var lastSeq: Long = 0
    private var attempt = 0
    private var retryFuture: ScheduledFuture<*>? = null
    private var disposed = false

    private val textBuffer = StringBuilder()
    private val stateListeners = CopyOnWriteArrayList<(String) -> Unit>()
    private val eventListeners = CopyOnWriteArrayList<(JsonObject) -> Unit>()

    private val credentialAttributes by lazy {
        CredentialAttributes(generateServiceName("Rift", "deviceToken"))
    }

    private class PendingCall(
        val resolve: CompletableFuture<JsonElement>,
        val timer: ScheduledFuture<*>
    )

    init {
        start()
    }

    fun start() {
        connect()
    }

    fun addStateListener(listener: (String) -> Unit) {
        stateListeners.add(listener)
        listener(state)
    }

    fun removeStateListener(listener: (String) -> Unit) {
        stateListeners.remove(listener)
    }

    fun addEventListener(listener: (JsonObject) -> Unit) {
        eventListeners.add(listener)
    }

    fun removeEventListener(listener: (JsonObject) -> Unit) {
        eventListeners.remove(listener)
    }

    private fun setState(s: String) {
        state = s
        for (l in stateListeners) {
            try {
                l(s)
            } catch (_: Exception) {}
        }
    }

    @Synchronized
    private fun connect() {
        if (disposed) return
        retryFuture?.cancel(false)
        setState("connecting")

        openWebSocket().thenCompose { webSocket ->
            this.ws = webSocket
            getOrPairToken()
        }.thenCompose { token ->
            performHandshake(token, retryOnBadToken = true)
        }.whenComplete { _, error ->
            if (error != null) {
                val realError = if (error is java.util.concurrent.CompletionException) error.cause ?: error else error
                lastError = realError.message
                ws?.abort()
                ws = null
                scheduleRetry()
            } else {
                attempt = 0
                lastError = null
                setState("connected")
            }
        }
    }

    private fun getStoredToken(): String? {
        return PasswordSafe.instance.getPassword(credentialAttributes)
    }

    private fun setStoredToken(token: String?) {
        PasswordSafe.instance.setPassword(credentialAttributes, token)
    }

    private fun getOrPairToken(): CompletableFuture<String> {
        val token = getStoredToken()
        return if (!token.isNullOrBlank()) {
            CompletableFuture.completedFuture(token)
        } else {
            pair()
        }
    }

    private fun pair(): CompletableFuture<String> {
        return CompletableFuture.supplyAsync {
            try {
                val pairResp = AgentLocal.adminRequest("/pair-code")
                pairResp.asJsonObject.get("code").asString
            } catch (e: Exception) {
                throw RpcError("PAIR_FAILED", e.message ?: "Failed to get pair code")
            }
        }.thenCompose { code ->
            val productName = ApplicationNamesInfo.getInstance().fullProductName
            val host = try {
                InetAddress.getLocalHost().hostName.removeSuffix(".local")
            } catch (_: Exception) {
                "localhost"
            }
            val deviceName = "JetBrains $productName ($host)"
            val params = JsonObject().apply {
                addProperty("code", code)
                addProperty("deviceName", deviceName)
            }
            call("pair.claim", params, 15_000)
        }.thenApply { claimResult ->
            val token = claimResult.asJsonObject.get("token").asString
            setStoredToken(token)
            token
        }
    }

    private fun performHandshake(token: String, retryOnBadToken: Boolean): CompletableFuture<Void> {
        val params = JsonObject().apply {
            addProperty("protocolVersion", PROTOCOL_VERSION)
            addProperty("token", token)
            if (lastSeq > 0) {
                addProperty("lastSeq", lastSeq)
            }
            addProperty("client", "jetbrains")
        }
        return call("hello", params, 15_000).handle { result, ex ->
            if (ex != null) {
                val realEx = if (ex is java.util.concurrent.CompletionException) ex.cause ?: ex else ex
                if (retryOnBadToken && realEx is RpcError && realEx.code == "BAD_TOKEN") {
                    setStoredToken(null)
                    return@handle pair().thenCompose { newToken ->
                        performHandshake(newToken, retryOnBadToken = false)
                    }
                }
                throw realEx
            } else {
                hello = result.asJsonObject
                if (lastSeq == 0L && hello.has("lastSeq") && !hello.get("lastSeq").isJsonNull) {
                    lastSeq = hello.get("lastSeq").asLong
                }
                CompletableFuture.completedFuture<Void>(null)
            }
        }.thenCompose { it }
    }

    private fun openWebSocket(): CompletableFuture<WebSocket> {
        val port = AgentLocal.agentPort()
        val uri = URI.create("ws://127.0.0.1:$port/ws")
        val client = HttpClient.newBuilder()
            .connectTimeout(Duration.ofSeconds(8))
            .build()

        val future = CompletableFuture<WebSocket>()

        client.newWebSocketBuilder()
            .connectTimeout(Duration.ofSeconds(8))
            .buildAsync(uri, object : WebSocket.Listener {
                override fun onOpen(webSocket: WebSocket) {
                    webSocket.request(1)
                    future.complete(webSocket)
                }

                override fun onText(webSocket: WebSocket, data: CharSequence, last: Boolean): CompletionStage<*> {
                    synchronized(textBuffer) {
                        textBuffer.append(data)
                        if (last) {
                            val raw = textBuffer.toString()
                            textBuffer.setLength(0)
                            handleMessage(raw)
                        }
                    }
                    webSocket.request(1)
                    return CompletableFuture.completedFuture(null)
                }

                override fun onClose(webSocket: WebSocket, statusCode: Int, reason: String): CompletionStage<*> {
                    handleClose(webSocket)
                    return CompletableFuture.completedFuture(null)
                }

                override fun onError(webSocket: WebSocket, error: Throwable) {
                    if (!future.isDone) {
                        future.completeExceptionally(IOException("${AgentLocal.NOT_RUNNING} (${error.message})", error))
                    }
                    handleClose(webSocket)
                }
            }).exceptionally { t ->
                future.completeExceptionally(IOException("${AgentLocal.NOT_RUNNING} (${t.message})", t))
                null
            }

        return future
    }

    private fun handleClose(webSocket: WebSocket) {
        if (this.ws === webSocket) {
            this.ws = null
            for ((_, pending) in calls) {
                pending.timer.cancel(false)
                pending.resolve.completeExceptionally(RpcError("DISCONNECTED", "Connection lost"))
            }
            calls.clear()
            // Only reconnect when an established connection drops; a failed connect() retries itself.
            if (!disposed && state == "connected") {
                scheduleRetry()
            }
        }
    }

    private fun scheduleRetry() {
        if (disposed) return
        setState("offline")
        retryFuture?.cancel(false)
        val secs = minOf(30, 1 shl attempt.coerceAtMost(5))
        attempt++
        retryFuture = AppExecutorUtil.getAppScheduledExecutorService().schedule(
            { connect() },
            secs.toLong(),
            TimeUnit.SECONDS
        )
    }

    fun reconnectNow() {
        attempt = 0
        try {
            ws?.abort()
        } catch (_: Exception) {}
        ws = null
        connect()
    }

    private fun handleMessage(raw: String) {
        val element = try {
            JsonParser.parseString(raw)
        } catch (_: Exception) {
            return
        }
        if (!element.isJsonObject) return
        val m = element.asJsonObject

        if (m.has("id") && !m.get("id").isJsonNull) {
            val id = m.get("id").asLong
            val pending = calls.remove(id)
            if (pending != null) {
                pending.timer.cancel(false)
                if (m.has("error") && !m.get("error").isJsonNull) {
                    val err = m.getAsJsonObject("error")
                    val code = err.get("code")?.asString ?: "ERROR"
                    val message = err.get("message")?.asString ?: "Error"
                    val data = err.get("data")
                    pending.resolve.completeExceptionally(RpcError(code, message, data))
                } else {
                    pending.resolve.complete(m.get("result") ?: JsonObject())
                }
                return
            }
        }

        if (m.has("method") && m.get("method").asString == "event") {
            val ev = m.getAsJsonObject("params")
            val seq = ev.get("seq")?.asLong ?: 0L
            if (seq > lastSeq) {
                lastSeq = seq
            }
            for (l in eventListeners) {
                try {
                    l(ev)
                } catch (_: Exception) {}
            }
        }
    }

    fun call(method: String, params: Any = emptyMap<String, Any>(), timeoutMs: Long = 60_000): CompletableFuture<JsonElement> {
        val currentWs = ws
        if (currentWs == null || state != "connected" && method != "hello" && method != "pair.claim") {
            return CompletableFuture.failedFuture(RpcError("OFFLINE", lastError ?: "Not connected to the Rift agent"))
        }

        val id = nextId.incrementAndGet()
        val future = CompletableFuture<JsonElement>()

        val timer = AppExecutorUtil.getAppScheduledExecutorService().schedule({
            if (calls.remove(id) != null) {
                future.completeExceptionally(RpcError("TIMEOUT", "$method timed out"))
            }
        }, timeoutMs, TimeUnit.MILLISECONDS)

        calls[id] = PendingCall(future, timer)

        val reqObj = JsonObject().apply {
            addProperty("jsonrpc", "2.0")
            addProperty("id", id)
            addProperty("method", method)
            add("params", when (params) {
                is JsonElement -> params
                is String -> JsonParser.parseString(params)
                else -> Gson().toJsonTree(params)
            })
        }

        currentWs.sendText(Gson().toJson(reqObj), true).exceptionally { ex ->
            if (calls.remove(id) != null) {
                timer.cancel(false)
                future.completeExceptionally(ex)
            }
            null
        }

        return future
    }

    override fun dispose() {
        disposed = true
        retryFuture?.cancel(false)
        try {
            ws?.abort()
        } catch (_: Exception) {}
        ws = null
        for ((_, pending) in calls) {
            pending.timer.cancel(false)
            pending.resolve.completeExceptionally(RpcError("DISCONNECTED", "Connection lost"))
        }
        calls.clear()
        stateListeners.clear()
        eventListeners.clear()
    }

    companion object {
        fun getInstance(): RiftClient = service<RiftClient>()
    }
}
