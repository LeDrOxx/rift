package com.droxx.rift

import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.PersistableBundle
import android.os.SystemClock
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

    /** What a tile says about its last tap for a while: [text] instead of its name, or a check mark. */
    data class Flash(val text: String?, val problem: Boolean = false)

    companion object {
        private const val COLUMNS = 4

        val flashes = ConcurrentHashMap<String, Flash>()

        /** Shows how a run ended, for a moment unless it is a problem. Blocks meanwhile. */
        fun flash(c: Context, id: String, f: Flash) {
            flashes[id] = f
            refresh(c)
            if (f.problem) return
            Thread.sleep(2000)
            if (flashes.remove(id, f)) refresh(c)
        }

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
            val marks = WidgetStore.marks(c)
            root.setViewVisibility(R.id.empty, if (tiles.isEmpty()) View.VISIBLE else View.GONE)
            root.setViewVisibility(R.id.rows, if (tiles.isEmpty()) View.GONE else View.VISIBLE)
            root.setOnClickPendingIntent(R.id.empty, open(c, "rift://actions"))
            for (line in tiles.chunked(columns)) {
                val row = RemoteViews(c.packageName, R.layout.actions_widget_row)
                for (t in line) row.addView(R.id.row, tile(c, t, marks[t.id]))
                // Keep tiles the same width in a row that isn't full.
                if (tiles.size > columns) repeat(columns - line.size) { row.addView(R.id.row, RemoteViews(c.packageName, R.layout.actions_widget_gap)) }
                root.addView(R.id.rows, row)
            }
            m.updateAppWidget(id, root)
        }

        private fun tile(c: Context, t: WidgetTile, mark: String?) = RemoteViews(c.packageName, R.layout.actions_widget_tile).apply {
            val flash = flashes[t.id]
            val note = flash?.text
            val worked = flash != null && note == null
            setImageViewResource(R.id.icon, icon(t.icon))
            setTextViewText(R.id.name, note ?: t.name)
            setContentDescription(R.id.tile, listOfNotNull(t.name, note ?: if (worked) "done" else mark).joinToString())
            setViewVisibility(R.id.mark, if (worked || mark != null) View.VISIBLE else View.GONE)
            setImageViewResource(R.id.mark, if (worked) R.drawable.ic_action_check else R.drawable.widget_dot)
            setInt(R.id.mark, "setColorFilter", if (mark == "failed" && !worked) 0xFFEF6B6B.toInt() else 0xFF7FC89A.toInt())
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
        if (!sending.add(id)) return
        val app = c.applicationContext
        val before = WidgetStore.marks(app)[id]
        ActionsWidget.flashes.remove(id)
        WidgetStore.mark(app, id, "running")
        ActionsWidget.refresh(app)
        val pending = goAsync()
        thread {
            try {
                run(app, id, before)
            } finally {
                sending.remove(id)
                pending.finish()
            }
        }
    }

    private fun run(c: Context, id: String, before: String?) {
        // Sent once, never retried: the computer may have run it even if the answer got lost.
        val (code, r) = try {
            WidgetClient.post(c, "run", JSONObject().put("id", id), 8000) // answered within 6 s
        } catch (_: Exception) {
            WidgetStore.mark(c, id, before)
            return ActionsWidget.flash(c, id, ActionsWidget.Flash("Offline", problem = true)) // a tile is too narrow for more
        }
        val state = if (code == 200) r.optString("state") else null
        WidgetStore.mark(c, id, if (state == "running" || state == "failed") state else if (state == null) before else null)
        when (state) {
            // Controls say what they left behind ("Muted").
            "done" -> ActionsWidget.flash(c, id, ActionsWidget.Flash(r.optString("result").ifEmpty { null }))
            null -> ActionsWidget.flash(c, id, ActionsWidget.Flash(if (code == 429) "Wait a minute" else "Open Rift", problem = true))
            else -> ActionsWidget.refresh(c)
        }
        if (state == "running") FollowRuns.schedule(c)
    }

    companion object {
        private val sending: MutableSet<String> = ConcurrentHashMap.newKeySet()
    }
}

/**
 * Follows scripts that outlast a tap (a receiver only gets 10 s), so their dot goes away when they
 * end. Closely for the first minutes, then with a look every quarter of an hour.
 */
class FollowRuns : JobService() {
    @Volatile
    private var stopped = false

    override fun onStartJob(p: JobParameters): Boolean {
        thread {
            val closely = p.extras.getInt("closely") == 1
            val until = SystemClock.elapsedRealtime() + 8 * 60_000
            var failures = 0
            while (!stopped) {
                try {
                    if (!check(applicationContext, if (closely) 25 else 0)) break
                    failures = 0
                } catch (_: Exception) {
                    // Offline: the dots stay until the computer can be asked.
                    failures++
                    if (closely && failures < 3) Thread.sleep(5000)
                }
                if (!closely || failures >= 3 || SystemClock.elapsedRealtime() > until) {
                    if (!stopped) schedule(applicationContext, closely = false)
                    break
                }
            }
            if (!stopped) jobFinished(p, false)
        }
        return true
    }

    override fun onStopJob(p: JobParameters): Boolean {
        stopped = true
        return true
    }

    companion object {
        private const val ID = 7878

        fun schedule(c: Context, closely: Boolean = true) {
            if (WidgetStore.marks(c).none { it.value == "running" }) return
            val job = JobInfo.Builder(ID, ComponentName(c, FollowRuns::class.java))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setExtras(PersistableBundle().apply { putInt("closely", if (closely) 1 else 0) })
                .setMinimumLatency(if (closely) 0 else 15 * 60_000L)
                .build()
            c.getSystemService(JobScheduler::class.java).schedule(job)
        }

        /** Waits up to [seconds] for a running action to end, and marks what changed. False: none runs any more. */
        private fun check(c: Context, seconds: Int): Boolean {
            val running = WidgetStore.marks(c).filterValues { it == "running" }.keys
            if (running.isEmpty()) return false
            val (code, r) = WidgetClient.post(c, "state", JSONObject().put("id", running.first()).put("wait", seconds), (seconds + 6) * 1000)
            val runs = if (code == 200) r.optJSONObject("runs") else null
            var worked = emptyList<String>()
            for (id in running) {
                val state = runs?.optString(id)
                if (state == "running") continue
                WidgetStore.mark(c, id, if (state == "failed") "failed" else null)
                if (state == "done") worked = worked + id
            }
            ActionsWidget.refresh(c)
            worked.forEach { ActionsWidget.flash(c, it, ActionsWidget.Flash(null)) }
            return WidgetStore.marks(c).any { it.value == "running" }
        }
    }
}

object WidgetClient {
    /**
     * POSTs over a socket of its own, to the Tailscale IP when it's known (like the app: the name may
     * not resolve). TLS still asks for, and checks, the certificate of the real host name.
     */
    fun post(c: Context, what: String, json: JSONObject, timeout: Int): Pair<Int, JSONObject> {
        val config = WidgetStore.load(c) ?: return 401 to JSONObject()
        val body = json.toString().toByteArray()
        val url = URL(config.url)
        // The address the app gives ends in /actions/run.
        val path = url.path.substringBeforeLast('/') + "/$what"
        val secure = url.protocol == "https"
        val port = if (url.port != -1) url.port else url.defaultPort
        val plain = Socket()
        plain.use {
            plain.connect(InetSocketAddress(config.ip ?: url.host, port), 4000)
            plain.soTimeout = timeout
            val socket = if (!secure) plain else (SSLSocketFactory.getDefault() as SSLSocketFactory).createSocket(plain, url.host, port, true).also {
                (it as SSLSocket).sslParameters = it.sslParameters.apply { endpointIdentificationAlgorithm = "HTTPS" }
                it.startHandshake()
            }
            socket.use {
                // HTTP/1.0: the reply ends with the connection and is never chunked.
                val head = "POST $path HTTP/1.0\r\nHost: ${url.authority}\r\nAuthorization: Bearer ${config.token}\r\nContent-Type: application/json\r\nContent-Length: ${body.size}\r\n\r\n"
                socket.getOutputStream().apply {
                    write(head.toByteArray() + body)
                    flush()
                }
                val reply = socket.getInputStream().readBytes().decodeToString()
                val code = reply.substringBefore("\r\n").split(" ")[1].toInt()
                return code to if (code == 200) JSONObject(reply.substringAfter("\r\n\r\n")) else JSONObject()
            }
        }
    }
}
