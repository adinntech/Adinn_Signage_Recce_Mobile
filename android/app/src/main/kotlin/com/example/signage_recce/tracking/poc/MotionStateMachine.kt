package com.example.signage_recce.tracking.poc

import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/*
 * PHASE 2 PROOF OF CONCEPT (test only). Nothing in the production tracking flow references this package.
 *
 * Pure Kotlin (no Android classes) so the rules can be replayed in JVM unit tests. It never invents, moves or rewrites a coordinate:
 * every observation it is given is judged and either accepted, held as a suspect, or rejected with a reason; the caller logs the
 * original observation untouched next to the verdict.
 */

enum class MotionState { INITIALIZING, MOVING, STATIONARY_CANDIDATE, STATIONARY_CONFIRMED, INTERRUPTED, RESUMED, GPS_UNAVAILABLE, PERMISSION_DENIED }

enum class Monitoring { HIGH_ACCURACY, LOW_POWER, NONE }

enum class Verdict {
    ACCEPTED,
    SUSPECT_PENDING,
    SUSPECT_CONFIRMED,
    SUSPECT_DISCARDED,
    REJECTED_INVALID,
    REJECTED_POOR_ACCURACY,
    REJECTED_OUT_OF_ORDER,
    DUPLICATE,
    IGNORED_NO_MONITORING,
}

/** All thresholds are constants of the experiment so 20 m vs 25 m (and the rest) can be judged from device evidence. */
data class PocConfig(
    val movingIntervalMs: Long = 30_000L,
    val movementThresholdM: Double = 50.0,
    /** Stationary confirmation area. Approved range 20-25 m; the movement threshold is a different number (hysteresis band between). */
    val stationaryRadiusM: Double = 25.0,
    val stationaryConfirmMs: Long = 120_000L,
    /** Observations less accurate than this are logged as rejected and never move the state. */
    val maxAccuracyM: Double = 50.0,
    /** A single reading never confirms stationary: at least this many accepted points inside the radius. */
    val minSupportPoints: Int = 3,
    /** Implied speed (m/s) above which a far point is held as a suspect (about 200 km/h). */
    val jumpSpeedMps: Double = 55.0,
    /** Consecutive points in the hysteresis band (radius..movement threshold) that end a stationary candidate. */
    val bandStrikesToReset: Int = 2,
    /** A suspect that is not confirmed within this time is dropped. */
    val suspectWindowMs: Long = 120_000L,
    val lowPowerIntervalMs: Long = 60_000L,
) {
    init {
        require(stationaryRadiusM in 5.0..movementThresholdM) { "stationary radius must not exceed the movement threshold" }
    }
}

data class Observation(
    val eventId: String,
    /** Monotonic time (SystemClock.elapsedRealtime of the fix). Order and elapsed-time rules use ONLY this. */
    val elapsedMs: Long,
    val wallMs: Long,
    val lat: Double,
    val lng: Double,
    val accuracy: Double,
    val provider: String,
)

data class Outcome(
    val verdict: Verdict,
    val state: MotionState,
    val previousState: MotionState,
    val transition: String?,
    val reason: String,
    val distFromAcceptedM: Double?,
    val distFromAnchorM: Double?,
    val monitoring: Monitoring,
    /** The movement is only claimed after a second GPS-grade reading: the service samples fast until it is settled. */
    val fastSampling: Boolean,
    val stationarySinceElapsedMs: Long?,
    val suspectEventId: String?,
)

class MotionStateMachine(val cfg: PocConfig = PocConfig()) {
    var state: MotionState = MotionState.INITIALIZING
        private set
    private var lastAccepted: Observation? = null
    private var anchor: Observation? = null
    private var candidateSince = 0L
    private var support = 0
    private var bandStrikes = 0
    private var lastSeenElapsed = Long.MIN_VALUE
    private var lastSeen: Observation? = null
    private var suspect: Observation? = null
    /** When the claim "movement" became trusted (second reading), and when the first evidence of it was seen. */
    var movementDetectedAtElapsedMs: Long? = null
        private set
    var movementFirstEvidenceAtElapsedMs: Long? = null
        private set

    val monitoring: Monitoring
        get() = when (state) {
            MotionState.STATIONARY_CONFIRMED -> if (suspect != null) Monitoring.HIGH_ACCURACY else Monitoring.LOW_POWER
            MotionState.INTERRUPTED, MotionState.GPS_UNAVAILABLE, MotionState.PERMISSION_DENIED -> Monitoring.NONE
            else -> Monitoring.HIGH_ACCURACY
        }

    val stationarySinceElapsedMs: Long?
        get() = if (state == MotionState.STATIONARY_CANDIDATE || state == MotionState.STATIONARY_CONFIRMED) candidateSince else null

    fun onObservation(o: Observation): Outcome {
        val before = state
        fun out(v: Verdict, reason: String, transition: String? = null, dAcc: Double? = null, dAnc: Double? = null) = Outcome(
            v, state, before, transition, reason, dAcc, dAnc, monitoring, state == MotionState.STATIONARY_CONFIRMED && suspect != null,
            stationarySinceElapsedMs, suspect?.eventId,
        )

        if (!valid(o)) return out(Verdict.REJECTED_INVALID, "INVALID_COORDINATES_OR_ACCURACY")
        if (state == MotionState.INTERRUPTED || state == MotionState.GPS_UNAVAILABLE || state == MotionState.PERMISSION_DENIED) {
            return out(Verdict.IGNORED_NO_MONITORING, "NO_MONITORING_IN_$state")
        }
        if (o.elapsedMs < lastSeenElapsed) return out(Verdict.REJECTED_OUT_OF_ORDER, "ELAPSED_BEFORE_LAST_SEEN")
        val seen = lastSeen
        if (seen != null && o.elapsedMs == lastSeenElapsed && seen.lat == o.lat && seen.lng == o.lng) return out(Verdict.DUPLICATE, "SAME_ELAPSED_AND_COORDINATES")
        lastSeenElapsed = o.elapsedMs
        lastSeen = o
        if (o.accuracy > cfg.maxAccuracyM) return out(Verdict.REJECTED_POOR_ACCURACY, "ACCURACY_${o.accuracy.toInt()}_OVER_${cfg.maxAccuracyM.toInt()}")

        // First reading after start or after an interruption: a new anchor of knowledge, never bridged to older points.
        if (state == MotionState.INITIALIZING || state == MotionState.RESUMED) {
            val reason = if (state == MotionState.INITIALIZING) "FIRST_FIX" else "RESUMED_FIRST_FIX"
            lastAccepted = o; anchor = null; suspect = null; support = 0; bandStrikes = 0
            state = MotionState.MOVING
            return out(Verdict.ACCEPTED, reason, "${before}->MOVING")
        }

        val prev = lastAccepted!!
        // A pending suspect is settled by the next reading: consistent with it -> real; otherwise it is dropped and kept only in the log.
        val pending = suspect
        if (pending != null) {
            suspect = null
            val expired = o.elapsedMs - pending.elapsedMs > cfg.suspectWindowMs
            val consistent = !expired && distance(pending, o) <= cfg.movementThresholdM &&
                (state != MotionState.STATIONARY_CONFIRMED || farFromAnchor(o))
            if (consistent) {
                val wasStop = state == MotionState.STATIONARY_CONFIRMED
                val first = evaluate(pending)
                var second: String? = null
                if (wasStop && state == MotionState.MOVING) {
                    // The confirming reading is evidence of movement, not the start of a new stop: just remember it as the last point.
                    lastAccepted = o
                    movementFirstEvidenceAtElapsedMs = pending.elapsedMs
                    movementDetectedAtElapsedMs = o.elapsedMs
                } else {
                    second = evaluate(o)
                }
                return out(Verdict.SUSPECT_CONFIRMED, "SUSPECT_${pending.eventId}_CONFIRMED_BY_${o.eventId}", second ?: first, dist(prev, o), dist(anchor, o))
            }
            val again = suspicious(o, prev)
            if (again) { suspect = o; return out(Verdict.SUSPECT_PENDING, "NEW_SUSPECT_AFTER_DISCARD_OF_${pending.eventId}", null, dist(prev, o), dist(anchor, o)) }
            val t = evaluate(o)
            return out(Verdict.SUSPECT_DISCARDED, "SUSPECT_${pending.eventId}_NOT_CONFIRMED", t, dist(prev, o), dist(anchor, o))
        }

        if (suspicious(o, prev)) {
            suspect = o
            return out(Verdict.SUSPECT_PENDING, if (state == MotionState.STATIONARY_CONFIRMED) "DEPARTURE_NEEDS_SECOND_READING" else "IMPLIED_SPEED_ABOVE_LIMIT", null, distance(prev, o), dist(anchor, o))
        }
        val dAcc = distance(prev, o)
        val dAnc = dist(anchor, o)
        val t = evaluate(o)
        return out(Verdict.ACCEPTED, t ?: "NO_CHANGE", t, dAcc, dAnc)
    }

    /**
     * Timer hook. Confirmation must not wait for the next reading (it may arrive late): once the evidence window is long enough and
     * the last accepted reading is recent and inside the radius, confirm now. Returns the transition text, or null.
     */
    fun onTick(nowElapsedMs: Long): String? {
        if (state != MotionState.STATIONARY_CANDIDATE) return null
        val last = lastAccepted ?: return null
        val a = anchor ?: return null
        if (suspect != null) return null
        if (nowElapsedMs - last.elapsedMs > cfg.movingIntervalMs * 2) return null // evidence is stale: do not confirm on old data
        if (distance(a, last) > cfg.stationaryRadiusM) return null
        if (nowElapsedMs - candidateSince < cfg.stationaryConfirmMs || support < cfg.minSupportPoints) return null
        state = MotionState.STATIONARY_CONFIRMED
        return "STATIONARY_CANDIDATE->STATIONARY_CONFIRMED(TIMER)"
    }

    fun interrupt(kind: MotionState, reason: String): String {
        require(kind == MotionState.INTERRUPTED || kind == MotionState.GPS_UNAVAILABLE || kind == MotionState.PERMISSION_DENIED)
        val t = "${state}->${kind}($reason)"
        state = kind
        anchor = null; suspect = null; support = 0; bandStrikes = 0
        return t
    }

    /** Monitoring is possible again. The next accepted reading starts fresh; older points are never joined to it. */
    fun resume(): String {
        val t = "${state}->RESUMED"
        state = MotionState.RESUMED
        lastAccepted = null; anchor = null; suspect = null; support = 0; bandStrikes = 0
        return t
    }

    /* --------------------------------------------------------------------------------------------------------- */

    private fun evaluate(p: Observation): String? {
        val prev = lastAccepted
        val from = state
        lastAccepted = p
        when (state) {
            MotionState.MOVING -> {
                if (prev != null && distance(prev, p) <= cfg.stationaryRadiusM) {
                    anchor = prev; candidateSince = prev.elapsedMs; support = 2; bandStrikes = 0
                    state = MotionState.STATIONARY_CANDIDATE
                    return "MOVING->STATIONARY_CANDIDATE"
                }
            }
            MotionState.STATIONARY_CANDIDATE -> {
                val a = anchor!!
                val d = distance(a, p)
                if (d <= cfg.stationaryRadiusM) {
                    support++; bandStrikes = 0
                    if (p.elapsedMs - candidateSince >= cfg.stationaryConfirmMs && support >= cfg.minSupportPoints) {
                        state = MotionState.STATIONARY_CONFIRMED
                        return "STATIONARY_CANDIDATE->STATIONARY_CONFIRMED"
                    }
                } else if (d >= cfg.movementThresholdM) {
                    resetToMoving()
                    return "STATIONARY_CANDIDATE->MOVING(CANDIDATE_RESET_MOVEMENT)"
                } else {
                    // Hysteresis band: not evidence for stationary, not yet movement. One stray reading does not end the candidate.
                    bandStrikes++
                    if (bandStrikes >= cfg.bandStrikesToReset) {
                        resetToMoving()
                        return "STATIONARY_CANDIDATE->MOVING(CANDIDATE_RESET_DRIFT)"
                    }
                }
            }
            MotionState.STATIONARY_CONFIRMED -> {
                if (farFromAnchor(p)) {
                    resetToMoving()
                    return "STATIONARY_CONFIRMED->MOVING(MOVEMENT_DETECTED)"
                }
                // Anything inside the movement threshold is jitter / a short walk around the place: no state change.
            }
            else -> {}
        }
        return if (from == state) null else "$from->$state"
    }

    private fun resetToMoving() {
        state = MotionState.MOVING
        anchor = null; support = 0; bandStrikes = 0
    }

    private fun farFromAnchor(p: Observation): Boolean {
        val a = anchor ?: return false
        // Movement must exceed both the threshold and the reading's own reported error, otherwise it cannot be told from noise.
        return distance(a, p) > max(cfg.movementThresholdM, p.accuracy)
    }

    private fun suspicious(o: Observation, prev: Observation): Boolean {
        val d = distance(prev, o)
        val dt = max(1.0, (o.elapsedMs - prev.elapsedMs) / 1000.0)
        if (d > cfg.movementThresholdM && d / dt > cfg.jumpSpeedMps) return true
        // Leaving a confirmed stop is only believed after a second reading (a low-power fix can be tens of metres off).
        return state == MotionState.STATIONARY_CONFIRMED && farFromAnchor(o)
    }

    private fun dist(a: Observation?, b: Observation): Double? = if (a == null) null else distance(a, b)

    companion object {
        private const val R = 6_371_000.0

        fun valid(o: Observation): Boolean =
            o.lat.isFinite() && o.lng.isFinite() && o.accuracy.isFinite() &&
                o.lat in -90.0..90.0 && o.lng in -180.0..180.0 && !(o.lat == 0.0 && o.lng == 0.0) && o.accuracy >= 0.0

        fun distance(a: Observation, b: Observation): Double = haversine(a.lat, a.lng, b.lat, b.lng)

        fun haversine(lat1: Double, lng1: Double, lat2: Double, lng2: Double): Double {
            val p1 = Math.toRadians(lat1)
            val p2 = Math.toRadians(lat2)
            val dp = p2 - p1
            val dl = Math.toRadians(lng2 - lng1)
            val h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
            return 2 * R * atan2(sqrt(h), sqrt(1 - h))
        }
    }
}

/** Interval statistics for the device evidence (nearest-rank percentiles on actual capture deltas). */
object PocStats {
    data class Summary(val count: Int, val medianMs: Long?, val p90Ms: Long?, val maxMs: Long?)

    fun intervals(elapsedMs: List<Long>): List<Long> = elapsedMs.sorted().zipWithNext { a, b -> b - a }

    fun summarize(deltas: List<Long>): Summary {
        if (deltas.isEmpty()) return Summary(0, null, null, null)
        val s = deltas.sorted()
        fun pct(p: Double) = s[min(s.size - 1, max(0, kotlin.math.ceil(p * s.size).toInt() - 1))]
        return Summary(s.size, pct(0.5), pct(0.9), s.last())
    }
}
