package com.example.signage_recce.tracking

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Tracking config v2: the 20-second readings taken while the person is confirmed stationary. They stay on THIS phone (local
 * evidence and movement detection input) and are never uploaded one by one: the service sends only the newest one as a STAY_UPDATE
 * point about every 10 minutes, through the normal GPS queue ([TrackingInbox]). Every line is a real reading with its own time and
 * accuracy; nothing is averaged, moved or invented. Per person, bounded (oldest lines dropped), kept apart from the GPS queue so it can
 * never be mistaken for a pending upload.
 */
object TrackingStationarySamples {
    private val lock = Any()
    private val safe = Regex("[^A-Za-z0-9_-]")
    /** About 11 hours at one reading per 20 s. */
    const val MAX_KEPT = 2000
    private const val TRIM_SLACK = 200
    /**
     * File size (bytes) at the last line count, per file. The file is scanned only after it grew by [CHECK_BYTES] since then, so no
     * 20 s reading scans the file. After a process restart the map is empty and the first append scans once: the bound holds across
     * restarts (the old append counter started from zero again and could let the file grow past the limit).
     */
    private val checkedLen = HashMap<String, Long>()
    /** Lines per file (by path), exact under [lock]; re-read once after a restart. */
    private val counts = HashMap<String, Int>()
    /** About [TRIM_SLACK] lines of ~250 bytes. */
    private const val CHECK_BYTES = 50_000L

    private fun fileIn(dir: File, user: String): File = File(dir.also { it.mkdirs() }, "stationary_${user.replace(safe, "_")}.jsonl")

    fun append(ctx: Context, user: String, eventId: String, capturedAtMs: Long, lat: Double, lng: Double, accuracy: Double, provider: String, sessions: JSONArray) =
        appendIn(File(ctx.filesDir, "tracking_native"), user, eventId, capturedAtMs, lat, lng, accuracy, provider, sessions)

    internal fun appendIn(dir: File, user: String, eventId: String, capturedAtMs: Long, lat: Double, lng: Double, accuracy: Double, provider: String, sessions: JSONArray) {
        if (user.isEmpty()) return
        synchronized(lock) {
            try {
                val line = JSONObject()
                    .put("eventId", eventId)
                    .put("capturedAt", java.time.Instant.ofEpochMilli(capturedAtMs).toString())
                    .put("lat", lat).put("lng", lng).put("accuracy", accuracy)
                    .put("provider", provider.take(30))
                    .put("sessionIds", sessions)
                    .toString()
                val f = fileIn(dir, user)
                val known = counts[f.path]
                f.appendText(line + "\n")
                if (known != null) counts[f.path] = known + 1
                if (f.length() - (checkedLen[f.path] ?: 0L) < CHECK_BYTES) return
                // Trimming rewrites the file, so it runs only after the file grew by about TRIM_SLACK lines (not on every reading).
                val lines = f.readLines().filter { it.isNotBlank() }
                if (lines.size > MAX_KEPT + TRIM_SLACK) {
                    val kept = lines.takeLast(MAX_KEPT)
                    val tmp = File(f.path + ".tmp")
                    tmp.writeText(kept.joinToString("\n") + "\n")
                    if (!tmp.renameTo(f)) { f.delete(); tmp.renameTo(f) }
                    counts[f.path] = kept.size
                } else {
                    counts[f.path] = lines.size
                }
                checkedLen[f.path] = f.length()
            } catch (_: Exception) {
                counts.remove(fileIn(dir, user).path) /* a local sample must never disturb capture */
            }
        }
    }

    fun count(ctx: Context, user: String): Int = countIn(File(ctx.filesDir, "tracking_native"), user)

    internal fun countIn(dir: File, user: String): Int = synchronized(lock) {
        val f = fileIn(dir, user)
        counts.getOrPut(f.path) { if (!f.exists()) 0 else f.useLines { s -> s.count { it.isNotBlank() } } }
    }
}
