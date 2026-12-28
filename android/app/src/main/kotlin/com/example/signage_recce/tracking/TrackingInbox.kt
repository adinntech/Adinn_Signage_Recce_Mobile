package com.example.signage_recce.tracking

import android.content.Context
import org.json.JSONObject
import java.io.File
import java.io.IOException

/**
 * The native GPS queue: one append-only file per signed-in person in the app's private folder (no tokens or credentials inside).
 * Every access goes through ONE lock in this process, so the service (capture + background upload) and Flutter (hand-over drain)
 * never write the file at the same time. Records leave the file only after the server answered for them (upload) or after Flutter
 * confirmed it saved them in its own queue (drain + ack). Batches the server cannot read move to a `.held` file, never deleted.
 *
 * Phase 4: each new record gets a stream sequence number ([TrackingSequence]) and is stored encrypted ([TrackingCrypto]); lines
 * written by older builds stay plain and readable (never rewritten or deleted for the migration). Readers always get plain JSON.
 */
object TrackingInbox {
    private val lock = Any()
    private val safe = Regex("[^A-Za-z0-9_-]")
    private const val MAX_HELD = 5000

    /**
     * Records in each inbox file (by path), kept under [lock]. Every write of the file goes through this object in this one process, so
     * the number stays exact; after a process restart the map is empty and the first [count] reads the file once (same rule as
     * before: non-blank lines). Status calls therefore never scan the whole queue again.
     */
    private val counts = HashMap<String, Int>()

    private fun dir(ctx: Context): File = File(ctx.filesDir, "tracking_native").also { it.mkdirs() }
    private fun name(user: String) = user.replace(safe, "_")
    private fun inbox(dir: File, user: String) = File(dir, "inbox_${name(user)}.jsonl")
    private fun draining(dir: File, user: String) = File(dir, "inbox_${name(user)}.draining.jsonl")
    private fun held(dir: File, user: String) = File(dir, "inbox_${name(user)}.held.jsonl")

    private fun linesIn(f: File): Int = if (!f.exists()) 0 else f.useLines { s -> s.count { it.isNotBlank() } }

    /** Persisted BEFORE any upload is attempted. False = the line could not be written (disk full / IO error); nothing was counted. */
    fun append(ctx: Context, user: String, jsonLine: String): Boolean { TrackingCrypto.ensure(); return appendIn(dir(ctx), user, jsonLine) }

    internal fun appendIn(dir: File, user: String, jsonLine: String): Boolean = synchronized(lock) {
        if (user.isEmpty()) return true
        val f = inbox(dir, user)
        val known: Int
        try {
            known = counts[f.path] ?: linesIn(f)
            f.appendText(TrackingCrypto.seal(TrackingSequence.stamp(dir, user, jsonLine.replace("\n", " "))) + "\n")
        } catch (_: IOException) {
            // A partly written line (disk full mid-write) is unreadable JSON: the uploader skips it and the server never sees it;
            // the caller keeps the record and writes it again. The count is re-read from the file at the next call.
            counts.remove(f.path)
            return false
        }
        counts[f.path] = known + 1
        true
    }

    fun count(ctx: Context, user: String): Int = countIn(dir(ctx), user)

    internal fun countIn(dir: File, user: String): Int = synchronized(lock) {
        val f = inbox(dir, user)
        counts.getOrPut(f.path) { linesIn(f) }
    }

    /** The oldest [max] records (copies; nothing is removed here). Reads only as far as needed. */
    fun take(ctx: Context, user: String, max: Int): List<String> { TrackingCrypto.ensure(); return takeIn(dir(ctx), user, max) }

    /** Plain JSON copies; a sealed line that cannot be opened is returned as stored (the uploader moves it to the held file). */
    internal fun takeIn(dir: File, user: String, max: Int): List<String> = synchronized(lock) {
        val f = inbox(dir, user)
        if (!f.exists()) emptyList() else f.useLines { s -> s.filter { it.isNotBlank() }.take(max).map { TrackingCrypto.open(it) ?: it }.toList() }
    }

    private fun idOf(line: String): String? = TrackingCrypto.idOf(line)

    /** Records the server answered for leave the queue (rewritten through a temp file + rename: a crash keeps old or new, never a mix). */
    fun remove(ctx: Context, user: String, eventIds: Set<String>) = removeIn(dir(ctx), user, eventIds)

    internal fun removeIn(dir: File, user: String, eventIds: Set<String>) = synchronized(lock) {
        val f = inbox(dir, user)
        if (!f.exists() || eventIds.isEmpty()) return
        val keep = f.readLines().filter { it.isNotBlank() && idOf(it) !in eventIds }
        rewrite(f, keep)
    }

    /** Temp file + rename; on any failure the old file stays as it was (records are never dropped) and the count is re-read. */
    private fun rewrite(f: File, keep: List<String>) {
        try {
            val tmp = File(f.path + ".tmp")
            tmp.writeText(if (keep.isEmpty()) "" else keep.joinToString("\n") + "\n")
            if (!tmp.renameTo(f)) { f.delete(); tmp.renameTo(f) }
            counts[f.path] = keep.size
        } catch (_: IOException) {
            counts.remove(f.path)
        }
    }

    /** A batch the server refused as a whole: kept aside (bounded), not lost, and no longer blocks newer points. */
    fun hold(ctx: Context, user: String, lines: List<String>, reason: String) = holdIn(dir(ctx), user, lines, reason)

    internal fun holdIn(dir: File, user: String, lines: List<String>, reason: String) = synchronized(lock) {
        val h = held(dir, user)
        // The refused batch leaves the queue only once it is safely in the held file; if the held file cannot be read or written the
        // queue stays as it is (nothing lost) and the caller's error path decides what happens next.
        try {
            val old = if (h.exists()) h.readLines().filter { it.isNotBlank() } else emptyList()
            // Held records stay encrypted like the queue (they hold coordinates); a line that could not be opened is kept as stored.
            val add = lines.map { l -> try { TrackingCrypto.seal(JSONObject(l).put("heldReason", reason).toString()) } catch (_: Exception) { JSONObject().put("raw", l).put("heldReason", reason).toString() } }
            val all = (old + add).takeLast(MAX_HELD)
            h.writeText(all.joinToString("\n") + "\n")
        } catch (_: IOException) { return }
        val ids = lines.mapNotNull { idOf(it) }.toSet()
        val f = inbox(dir, user)
        if (f.exists()) {
            val keep = f.readLines().filter { it.isNotBlank() && idOf(it) !in ids && it !in lines }
            rewrite(f, keep)
        }
    }

    /** Hand-over to Flutter (used only while the service is not uploading itself): inbox -> draining, read, acked by Flutter. */
    fun drain(ctx: Context, user: String): List<String> { TrackingCrypto.ensure(); return drainIn(dir(ctx), user) }

    internal fun drainIn(dir: File, user: String): List<String> = synchronized(lock) {
        if (user.isEmpty()) return emptyList()
        val inb = inbox(dir, user)
        val dr = draining(dir, user)
        if (inb.exists() && inb.length() > 0) {
            if (dr.exists()) {
                dr.appendText(inb.readText())
                inb.delete()
            } else if (!inb.renameTo(dr)) {
                dr.writeText(inb.readText()); inb.delete()
            }
        }
        counts.remove(inb.path) // the inbox was moved or emptied: read again at the next count
        if (!dr.exists()) return emptyList()
        val all = dr.readLines().filter { it.isNotBlank() }
        // A line that cannot be opened is moved to the held file first (ack deletes the draining file: it must never be lost there).
        val bad = all.filter { TrackingCrypto.open(it) == null }
        if (bad.isNotEmpty()) {
            try {
                val h = held(dir, user)
                val old = if (h.exists()) h.readLines().filter { it.isNotBlank() } else emptyList()
                h.writeText((old + bad.map { JSONObject().put("raw", it).put("heldReason", "UNREADABLE").toString() }).takeLast(MAX_HELD).joinToString("\n") + "\n")
                val keep = all - bad.toSet()
                dr.writeText(if (keep.isEmpty()) "" else keep.joinToString("\n") + "\n")
            } catch (_: IOException) { return emptyList() } // nothing handed over (and nothing acked) until the held file works
        }
        all.mapNotNull { TrackingCrypto.open(it) }
    }

    fun ack(ctx: Context, user: String) = synchronized(lock) {
        draining(dir(ctx), user).delete()
    }
}
