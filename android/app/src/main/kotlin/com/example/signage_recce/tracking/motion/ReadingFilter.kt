package com.example.signage_recce.tracking.motion

/**
 * Tracking config v4: GPS and network are asked together every 10 s, so one moment can give two readings. This keeps ONE real reading per
 * interval (nothing is averaged or changed) so a two-hour stop is about 720 readings, not 1440:
 * - a usable GPS reading passes once per interval;
 * - a usable network reading passes only while GPS has given nothing usable for [gpsFreshMs] (inside a building);
 * - an inaccurate reading passes only while nothing usable came for [gpsFreshMs] (it still proves "GPS weak").
 * Pure Kotlin, monotonic clock only.
 */
class ReadingFilter(intervalMs: Long, private val maxAccuracyM: Double) {
    /** Android delivers a little early or late: a reading this long after the previous one is the next one. */
    private val minGapMs = intervalMs * 6 / 10
    private val gpsFreshMs = intervalMs * 5 / 2
    private var lastUsable: Long? = null
    private var lastGps: Long? = null
    private var lastPoor: Long? = null

    private fun within(t: Long?, now: Long, ms: Long) = t != null && now - t < ms

    fun pass(elapsedMs: Long, accuracy: Double, gps: Boolean): Boolean {
        if (accuracy > maxAccuracyM) {
            if (within(lastUsable, elapsedMs, gpsFreshMs) || within(lastPoor, elapsedMs, minGapMs)) return false
            lastPoor = elapsedMs
            return true
        }
        if (gps) {
            if (within(lastGps, elapsedMs, minGapMs)) return false
            lastGps = elapsedMs
        } else if (within(lastGps, elapsedMs, gpsFreshMs) || within(lastUsable, elapsedMs, minGapMs)) return false
        lastUsable = elapsedMs
        return true
    }
}
