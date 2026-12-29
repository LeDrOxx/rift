package com.droxx.rift

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import kotlin.concurrent.thread

/** Home screen widget: the actions marked "Show in the home screen widget", one tap each. */
class ActionsWidget : AppWidgetProvider() {
    override fun onUpdate(c: Context, m: AppWidgetManager, ids: IntArray) = ids.forEach { draw(c, m, it) }

    override fun onAppWidgetOptionsChanged(c: Context, m: AppWidgetManager, id: Int, options: Bundle) = draw(c, m, id)

    companion object {
        private const val COLUMNS = 4

        /** What a tile says instead of its name, while and shortly after it runs. */
        val status = ConcurrentHashMap<String, String>()

        fun refresh(c: Context) {
            val m = AppWidgetManager.getInstance(c)
            m.getAppWidgetIds(ComponentName(c, ActionsWidget::class.java)).forEach { draw(c, m, it) }
        }

        private fun draw(c: Context, m: AppWidgetManager, id: Int) {
            val config = WidgetStore.load(c)
            val o = m.getAppWidgetOptions(id)
            val width = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 250)
            // Portrait: the widget is as tall as MAX_HEIGHT says.
            val height = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 110)
            val columns = (width / 64).coerceIn(1, COLUMNS)
            val rows = (height / 72).coerceIn(1, 8 / columns)

            val root = RemoteViews(c.packageName, R.layout.actions_widget)
            root.removeAllViews(R.id.rows)
            val tiles = config?.tiles.orEmpty().take(columns * rows)
            root.setViewVisibility(R.id.empty, if (tiles.isEmpty()) View.VISIBLE else View.GONE)
            root.setViewVisibility(R.id.rows, if (tiles.isEmpty()) View.GONE else View.VISIBLE)
            root.setOnClickPendingIntent(R.id.empty, open(c, "rift://actions"))
            for (line in tiles.chunked(columns)) {
                val row = RemoteViews(c.packageName, R.layout.actions_widget_row)
                for (t in line) row.addView(R.id.row, tile(c, t))
                // Keep tiles the same width in a row that isn't full.
                if (tiles.size > columns) repeat(columns - line.size) { row.addView(R.id.row, RemoteViews(c.packageName, R.layout.actions_widget_gap)) }
                root.addView(R.id.rows, row)
            }
            m.updateAppWidget(id, root)
        }

        private fun tile(c: Context, t: WidgetTile) = RemoteViews(c.packageName, R.layout.actions_widget_tile).apply {
            val note = status[t.id]
            setImageViewResource(R.id.icon, icon(t.icon))
            setTextViewText(R.id.name, note ?: t.name)
            setContentDescription(R.id.tile, if (note == null) t.name else "${t.name}, $note")
            setOnClickPendingIntent(
                R.id.tile,
                if (t.open) {
                    open(c, "rift://action/${Uri.encode(t.id)}")
                } else {
                    // The id is in the data as well: PendingIntents that differ only in extras are the same one.
                    val run = Intent(c, RunActionReceiver::class.java).setData(Uri.parse("rift://run/${Uri.encode(t.id)}")).putExtra("id", t.id)
                    PendingIntent.getBroadcast(c, 0, run, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
                },
            )
        }

        private fun open(c: Context, link: String): PendingIntent {
            val i = Intent(Intent.ACTION_VIEW, Uri.parse(link), c, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            return PendingIntent.getActivity(c, 0, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }

        // Named one by one so release builds don't strip them as unused.
        private fun icon(name: String): Int = when (name) {
            "terminal" -> R.drawable.ic_action_terminal
            "play" -> R.drawable.ic_action_play
            "refresh" -> R.drawable.ic_action_refresh
            "trash" -> R.drawable.ic_action_trash
            "wrench" -> R.drawable.ic_action_wrench
            "cloud-upload" -> R.drawable.ic_action_cloud_upload
            "cloud-download" -> R.drawable.ic_action_cloud_download
            "archive" -> R.drawable.ic_action_archive
            "folder" -> R.drawable.ic_action_folder
            "globe" -> R.drawable.ic_action_globe
            "external-link" -> R.drawable.ic_action_external_link
            "layers" -> R.drawable.ic_action_layers
            "shield" -> R.drawable.ic_action_shield
            "camera" -> R.drawable.ic_action_camera
            "bell" -> R.drawable.ic_action_bell
            "home" -> R.drawable.ic_action_home
            "lock" -> R.drawable.ic_action_lock
            "monitor" -> R.drawable.ic_action_monitor
            "power" -> R.drawable.ic_action_power
            "volume" -> R.drawable.ic_action_volume
            "volume-minus" -> R.drawable.ic_action_volume_minus
            "volume-plus" -> R.drawable.ic_action_volume_plus
            "volume-off" -> R.drawable.ic_action_volume_off
            else -> R.drawable.ic_action_bolt
        }
    }
}

/** Runs a tapped tile. Not exported: only the widget's own PendingIntents reach it. */
class RunActionReceiver : BroadcastReceiver() {
    override fun onReceive(c: Context, intent: Intent) {
        val id = intent.getStringExtra("id") ?: return
        // A second tap while the first is still on its way.
        if (ActionsWidget.status.putIfAbsent(id, "Running…") == "Running…") return
        ActionsWidget.status[id] = "Running…"
        val app = c.applicationContext
        ActionsWidget.refresh(app)
        val pending = goAsync()
        thread {
            try {
                // Sent once, never retried: the computer may have run it even if the answer got lost.
                val (text, ok) = post(app, id)
                ActionsWidget.status[id] = text
                ActionsWidget.refresh(app)
                if (ok) {
                    Thread.sleep(2000)
                    ActionsWidget.status.remove(id, text)
                    ActionsWidget.refresh(app)
                }
            } finally {
                pending.finish()
            }
        }
    }

    /** What to show, and whether it went well. */
    private fun post(c: Context, id: String): Pair<String, Boolean> {
        val config = WidgetStore.load(c) ?: return "Open Rift" to false
        return try {
            val (code, reply) = send(config, JSONObject().put("id", id).toString().toByteArray())
            when (code) {
                200 -> {
                    val r = JSONObject(reply)
                    when (r.optString("state")) {
                        // Controls say what they left behind ("Muted").
                        "done" -> r.optString("result").ifEmpty { "Done" } to true
                        "running" -> "Started" to true
                        "stopped" -> "Stopped" to true
                        else -> "Failed" to false
                    }
                }
                429 -> "Wait a minute" to false
                else -> "Open Rift" to false
            }
        } catch (_: Exception) {
            "Offline" to false // a tile is too narrow for more
        }
    }

    /**
     * POSTs over a socket of its own, to the Tailscale IP when it's known (like the app: the name may
     * not resolve). TLS still asks for, and checks, the certificate of the real host name.
     */
    private fun send(config: WidgetConfig, body: ByteArray): Pair<Int, String> {
        val url = URL(config.url)
        val secure = url.protocol == "https"
        val port = if (url.port != -1) url.port else url.defaultPort
        val plain = Socket()
        plain.use {
            plain.connect(InetSocketAddress(config.ip ?: url.host, port), 4000)
            plain.soTimeout = 8000 // the agent answers within 6 s
            val socket = if (!secure) plain else (SSLSocketFactory.getDefault() as SSLSocketFactory).createSocket(plain, url.host, port, true).also {
                (it as SSLSocket).sslParameters = it.sslParameters.apply { endpointIdentificationAlgorithm = "HTTPS" }
                it.startHandshake()
            }
            socket.use {
                // HTTP/1.0: the reply ends with the connection and is never chunked.
                val head = "POST ${url.path} HTTP/1.0\r\nHost: ${url.authority}\r\nAuthorization: Bearer ${config.token}\r\nContent-Type: application/json\r\nContent-Length: ${body.size}\r\n\r\n"
                socket.getOutputStream().apply {
                    write(head.toByteArray() + body)
                    flush()
                }
                val reply = socket.getInputStream().readBytes().decodeToString()
                return reply.substringBefore("\r\n").split(" ")[1].toInt() to reply.substringAfter("\r\n\r\n", "")
            }
        }
    }
}
