package dev.rift

import com.google.gson.Gson
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.io.RandomAccessFile
import java.net.ConnectException
import java.net.StandardProtocolFamily
import java.net.UnixDomainSocketAddress
import java.nio.ByteBuffer
import java.nio.channels.SocketChannel
import java.nio.charset.StandardCharsets
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.Paths

object AgentLocal {
    const val NOT_RUNNING = "The Rift agent is not running on this computer."

    fun riftDir(): Path {
        val env = System.getenv("RIFT_HOME")
        return if (!env.isNullOrBlank()) {
            Paths.get(env)
        } else {
            Paths.get(System.getProperty("user.home"), ".rift")
        }
    }

    fun agentPort(): Int {
        return try {
            val configFile = riftDir().resolve("config.json").toFile()
            if (!configFile.exists()) return 7878
            val json = JsonParser.parseString(configFile.readText(StandardCharsets.UTF_8)).asJsonObject
            if (json.has("port") && !json.get("port").isJsonNull) json.get("port").asInt else 7878
        } catch (_: Exception) {
            7878
        }
    }

    fun adminEndpoint(): String {
        val isWindows = System.getProperty("os.name").lowercase().contains("windows")
        if (isWindows) {
            var user = System.getenv("USERNAME") ?: ""
            if (user.isBlank()) {
                user = System.getProperty("user.name") ?: "user"
            }
            val sanitized = user.replace(Regex("[^A-Za-z0-9_.-]"), "_")
            return "\\\\.\\pipe\\rift-admin-$sanitized"
        }
        return riftDir().resolve("admin.sock").toString()
    }

    @Throws(IOException::class)
    fun adminRequest(path: String, body: Any = emptyMap<String, Any>()): JsonElement {
        val isWindows = System.getProperty("os.name").lowercase().contains("windows")
        val jsonBody = when (body) {
            is JsonElement -> Gson().toJson(body)
            is String -> body
            else -> Gson().toJson(body)
        }
        val bodyBytes = jsonBody.toByteArray(StandardCharsets.UTF_8)
        val requestString = "POST $path HTTP/1.1\r\n" +
                "Host: localhost\r\n" +
                "Content-Type: application/json\r\n" +
                "Content-Length: ${bodyBytes.size}\r\n" +
                "Connection: close\r\n\r\n" +
                jsonBody
        val requestBytes = requestString.toByteArray(StandardCharsets.UTF_8)

        val responseBytes: ByteArray = if (isWindows) {
            val pipePath = adminEndpoint()
            try {
                RandomAccessFile(File(pipePath), "rw").use { raf ->
                    raf.write(requestBytes)
                    val baos = ByteArrayOutputStream()
                    val buffer = ByteArray(4096)
                    while (true) {
                        val read = raf.read(buffer)
                        if (read <= 0) break
                        baos.write(buffer, 0, read)
                    }
                    baos.toByteArray()
                }
            } catch (e: FileNotFoundException) {
                throw IOException(NOT_RUNNING, e)
            } catch (e: IOException) {
                if (e.message?.contains("pipe", ignoreCase = true) == true ||
                    e.message?.contains("system cannot find the file", ignoreCase = true) == true) {
                    throw IOException(NOT_RUNNING, e)
                }
                throw e
            }
        } else {
            val socketPath = adminEndpoint()
            val address = UnixDomainSocketAddress.of(socketPath)
            try {
                SocketChannel.open(StandardProtocolFamily.UNIX).use { channel ->
                    channel.connect(address)
                    val writeBuf = ByteBuffer.wrap(requestBytes)
                    while (writeBuf.hasRemaining()) {
                        channel.write(writeBuf)
                    }
                    val baos = ByteArrayOutputStream()
                    val readBuf = ByteBuffer.allocate(4096)
                    while (true) {
                        readBuf.clear()
                        val bytesRead = channel.read(readBuf)
                        if (bytesRead == -1) break
                        baos.write(readBuf.array(), 0, bytesRead)
                    }
                    baos.toByteArray()
                }
            } catch (e: NoSuchFileException) {
                throw IOException(NOT_RUNNING, e)
            } catch (e: ConnectException) {
                throw IOException(NOT_RUNNING, e)
            } catch (e: IOException) {
                val msg = e.message ?: ""
                if (msg.contains("No such file", ignoreCase = true) ||
                    msg.contains("Connection refused", ignoreCase = true) ||
                    msg.contains("ENOENT", ignoreCase = true) ||
                    msg.contains("ECONNREFUSED", ignoreCase = true)) {
                    throw IOException(NOT_RUNNING, e)
                }
                throw e
            }
        }

        if (responseBytes.isEmpty()) {
            throw IOException("$NOT_RUNNING (Empty response from admin socket)")
        }

        return parseHttpResponse(responseBytes)
    }

    private fun parseHttpResponse(raw: ByteArray): JsonElement {
        val s = String(raw, StandardCharsets.UTF_8)
        val headerEnd = s.indexOf("\r\n\r\n")
        val delimiterLen: Int
        val actualHeaderEnd: Int
        if (headerEnd != -1) {
            actualHeaderEnd = headerEnd
            delimiterLen = 4
        } else {
            val altEnd = s.indexOf("\n\n")
            if (altEnd != -1) {
                actualHeaderEnd = altEnd
                delimiterLen = 2
            } else {
                throw IOException("Invalid HTTP response from agent")
            }
        }

        val headersPart = s.substring(0, actualHeaderEnd)
        var bodyPart = s.substring(actualHeaderEnd + delimiterLen)

        val lines = headersPart.split(Regex("\r?\n"))
        if (lines.isEmpty()) throw IOException("Empty HTTP status line")
        val statusLine = lines[0]
        val statusParts = statusLine.split(" ", limit = 3)
        val statusCode = if (statusParts.size >= 2) statusParts[1].toIntOrNull() ?: 500 else 500

        val isChunked = lines.any {
            val lower = it.lowercase()
            lower.startsWith("transfer-encoding:") && lower.contains("chunked")
        }

        if (isChunked) {
            bodyPart = decodeChunked(bodyPart)
        }

        val json = try {
            JsonParser.parseString(if (bodyPart.isBlank()) "{}" else bodyPart)
        } catch (e: Exception) {
            throw IOException("Malformed JSON response (HTTP $statusCode): $bodyPart", e)
        }

        if (statusCode != 200) {
            val errorMsg = if (json.isJsonObject && json.asJsonObject.has("error")) {
                json.asJsonObject.get("error").asString
            } else {
                "HTTP $statusCode"
            }
            throw IOException(errorMsg)
        }

        return json
    }

    private fun decodeChunked(chunked: String): String {
        val sb = StringBuilder()
        var pos = 0
        while (pos < chunked.length) {
            val crlf = chunked.indexOf("\r\n", pos)
            val lineEnd = if (crlf != -1) crlf else chunked.indexOf("\n", pos)
            if (lineEnd == -1) break
            val hexStr = chunked.substring(pos, lineEnd).trim().split(";")[0]
            val chunkSize = hexStr.toIntOrNull(16) ?: break
            if (chunkSize == 0) break
            val dataStart = if (chunked.startsWith("\r\n", lineEnd)) lineEnd + 2 else lineEnd + 1
            val dataEnd = (dataStart + chunkSize).coerceAtMost(chunked.length)
            sb.append(chunked.substring(dataStart, dataEnd))
            pos = if (chunked.startsWith("\r\n", dataEnd)) dataEnd + 2 else if (dataEnd < chunked.length && chunked[dataEnd] == '\n') dataEnd + 1 else dataEnd
        }
        return sb.toString()
    }
}
