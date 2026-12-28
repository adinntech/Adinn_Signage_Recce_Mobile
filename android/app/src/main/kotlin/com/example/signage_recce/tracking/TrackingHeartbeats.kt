package com.example.signage_recce.tracking

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Stationary heartbeats of MOTION mode, kept apart from the GPS queue ([TrackingInbox]) on purpose: a heartbeat is a status-only
 * "the service is alive and the person is still stationary" note. It carries NO coordinate, is never a LocationFix and is never read
 * as a fix. Stored per person, bounded; [TrackingUploader] sends them in the `heartbeats` list of the same upload request (only for a
 * MOTION grant, which the server issues only when it understands heartbeats) and removes them after the server answered.
 *
 * GPS recovery phase: a heartbeat also carries `gpsAt`, the time of the last USABLE GPS reading (null = none in this run). It is a
 * time only, never a coordinate. The server keeps "service alive" (heartbeat time) and "GPS works" (gpsAt) as separate signals, so a
 * running service with a stuck GPS is still reported. It is uploaded only to a server that announced it understands the field.
 */
object TrackingHeartbeats {
    private val lock = Any()
    private val safe = Regex("[^A-Za-z0-9_-]")
    const val MAX_KEPT = 500
    /** Heartbeats per file (by path), kept under [lock] (exact: every write goes through this object); re-read once after a restart. */
    private val counts = HashMap<String, Int>()

    private fun file(ctx: Context, user: String): File =
        File(File(ctx.filesDir, "tracking_native").also { it.mkdirs() }, "heartbeat_${user.replace(safe, "_")}.jsonl")

    /**
     * Phase 3 fields (time + accuracy only, never a coordinate): [readingAtMs]/[readingAccuracyM] = newest reading of ANY quality,
     * [gpsAccuracyM] = accuracy of the last usable reading, [pending] = points still waiting on the phone. Uploaded only to a server
     * that announced `heartbeatReading`.
     */
    fun append(ctx: Context, user: String, eventId: String, atMs: Long, sessions: JSONArray, motionState: String, gpsAtMs: Long = 0L,
               readingAtMs: Long = 0L, readingAccuracyM: Double? = null, gpsAccuracyM: Double? = null, pending: Int? = null) {
        if (user.isEmpty()) return
        synchronized(lock) { write(ctx, user, eventId, atMs, sessions, motionState, gpsAtMs, readingAtMs, readingAccuracyM, gpsAccuracyM, pending) }
    }

    private fun write(ctx: Context, user: String, eventId: String, atMs: Long, sessions: JSONArray, motionState: String, gpsAtMs: Long,
                      readingAtMs: Long, readingAccuracyM: Double?, gpsAccuracyM: Double?, pending: Int?) {
        try {
            val line = JSONObject()
                .put("kind", "heartbeat")
                .put("eventId", eventId)
                .put("at", java.time.Instant.ofEpochMilli(atMs).toString())
                .put("motionState", motionState)
                .put("sessionIds", sessions)
                .put("gpsAt", if (gpsAtMs > 0) java.time.Instant.ofEpochMilli(gpsAtMs).toString() else JSONObject.NULL)
                .put("lastReadingAt", if (readingAtMs > 0) java.time.Instant.ofEpochMilli(readingAtMs).toString() else JSONObject.NULL)
                .put("lastReadingAccuracyM", readingAccuracyM?.takeIf { it.isFinite() && it >= 0 } ?: JSONObject.NULL)
                .put("gpsAccuracyM", gpsAccuracyM?.takeIf { it.isFinite() && it >= 0 } ?: JSONObject.NULL)
                .apply { if (pending != null && pending >= 0) put("pending", pending) }
                .toString()
            val f = file(ctx, user)
            val old = if (f.exists()) f.readLines().filter { it.isNotBlank() } else emptyList()
            val all = (old + line).takeLast(MAX_KEPT)
            val tmp = File(f.path + ".tmp")
            tmp.writeText(all.joinToString("\n") + "\n")
            if (!tmp.renameTo(f)) { f.delete(); tmp.renameTo(f) }
            counts[f.path] = all.size
        } catch (_: Exception) { counts.remove(file(ctx, user).path) /* a heartbeat note must never disturb capture */ }
    }

    /** The oldest [max] heartbeats (copies). */
    fun take(ctx: Context, user: String, max: Int): List<String> = synchronized(lock) {
        val f = file(ctx, user)
        if (!f.exists()) emptyList() else f.readLines().filter { it.isNotBlank() }.take(max)
    }

    /** Heartbeats the server answered for (or refused as a whole) leave the file. */
    fun remove(ctx: Context, user: String, eventIds: Set<String>) {
        if (eventIds.isEmpty()) return
        synchronized(lock) {
            val f = file(ctx, user)
            if (!f.exists()) return
            val keep = f.readLines().filter { it.isNotBlank() && (try { JSONObject(it).optString("eventId") } catch (_: Exception) { "" }) !in eventIds }
            try {
                val tmp = File(f.path + ".tmp")
                tmp.writeText(if (keep.isEmpty()) "" else keep.joinToString("\n") + "\n")
                if (!tmp.renameTo(f)) { f.delete(); tmp.renameTo(f) }
                counts[f.path] = keep.size
            } catch (_: Exception) { counts.remove(f.path) }
        }
    }

    fun count(ctx: Context, user: String): Int = synchronized(lock) {
        val f = file(ctx, user)
        counts.getOrPut(f.path) { if (!f.exists()) 0 else f.useLines { s -> s.count { it.isNotBlank() } } }
    }
}
