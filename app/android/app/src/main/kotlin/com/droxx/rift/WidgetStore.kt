package com.droxx.rift

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** One tile of the home screen widget. [open]: it opens Rift instead of running on its own. */
data class WidgetTile(val id: String, val name: String, val icon: String, val open: Boolean)

/** [ip]: the computer's Tailscale IP, when known. */
data class WidgetConfig(val url: String, val ip: String?, val token: String, val tiles: List<WidgetTile>)

/**
 * What the app hands the widget (`WidgetBridge` in Dart). It holds the widget's own token, so it is
 * encrypted with a key that never leaves the Android Keystore.
 */
object WidgetStore {
    private const val ALIAS = "rift-widget"
    private const val PREFS = "rift_widget"

    private fun prefs(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(
                KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .build(),
            )
            generateKey()
        }
    }

    fun save(c: Context, json: String) {
        val tiles = JSONObject(json).getJSONArray("tiles")
        parse(json) // refuse anything the widget couldn't read back
        val marks = (0 until tiles.length()).map { tiles.getJSONObject(it) }.filter { it.has("run") }.associate { it.getString("id") to it.getString("run") }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        val data = cipher.iv + cipher.doFinal(json.toByteArray())
        prefs(c).edit().putString("config", Base64.encodeToString(data, Base64.NO_WRAP)).putString("marks", JSONObject(marks).toString()).apply()
    }

    /** Actions that are `running` or `failed`, by id: from the app, then from what the widget finds out. */
    @Synchronized
    fun marks(c: Context): Map<String, String> = try {
        JSONObject(prefs(c).getString("marks", null) ?: "{}").let { j -> j.keys().asSequence().associateWith { j.getString(it) } }
    } catch (_: Exception) {
        emptyMap()
    }

    @Synchronized
    fun mark(c: Context, id: String, mark: String?) {
        val next = if (mark == null) marks(c) - id else marks(c) + (id to mark)
        prefs(c).edit().putString("marks", JSONObject(next).toString()).apply()
    }

    fun clear(c: Context) = prefs(c).edit().clear().apply()

    fun load(c: Context): WidgetConfig? = try {
        prefs(c).getString("config", null)?.let {
            val data = Base64.decode(it, Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, data, 0, 12)) }
            parse(String(cipher.doFinal(data, 12, data.size - 12)))
        }
    } catch (_: Exception) {
        // Restored to another phone, whose Keystore doesn't have the key: opening Rift fixes it.
        null
    }

    private fun parse(json: String): WidgetConfig {
        val j = JSONObject(json)
        val tiles = j.getJSONArray("tiles")
        return WidgetConfig(
            j.getString("url"),
            j.optString("ip").ifEmpty { null },
            j.getString("token"),
            List(tiles.length()) { i -> tiles.getJSONObject(i).run { WidgetTile(getString("id"), getString("name"), getString("icon"), getBoolean("open")) } },
        )
    }
}
