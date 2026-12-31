package com.droxx.rift

import android.app.AppOpsManager
import android.app.PictureInPictureParams
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Rect
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.provider.DocumentsContract
import android.util.Rational
import android.webkit.MimeTypeMap
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.RequiresApi
import androidx.core.content.FileProvider
import androidx.lifecycle.Lifecycle
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

class MainActivity : FlutterFragmentActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var pip: MethodChannel? = null
    private var pipArmed = false

    /** The downloaded file being saved, while the user picks where. */
    private var saving: Pair<File, MethodChannel.Result>? = null
    private val savePicker = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { saveTo(it.data?.data) }
    private var pipMinimal = false

    override fun onCreate(savedInstanceState: Bundle?) {
        // Android restores an app it closed in the background with the link that first opened it: an
        // old pairing link would open again, and hide the link (a widget's tile) being opened now.
        if (savedInstanceState != null) intent = Intent(Intent.ACTION_MAIN)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rift/lock").setMethodCallHandler { call, result ->
            // A biometric prompt made after the state is saved is dropped without an answer.
            if (call.method == "ready") result.success(lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) && !supportFragmentManager.isStateSaved)
            else result.notImplemented()
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rift/share").setMethodCallHandler { call, result ->
            if (call.method != "message") return@setMethodCallHandler result.notImplemented()
            try {
                share(call.argument<String>("plain")!!, call.argument<String>("chat")!!, call.argument<String>("html")!!)
                result.success(null)
            } catch (e: Exception) {
                result.error("share", "Couldn't open the share sheet", null)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rift/files").setMethodCallHandler { call, result ->
            if (call.method != "save") return@setMethodCallHandler result.notImplemented()
            save(File(call.arguments as String), result)
        }
        pip = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rift/pip").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "supported" -> result.success(pipAllowed())
                    "arm" -> {
                        pipArmed = call.arguments == true
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) setPictureInPictureParams(pipParams())
                        result.success(null)
                    }
                    // Flutter draws the window's content itself; only its shape matters here.
                    "update" -> {
                        val minimal = call.argument<Boolean>("minimal") == true
                        if (minimal != pipMinimal) {
                            pipMinimal = minimal
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) setPictureInPictureParams(pipParams())
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rift/widget").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "save" -> WidgetStore.save(applicationContext, call.arguments as String)
                    "clear" -> WidgetStore.clear(applicationContext)
                    else -> return@setMethodCallHandler result.notImplemented()
                }
                ActionsWidget.flashes.clear()
                ActionsWidget.refresh(applicationContext)
                // It may outlast the app being open.
                FollowRuns.schedule(applicationContext)
                result.success(null)
            } catch (e: Exception) {
                result.error("widget", "Couldn't update the widget", null)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rift/clipboard").setMethodCallHandler { call, result ->
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            when (call.method) {
                // Reading the clip description (not the clip) doesn't show Android's "pasted from" notice.
                "imageId" -> result.success(if (clipImageType(cm) != null) clipTime(cm) else null)
                "readImage" -> {
                    val uri = if (clipImageType(cm) != null) cm.primaryClip?.getItemAt(0)?.uri else null
                    if (uri == null) return@setMethodCallHandler result.success(null)
                    background(result) { contentResolver.openInputStream(uri)?.use { it.readBytes() }?.let(::compress) }
                }
                "compressImage" -> {
                    val bytes = call.arguments as? ByteArray ?: return@setMethodCallHandler result.success(null)
                    background(result) { compress(bytes) }
                }
                "writeImage" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val ext = when (call.argument<String>("type")) {
                        "image/png" -> "png"
                        "image/jpeg" -> "jpg"
                        "image/gif" -> "gif"
                        else -> null
                    }
                    if (bytes == null || ext == null) return@setMethodCallHandler result.error("image", "Couldn't copy the image", null)
                    background(result) {
                        copyImage(cm, bytes, ext)
                        null
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Asks where to keep [file] and copies it there. Answers false when the user backs out. */
    private fun save(file: File, result: MethodChannel.Result) {
        saving?.second?.success(false)
        saving = file to result
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream"
        try {
            savePicker.launch(Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType(type).putExtra(Intent.EXTRA_TITLE, file.name))
        } catch (e: Exception) {
            saving = null
            result.error("save", "This phone has no app to save files with", null)
        }
    }

    private fun saveTo(uri: Uri?) {
        val (file, result) = saving ?: return
        saving = null
        if (uri == null) return result.success(false)
        worker.execute {
            val error = try {
                contentResolver.openOutputStream(uri, "w")!!.use { out -> file.inputStream().use { it.copyTo(out) } }
                null
            } catch (e: Exception) {
                // Half a file is worse than none.
                runCatching { DocumentsContract.deleteDocument(contentResolver, uri) }
                e
            }
            main.post { if (error == null) result.success(true) else result.error("save", "Couldn't save the file. Is there enough space?", null) }
        }
    }

    /** Android 8+, unless the user turned floating windows off for Rift. */
    private fun pipAllowed(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || !packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) return false
        val ops = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
        @Suppress("DEPRECATION")
        return ops.checkOpNoThrow(AppOpsManager.OPSTR_PICTURE_IN_PICTURE, Process.myUid(), packageName) == AppOpsManager.MODE_ALLOWED
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun pipParams(): PictureInPictureParams = PictureInPictureParams.Builder().setAspectRatio(if (pipMinimal) Rational(2, 1) else Rational(6, 5)).apply {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            setAutoEnterEnabled(pipArmed)
            setSeamlessResizeEnabled(false)
        }
    }.build()

    /** Before Android 12, which opens the window by itself. */
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (!pipArmed || Build.VERSION.SDK_INT !in Build.VERSION_CODES.O until Build.VERSION_CODES.S) return
        try {
            enterPictureInPictureMode(pipParams())
        } catch (e: IllegalStateException) {
            // Turned off in the system settings meanwhile.
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pip?.invokeMethod("changed", isInPictureInPictureMode)
    }

    /**
     * Opens the share sheet. Each app gets the richest form it takes: HTML for email apps, `*bold*`
     * marks for WhatsApp, and plain text for the rest.
     */
    private fun share(plain: String, chat: String, html: String) {
        val send = Intent(Intent.ACTION_SEND)
            .setType("text/plain")
            .putExtra(Intent.EXTRA_TEXT, plain)
            .putExtra(Intent.EXTRA_HTML_TEXT, html)
        val marks = Bundle().apply { putString(Intent.EXTRA_TEXT, chat) }
        val perApp = Bundle().apply { for (app in listOf("com.whatsapp", "com.whatsapp.w4b")) putBundle(app, marks) }
        // Not the user leaving Rift: the floating chat window stays closed.
        startActivity(Intent.createChooser(send, null).putExtra(Intent.EXTRA_REPLACEMENT_EXTRAS, perApp).addFlags(Intent.FLAG_ACTIVITY_NO_USER_ACTION))
    }

    /**
     * The clipboard holds a link to the image, not the image, so it's kept in a file until the next
     * copy. The name is new each time: apps may cache what a link pointed to.
     */
    private fun copyImage(cm: ClipboardManager, bytes: ByteArray, ext: String) {
        val dir = File(cacheDir, "clipboard")
        val old = dir.listFiles().orEmpty()
        dir.mkdirs()
        val file = File(dir, "image-${System.currentTimeMillis()}.$ext")
        file.writeBytes(bytes)
        val uri = FileProvider.getUriForFile(this, "$packageName.clipboard", file)
        cm.setPrimaryClip(ClipData.newUri(contentResolver, "Image", uri))
        for (f in old) if (f != file) f.delete()
    }

    /** When the clip was copied, which tells one copy from the next. */
    private fun clipTime(cm: ClipboardManager): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) cm.primaryClipDescription?.timestamp ?: 0L else 0L

    private fun clipImageType(cm: ClipboardManager): String? {
        val d = cm.primaryClipDescription ?: return null
        return (0 until d.mimeTypeCount).map { d.getMimeType(it) }.firstOrNull { it.startsWith("image/") }
    }

    private fun background(result: MethodChannel.Result, work: () -> ByteArray?) {
        worker.execute {
            val out = try {
                Result.success(work())
            } catch (e: Exception) {
                Result.failure(e)
            }
            main.post {
                out.fold({ result.success(it) }, { result.error("image", it.message, null) })
            }
        }
    }

    /**
     * Same shape as the photo picker's output (long side ≤ 2048, JPEG 85%), so pasted and picked
     * images are the same size. Transparency is flattened onto white.
     */
    private fun compress(bytes: ByteArray): ByteArray? {
        val src = decode(bytes) ?: return null
        val scale = minOf(1f, MAX_SIDE / max(src.width, src.height).toFloat())
        val w = max(1, (src.width * scale).roundToInt())
        val h = max(1, (src.height * scale).roundToInt())
        val flat = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        Canvas(flat).apply {
            drawColor(Color.WHITE)
            drawBitmap(src, null, Rect(0, 0, w, h), null)
        }
        src.recycle()
        val out = ByteArrayOutputStream()
        flat.compress(Bitmap.CompressFormat.JPEG, 85, out)
        flat.recycle()
        return out.toByteArray()
    }

    /** Decodes at roughly the target size; ImageDecoder also applies EXIF rotation and reads HEIC. */
    private fun decode(bytes: ByteArray): Bitmap? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            return ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes))) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val s = minOf(1f, MAX_SIDE / max(info.size.width, info.size.height).toFloat())
                decoder.setTargetSize(max(1, (info.size.width * s).roundToInt()), max(1, (info.size.height * s).roundToInt()))
            }
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        var sample = 1
        while (max(bounds.outWidth, bounds.outHeight) / (sample * 2) >= MAX_SIDE) sample *= 2
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
    }

    companion object {
        private const val MAX_SIDE = 2048f
    }
}

/** Serves the copied image. Its own class, so it can't clash with a plugin's FileProvider. */
class ClipboardImageProvider : FileProvider()
