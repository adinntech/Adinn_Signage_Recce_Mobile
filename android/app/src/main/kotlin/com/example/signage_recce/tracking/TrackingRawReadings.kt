package com.example.signage_recce.tracking

import android.content.Context
import org.json.JSONObject
import java.io.File

/**
 * Tracking config v4: raw 10-second readings that did not become a route point. Encrypted at rest, per person, in capture order, and
 * removed only after the server answered for them. Readings of the stop that is still running stay here; they are uploaded in batches when
 * the person moves on or the session ends (see [takeIn]).
 *
 * Kept in small files of [SEGMENT] lines, so an append never reads the whole store and an acknowledgement rewrites one small file. At
 * [MAX_KEPT] a NEW reading is refused and reported by the caller; stored readings are never dropped to make room.
 */
object TrackingRawReadings {
    private val lock = Any()
    private val safe = Regex("[^A-Za-z0-9_-]")
    const val SEGMENT = 500
    /** About three weeks of 8-hour days at one reading per 10 s without any connection. */
    const val MAX_KEPT = 60_000
    /** Lines per segment (by path), re-read once after a restart. */
    private val counts = HashMap<String, Int>()

    private fun dir(ctx: Context) = File(ctx.filesDir, "tracking_native")
    private fun name(user: String) = user.replace(safe, "_")
    private fun held(dir: File, user: String) = File(dir, "raw_${name(user)}.held.jsonl")

    private fun segments(dir: File, user: String): List<File> {
        val rx = Regex("raw_" + Regex.escape(name(user)) + "_\\d{10}\\.jsonl")
        return (dir.listFiles() ?: emptyArray()).filter { rx.matches(it.name) }.sortedBy { it.name }
    }

    private fun linesIn(f: File): Int = counts.getOrPut(f.path) { f.useLines { s -> s.count { it.isNotBlank() } } }
    private fun indexOf(f: File) = f.name.removeSuffix(".jsonl").takeLast(10).toLong()

    fun append(ctx: Context, user: String, line: String): TrackingStationarySamples.Append { TrackingCrypto.ensure(); return appendIn(dir(ctx), user, line) }

    internal fun appendIn(dir: File, user: String, line: String, maxKept: Int = MAX_KEPT): TrackingStationarySamples.Append = synchronized(lock) {
        if (user.isEmpty()) return TrackingStationarySamples.Append.NO_USER
        var target: File? = null
        try {
            dir.mkdirs()
            val all = segments(dir, user)
            if (all.sumOf { linesIn(it) } >= maxKept) return TrackingStationarySamples.Append.FULL
            val last = all.lastOrNull()
            val f = if (last != null && linesIn(last) < SEGMENT) last else File(dir, "raw_${name(user)}_${"%010d".format(java.util.Locale.ROOT, (last?.let { indexOf(it) } ?: 0L) + 1)}.jsonl")
            target = f
            val n = if (f.exists()) linesIn(f) else 0
            f.appendText(TrackingCrypto.seal(line.replace("\n", " ")) + "\n")
            counts[f.path] = n + 1
            TrackingStationarySamples.Append.SAVED
        } catch (_: Exception) {
            target?.let { counts.remove(it.path) } // counted again from the file itself
            TrackingStationarySamples.Append.STORAGE_ERROR
        }
    }

    fun take(ctx: Context, user: String, max: Int, openEpisode: String?): List<String> { TrackingCrypto.ensure(); return takeIn(dir(ctx), user, max, openEpisode) }

    /**
     * Oldest [max] readings as plain JSON (copies). Stops at the first reading of [openEpisode] (the stop that is still running). A line that
     * cannot be opened moves to the held file, never deleted.
     */
    internal fun takeIn(dir: File, user: String, max: Int, openEpisode: String?): List<String> = synchronized(lock) {
        val out = ArrayList<String>()
        for (f in segments(dir, user)) {
            val bad = HashSet<String>()
            var stop = false
            for (raw in f.readLines()) {
                if (raw.isBlank()) continue
                if (out.size >= max) { stop = true; break }
                val plain = TrackingCrypto.open(raw)
                val o = plain?.let { runCatching { JSONObject(it) }.getOrNull() }
                if (plain == null || o == null || o.optString("eventId").isEmpty()) { bad += raw; continue }
                if (openEpisode != null && o.optString("episodeId") == openEpisode) { stop = true; break }
                out += plain
            }
            if (bad.isNotEmpty()) setAside(dir, user, f) { it in bad }
            if (stop) break
        }
        return out
    }

    fun remove(ctx: Context, user: String, eventIds: Set<String>) = removeIn(dir(ctx), user, eventIds)

    /** The server answered for these readings (stored, repeated or refused one by one): the phone copy goes. */
    internal fun removeIn(dir: File, user: String, eventIds: Set<String>) = synchronized(lock) {
        val left = HashSet(eventIds)
        for (f in segments(dir, user)) {
            if (left.isEmpty()) break
            val lines = f.readLines().filter { it.isNotBlank() }
            val keep = lines.filter { l -> TrackingCrypto.idOf(l).let { it == null || !left.remove(it) } }
            if (keep.size != lines.size) rewrite(f, keep)
        }
    }

    /** The server refused the whole batch: kept aside as evidence, not retried forever and never deleted. */
    fun hold(ctx: Context, user: String, eventIds: Set<String>) = holdIn(dir(ctx), user, eventIds)
    internal fun holdIn(dir: File, user: String, eventIds: Set<String>) = synchronized(lock) {
        for (f in segments(dir, user)) setAside(dir, user, f) { TrackingCrypto.idOf(it) in eventIds }
    }

    private fun setAside(dir: File, user: String, f: File, pick: (String) -> Boolean) {
        val (out, keep) = f.readLines().filter { it.isNotBlank() }.partition(pick)
        if (out.isEmpty()) return
        try {
            held(dir, user).appendText(out.joinToString("\n", postfix = "\n"))
            rewrite(f, keep)
        } catch (_: Exception) {}
    }

    private fun rewrite(f: File, keep: List<String>) {
        try {
            if (keep.isEmpty()) { if (f.delete()) counts.remove(f.path); return }
            val tmp = File(f.path + ".tmp")
            tmp.writeText(keep.joinToString("\n", postfix = "\n"))
            if (!tmp.renameTo(f)) { f.delete(); tmp.renameTo(f) }
            counts[f.path] = keep.size
        } catch (_: Exception) { counts.remove(f.path) }
    }

    fun count(ctx: Context, user: String): Int = countIn(dir(ctx), user)
    internal fun countIn(dir: File, user: String): Int = synchronized(lock) { segments(dir, user).sumOf { linesIn(it) } }

    /** Position of the newest stored reading when it belongs to [episodeId], else 0 (continues the numbering after a process death). */
    fun lastSeq(ctx: Context, user: String, episodeId: String): Int { TrackingCrypto.ensure(); return lastSeqIn(dir(ctx), user, episodeId) }
    internal fun lastSeqIn(dir: File, user: String, episodeId: String): Int = synchronized(lock) {
        val l = segments(dir, user).lastOrNull()?.readLines()?.lastOrNull { it.isNotBlank() } ?: return 0
        val o = TrackingCrypto.open(l)?.let { runCatching { JSONObject(it) }.getOrNull() } ?: return 0
        return if (o.optString("episodeId") == episodeId) o.optInt("episodeSeq", 0) else 0
    }
}
