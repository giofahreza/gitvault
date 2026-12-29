package com.giofahreza.gitvault

import android.Manifest
import android.app.Activity
import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.Intent
import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Bundle
import android.provider.Settings
import android.view.autofill.AutofillManager
import android.service.autofill.Dataset
import android.view.autofill.AutofillId
import android.view.autofill.AutofillValue
import android.view.WindowManager
import android.widget.RemoteViews
import android.view.inputmethod.InputMethodManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import com.giofahreza.gitvault.ime.CredentialCacheManager
import com.giofahreza.gitvault.ime.CredentialMetadata
import com.google.gson.Gson
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import android.util.Log
import java.io.File
import java.util.UUID

class MainActivity : FlutterFragmentActivity() {
    private var notesWidgetMethodChannel: MethodChannel? = null

    companion object {
        private const val TAG = "MainActivity"
        private const val IME_CHANNEL = "com.giofahreza.gitvault/ime"
        private const val NOTES_VOICE_CHANNEL = "com.giofahreza.gitvault/notes_voice"
        private const val VOICE_PERMISSION_REQUEST_CODE = 8741
        const val ACTION_CREATE_NOTE = "com.giofahreza.gitvault.CREATE_NOTE"
        const val ACTION_OPEN_WIDGET_NOTE = "com.giofahreza.gitvault.OPEN_WIDGET_NOTE"
        const val ACTION_OPEN_WIDGET_COLLECTION = "com.giofahreza.gitvault.OPEN_WIDGET_COLLECTION"
        const val ACTION_DECRYPT_FOR_IME = "com.giofahreza.gitvault.DECRYPT_FOR_IME"
        const val EXTRA_NOTE_UUID = "gitvault_widget_note_uuid"
        const val EXTRA_COLLECTION_IDS = "gitvault_widget_collection_ids"
        const val EXTRA_REQUEST_TOKEN = "ime_request_token"
        const val EXTRA_UUID = "ime_uuid"
        const val EXTRA_FIELD = "ime_field"

        // Static reference to Flutter engine for IME credential requests
        @Volatile
        private var flutterEngineInstance: FlutterEngine? = null

        // Application context for starting activities when engine is null
        @Volatile
        var appContext: android.content.Context? = null

        // Pending IME decrypt when engine was null at request time
        @Volatile
        var pendingIMEToken: String? = null
        @Volatile
        var pendingIMEUuid: String? = null
        @Volatile
        var pendingIMEField: String? = null

        fun isEngineAvailable(): Boolean = flutterEngineInstance != null

        // Pending autofill request stored on cold start for Flutter to poll
        @Volatile var pendingAutofillPackage: String? = null
        @Volatile var pendingAutofillDomain: String? = null
        @Volatile var hasPendingAutofill: Boolean = false

        /**
         * Decrypt credential for IME after biometric authentication.
         * Called from SecureCredentialRequestActivity after successful auth.
         *
         * SECURITY: Only called after biometric auth passes in SecureCredentialRequestActivity.
         */
        fun decryptCredentialForIME(
            uuid: String,
            field: String,
            callback: (String?) -> Unit
        ) {
            val engine = flutterEngineInstance
            if (engine == null) {
                Log.e(TAG, "Flutter engine not initialized - cannot decrypt credential")
                callback(null)
                return
            }

            try {
                val channel = MethodChannel(engine.dartExecutor.binaryMessenger, IME_CHANNEL)

                channel.invokeMethod(
                    "getCredentialFieldForIME",
                    mapOf("uuid" to uuid, "field" to field),
                    object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            // Result is the decrypted credential string
                            val credential = result as? String

                            // DO NOT LOG THE ACTUAL CREDENTIAL
                            Log.d(TAG, "Credential decrypted: ${if (credential != null) "success" else "null"}")

                            callback(credential)
                        }

                        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                            Log.e(TAG, "Flutter returned error: $errorCode - $errorMessage")
                            callback(null)
                        }

                        override fun notImplemented() {
                            Log.e(TAG, "Method not implemented in Flutter")
                            callback(null)
                        }
                    }
                )
            } catch (e: Exception) {
                Log.e(TAG, "Error decrypting credential: ${e.message}", e)
                callback(null)
            }
        }
    }

    private val AUTOFILL_CHANNEL = "com.giofahreza.gitvault/autofill"
    private var autofillMethodChannel: MethodChannel? = null
    private var imeMethodChannel: MethodChannel? = null
    private var voiceRecorder: MediaRecorder? = null
    private var voiceRecordingFile: File? = null
    private var voicePlayer: MediaPlayer? = null
    private var voicePlaybackFile: File? = null
    private var pendingVoicePlaybackResult: MethodChannel.Result? = null
    private var pendingVoicePermissionResult: MethodChannel.Result? = null

    // Store autofill IDs when authentication is requested
    private var pendingUsernameId: AutofillId? = null
    private var pendingPasswordId: AutofillId? = null

    // IME credential cache manager
    private lateinit var credentialCacheManager: CredentialCacheManager
    private val gson = Gson()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Store static reference for IME credential decryption
        flutterEngineInstance = flutterEngine
        appContext = applicationContext

        credentialCacheManager = CredentialCacheManager(this)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.giofahreza.gitvault/notes_ocr"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "recognizeImage" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes == null || bytes.isEmpty()) {
                        result.error("invalid_image", "Image bytes are empty", null)
                    } else {
                        recognizeImageText(bytes, result)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            NOTES_VOICE_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startRecording" -> startVoiceRecording(result)
                "stopRecording" -> stopVoiceRecording(result)
                "cancelRecording" -> {
                    cancelVoiceRecording()
                    result.success(null)
                }
                "play" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val mimeType = call.argument<String>("mimeType") ?: "audio/mp4"
                    if (bytes == null || bytes.isEmpty()) {
                        result.error("invalid_audio", "Audio bytes are empty", null)
                    } else {
                        playVoice(bytes, mimeType, result)
                    }
                }
                "stopPlayback" -> {
                    stopVoicePlayback()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.giofahreza.gitvault/notes_reminder"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getLocalTimeZone" -> result.success(java.util.TimeZone.getDefault().id)
                else -> result.notImplemented()
            }
        }

        notesWidgetMethodChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.giofahreza.gitvault/notes_widget"
        )
        notesWidgetMethodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "pinWidget" -> {
                    val kind = call.argument<String>("kind")
                    val payload = call.argument<String>("payload")
                    if (kind !in setOf("single", "collection") || payload.isNullOrBlank()) {
                        result.error("invalid_widget_payload", "Widget data is missing", null)
                        return@setMethodCallHandler
                    }
                    if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.O) {
                        result.error(
                            "pin_widget_unsupported",
                            "Use the Android home-screen widget picker on this Android version",
                            null
                        )
                        return@setMethodCallHandler
                    }
                    val provider = if (kind == "single") {
                        NoteSingleWidgetProvider::class.java
                    } else {
                        NoteCollectionWidgetProvider::class.java
                    }
                    // requestPinAppWidget extras are for the launcher. Carry the encrypted
                    // note snapshot through the success callback, which also receives the
                    // newly assigned widget ID. A receiver can configure it without trying
                    // to start an activity from the background.
                    val callbackIntent = Intent(this, NoteWidgetPinReceiver::class.java).apply {
                        putExtra(NoteWidgetPayloadStore.EXTRA_PAYLOAD, payload)
                    }
                    val successCallback = PendingIntent.getBroadcast(
                        this,
                        android.os.SystemClock.elapsedRealtime().toInt(),
                        callbackIntent,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
                    )
                    val requested = android.appwidget.AppWidgetManager.getInstance(this)
                        .requestPinAppWidget(
                            android.content.ComponentName(this, provider),
                            null,
                            successCallback,
                        )
                    result.success(requested)
                }
                "updateNote" -> {
                    val uuid = call.argument<String>("uuid")
                    if (uuid.isNullOrBlank()) {
                        result.error("invalid_note_uuid", "Note id is missing", null)
                        return@setMethodCallHandler
                    }
                    NoteWidgetPayloadStore.updateNote(
                        this,
                        HomeWidgetNote(
                            uuid = uuid,
                            title = call.argument<String>("title") ?: "",
                            preview = call.argument<String>("preview") ?: "",
                            color = call.argument<Int>("color") ?: 0xFFFFFFFF.toInt(),
                        ),
                        call.argument<Boolean>("available") ?: true
                    )
                    result.success(null)
                }
                "consumeWidgetAction" -> {
                    val currentIntent = intent
                    val action = when (currentIntent?.action) {
                        ACTION_CREATE_NOTE -> mapOf("type" to "create")
                        ACTION_OPEN_WIDGET_NOTE -> {
                            val uuid = currentIntent.getStringExtra(EXTRA_NOTE_UUID)
                            if (uuid.isNullOrBlank()) null else mapOf(
                                "type" to "note",
                                "uuid" to uuid
                            )
                        }
                        ACTION_OPEN_WIDGET_COLLECTION -> mapOf(
                            "type" to "collection",
                            "ids" to currentIntent.getStringExtra(EXTRA_COLLECTION_IDS).orEmpty()
                        )
                        else -> null
                    }
                    if (action != null) setIntent(Intent(this, MainActivity::class.java))
                    result.success(action)
                }
                "consumeQuickCapture" -> {
                    val shouldCreateNote = intent?.action == ACTION_CREATE_NOTE
                    if (shouldCreateNote) {
                        setIntent(Intent(this, MainActivity::class.java))
                    }
                    result.success(shouldCreateNote)
                }
                else -> result.notImplemented()
            }
        }

        // Setup autofill channel
        autofillMethodChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            AUTOFILL_CHANNEL
        )

        // Set the channel for AutofillService to use
        GitVaultAutofillService.methodChannel = autofillMethodChannel

        autofillMethodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "enableAutofillService" -> {
                    enableAutofillService()
                    result.success(null)
                }
                "isAutofillServiceEnabled" -> {
                    val enabled = isAutofillServiceEnabled()
                    result.success(enabled)
                }
                "getPendingAutofillRequest" -> {
                    if (hasPendingAutofill) {
                        val data = mapOf(
                            "package" to pendingAutofillPackage,
                            "domain" to pendingAutofillDomain
                        )
                        hasPendingAutofill = false
                        pendingAutofillPackage = null
                        pendingAutofillDomain = null
                        Log.d(TAG, "Delivering pending autofill request to Flutter")
                        result.success(data)
                    } else {
                        result.success(null)
                    }
                }
                "provideAutofillData" -> {
                    val username = call.argument<String>("username")
                    val password = call.argument<String>("password")
                    setAutofillResult(username, password)
                    result.success(true)
                }
                "cancelAutofill" -> {
                    setResult(Activity.RESULT_CANCELED)
                    finish()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // Setup IME channel
        imeMethodChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            IME_CHANNEL
        )

        imeMethodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "updateCredentialCache" -> {
                    val metadataJson = call.argument<String>("metadata")
                    if (metadataJson != null) {
                        try {
                            updateCredentialCache(metadataJson)
                            result.success(true)
                        } catch (e: Exception) {
                            Log.e(TAG, "Failed to update credential cache: ${e.message}")
                            result.error("CACHE_ERROR", e.message, null)
                        }
                    } else {
                        result.error("INVALID_ARG", "metadata is null", null)
                    }
                }
                "getCredentialForIME" -> {
                    val uuid = call.argument<String>("uuid")
                    if (uuid != null) {
                        // This will be called by Flutter to provide a single credential
                        // The IME will receive the result and fill it
                        result.success(null)
                    } else {
                        result.error("INVALID_ARG", "uuid is null", null)
                    }
                }
                "isIMEEnabled" -> {
                    val enabled = isIMEEnabled()
                    result.success(enabled)
                }
                "openIMESettings" -> {
                    openIMESettings()
                    result.success(null)
                }
                "showKeyboardPicker" -> {
                    showKeyboardPicker()
                    result.success(null)
                }
                "setThemeMode" -> {
                    val mode = call.argument<String>("mode") ?: "system"
                    saveThemeMode(mode)
                    result.success(null)
                }
                "getCredentialFieldForIME" -> {
                    // This is called from SecureCredentialRequestActivity
                    // Flutter will handle the actual decryption
                    // Just forward the call to Flutter
                    result.success(null) // Will be handled by Flutter method channel
                }
                else -> result.notImplemented()
            }
        }

        // After engine and channels are set up, process any pending IME decrypt
        // Delay to allow Flutter/Dart side to initialize its method handlers
        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
            processPendingIMEDecrypt()
        }, 1000)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE
        )
        super.onCreate(savedInstanceState)
        purgeTemporaryVoiceFiles()

        // Check if this is an autofill authentication request
        if (intent?.getBooleanExtra("autofill_request", false) == true) {
            val packageName = intent?.getStringExtra("autofill_package")
            val domain = intent?.getStringExtra("autofill_domain")

            // Extract autofill IDs from intent (needed for setAutofillResult later)
            @Suppress("DEPRECATION")
            pendingUsernameId = intent?.getParcelableExtra("username_id")
            @Suppress("DEPRECATION")
            pendingPasswordId = intent?.getParcelableExtra("password_id")

            // Store for Flutter to poll — avoids cold-start timing race where
            // the Dart isolate hasn't registered its method handler yet.
            pendingAutofillPackage = packageName
            pendingAutofillDomain = domain
            hasPendingAutofill = true
            Log.d(TAG, "Autofill request stored for Flutter poll: pkg=$packageName, domain=$domain")
        }
    }

    private fun recognizeImageText(bytes: ByteArray, result: MethodChannel.Result) {
        Thread {
            var bitmap: Bitmap? = null
            var recognizer: TextRecognizer? = null
            try {
                val activeRecognizer =
                    TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
                recognizer = activeRecognizer
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
                    runOnUiThread {
                        activeRecognizer.close()
                        result.error("invalid_image", "Could not decode image", null)
                    }
                    return@Thread
                }

                val options = BitmapFactory.Options().apply {
                    inSampleSize = sampleSizeFor(bounds.outWidth, bounds.outHeight, 2560)
                }
                bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
                val decodedBitmap = bitmap
                if (decodedBitmap == null) {
                    runOnUiThread {
                        activeRecognizer.close()
                        result.error("invalid_image", "Could not decode image", null)
                    }
                    return@Thread
                }

                runOnUiThread {
                    activeRecognizer.process(InputImage.fromBitmap(decodedBitmap, 0))
                        .addOnSuccessListener { recognized ->
                            result.success(recognized.text.take(50000))
                            decodedBitmap.recycle()
                            activeRecognizer.close()
                        }
                        .addOnFailureListener { error ->
                            result.error("ocr_failed", error.message, null)
                            decodedBitmap.recycle()
                            activeRecognizer.close()
                        }
                }
            } catch (error: Exception) {
                bitmap?.recycle()
                runOnUiThread {
                    recognizer?.close()
                    result.error("ocr_failed", error.message, null)
                }
            }
        }.start()
    }

    private fun sampleSizeFor(width: Int, height: Int, maxDimension: Int): Int {
        var sampleSize = 1
        while (width / sampleSize > maxDimension || height / sampleSize > maxDimension) {
            sampleSize *= 2
        }
        return sampleSize
    }

    private fun startVoiceRecording(result: MethodChannel.Result) {
        if (voiceRecorder != null) {
            result.error("already_recording", "A voice note is already recording", null)
            return
        }
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            if (pendingVoicePermissionResult != null) {
                result.error("permission_pending", "Microphone permission is pending", null)
                return
            }
            pendingVoicePermissionResult = result
            requestPermissions(
                arrayOf(Manifest.permission.RECORD_AUDIO),
                VOICE_PERMISSION_REQUEST_CODE
            )
            return
        }
        createVoiceRecorder(result)
    }

    private fun createVoiceRecorder(result: MethodChannel.Result) {
        val output = File(cacheDir, "gitvault-voice-${UUID.randomUUID()}.m4a")
        val recorder = MediaRecorder()
        try {
            recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
            recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            recorder.setAudioSamplingRate(44100)
            recorder.setAudioEncodingBitRate(96000)
            recorder.setOutputFile(output.absolutePath)
            recorder.setMaxFileSize(30L * 1024 * 1024)
            recorder.prepare()
            recorder.start()
            voiceRecorder = recorder
            voiceRecordingFile = output
            result.success(null)
        } catch (error: Exception) {
            try {
                recorder.release()
            } catch (_: Exception) {
                // Release may fail if recorder setup never reached prepare.
            }
            output.delete()
            result.error("recording_start_failed", error.message, null)
        }
    }

    private fun stopVoiceRecording(result: MethodChannel.Result) {
        val recorder = voiceRecorder
        val output = voiceRecordingFile
        if (recorder == null || output == null) {
            result.error("not_recording", "No voice note is being recorded", null)
            return
        }
        voiceRecorder = null
        voiceRecordingFile = null
        try {
            try {
                recorder.stop()
            } catch (_: RuntimeException) {
                // A recorder that reached its platform size limit may already be stopped.
                if (!output.exists() || output.length() == 0L) {
                    throw IllegalStateException("Recording ended before audio was captured")
                }
            }
            val bytes = output.readBytes()
            recorder.release()
            output.delete()
            if (bytes.isEmpty()) {
                result.error("empty_recording", "No audio was recorded", null)
            } else {
                result.success(mapOf("bytes" to bytes, "mimeType" to "audio/mp4"))
            }
        } catch (error: Exception) {
            try {
                recorder.release()
            } catch (_: Exception) {
                // It may already have been released above.
            }
            output.delete()
            result.error("recording_stop_failed", error.message, null)
        }
    }

    private fun cancelVoiceRecording() {
        val recorder = voiceRecorder
        val output = voiceRecordingFile
        voiceRecorder = null
        voiceRecordingFile = null
        if (recorder != null) {
            try {
                recorder.stop()
            } catch (_: Exception) {
                // A cancelled or very short recording may not have valid samples.
            }
            try {
                recorder.release()
            } catch (_: Exception) {
                // The recorder may already have been released.
            }
        }
        output?.delete()
    }

    private fun playVoice(bytes: ByteArray, mimeType: String, result: MethodChannel.Result) {
        stopVoicePlayback()
        val extension = when {
            mimeType.contains("webm", ignoreCase = true) -> "webm"
            mimeType.contains("ogg", ignoreCase = true) -> "ogg"
            mimeType.contains("wav", ignoreCase = true) -> "wav"
            else -> "m4a"
        }
        val output = File(cacheDir, "gitvault-play-${UUID.randomUUID()}.$extension")
        val player = MediaPlayer()
        try {
            output.writeBytes(bytes)
            voicePlayer = player
            voicePlaybackFile = output
            pendingVoicePlaybackResult = result
            player.setOnCompletionListener { finishVoicePlayback() }
            player.setOnErrorListener { _, what, extra ->
                finishVoicePlayback(
                    "audio_playback_failed",
                    "Audio playback failed ($what/$extra)"
                )
                true
            }
            player.setOnPreparedListener { prepared ->
                if (voicePlayer === prepared) prepared.start()
            }
            player.setDataSource(output.absolutePath)
            player.prepareAsync()
        } catch (error: Exception) {
            try {
                player.release()
            } catch (_: Exception) {
                // Release may fail if the source was not configured.
            }
            output.delete()
            voicePlayer = null
            voicePlaybackFile = null
            pendingVoicePlaybackResult = null
            result.error("audio_playback_failed", error.message, null)
        }
    }

    private fun stopVoicePlayback() {
        finishVoicePlayback()
    }

    private fun purgeTemporaryVoiceFiles() {
        cacheDir.listFiles()
            ?.filter {
                it.name.startsWith("gitvault-voice-") ||
                    it.name.startsWith("gitvault-play-")
            }
            ?.forEach { it.delete() }
    }

    private fun finishVoicePlayback(errorCode: String? = null, errorMessage: String? = null) {
        val player = voicePlayer
        voicePlayer = null
        try {
            player?.release()
        } catch (_: Exception) {
            // MediaPlayer may already be in an error state.
        }
        voicePlaybackFile?.delete()
        voicePlaybackFile = null

        val result = pendingVoicePlaybackResult
        pendingVoicePlaybackResult = null
        if (result != null) {
            if (errorCode == null) result.success(null)
            else result.error(errorCode, errorMessage, null)
        }
    }

    @Suppress("DEPRECATION")
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != VOICE_PERMISSION_REQUEST_CODE) return

        val result = pendingVoicePermissionResult ?: return
        pendingVoicePermissionResult = null
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            createVoiceRecorder(result)
        } else {
            result.error("microphone_permission_denied", "Microphone permission was denied", null)
        }
    }

    override fun onDestroy() {
        cancelVoiceRecording()
        stopVoicePlayback()
        pendingVoicePermissionResult?.error(
            "activity_destroyed",
            "The app closed before recording could start",
            null
        )
        pendingVoicePermissionResult = null
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.action == ACTION_DECRYPT_FOR_IME) {
            Log.d(TAG, "onNewIntent: decrypt for IME request")
            processPendingIMEDecrypt()
        } else if (intent.action in setOf(
                ACTION_CREATE_NOTE,
                ACTION_OPEN_WIDGET_NOTE,
                ACTION_OPEN_WIDGET_COLLECTION,
            )) {
            notesWidgetMethodChannel?.invokeMethod("widgetActionReceived", null)
        }
    }

    private fun processPendingIMEDecrypt() {
        val token = pendingIMEToken ?: return
        val uuid = pendingIMEUuid ?: return
        val field = pendingIMEField ?: return

        pendingIMEToken = null
        pendingIMEUuid = null
        pendingIMEField = null

        Log.d(TAG, "Processing pending IME decrypt for token $token")

        val request = com.giofahreza.gitvault.ime.SecureCredentialBridge.getRequestDetails(token)
        if (request == null) {
            Log.w(TAG, "Pending IME decrypt: request expired or not found")
            return
        }

        decryptCredentialForIME(uuid, field) { credential ->
            Log.d(TAG, "Pending IME decrypt result: ${if (credential != null) "success" else "null"}")
            com.giofahreza.gitvault.ime.SecureCredentialBridge.deliverResult(token, credential)

            // The credential has been delivered to the IME. Move GitVault to the
            // background so the target app (e.g. Chrome) regains focus and the IME
            // can fill the credential into the correct input field.
            if (!isFinishing) {
                Log.d(TAG, "IME credential delivered; moving task to back")
                moveTaskToBack(true)
            }
        }
    }

    private fun enableAutofillService() {
        val autofillManager = getSystemService(AutofillManager::class.java)
        if (autofillManager != null && !autofillManager.hasEnabledAutofillServices()) {
            val intent = Intent(android.provider.Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE)
            intent.data = android.net.Uri.parse("package:$packageName")
            startActivity(intent)
        }
    }

    private fun isAutofillServiceEnabled(): Boolean {
        val autofillManager = getSystemService(AutofillManager::class.java)
        return autofillManager?.hasEnabledAutofillServices() == true
    }

    private fun setAutofillResult(username: String?, password: String?) {
        // Create a presentation for the dataset
        val presentation = RemoteViews(packageName, android.R.layout.simple_list_item_1).apply {
            setTextViewText(android.R.id.text1, "GitVault")
        }

        // Build the dataset with actual credentials
        val datasetBuilder = Dataset.Builder()

        if (pendingUsernameId != null && username != null) {
            datasetBuilder.setValue(
                pendingUsernameId!!,
                AutofillValue.forText(username),
                presentation
            )
        }

        if (pendingPasswordId != null && password != null) {
            datasetBuilder.setValue(
                pendingPasswordId!!,
                AutofillValue.forText(password),
                presentation
            )
        }

        // For dataset-level authentication (Dataset.setAuthentication), the reply must be
        // the Dataset directly — NOT wrapped in FillResponse.
        // Wrapping in FillResponse causes the framework to show the fill UI again instead
        // of filling the fields directly.
        val replyIntent = Intent().apply {
            putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, datasetBuilder.build())
        }

        setResult(Activity.RESULT_OK, replyIntent)
        finish()
    }

    /**
     * Update the encrypted credential metadata cache.
     * Receives JSON array of {uuid, title, url} and encrypts it with KeyStore.
     */
    private fun updateCredentialCache(metadataJson: String) {
        try {
            // Parse the JSON array
            val metadataList = mutableListOf<CredentialMetadata>()
            val jsonArray = com.google.gson.JsonParser.parseString(metadataJson).asJsonArray

            for (element in jsonArray) {
                val obj = element.asJsonObject
                metadataList.add(
                    CredentialMetadata(
                        uuid = obj.get("uuid")?.asString ?: "",
                        title = obj.get("title")?.asString ?: "",
                        url = if (obj.has("url") && !obj.get("url").isJsonNull) obj.get("url").asString else null,
                        group = if (obj.has("group") && !obj.get("group").isJsonNull) obj.get("group").asString else null,
                        hasTotpSecret = obj.get("hasTotpSecret")?.asBoolean ?: false,
                        totpSecret = if (obj.has("totpSecret") && !obj.get("totpSecret").isJsonNull) obj.get("totpSecret").asString else null
                    )
                )
            }

            // Get encryption cipher (with fresh IV, no auth needed for write)
            val cipher = credentialCacheManager.getCipherForEncryption()

            // Write encrypted cache
            credentialCacheManager.writeMetadataCache(metadataList, cipher)
            Log.d(TAG, "Credential cache updated: ${metadataList.size} entries")
        } catch (e: Exception) {
            Log.e(TAG, "Error updating credential cache: ${e.message}")
            throw e
        }
    }

    /** Save theme mode to SharedPreferences so the IME can read it without Flutter. */
    private fun saveThemeMode(mode: String) {
        getSharedPreferences("gitvault_ime_prefs", android.content.Context.MODE_PRIVATE)
            .edit().putString("theme_mode", mode).apply()
        Log.d(TAG, "Theme mode saved: $mode")
    }

    /**
     * Check if GitVault IME keyboard is enabled as the current input method.
     */
    private fun isIMEEnabled(): Boolean {
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        val currentImeId = Settings.Secure.getString(
            contentResolver,
            Settings.Secure.DEFAULT_INPUT_METHOD
        )
        return currentImeId?.contains("com.giofahreza.gitvault") ?: false
    }

    /**
     * Open the system IME settings page.
     */
    private fun openIMESettings() {
        startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))
    }

    /**
     * Show the keyboard picker to let user switch to GitVault IME.
     */
    private fun showKeyboardPicker() {
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        imm.showInputMethodPicker()
    }

}
