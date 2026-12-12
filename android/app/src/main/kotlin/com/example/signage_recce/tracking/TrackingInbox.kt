package com.example.signage_recce.tracking

import android.content.Context
import org.json.JSONObject
import java.io.File

/**
 * The native GPS queue: one append-only file per signed-in person in the app's private folder (no tokens or credentials inside).
 * Every access goes through ONE lock in this process, so the service (capture + background upload) and Flutter (hand-over drain)
 * never write the file at the same time. Records leave the file only after the server answered for them (upload) or after Flutter
 * confirmed it saved them in its own queue (drain + ack). Batches the server cannot read move to a `.held` file, never deleted.
 */
object TrackingInbox {
    private val lock = Any()
    private val safe = Regex("[^A-Za-z0-9_-]")
    private const val MAX_HELD = 5000

    private fun dir(ctx: Context): File = File(ctx.filesDir, "tracking_native").also { it.mkdirs() }
    private fun name(user: String) = user.replace(safe, "_")
    private fun inbox(ctx: Context, user: String) = File(dir(ctx), "inbox_${name(user)}.jsonl")
    private fun draining(ctx: Context, user: String) = File(dir(ctx), "inbox_${name(user)}.draining.jsonl")
    private fun held(ctx: Context, user: String) = File(dir(ctx), "inbox_${name(user)}.held.jsonl")

    /** Persisted BEFORE any upload is attempted. */
    fun append(ctx: Context, user: String, jsonLine: String) = synchronized(lock) {
        if (user.isEmpty()) return
        inbox(ctx, user).appendText(jsonLine.replace("\n", " ") + "\n")
    }

    fun count(ctx: Context, user: String): Int = synchronized(lock) {
        val f = inbox(ctx, user)
        if (!f.exists()) 0 else f.readLines().count { it.isNotBlank() }
    }

    /** The oldest [max] records (copies; nothing is removed here). */
    fun take(ctx: Context, user: String, max: Int): List<String> = synchronized(lock) {
        val f = inbox(ctx, user)
        if (!f.exists()) emptyList() else f.readLines().filter { it.isNotBlank() }.take(max)
    }

    private fun idOf(line: String): String? = try { JSONObject(line).optString("eventId").ifEmpty { null } } catch (_: Exception) { null }

    /** Records the server answered for leave the queue (rewritten through a temp file + rename: a crash keeps old or new, never a mix). */
    fun remove(ctx: Context, user: String, eventIds: Set<String>) = synchronized(lock) {
        val f = inbox(ctx, user)
        if (!f.exists() || eventIds.isEmpty()) return
        val keep = f.readLines().filter { it.isNotBlank() && idOf(it) !in eventIds }
        val tmp = File(f.path + ".tmp")
        tmp.writeText(if (keep.isEmpty()) "" else keep.joinToString("\n") + "\n")
        if (!tmp.renameTo(f)) { f.delete(); tmp.renameTo(f) }
    }

    /** A batch the server refused as a whole: kept aside (bounded), not lost, and no longer blocks newer points. */
    fun hold(ctx: Context, user: String, lines: List<String>, reason: String) = synchronized(lock) {
        val h = held(ctx, user)
        val old = if (h.exists()) h.readLines().filter { it.isNotBlank() } else emptyList()
        val add = lines.map { l -> try { JSONObject(l).put("heldReason", reason).toString() } catch (_: Exception) { JSONObject().put("raw", l).put("heldReason", reason).toString() } }
        val all = (old + add).takeLast(MAX_HELD)
        h.writeText(all.joinToString("\n") + "\n")
        val ids = lines.mapNotNull { idOf(it) }.toSet()
        val f = inbox(ctx, user)
        if (f.exists()) {
            val keep = f.readLines().filter { it.isNotBlank() && idOf(it) !in ids && it !in lines }
            val tmp = File(f.path + ".tmp")
            tmp.writeText(if (keep.isEmpty()) "" else keep.joinToString("\n") + "\n")
            if (!tmp.renameTo(f)) { f.delete(); tmp.renameTo(f) }
        }
    }

    /** Hand-over to Flutter (used only while the service is not uploading itself): inbox -> draining, read, acked by Flutter. */
    fun drain(ctx: Context, user: String): List<String> = synchronized(lock) {
        if (user.isEmpty()) return emptyList()
        val inb = inbox(ctx, user)
        val dr = draining(ctx, user)
        if (inb.exists() && inb.length() > 0) {
            if (dr.exists()) {
                dr.appendText(inb.readText())
                inb.delete()
            } else if (!inb.renameTo(dr)) {
                dr.writeText(inb.readText()); inb.delete()
            }
        }
        if (!dr.exists()) emptyList() else dr.readLines().filter { it.isNotBlank() }
    }

    fun ack(ctx: Context, user: String) = synchronized(lock) {
        draining(ctx, user).delete()
    }
}
