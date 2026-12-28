package com.example.signage_recce.tracking

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Tracking config v2: the 20-second readings taken while the person is confirmed stationary. They stay on THIS phone (local
 * evidence and movement detection input) and are never uploaded one by one: the service sends only the newest one as a STAY_UPDATE
 * point about every 10 minutes, through the normal GPS queue ([TrackingInbox]). Every line is a real reading with its own time and
 * accuracy; nothing is averaged, moved or invented. Per person, bounded (at the limit new readings are refused and counted; a sample is removed only after 30 days AND once an acknowledged stop summary covers it, see [pruneIn]), kept apart from the GPS queue so it can
 * never be mistaken for a pending upload.
 */
object TrackingStationarySamples {
    private val lock = Any()
    private val safe = Regex("[^A-Za-z0-9_-]")
    /** About 11 hours at one reading per 20 s. Reached = new readings refused and counted (old ones are kept). */
    const val MAX_KEPT = 2000
    /** Lines per file (by path), exact under [lock]; re-read once after a restart. */
    private val counts = HashMap<String, Int>()

    private fun fileIn(dir: File, user: String): File = File(dir.also { it.mkdirs() }, "stationary_${user.replace(safe, "_")}.jsonl")

    fun append(ctx: Context, user: String, eventId: String, capturedAtMs: Long, lat: Double, lng: Double, accuracy: Double, provider: String, sessions: JSONArray): Append =
        TrackingCrypto.ensure().let { appendIn(File(ctx.filesDir, "tracking_native"), user, eventId, capturedAtMs, lat, lng, accuracy, provider, sessions) }

    /** Result of one append. Only SAVED keeps the reading; every other value is counted by the caller (never silent). */
    enum class Append { SAVED, FULL, STORAGE_ERROR, NO_USER, QUEUE_FULL }

    /**
     * F2: stored samples are never deleted here (they have no server acknowledgement: by design they are not uploaded). When the
     * person's file already holds [MAX_KEPT] samples the NEW reading is refused (FULL) instead of dropping old ones; a write failure
     * (storage full, I/O error) answers STORAGE_ERROR and leaves the file as it was.
     */
    internal fun appendIn(dir: File, user: String, eventId: String, capturedAtMs: Long, lat: Double, lng: Double, accuracy: Double, provider: String, sessions: JSONArray): Append {
        if (user.isEmpty()) return Append.NO_USER
        synchronized(lock) {
            val f = try { fileIn(dir, user) } catch (_: Exception) { return Append.STORAGE_ERROR }
            return try {
                val n = counts.getOrPut(f.path) { if (!f.exists()) 0 else f.useLines { s -> s.count { it.isNotBlank() } } }
                if (n >= MAX_KEPT) return Append.FULL
                val line = JSONObject()
                    .put("eventId", eventId)
                    .put("capturedAt", java.time.Instant.ofEpochMilli(capturedAtMs).toString())
                    .put("lat", lat).put("lng", lng).put("accuracy", accuracy)
                    .put("provider", provider.take(30))
                    .put("sessionIds", sessions)
                    .toString()
                f.appendText(TrackingCrypto.seal(line) + "\n") // Phase 4: encrypted at rest (plain when no Keystore)
                counts[f.path] = n + 1
                Append.SAVED
            } catch (_: Exception) {
                counts.remove(f.path) // re-read on the next append: a partial write is counted from the file itself
                Append.STORAGE_ERROR
            }
        }
    }

    fun count(ctx: Context, user: String): Int = countIn(File(ctx.filesDir, "tracking_native"), user)

    internal fun countIn(dir: File, user: String): Int = synchronized(lock) {
        val f = fileIn(dir, user)
        counts.getOrPut(f.path) { if (!f.exists()) 0 else f.useLines { s -> s.count { it.isNotBlank() } } }
    }

    /** Samples are kept at least this long, and only removed when an acknowledged stop summary covers them. */
    const val RETENTION_MS = 30L * 24 * 60 * 60 * 1000

    private fun ackFile(dir: File, user: String) = File(dir.also { it.mkdirs() }, "stationary_ack_${user.replace(safe, "_")}")

    fun noteAcked(ctx: Context, user: String, summaryToMs: Long) = noteAckedIn(File(ctx.filesDir, "tracking_native"), user, summaryToMs)
    fun prune(ctx: Context, user: String, nowMs: Long): Int { TrackingCrypto.ensure(); return pruneIn(File(ctx.filesDir, "tracking_native"), user, nowMs) }

    /** Highest end time of a stop summary the server accepted (never moves backwards). */
    internal fun noteAckedIn(dir: File, user: String, summaryToMs: Long) = synchronized(lock) {
        if (user.isEmpty() || summaryToMs <= 0) return
        val f = ackFile(dir, user)
        val cur = runCatching { f.readText().trim().toLong() }.getOrDefault(0L)
        if (summaryToMs > cur) runCatching { val t = File(f.path + ".tmp"); t.writeText(summaryToMs.toString()); if (!t.renameTo(f)) { f.delete(); t.renameTo(f) } }
    }

    /**
     * Removes a sample only when BOTH hold: older than [RETENTION_MS] and at/before the acknowledged-summary time. A sample that cannot
     * be opened or has no readable time is kept. Atomic rewrite (temp + rename). Returns the number removed.
     */
    internal fun pruneIn(dir: File, user: String, nowMs: Long): Int = synchronized(lock) {
        if (user.isEmpty()) return 0
        val acked = runCatching { ackFile(dir, user).readText().trim().toLong() }.getOrDefault(0L)
        if (acked <= 0) return 0
        val limit = minOf(acked, nowMs - RETENTION_MS)
        val f = fileIn(dir, user)
        if (!f.exists()) return 0
        return try {
            val lines = f.readLines().filter { it.isNotBlank() }
            val keep = lines.filter { l ->
                val at = TrackingCrypto.open(l)?.let { runCatching { java.time.Instant.parse(JSONObject(it).optString("capturedAt")).toEpochMilli() }.getOrNull() }
                at == null || at > limit
            }
            val removed = lines.size - keep.size
            if (removed > 0) {
                val t = File(f.path + ".tmp")
                t.writeText(if (keep.isEmpty()) "" else keep.joinToString("\n", postfix = "\n"))
                if (!t.renameTo(f)) { f.delete(); t.renameTo(f) }
                counts[f.path] = keep.size
            }
            removed
        } catch (_: Exception) { counts.remove(f.path); 0 }
    }
}
