package dev.rift.nativechat

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import com.intellij.openapi.Disposable
import com.intellij.openapi.components.service
import com.intellij.openapi.project.Project
import com.intellij.openapi.wm.ToolWindow
import com.intellij.ui.content.ContentFactory
import dev.rift.RiftNewSessionAction
import dev.rift.RiftPickSessionAction
import dev.rift.RiftProjectService
import androidx.compose.ui.awt.ComposePanel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.jetbrains.jewel.bridge.theme.SwingBridgeTheme

object NativeChat {
    fun install(project: Project, toolWindow: ToolWindow) {
        val service = project.service<RiftProjectService>()
        val state = ChatState()
        val rpc = Rpc { json -> service.onMessage(json) }
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
        val reducer = Reducer(state, rpc, scope)
        val view = NativeChatView(reducer)
        service.view = view

        toolWindow.setTitleActions(listOf(
            RiftNewSessionAction(),
            RiftPickSessionAction()
        ))

        var readyPosted = false
        val panel = ComposePanel().apply {
            setContent {
                SwingBridgeTheme {
                    LaunchedEffect(Unit) {
                        if (!readyPosted) {
                            readyPosted = true
                            rpc.postReady()
                        }
                    }
                    ChatRoot(state, reducer, project)
                }
            }
        }

        val content = ContentFactory.getInstance().createContent(panel, "", false)
        content.setDisposer(Disposable {
            scope.cancel()
            if (service.view === view) {
                service.view = null
            }
        })
        toolWindow.contentManager.addContent(content)
    }
}

@Composable
fun ChatRoot(
    state: ChatState,
    reducer: Reducer,
    project: Project? = null
) {
    val scope = rememberCoroutineScope()
    Column(modifier = Modifier.fillMaxSize()) {
        renderChrome(state, reducer)
        Box(modifier = Modifier.weight(1f)) {
            Transcript(
                state = state,
                reducer = reducer,
                project = project,
                onSelectStarter = { prompt ->
                    state.input = prompt
                }
            )
        }
        SubagentsStrip(state)
        renderWorking(state)
        Composer(
            state = state,
            reducer = reducer,
            scope = scope
        )
    }
}
