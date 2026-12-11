package com.example.signage_recce

import android.Manifest
import android.app.Activity
import android.content.ContentUris
import android.content.pm.PackageManager
import android.os.Build
import android.provider.MediaStore
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Native call-recording DETECTION (feature switched OFF on the server until a real-device test passes; nothing here runs unless the
 * app asks for it). It never records anything. It can only look inside ONE folder that the person chose once through the system
 * folder picker (Storage Access Framework): no storage / media-audio permission, no scan outside that folder, no call log.
 *
 * Method channel `adinn/call_recording`:
 * * `pickFolder` -> true when a folder was chosen (the read permission is kept across restarts)
 * * `hasFolder` -> true when a chosen folder is still readable
 * * `forgetFolder` -> true (releases the permission)
 * * `candidates` {fromMs, toMs} -> [{uri, name, modifiedMs, size, mime}] audio files of the chosen folder (direct children only)
 *   whose modified time is inside the window; the phone matches them to the call session.
 * * `autoGranted` -> true when the audio-read permission is held (Android 13+: READ_MEDIA_AUDIO, older: READ_EXTERNAL_STORAGE)
 * * `autoCandidates` {fromMs, toMs, phoneTail} -> same list as `candidates`, found automatically through MediaStore (no folder choice) but ONLY
 *   audio created inside the call window whose folder or name says "call" (or holds the shop number); plus `folder` (where it was found)
 * * `copyToCache` {uri, name} -> path of a private copy (the original is never touched or deleted)
 */
class CallRecordingBridge(private val activity: Activity, messenger: BinaryMessenger) {
    private var pending: MethodChannel.Result? = null
    private val prefs get() = activity.getSharedPreferences("call_recording", Activity.MODE_PRIVATE)

    init {
        MethodChannel(messenger, "adinn/call_recording").setMethodCallHandler { call, result -> handle(call, result) }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "pickFolder" -> {
                    if (pending != null) { result.error("busy", "A folder picker is already open", null); return }
                    pending = result
                    val i = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
                    )
                    activity.startActivityForResult(i, REQ_FOLDER)
                }
                "openDialerSettings" -> {
                    // The dialer's own settings (call recording is switched on there). Falls back to the system settings; never throws.
                    val i = Intent("android.telecom.action.SHOW_CALL_SETTINGS").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    val ok = runCatching { activity.startActivity(i); true }.getOrElse {
                        runCatching { activity.startActivity(Intent(android.provider.Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); true }.getOrDefault(false)
                    }
                    result.success(ok)
                }
                "hasFolder" -> result.success(folder() != null)
                "autoGranted" -> result.success(hasAudioPermission())
                "autoCandidates" -> result.success(autoCandidates((call.argument<Number>("fromMs") ?: 0).toLong(), (call.argument<Number>("toMs") ?: 0).toLong(), call.argument<String>("phoneTail") ?: ""))
                "forgetFolder" -> {
                    folder()?.let { runCatching { activity.contentResolver.releasePersistableUriPermission(it, Intent.FLAG_GRANT_READ_URI_PERMISSION) } }
                    prefs.edit().remove(KEY).apply()
                    result.success(true)
                }
                "candidates" -> {
                    val from = (call.argument<Number>("fromMs") ?: 0).toLong()
                    val to = (call.argument<Number>("toMs") ?: 0).toLong()
                    result.success(candidates(from, to))
                }
                "copyToCache" -> result.success(copyToCache(Uri.parse(call.argument<String>("uri") ?: ""), call.argument<String>("name") ?: ""))
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("failed", e.javaClass.simpleName, null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQ_FOLDER) return false
        val r = pending ?: return true
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) { r.success(false); return true }
        runCatching { activity.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        prefs.edit().putString(KEY, uri.toString()).apply()
        r.success(true)
        return true
    }

    /** The chosen folder, only while its permission is still held. */
    private fun folder(): Uri? {
        val s = prefs.getString(KEY, null) ?: return null
        val u = Uri.parse(s)
        return if (activity.contentResolver.persistedUriPermissions.any { it.uri == u && it.isReadPermission }) u else null
    }

    private fun hasAudioPermission(): Boolean {
        val p = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_AUDIO else Manifest.permission.READ_EXTERNAL_STORAGE
        return activity.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED
    }

    /** MediaStore search, narrowed hard: the call's time window AND a "call" folder/name (or the shop number). Nothing else is returned. */
    private fun autoCandidates(fromMs: Long, toMs: Long, phoneTail: String): List<Map<String, Any?>> {
        if (!hasAudioPermission()) return emptyList()
        val base = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val proj = ArrayList<String>().apply {
            add(MediaStore.Audio.Media._ID); add(MediaStore.Audio.Media.DISPLAY_NAME); add(MediaStore.Audio.Media.DATE_ADDED)
            add(MediaStore.Audio.Media.DATE_MODIFIED); add(MediaStore.Audio.Media.SIZE); add(MediaStore.Audio.Media.MIME_TYPE); add(MediaStore.Audio.Media.DURATION)
            if (Build.VERSION.SDK_INT >= 29) add(MediaStore.Audio.Media.RELATIVE_PATH)
        }.toTypedArray()
        val f = (fromMs / 1000).toString()
        val t = (toMs / 1000).toString()
        val sel = "(${MediaStore.Audio.Media.DATE_ADDED} BETWEEN ? AND ?) OR (${MediaStore.Audio.Media.DATE_MODIFIED} BETWEEN ? AND ?)"
        val out = ArrayList<Map<String, Any?>>()
        activity.contentResolver.query(base, proj, sel, arrayOf(f, t, f, t), "${MediaStore.Audio.Media.DATE_ADDED} DESC")?.use { c ->
            while (c.moveToNext() && out.size < 50) {
                val name = c.getString(1) ?: ""
                val folder = if (Build.VERSION.SDK_INT >= 29) (c.getString(7) ?: "") else ""
                val hay = (folder + "/" + name).lowercase()
                val digits = name.filter { it.isDigit() }
                val looksLikeCall = hay.contains("call") || (phoneTail.length >= 6 && digits.contains(phoneTail))
                if (!looksLikeCall) continue
                val modified = maxOf(c.getLong(2), c.getLong(3)) * 1000
                out.add(mapOf("uri" to ContentUris.withAppendedId(base, c.getLong(0)).toString(), "name" to name, "modifiedMs" to modified, "size" to c.getLong(4), "mime" to (c.getString(5) ?: ""), "durationSec" to (c.getLong(6) / 1000), "folder" to folder))
            }
        }
        return out
    }

    private fun candidates(fromMs: Long, toMs: Long): List<Map<String, Any?>> {
        val tree = folder() ?: return emptyList()
        val parent = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        val cols = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED, DocumentsContract.Document.COLUMN_SIZE, DocumentsContract.Document.COLUMN_MIME_TYPE,
        )
        val out = ArrayList<Map<String, Any?>>()
        activity.contentResolver.query(parent, cols, null, null, null)?.use { c ->
            while (c.moveToNext() && out.size < 50) {
                val mime = c.getString(4) ?: ""
                val modified = c.getLong(2)
                if (!mime.startsWith("audio/") || modified < fromMs || modified > toMs) continue
                val doc = DocumentsContract.buildDocumentUriUsingTree(tree, c.getString(0))
                out.add(mapOf("uri" to doc.toString(), "name" to c.getString(1), "modifiedMs" to modified, "size" to c.getLong(3), "mime" to mime))
            }
        }
        return out
    }

    private fun copyToCache(uri: Uri, name: String): String? {
        val tree = folder()
        val u = uri.toString()
        // Only a file inside the chosen folder, or one MediaStore listed for this call (permission held), may be copied.
        val ok = (tree != null && u.startsWith(tree.toString())) || (hasAudioPermission() && u.startsWith(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI.toString()))
        if (!ok) return null
        val dir = File(activity.cacheDir, "call_native").apply { mkdirs() }
        val ext = name.substringAfterLast('.', "").lowercase().filter { it.isLetterOrDigit() }.take(5).ifEmpty { "m4a" }
        val dest = File(dir, "native-${System.currentTimeMillis()}.$ext")
        activity.contentResolver.openInputStream(uri)?.use { input -> dest.outputStream().use { input.copyTo(it) } } ?: return null
        return if (dest.length() > 0) dest.absolutePath else { dest.delete(); null }
    }

    companion object {
        private const val REQ_FOLDER = 7311
        private const val KEY = "folder_uri"
    }
}
