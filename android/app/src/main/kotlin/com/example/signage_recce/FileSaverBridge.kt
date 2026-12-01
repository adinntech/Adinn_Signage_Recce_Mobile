package com.example.signage_recce

import android.annotation.TargetApi
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Saves a generated file where the user can find it.
 *
 * Method channel `adinn/files`:
 * * `saveToDownloads` {bytes, name, mime} -> {uri, name, displayPath}
 *   Android 10+ (API 29+): public Download/AdinnRecce through MediaStore.Downloads,
 *   no storage permission needed. Older phones: the app's own external
 *   "Download/AdinnRecce" folder (no permission, visible under
 *   Android/data/<package>/files). A name that already exists gets " (1)",
 *   " (2)" ... so earlier reports are never overwritten.
 * * `openFile` {uri, mime} -> true (opens a viewer app for a saved file)
 */
class FileSaverBridge(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private val main = Handler(Looper.getMainLooper())

    init {
        MethodChannel(messenger, "adinn/files").setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "saveToDownloads" -> {
                val bytes = call.argument<ByteArray>("bytes")
                val name = call.argument<String>("name")
                val mime = call.argument<String>("mime") ?: "application/pdf"
                if (bytes == null || name.isNullOrBlank()) {
                    result.error("bad_args", "File bytes and name are required.", null)
                    return
                }
                // Disk work off the UI thread; the reply goes back on it.
                Thread {
                    try {
                        val out = save(bytes, name, mime)
                        main.post { result.success(out) }
                    } catch (e: Exception) {
                        main.post { result.error("save_failed", e.message ?: e.toString(), null) }
                    }
                }.start()
            }
            "openFile" -> {
                val uri = call.argument<String>("uri")
                val mime = call.argument<String>("mime") ?: "application/pdf"
                if (uri.isNullOrBlank()) {
                    result.success(false)
                    return
                }
                try {
                    val intent = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(Uri.parse(uri), mime)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    activity.startActivity(intent)
                    result.success(true)
                } catch (e: ActivityNotFoundException) {
                    result.success(false)
                } catch (e: Exception) {
                    result.error("open_failed", e.message ?: e.toString(), null)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun save(bytes: ByteArray, name: String, mime: String): Map<String, String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) saveMediaStore(bytes, name, mime)
        else saveAppFolder(bytes, name)

    @TargetApi(Build.VERSION_CODES.Q)
    private fun saveMediaStore(bytes: ByteArray, wanted: String, mime: String): Map<String, String> {
        val resolver = activity.contentResolver
        val collection = MediaStore.Downloads.EXTERNAL_CONTENT_URI
        val relative = "${Environment.DIRECTORY_DOWNLOADS}/$FOLDER/"
        val name = freeName(wanted) { candidate ->
            resolver.query(
                collection,
                arrayOf(MediaStore.Downloads._ID),
                "${MediaStore.Downloads.DISPLAY_NAME}=? AND ${MediaStore.Downloads.RELATIVE_PATH}=?",
                arrayOf(candidate, relative),
                null,
            )?.use { it.count > 0 } ?: false
        }
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, mime)
            put(MediaStore.Downloads.RELATIVE_PATH, relative)
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = resolver.insert(collection, values)
            ?: throw IllegalStateException("The phone refused to create the file in Downloads.")
        try {
            resolver.openOutputStream(uri)?.use { it.write(bytes); it.flush() }
                ?: throw IllegalStateException("Could not open the file for writing.")
            val done = ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }
            resolver.update(uri, done, null, null)
        } catch (e: Exception) {
            // Never leave a half-written file behind.
            try { resolver.delete(uri, null, null) } catch (ignored: Exception) {}
            throw e
        }
        // MediaStore may have adjusted the name itself: report the real one.
        val finalName = resolver.query(
            uri, arrayOf(MediaStore.Downloads.DISPLAY_NAME), null, null, null,
        )?.use { if (it.moveToFirst()) it.getString(0) else null } ?: name
        return mapOf(
            "uri" to uri.toString(),
            "name" to finalName,
            "displayPath" to "Downloads/$FOLDER/$finalName",
        )
    }

    private fun saveAppFolder(bytes: ByteArray, wanted: String): Map<String, String> {
        val base = activity.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
            ?: activity.filesDir
        val dir = File(base, FOLDER)
        if (!dir.exists() && !dir.mkdirs()) {
            throw IllegalStateException("Could not create the folder ${dir.path}.")
        }
        val name = freeName(wanted) { File(dir, it).exists() }
        val file = File(dir, name)
        file.writeBytes(bytes)
        return mapOf(
            "uri" to "",
            "name" to name,
            "displayPath" to file.path,
        )
    }

    /** "a.pdf" -> "a (1).pdf" -> "a (2).pdf" ... first one not [taken]. */
    private fun freeName(wanted: String, taken: (String) -> Boolean): String {
        if (!taken(wanted)) return wanted
        val dot = wanted.lastIndexOf('.')
        val stem = if (dot > 0) wanted.substring(0, dot) else wanted
        val ext = if (dot > 0) wanted.substring(dot) else ""
        var i = 1
        while (true) {
            val candidate = "$stem ($i)$ext"
            if (!taken(candidate)) return candidate
            i++
        }
    }

    companion object {
        const val FOLDER = "AdinnRecce"
    }
}
