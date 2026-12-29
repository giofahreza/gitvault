package com.giofahreza.gitvault

import android.app.Activity
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.util.Base64
import android.view.View
import android.widget.RemoteViews
import com.google.gson.Gson
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log

internal data class HomeWidgetNote(
    val uuid: String = "",
    val title: String = "",
    val preview: String = "",
    val color: Int = 0xFFFFFFFF.toInt(),
)

internal data class HomeWidgetPayload(
    val kind: String = "",
    val title: String = "",
    val notes: List<HomeWidgetNote> = emptyList(),
)

internal object NoteWidgetPayloadStore {
    const val EXTRA_PAYLOAD = "com.giofahreza.gitvault.widget_payload"

    private const val PREFERENCES = "gitvault_note_widgets"
    private const val KEY_ALIAS = "gitvault_note_widget_payload_v1"
    private const val WIDGET_PREFIX = "widget_"
    private const val GCM_TAG_BITS = 128
    private const val IV_BYTES = 12

    private val gson = Gson()

    fun save(context: Context, widgetId: Int, json: String) {
        val encrypted = encrypt(context, json)
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
            .edit()
            .putString(widgetKey(widgetId), encrypted)
            .apply()
    }

    fun read(context: Context, widgetId: Int): HomeWidgetPayload? {
        val encoded = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
            .getString(widgetKey(widgetId), null) ?: return null
        return try {
            gson.fromJson(decrypt(context, encoded), HomeWidgetPayload::class.java)
        } catch (_: Exception) {
            null
        }
    }

    fun remove(context: Context, widgetId: Int) {
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
            .edit()
            .remove(widgetKey(widgetId))
            .apply()
    }

    fun updateNote(context: Context, note: HomeWidgetNote, available: Boolean) {
        val manager = AppWidgetManager.getInstance(context)
        updateSavedPayloads(
            context,
            manager,
            NoteSingleWidgetProvider::class.java,
        ) { payload ->
            if (payload.kind != "single" || payload.notes.none { it.uuid == note.uuid }) {
                payload
            } else {
                payload.copy(
                    notes = if (available) listOf(note) else emptyList(),
                )
            }
        }
        updateSavedPayloads(
            context,
            manager,
            NoteCollectionWidgetProvider::class.java,
        ) { payload ->
            if (payload.kind != "collection" || payload.notes.none { it.uuid == note.uuid }) {
                payload
            } else {
                payload.copy(
                    notes = if (available) {
                        payload.notes.map { current ->
                            if (current.uuid == note.uuid) note else current
                        }
                    } else {
                        payload.notes.filterNot { it.uuid == note.uuid }
                    },
                )
            }
        }
    }

    private fun updateSavedPayloads(
        context: Context,
        manager: AppWidgetManager,
        providerClass: Class<out AppWidgetProvider>,
        update: (HomeWidgetPayload) -> HomeWidgetPayload,
    ) {
        val provider = ComponentName(context, providerClass)
        for (widgetId in manager.getAppWidgetIds(provider)) {
            val current = read(context, widgetId) ?: continue
            val updated = update(current)
            if (updated != current) {
                save(context, widgetId, gson.toJson(updated))
                when (providerClass) {
                    NoteSingleWidgetProvider::class.java ->
                        NoteSingleWidgetProvider.update(context, manager, widgetId)
                    NoteCollectionWidgetProvider::class.java ->
                        NoteCollectionWidgetProvider.update(context, manager, widgetId)
                }
            }
        }
    }

    private fun encrypt(context: Context, value: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        val encrypted = cipher.doFinal(value.toByteArray(StandardCharsets.UTF_8))
        val packed = cipher.iv + encrypted
        return Base64.encodeToString(packed, Base64.NO_WRAP)
    }

    private fun decrypt(context: Context, encoded: String): String {
        val packed = Base64.decode(encoded, Base64.NO_WRAP)
        require(packed.size > IV_BYTES) { "Invalid widget payload" }
        val iv = packed.copyOfRange(0, IV_BYTES)
        val ciphertext = packed.copyOfRange(IV_BYTES, packed.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(GCM_TAG_BITS, iv))
        return String(cipher.doFinal(ciphertext), StandardCharsets.UTF_8)
    }

    private fun secretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = keyStore.getKey(KEY_ALIAS, null) as? SecretKey
        if (existing != null) return existing

        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            "AndroidKeyStore",
        )
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true)
                .build(),
        )
        return generator.generateKey()
    }

    private fun widgetKey(widgetId: Int) = "$WIDGET_PREFIX$widgetId"
}

class NoteWidgetPinReceiver : BroadcastReceiver() {
    companion object {
        private const val TAG = "NoteWidgetPin"
    }

    override fun onReceive(context: Context, intent: Intent) {
        val widgetId = intent.getIntExtra(
            AppWidgetManager.EXTRA_APPWIDGET_ID,
            AppWidgetManager.INVALID_APPWIDGET_ID,
        )
        val payload = intent.getStringExtra(NoteWidgetPayloadStore.EXTRA_PAYLOAD)
        if (widgetId == AppWidgetManager.INVALID_APPWIDGET_ID || payload.isNullOrBlank()) {
            return
        }

        val manager = AppWidgetManager.getInstance(context)
        val providerClassName = manager.getAppWidgetInfo(widgetId)?.provider?.className
        try {
            when (providerClassName) {
                NoteSingleWidgetProvider::class.java.name -> {
                    NoteWidgetPayloadStore.save(context, widgetId, payload)
                    NoteSingleWidgetProvider.update(context, manager, widgetId)
                }
                NoteCollectionWidgetProvider::class.java.name -> {
                    NoteWidgetPayloadStore.save(context, widgetId, payload)
                    NoteCollectionWidgetProvider.update(context, manager, widgetId)
                }
                else -> NoteWidgetPayloadStore.remove(context, widgetId)
            }
        } catch (error: Exception) {
            Log.e(TAG, "Could not save pinned widget id=$widgetId", error)
            NoteWidgetPayloadStore.remove(context, widgetId)
            when (providerClassName) {
                NoteSingleWidgetProvider::class.java.name ->
                    NoteSingleWidgetProvider.update(context, manager, widgetId)
                NoteCollectionWidgetProvider::class.java.name ->
                    NoteCollectionWidgetProvider.update(context, manager, widgetId)
            }
        }
    }
}

class NoteSingleWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        manager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        appWidgetIds.forEach { update(context, manager, it) }
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        appWidgetIds.forEach { NoteWidgetPayloadStore.remove(context, it) }
    }

    companion object {
        fun update(context: Context, manager: AppWidgetManager, widgetId: Int) {
            val payload = NoteWidgetPayloadStore.read(context, widgetId)
            val note = payload?.notes?.firstOrNull()
            val views = RemoteViews(context.packageName, R.layout.note_single_widget)
            views.setTextViewText(
                R.id.single_note_title,
                note?.title?.ifBlank { "Untitled note" } ?: "Note unavailable",
            )
            views.setTextViewText(
                R.id.single_note_preview,
                note?.preview?.ifBlank { "Open note in GitVault" }
                    ?: "Open GitVault to choose another note",
            )
            views.setInt(
                R.id.single_note_root,
                "setBackgroundColor",
                note?.color ?: 0xFFFFFFFF.toInt(),
            )
            views.setOnClickPendingIntent(
                R.id.single_note_root,
                note?.let { openNoteIntent(context, it.uuid, widgetId) }
                    ?: openCollectionIntent(context, "[]", widgetId),
            )
            manager.updateAppWidget(widgetId, views)
        }

        private fun openNoteIntent(context: Context, uuid: String, requestCode: Int) =
            PendingIntent.getActivity(
                context,
                requestCode,
                Intent(context, MainActivity::class.java).apply {
                    action = MainActivity.ACTION_OPEN_WIDGET_NOTE
                    putExtra(MainActivity.EXTRA_NOTE_UUID, uuid)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                },
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

        private fun openCollectionIntent(context: Context, ids: String, requestCode: Int) =
            PendingIntent.getActivity(
                context,
                requestCode,
                Intent(context, MainActivity::class.java).apply {
                    action = MainActivity.ACTION_OPEN_WIDGET_COLLECTION
                    putExtra(MainActivity.EXTRA_COLLECTION_IDS, ids)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                },
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
    }
}

class NoteCollectionWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        manager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        appWidgetIds.forEach { update(context, manager, it) }
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        appWidgetIds.forEach { NoteWidgetPayloadStore.remove(context, it) }
    }

    companion object {
        fun update(context: Context, manager: AppWidgetManager, widgetId: Int) {
            val payload = NoteWidgetPayloadStore.read(context, widgetId)
            val views = RemoteViews(context.packageName, R.layout.note_collection_widget)
            views.setTextViewText(
                R.id.collection_widget_title,
                payload?.title?.ifBlank { "Notes" } ?: "Notes",
            )
            val notes = payload?.notes.orEmpty().take(4)
            val rowIds = listOf(
                R.id.collection_note_1,
                R.id.collection_note_2,
                R.id.collection_note_3,
                R.id.collection_note_4,
            )
            rowIds.forEachIndexed { index, rowId ->
                val note = notes.getOrNull(index)
                views.setViewVisibility(rowId, if (note == null) View.GONE else View.VISIBLE)
                if (note != null) {
                    val title = note.title.ifBlank { "Untitled note" }
                    val text = note.preview.takeIf { it.isNotBlank() }
                        ?.let { "$title\n$it" }
                        ?: title
                    views.setTextViewText(rowId, text)
                    views.setInt(rowId, "setBackgroundColor", note.color)
                    views.setOnClickPendingIntent(
                        rowId,
                        PendingIntent.getActivity(
                            context,
                            widgetId * 8 + index,
                            Intent(context, MainActivity::class.java).apply {
                                action = MainActivity.ACTION_OPEN_WIDGET_NOTE
                                putExtra(MainActivity.EXTRA_NOTE_UUID, note.uuid)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                            },
                            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                        ),
                    )
                }
            }
            val ids = notes.map { it.uuid }
            views.setOnClickPendingIntent(
                R.id.collection_widget_root,
                PendingIntent.getActivity(
                    context,
                    widgetId * 8 + 7,
                    Intent(context, MainActivity::class.java).apply {
                        action = MainActivity.ACTION_OPEN_WIDGET_COLLECTION
                        putExtra(MainActivity.EXTRA_COLLECTION_IDS, Gson().toJson(ids))
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    },
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
            manager.updateAppWidget(widgetId, views)
        }
    }
}

class NoteWidgetConfigureActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val widgetId = intent.getIntExtra(
            AppWidgetManager.EXTRA_APPWIDGET_ID,
            AppWidgetManager.INVALID_APPWIDGET_ID,
        )
        val payload = intent.getStringExtra(NoteWidgetPayloadStore.EXTRA_PAYLOAD)
        if (widgetId == AppWidgetManager.INVALID_APPWIDGET_ID || payload.isNullOrBlank()) {
            setResult(RESULT_CANCELED)
            finish()
            return
        }

        try {
            NoteWidgetPayloadStore.save(this, widgetId, payload)
            val manager = AppWidgetManager.getInstance(this)
            when (manager.getAppWidgetInfo(widgetId)?.provider?.className) {
                NoteSingleWidgetProvider::class.java.name ->
                    NoteSingleWidgetProvider.update(this, manager, widgetId)
                NoteCollectionWidgetProvider::class.java.name ->
                    NoteCollectionWidgetProvider.update(this, manager, widgetId)
                else -> {
                    NoteWidgetPayloadStore.remove(this, widgetId)
                    setResult(RESULT_CANCELED)
                    finish()
                    return
                }
            }
            setResult(RESULT_OK, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId))
        } catch (_: Exception) {
            NoteWidgetPayloadStore.remove(this, widgetId)
            setResult(RESULT_CANCELED)
        }
        finish()
    }
}
