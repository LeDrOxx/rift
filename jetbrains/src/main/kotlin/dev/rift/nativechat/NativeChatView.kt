package dev.rift.nativechat

import com.google.gson.Gson
import com.google.gson.JsonObject
import com.intellij.openapi.application.ApplicationManager
import dev.rift.ChatView

class NativeChatView(val reducer: Reducer) : ChatView {
    override fun deliver(json: String) {
        val msg = try {
            Gson().fromJson(json, JsonObject::class.java)
        } catch (_: Exception) {
            return
        }
        val app = ApplicationManager.getApplication()
        if (app != null) {
            if (app.isDispatchThread) {
                reducer.onHostMessage(msg)
            } else {
                app.invokeLater {
                    reducer.onHostMessage(msg)
                }
            }
        } else {
            reducer.onHostMessage(msg)
        }
    }
}
