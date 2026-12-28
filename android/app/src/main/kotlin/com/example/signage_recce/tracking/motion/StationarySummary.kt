package com.example.signage_recce.tracking.motion

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Phase 4: one summary of a confirmed stop, built from the real readings taken while the person stayed (nothing averaged into a fake
 * point). The anchor is the most accurate usable reading itself (its own coordinate and time). Sent to the server instead of every
 * stationary reading; the readings stay on the phone.
 */
class StationarySummaryBuilder(val fromMs: Long, private val sessions: JSONArray) {
    private var observations = 0
    private val usable = ArrayList<Observation>()

    val readings: Int get() = observations

    fun add(o: Observation, usableReading: Boolean) {
        observations++
        if (usableReading) usable += o
    }

    /** Null when no usable reading was taken at the stop (nothing to anchor: no summary is invented). */
    fun build(eventId: String, toMs: Long, endReason: String, configVersion: Int, episodeId: String? = null, rawCount: Int = 0): JSONObject? {
        if (usable.isEmpty() || sessions.length() == 0) return null
        val anchor = usable.minWith(compareBy<Observation> { it.accuracy }.thenBy { it.elapsedMs })
        val acc = usable.map { it.accuracy }.sorted()
        val p50 = if (acc.size % 2 == 1) acc[acc.size / 2] else (acc[acc.size / 2 - 1] + acc[acc.size / 2]) / 2
        val spread = usable.maxOf { metres(anchor.lat, anchor.lng, it.lat, it.lng) }
        return JSONObject()
            .put("kind", "summary")
            .put("eventId", eventId)
            .put("from", java.time.Instant.ofEpochMilli(fromMs).toString())
            .put("to", java.time.Instant.ofEpochMilli(maxOf(toMs, fromMs)).toString())
            .put("observations", observations)
            .put("usableObservations", usable.size)
            .put("anchor", JSONObject().put("lat", anchor.lat).put("lng", anchor.lng).put("accuracy", anchor.accuracy).put("capturedAt", java.time.Instant.ofEpochMilli(anchor.wallMs).toString()))
            .put("accuracyP50M", p50)
            .put("maxSpreadM", spread)
            .put("endReason", endReason)
            .put("configVersion", configVersion)
            .put("sessionIds", sessions)
            .apply { if (episodeId != null) put("episodeId", episodeId).put("rawCount", rawCount) } // config v4 only
    }

    companion object {
        val END_REASONS = setOf("DEPARTED", "SESSION_ENDED", "INTERRUPTED", "SERVICE_STOPPED")
        fun metres(aLat: Double, aLng: Double, bLat: Double, bLng: Double): Double {
            val r = 6371000.0
            val rad = Math.PI / 180
            val h = sin((bLat - aLat) * rad / 2).let { it * it } + cos(aLat * rad) * cos(bLat * rad) * sin((bLng - aLng) * rad / 2).let { it * it }
            return 2 * r * asin(sqrt(h))
        }
    }
}

/**
 * Tracking config v3: GPS is read every 10 s while moving, but movement is judged every 30 s on the MOST ACCURATE reading of that
 * window (a real reading; the others are not used for movement). Windows are measured on the monotonic clock.
 */
class EvaluationWindow<T>(private val windowMs: Long, private val accuracyOf: (T) -> Double, private val elapsedOf: (T) -> Long) {
    private var startMs: Long? = null
    private var best: T? = null

    /** Offers a reading; returns the best reading of a window once the window has run its length, else null. */
    fun offer(r: T): T? {
        val s = startMs ?: elapsedOf(r).also { startMs = it }
        val b = best
        if (b == null || accuracyOf(r) < accuracyOf(b)) best = r
        if (elapsedOf(r) - s >= windowMs) {
            val out = best
            reset()
            return out
        }
        return null
    }

    fun reset() { startMs = null; best = null }
}
