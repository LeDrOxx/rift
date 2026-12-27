package com.droxx.rift

import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

class MainActivity : FlutterFragmentActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rift/share").setMethodCallHandler { call, result ->
            if (call.method != "message") return@setMethodCallHandler result.notImplemented()
            try {
                share(call.argument<String>("plain")!!, call.argument<String>("chat")!!, call.argument<String>("html")!!)
                result.success(null)
            } catch (e: Exception) {
                result.error("share", "Couldn't open the share sheet", null)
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
                else -> result.notImplemented()
            }
        }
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
        startActivity(Intent.createChooser(send, null).putExtra(Intent.EXTRA_REPLACEMENT_EXTRAS, perApp))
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
