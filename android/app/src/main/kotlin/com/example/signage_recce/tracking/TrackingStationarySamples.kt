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
    /** Appends since the last size check, per file: the file is read only every [TRIM_SLACK] appends, not on every reading. */
    private val sinceCheck = HashMap<String, Int>()

    private fun file(ctx: Context, user: String): File =
        File(File(ctx.filesDir, "tracking_native").also { it.mkdirs() }, "stationary_${user.replace(safe, "_")}.jsonl")

    fun append(ctx: Context, user: String, eventId: String, capturedAtMs: Long, lat: Double, lng: Double, accuracy: Double, provider: String, sessions: JSONArray) {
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
                val f = file(ctx, user)
                f.appendText(line + "\n")
                val n = (sinceCheck[f.path] ?: 0) + 1
                if (n < TRIM_SLACK) { sinceCheck[f.path] = n; return }
                sinceCheck[f.path] = 0
                // Trimming rewrites the file, so it runs only once the slack is used up (not on every 20 s reading).
                val lines = f.readLines().filter { it.isNotBlank() }
                if (lines.size > MAX_KEPT + TRIM_SLACK) {
                    val tmp = File(f.path + ".tmp")
                    tmp.writeText(lines.takeLast(MAX_KEPT).joinToString("\n") + "\n")
                    if (!tmp.renameTo(f)) { f.delete(); tmp.renameTo(f) }
                }
            } catch (_: Exception) { /* a local sample must never disturb capture */ }
        }
    }

    fun count(ctx: Context, user: String): Int = synchronized(lock) {
        val f = file(ctx, user)
        if (!f.exists()) 0 else f.readLines().count { it.isNotBlank() }
    }
}
