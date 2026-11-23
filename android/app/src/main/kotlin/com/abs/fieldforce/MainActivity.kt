package com.abs.fieldforce

import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // "ff/whatsapp":
        //  - sendFile: a PDF from the cache's ledgers folder straight into one WhatsApp chat.
        //  - saveToDownloads: a file (report, PDF) into the phone's Downloads folder, where Files shows it.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ff/whatsapp").setMethodCallHandler { call, result ->
            when (call.method) {
                "sendFile" -> {
                    val path = call.argument<String>("path")
                    val phone = call.argument<String>("phone")
                    val text = call.argument<String>("text")
                    result.success(path != null && phone != null && sendFile(File(path), phone, text))
                }
                "saveToDownloads" -> {
                    val name = call.argument<String>("name")
                    val bytes = call.argument<ByteArray>("bytes")
                    val mime = call.argument<String>("mime") ?: "application/pdf"
                    if (name == null || bytes == null) {
                        result.success(false)
                    } else {
                        try {
                            result.success(saveToDownloads(name, bytes, mime))
                        } catch (e: Exception) {
                            result.error("save_failed", e.message, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Writes [bytes] as [name] into Downloads. Android 10 and later go through MediaStore (no storage
     *  permission needed); older phones write the file directly. */
    private fun saveToDownloads(name: String, bytes: ByteArray, mime: String): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = contentResolver
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, mime)
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: return false
            val stream = resolver.openOutputStream(uri)
            if (stream == null) {
                resolver.delete(uri, null, null)
                return false
            }
            stream.use { it.write(bytes) }
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return true
        }
        @Suppress("DEPRECATION")
        val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        dir.mkdirs()
        File(dir, name).writeBytes(bytes)
        return true
    }

    /** Opens the chat with [phone] (digits with the country code) with the file attached, in WhatsApp
     *  or else WhatsApp Business. False when neither is installed, so the app can share another way. */
    private fun sendFile(file: File, phone: String, text: String?): Boolean {
        if (!file.exists()) return false
        val uri = FileProvider.getUriForFile(this, "$packageName.ledger_files", file)
        for (app in listOf("com.whatsapp", "com.whatsapp.w4b")) {
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = "application/pdf"
                setPackage(app)
                putExtra(Intent.EXTRA_STREAM, uri)
                if (text != null) putExtra(Intent.EXTRA_TEXT, text)
                // WhatsApp's way to pick the chat: the number as its "jid".
                putExtra("jid", "$phone@s.whatsapp.net")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            try {
                startActivity(intent)
                return true
            } catch (_: ActivityNotFoundException) {
                // Not installed: try the next one.
            }
        }
        return false
    }
}
