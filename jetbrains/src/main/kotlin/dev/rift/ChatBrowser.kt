package dev.rift

import com.google.gson.Gson
import com.google.gson.JsonObject
import com.intellij.ide.BrowserUtil
import com.intellij.openapi.components.service
import com.intellij.openapi.project.Project
import com.intellij.openapi.wm.ToolWindow
import com.intellij.ui.content.ContentFactory
import com.intellij.ui.jcef.JBCefApp
import com.intellij.ui.jcef.JBCefBrowser
import com.intellij.ui.jcef.JBCefBrowserBase
import com.intellij.ui.jcef.JBCefJSQuery
import org.cef.browser.CefBrowser
import org.cef.browser.CefFrame
import org.cef.callback.CefCallback
import org.cef.handler.CefLoadHandlerAdapter
import org.cef.handler.CefRequestHandlerAdapter
import org.cef.handler.CefResourceHandler
import org.cef.handler.CefResourceHandlerAdapter
import org.cef.handler.CefResourceRequestHandler
import org.cef.handler.CefResourceRequestHandlerAdapter
import org.cef.misc.BoolRef
import org.cef.misc.IntRef
import org.cef.misc.StringRef
import org.cef.network.CefRequest
import org.cef.network.CefResponse
import java.io.InputStream
import java.util.UUID

/** Everything that touches JCEF lives here, so IDEs without the JCEF module never load these classes. */
internal object ChatBrowser {
    fun isSupported(): Boolean = JBCefApp.isSupported()

    fun install(project: Project, toolWindow: ToolWindow) {
        val browser = JBCefBrowser()
        val service = project.service<RiftProjectService>()
        service.view = JcefChatView(browser)

        var html = ""
        val jsQuery = JBCefJSQuery.create(browser as JBCefBrowserBase)
        jsQuery.addHandler { json ->
            service.onMessage(json)
            null
        }

        browser.jbCefClient.addRequestHandler(object : CefRequestHandlerAdapter() {
            override fun onBeforeBrowse(
                browser: CefBrowser,
                frame: CefFrame,
                request: CefRequest,
                userGesture: Boolean,
                isRedirect: Boolean
            ): Boolean {
                val url = request.url ?: ""
                if (url.startsWith("http://rift.local/") || url == "http://rift.local") {
                    return false
                }
                if (url.startsWith("http://") || url.startsWith("https://") || url.startsWith("mailto:")) {
                    BrowserUtil.browse(url)
                }
                return true
            }

            override fun getResourceRequestHandler(
                browser: CefBrowser,
                frame: CefFrame,
                request: CefRequest,
                isNavigation: Boolean,
                isDownload: Boolean,
                requestInitiator: String?,
                disableDefaultHandling: BoolRef?
            ): CefResourceRequestHandler? {
                val url = request.url ?: ""
                if (url.startsWith("http://rift.local/")) {
                    return object : CefResourceRequestHandlerAdapter() {
                        override fun getResourceHandler(
                            browser: CefBrowser,
                            frame: CefFrame,
                            request: CefRequest
                        ): CefResourceHandler {
                            return RiftResourceHandler(request.url, html)
                        }
                    }
                }
                return null
            }
        }, browser.cefBrowser)

        browser.jbCefClient.addLoadHandler(object : CefLoadHandlerAdapter() {
            override fun onLoadEnd(b: CefBrowser, frame: CefFrame, httpStatusCode: Int) {
                if (frame.isMain) {
                    injectTheme(browser)
                }
            }
        }, browser.cefBrowser)

        Theme.registerListeners(toolWindow.disposable) {
            injectTheme(browser)
            FileIcons.reset()
            service.post(JsonObject().apply { addProperty("t", "fileIconsReset") })
        }

        val nonce = UUID.randomUUID().toString().replace("-", "")
        val bodyClass = if (Theme.isDark()) "vscode-dark" else "vscode-light"
        val queryInject = jsQuery.inject("s")

        html = """
            <!doctype html>
            <html lang="en"><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src http://rift.local data:; style-src http://rift.local 'unsafe-inline'; script-src http://rift.local 'nonce-$nonce';">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <link rel="stylesheet" href="http://rift.local/style.css">
            <style id="rift-theme">${Theme.generateCss()}</style>
            </head>
            <body class="$bodyClass"><div id="app"></div>
            <script nonce="$nonce">
            window.riftHost = { postMessage: function(s) { $queryInject } };
            </script>
            <script nonce="$nonce" src="http://rift.local/webview.js"></script>
            </body></html>
        """.trimIndent()

        // loadHTML would navigate to file:///jbcefbrowser/…, which onBeforeBrowse blocks; serve the page from rift.local instead.
        browser.loadURL("http://rift.local/index.html")

        toolWindow.setTitleActions(listOf(
            RiftNewSessionAction(),
            RiftPickSessionAction()
        ))

        val content = ContentFactory.getInstance().createContent(browser.component, "", false)
        content.setDisposer(browser)
        toolWindow.contentManager.addContent(content)
    }

    private class RiftResourceHandler(private val url: String, private val html: String) : CefResourceHandlerAdapter() {
        private var data: ByteArray? = null
        private var offset = 0
        private var mimeType: String = "text/plain"

        override fun processRequest(request: CefRequest, callback: CefCallback): Boolean {
            if (url.substringBefore('?').substringBefore('#').let { it == "http://rift.local/" || it.endsWith("/index.html") }) {
                data = html.toByteArray(Charsets.UTF_8)
                mimeType = "text/html"
                callback.Continue()
                return true
            }
            val resourcePath = when {
                url.endsWith("/style.css") -> {
                    mimeType = "text/css; charset=utf-8"
                    "/webview/style.css"
                }
                url.endsWith("/webview.js") -> {
                    mimeType = "application/javascript; charset=utf-8"
                    "/webview/webview.js"
                }
                url.endsWith("/rift.svg") -> {
                    mimeType = "image/svg+xml"
                    "/webview/rift.svg"
                }
                else -> null
            }

            if (resourcePath != null) {
                val stream: InputStream? = javaClass.getResourceAsStream(resourcePath)
                if (stream != null) {
                    data = stream.use { it.readAllBytes() }
                }
            }

            callback.Continue()
            return true
        }

        override fun getResponseHeaders(response: CefResponse, responseLength: IntRef, redirectUrl: StringRef) {
            val bytes = data
            if (bytes != null) {
                response.status = 200
                response.mimeType = mimeType
                responseLength.set(bytes.size)
            } else {
                response.status = 404
                responseLength.set(0)
            }
        }

        override fun readResponse(dataOut: ByteArray, bytesToRead: Int, bytesRead: IntRef, callback: CefCallback): Boolean {
            val bytes = data
            if (bytes == null || offset >= bytes.size) {
                bytesRead.set(0)
                return false
            }
            val remaining = bytes.size - offset
            val toCopy = minOf(bytesToRead, remaining)
            System.arraycopy(bytes, offset, dataOut, 0, toCopy)
            offset += toCopy
            bytesRead.set(toCopy)
            return true
        }
    }

    private fun injectTheme(browser: JBCefBrowser) {
        val css = Theme.generateCss().replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", " ")
        val bodyClass = if (Theme.isDark()) "vscode-dark" else "vscode-light"
        val js = """
            (function() {
                var style = document.getElementById('rift-theme');
                if (!style) {
                    style = document.createElement('style');
                    style.id = 'rift-theme';
                    document.head.appendChild(style);
                }
                style.textContent = "$css";
                document.body.className = '$bodyClass';
            })();
        """.trimIndent()
        browser.cefBrowser.executeJavaScript(js, browser.cefBrowser.url ?: "http://rift.local/", 0)
    }

    private class JcefChatView(private val browser: JBCefBrowser) : ChatView {
        override fun deliver(json: String) {
            val escaped = Gson().toJson(json)
            val js = "window.postMessage(JSON.parse($escaped), '*');"
            browser.cefBrowser.executeJavaScript(js, browser.cefBrowser.url ?: "http://rift.local/", 0)
        }
    }
}
