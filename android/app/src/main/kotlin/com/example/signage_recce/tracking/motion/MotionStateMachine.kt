package com.example.signage_recce.tracking.motion

import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/*
 * Movement-based capture engine (Phase 3; promoted from the Phase 2 proof of concept, rules unchanged). Not yet wired into
 * TrackingService: the 10-minute INTERVAL capture stays the behaviour until a later phase switches a session to MOTION mode.
 *
 * Two separate ideas:
 *  - a VALID reading (verdict ACCEPTED) drives the motion state (moving / stationary evidence, `lastAccepted`);
 *  - a RECORDED point (`Outcome.record`) is what the service may store and upload: the first reading after start / resume, then
 *    only a valid reading at least `movementThresholdM` from the LAST RECORDED point. Rejected, suspect and short-move readings
 *    never move that reference.
 * Production uses the moving / low-power intervals only; `Outcome.fastSampling` belongs to the proof-of-concept service.
 *
 * Pure Kotlin (no Android classes) so the rules can be replayed in JVM unit tests. It never invents, moves or rewrites a coordinate:
 * every observation it is given is judged and either accepted, held as a suspect, or rejected with a reason; the caller logs the
 * original observation untouched next to the verdict.
 */

enum class MotionState { INITIALIZING, MOVING, STATIONARY_CANDIDATE, STATIONARY_CONFIRMED, INTERRUPTED, RESUMED, GPS_UNAVAILABLE, PERMISSION_DENIED }

/**
 * STATIONARY_SAMPLING (tracking config v2 only): confirmed stationary, GPS + network asked every [MotionConfig.stationarySampleMs]
 * (20 s). The readings are kept on the phone as stationary samples; only the recording gate still decides what becomes a point.
 */
enum class Monitoring { HIGH_ACCURACY, LOW_POWER, STATIONARY_SAMPLING, NONE }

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

/** Approved Phase 3 values: 30 s moving, 50 m, 25 m / 2 min stationary (3 supporting readings), 60 s low power, 5 min heartbeat. */
data class MotionConfig(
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
    /** While STATIONARY_CONFIRMED: a status-only "still here" signal this often. Never a GPS point, never a coordinate. */
    val heartbeatIntervalMs: Long = 300_000L,
    /**
     * Leaving a stop at 30 s sampling (faster than ~1.7 m/s): the confirming reading is more than 50 m past the suspect. It still
     * confirms when the outward gain from the anchor is at least this share of the suspect->current displacement (a straight
     * departure gives 1.0; drift that jumps sideways around the stop gives far less).
     */
    val departureProgressRatio: Double = 0.5,
    /**
     * GPS recovery (approved 5 min): while STATIONARY_CONFIRMED on LOW_POWER (network / passive only), no usable reading (within
     * [maxAccuracyM]) for this long starts ONE temporary HIGH_ACCURACY burst. A low-power cell fix (100 m+) is rejected by the accuracy
     * rule, so without this the GPS radio would never be switched on again and a departure could never be detected.
     */
    val lowPowerRecoveryMs: Long = 300_000L,
    /** Length of one recovery burst (GPS + network at the moving rate). Ends early on the first usable reading; never continuous. */
    val recoveryBurstMs: Long = 120_000L,
    /**
     * Leaving a stop: the last usable reading taken AT the stop is stored too, when the last recorded point is at least this old. A still
     * phone records nothing, so after a long stay the route had only the arrival point and the first point after leaving (a hole, cut as a
     * GPS gap after 30 min). At most one such point per departure; short stops are unchanged.
     */
    val stayPointMinAgeMs: Long = 300_000L,
    /**
     * Tracking config v2: extra distance on top of [movementThresholdM] before a reading counts as "away" from the stationary anchor
     * (candidate reset and departure suspect). With radius == threshold (25 m / 25 m) this is the hysteresis band that stops drift from
     * flipping the state. 0 = v1 behaviour (unchanged). Start value only: calibrate on real devices.
     */
    val departureMarginM: Double = 0.0,
    /** Tracking config v2: GPS + network request interval while confirmed stationary (20 s). Null = v1 low-power monitoring. */
    val stationarySampleMs: Long? = null,
    /** Tracking config v2: while confirmed stationary, the newest stationary sample is uploaded this often (stay update, 10 min). */
    val stayUpdateMs: Long = 600_000L,
    /** Tracking config v3: the status-only heartbeat runs in every working state (moving too), not only while stationary. */
    val heartbeatAllStates: Boolean = false,
    /**
     * Tracking config v3: GPS is asked every [movingIntervalMs] (10 s) while moving, but movement is judged once per this window on
     * the most accurate reading of the window (see EvaluationWindow, applied by the service). Null = every reading is judged (v1/v2).
     */
    val evaluationIntervalMs: Long? = null,
    /**
     * Tracking config v4: every usable reading that did not become a point is kept as raw evidence (encrypted, uploaded in batches after
     * the stop), and GPS / network readings of the same moment are reduced to one (see ReadingFilter).
     */
    val rawEvidence: Boolean = false,
) {
    init {
        require(stationaryRadiusM in 5.0..movementThresholdM) { "stationary radius must not exceed the movement threshold" }
        require(heartbeatIntervalMs > 0) { "heartbeat interval must be positive" }
        require(lowPowerRecoveryMs > 0 && recoveryBurstMs > 0) { "recovery timings must be positive" }
        require(departureProgressRatio in 0.1..1.0) { "departure progress ratio must be between 0.1 and 1" }
        require(departureMarginM in 0.0..100.0) { "departure margin must be between 0 and 100 m" }
        require(stationarySampleMs == null || stationarySampleMs in 5_000L..maxOf(movingIntervalMs, evaluationIntervalMs ?: 0L)) { "stationary sample interval must be 5 s..moving / evaluation interval" }
        require(evaluationIntervalMs == null || evaluationIntervalMs in movingIntervalMs..300_000L) { "evaluation window must be at least the GPS interval" }
        require(stayUpdateMs >= 60_000L) { "stay update interval must be at least 60 s" }
    }

    /** True when this is the v2 profile (stationary sampling on). */
    val sampling: Boolean get() = stationarySampleMs != null

    companion object {
        /** Approved 2026-12-24 (tracking config v2): 25 m movement, 25 m / 2 min stationary, 20 s stationary GPS + network, 10 min stay update. */
        fun v2(): MotionConfig = MotionConfig(movementThresholdM = 25.0, stationaryRadiusM = 25.0, departureMarginM = 10.0, stationarySampleMs = 20_000L)

        /**
         * Approved Phase 6 (tracking config v3): GPS every 10 s while moving, movement judged every 30 s, 25 m threshold, 10 m departure
         * margin, 25 m / 2 min stationary, 30 s stationary GPS + network, stay update every 2 min, 5 min heartbeat in every state.
         */
        fun v3(): MotionConfig = MotionConfig(
            movingIntervalMs = 10_000L, evaluationIntervalMs = 30_000L, movementThresholdM = 25.0, stationaryRadiusM = 25.0, departureMarginM = 10.0,
            stationarySampleMs = 30_000L, stayUpdateMs = 120_000L, heartbeatIntervalMs = 300_000L, heartbeatAllStates = true,
        )

        /**
         * Tracking config v4: GPS every 10 s moving and stationary, every reading judged, movement beyond exactly 25 m (no margin). The
         * second-reading check and the accuracy rule (a reading must be farther than its own reported error) are unchanged.
         */
        fun v4(): MotionConfig = v3().copy(evaluationIntervalMs = null, departureMarginM = 0.0, stationarySampleMs = 10_000L, rawEvidence = true)

        /** Profile for a server-issued tracking config version (unknown / older = v1; newer than 4 = v4). */
        fun forVersion(version: Int): MotionConfig = when {
            version >= 4 -> v4()
            version >= 3 -> v3()
            version == 2 -> v2()
            else -> MotionConfig()
        }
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
    /** True only for a point to store / upload (first reading, or >= movementThresholdM from the last recorded point). */
    val record: Boolean = false,
    /** Distance from the last RECORDED point (before this reading), when there is one. */
    val distFromRecordedM: Double? = null,
    /**
     * Only on the reading that confirms a departure: the last real reading at the stop, to be stored BEFORE this one with its own event id,
     * time and coordinate (see [MotionConfig.stayPointMinAgeMs]). It is never the 50 m reference and not counted in `recordedCount`.
     */
    val stayPoint: Observation? = null,
    /** v2 only: a usable reading while confirmed stationary that is NOT a recorded point. Kept on the phone (stationary sample). */
    val stationarySample: Boolean = false,
)

class MotionStateMachine(val cfg: MotionConfig = MotionConfig()) {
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
    /** The last point handed out for storage (Outcome.record). Only a recorded reading replaces it. */
    var lastRecorded: Observation? = null
        private set
    var recordedCount: Int = 0
        private set
    /** Heartbeat clock base: the elapsed time of the stop confirmation, then of the last heartbeat. Null when not stationary. */
    private var heartbeatBaseMs: Long? = null
    /** GPS recovery clock base while confirmed stationary: the stop confirmation, the last usable reading, or the end of the last burst. */
    private var recoveryBaseMs: Long? = null
    /** End of the running recovery burst (elapsed ms); null = no burst. */
    private var recoveryUntilMs: Long? = null
    /** Recovery bursts started in this run (diagnostics only). */
    var recoveryBursts: Int = 0
        private set
    /** True while a temporary HIGH_ACCURACY recovery burst runs (diagnostics: the status screen shows it). */
    val recovering: Boolean get() = recoveryUntilMs != null

    val monitoring: Monitoring
        get() = when (state) {
            MotionState.STATIONARY_CONFIRMED -> when {
                suspect != null || recoveryUntilMs != null -> Monitoring.HIGH_ACCURACY
                cfg.sampling -> Monitoring.STATIONARY_SAMPLING
                else -> Monitoring.LOW_POWER
            }
            MotionState.INTERRUPTED, MotionState.GPS_UNAVAILABLE, MotionState.PERMISSION_DENIED -> Monitoring.NONE
            else -> Monitoring.HIGH_ACCURACY
        }

    /**
     * F1: a confirmed stop that survives a service / process restart. Only this is carried over; every other state restarts fresh
     * (a moving or not-yet-confirmed person gets a new first point, never a line across the unknown gap).
     */
    data class StopSnapshot(val anchor: Observation, val lastRecorded: Observation, val sinceElapsedMs: Long)

    /** The current confirmed stop, or null when the person is not confirmed stationary (nothing to carry over). */
    fun stopSnapshot(): StopSnapshot? {
        val a = anchor
        val r = lastRecorded
        return if (state == MotionState.STATIONARY_CONFIRMED && a != null && r != null) StopSnapshot(a, r, candidateSince) else null
    }

    private var restoredStop: StopSnapshot? = null
    val restorePending: Boolean get() = restoredStop != null

    /**
     * F1: offers a saved stop to a NEW engine (INITIALIZING only). Nothing changes yet: the first fresh accurate reading decides.
     * Inside the stop radius -> the stop continues (same anchor and start, no new point). Anywhere else -> dropped, normal first fix.
     */
    fun restoreStop(s: StopSnapshot): Boolean {
        if (state != MotionState.INITIALIZING) return false
        restoredStop = s
        return true
    }

    val stationarySinceElapsedMs: Long?
        get() = if (state == MotionState.STATIONARY_CANDIDATE || state == MotionState.STATIONARY_CONFIRMED) candidateSince else null

    /** Judges one reading (motion rules unchanged), then decides whether it is a point to record. */
    fun onObservation(o: Observation): Outcome {
        val judged = judge(o)
        syncHeartbeat(o.elapsedMs)
        syncRecovery(o.elapsedMs, usable = judged.verdict in USABLE)
        // The monitoring level after the recovery clock saw this reading (a usable reading ends a running burst).
        val r = if (judged.monitoring == monitoring) judged else judged.copy(monitoring = monitoring)
        if (r.verdict != Verdict.ACCEPTED && r.verdict != Verdict.SUSPECT_CONFIRMED && r.verdict != Verdict.SUSPECT_DISCARDED) return r
        val ref = lastRecorded
        val d = if (ref == null) null else distance(ref, o)
        // v2: radius == threshold (25 m), so a drift reading 25-35 m from the stop would pass the distance gate. While the person is
        // (becoming) stationary, only a confirmed departure (state MOVING) may record; everything else stays a local sample.
        val still = r.state == MotionState.STATIONARY_CONFIRMED || r.state == MotionState.STATIONARY_CANDIDATE
        if (cfg.sampling && still && r.verdict == Verdict.ACCEPTED && ref != null) {
            return r.copy(distFromRecordedM = d, stayPoint = null, stationarySample = r.state == MotionState.STATIONARY_CONFIRMED)
        }
        if (d != null && d < cfg.movementThresholdM) {
            val sample = cfg.sampling && r.verdict == Verdict.ACCEPTED && r.state == MotionState.STATIONARY_CONFIRMED
            return r.copy(distFromRecordedM = d, stayPoint = null, stationarySample = sample)
        }
        val stay = r.stayPoint?.takeIf { ref != null && it.elapsedMs - ref.elapsedMs >= cfg.stayPointMinAgeMs }
        lastRecorded = o
        recordedCount++
        return r.copy(record = true, distFromRecordedM = d, stayPoint = stay)
    }

    /**
     * Heartbeat (status only): true when the person has been confirmed stationary and `heartbeatIntervalMs` has passed since the
     * confirmation or the last [markHeartbeat]. Reads no GPS, returns no coordinate and changes no point or state.
     */
    fun heartbeatDue(nowElapsedMs: Long): Boolean {
        val base = heartbeatBaseMs ?: return false
        val working = if (cfg.heartbeatAllStates) state in HEARTBEAT_STATES else state == MotionState.STATIONARY_CONFIRMED
        return working && nowElapsedMs - base >= cfg.heartbeatIntervalMs
    }

    /** The service sent a heartbeat: the next one is due a full interval later. Ignored when none is due. */
    fun markHeartbeat(nowElapsedMs: Long): Boolean {
        if (!heartbeatDue(nowElapsedMs)) return false
        heartbeatBaseMs = nowElapsedMs
        return true
    }

    /** Starts the heartbeat clock when a stop is confirmed; clears it when the person is no longer confirmed stationary. */
    private fun syncHeartbeat(atElapsedMs: Long) {
        if (cfg.heartbeatAllStates) {
            // v3: one clock for the whole run; a broken state (no GPS / permission / interrupted) sends nothing (see heartbeatDue).
            if (state !in HEARTBEAT_STATES) heartbeatBaseMs = null else if (heartbeatBaseMs == null) heartbeatBaseMs = atElapsedMs
            return
        }
        if (state != MotionState.STATIONARY_CONFIRMED) heartbeatBaseMs = null
        else if (heartbeatBaseMs == null) heartbeatBaseMs = atElapsedMs
    }

    /**
     * GPS recovery clock. Outside STATIONARY_CONFIRMED there is no recovery (MOVING already runs HIGH_ACCURACY). A usable reading
     * (accuracy within the limit, whatever its verdict) restarts the clock and ends a running burst: the 25 m / 2 min and 50 m rules then
     * judge it as before (a far reading becomes a suspect and keeps HIGH_ACCURACY through the existing departure check).
     */
    private fun syncRecovery(atElapsedMs: Long, usable: Boolean) {
        if (state != MotionState.STATIONARY_CONFIRMED) { recoveryBaseMs = null; recoveryUntilMs = null; return }
        if (usable) { recoveryBaseMs = atElapsedMs; recoveryUntilMs = null }
        else if (recoveryBaseMs == null) recoveryBaseMs = atElapsedMs
    }

    /** Timer part of the recovery: starts a burst after [MotionConfig.lowPowerRecoveryMs] without a usable reading, ends it after its length. */
    private fun recoveryTick(nowElapsedMs: Long): String? {
        if (state != MotionState.STATIONARY_CONFIRMED) { recoveryBaseMs = null; recoveryUntilMs = null; return null }
        val until = recoveryUntilMs
        if (until != null) {
            if (nowElapsedMs < until) return null
            // No usable reading in the whole burst: back to low power; the next burst waits a full recovery interval again.
            recoveryUntilMs = null
            recoveryBaseMs = nowElapsedMs
            return "RECOVERY_BURST_ENDED(NO_USABLE_READING)"
        }
        val base = recoveryBaseMs ?: run { recoveryBaseMs = nowElapsedMs; return null }
        if (suspect != null || nowElapsedMs - base < cfg.lowPowerRecoveryMs) return null
        recoveryUntilMs = nowElapsedMs + cfg.recoveryBurstMs
        recoveryBursts++
        return "LOW_POWER->RECOVERY_BURST(NO_USABLE_READING_${(nowElapsedMs - base) / 1000}S)"
    }

    private fun judge(o: Observation): Outcome {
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
            val saved = restoredStop
            restoredStop = null
            if (saved != null && state == MotionState.INITIALIZING && o.elapsedMs >= saved.anchor.elapsedMs &&
                distance(saved.anchor, o) <= cfg.stationaryRadiusM
            ) {
                // F1: a fresh reading at the saved stop -> the stop continues; no point is recorded (lastRecorded is the saved one).
                lastAccepted = o; anchor = saved.anchor; candidateSince = saved.sinceElapsedMs; support = cfg.minSupportPoints
                suspect = null; bandStrikes = 0
                lastRecorded = saved.lastRecorded
                state = MotionState.STATIONARY_CONFIRMED
                heartbeatBaseMs = o.elapsedMs
                recoveryBaseMs = o.elapsedMs; recoveryUntilMs = null
                return out(Verdict.ACCEPTED, "RESTORED_STOP", "${before}->STATIONARY_CONFIRMED")
            }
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
            val departing = state == MotionState.STATIONARY_CONFIRMED
            // Original rule (unchanged): the second reading lies close to the suspect. Leaving a stop may also be confirmed by a
            // genuine outward progression from the stationary anchor (outwardDeparture), which faster departures need at 30 s.
            val consistent = !expired && (
                (distance(pending, o) <= cfg.movementThresholdM && (!departing || farFromAnchor(o))) ||
                    (departing && outwardDeparture(prev, pending, o))
                )
            if (consistent) {
                val wasStop = state == MotionState.STATIONARY_CONFIRMED
                val first = evaluate(pending)
                var second: String? = null
                val departed = wasStop && state == MotionState.MOVING
                if (departed) {
                    // The confirming reading is evidence of movement, not the start of a new stop: just remember it as the last point.
                    lastAccepted = o
                    movementFirstEvidenceAtElapsedMs = pending.elapsedMs
                    movementDetectedAtElapsedMs = o.elapsedMs
                } else {
                    second = evaluate(o)
                }
                return out(Verdict.SUSPECT_CONFIRMED, "SUSPECT_${pending.eventId}_CONFIRMED_BY_${o.eventId}", second ?: first, dist(prev, o), dist(anchor, o))
                    .copy(stayPoint = if (departed) prev else null) // `prev` = last accepted reading while still at the stop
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
        if (state == MotionState.STATIONARY_CONFIRMED) return recoveryTick(nowElapsedMs)
        if (state != MotionState.STATIONARY_CANDIDATE) return null
        val last = lastAccepted ?: return null
        val a = anchor ?: return null
        if (suspect != null) return null
        if (nowElapsedMs - last.elapsedMs > cfg.movingIntervalMs * 2) return null // evidence is stale: do not confirm on old data
        if (distance(a, last) > cfg.stationaryRadiusM) return null
        if (nowElapsedMs - candidateSince < cfg.stationaryConfirmMs || support < cfg.minSupportPoints) return null
        state = MotionState.STATIONARY_CONFIRMED
        syncHeartbeat(nowElapsedMs)
        recoveryBaseMs = last.elapsedMs; recoveryUntilMs = null // the recovery clock runs from the last usable reading
        return "STATIONARY_CANDIDATE->STATIONARY_CONFIRMED(TIMER)"
    }

    fun interrupt(kind: MotionState, reason: String): String {
        require(kind == MotionState.INTERRUPTED || kind == MotionState.GPS_UNAVAILABLE || kind == MotionState.PERMISSION_DENIED)
        val t = "${state}->${kind}($reason)"
        state = kind
        restoredStop = null
        anchor = null; suspect = null; support = 0; bandStrikes = 0; heartbeatBaseMs = null
        recoveryBaseMs = null; recoveryUntilMs = null
        return t
    }

    /** Monitoring is possible again. The next accepted reading starts fresh; older points are never joined to it. */
    fun resume(): String {
        val t = "${state}->RESUMED"
        state = MotionState.RESUMED
        restoredStop = null
        lastAccepted = null; anchor = null; suspect = null; support = 0; bandStrikes = 0; heartbeatBaseMs = null
        recoveryBaseMs = null; recoveryUntilMs = null
        lastRecorded = null // the first reading after a gap is recorded fresh, never measured across the gap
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
                } else if (d >= cfg.movementThresholdM + cfg.departureMarginM) {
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
        return distance(a, p) > max(cfg.movementThresholdM + cfg.departureMarginM, p.accuracy)
    }

    /**
     * Departure from a confirmed stop with the suspect -> current reading farther apart than the movement threshold. Every check uses
     * the existing anchor, accuracy and jump rules; none of them is relaxed:
     *  - current reading is itself far from the anchor (threshold AND its own accuracy, as [farFromAnchor]);
     *  - time moves forward from the suspect;
     *  - suspect -> current displacement and the outward gain from the anchor both exceed the noise margin
     *    (stationary radius, or the larger reported accuracy of the two readings);
     *  - the gain is at least [MotionConfig.departureProgressRatio] of the displacement (moving away, not around the stop);
     *  - neither last accepted -> suspect nor suspect -> current implies more than [MotionConfig.jumpSpeedMps].
     * Being farther from the anchor alone is never enough.
     */
    private fun outwardDeparture(prev: Observation, pending: Observation, o: Observation): Boolean {
        val a = anchor ?: return false
        if (!farFromAnchor(o)) return false
        val dtSec = (o.elapsedMs - pending.elapsedMs) / 1000.0
        if (dtSec <= 0.0) return false
        val disp = distance(pending, o)
        val gain = distance(a, o) - distance(a, pending)
        val margin = max(cfg.stationaryRadiusM, max(pending.accuracy, o.accuracy))
        if (disp < margin || gain < margin) return false
        if (gain < disp * cfg.departureProgressRatio) return false
        if (disp / dtSec > cfg.jumpSpeedMps) return false
        val dtPrev = max(1.0, (pending.elapsedMs - prev.elapsedMs) / 1000.0)
        return distance(prev, pending) / dtPrev <= cfg.jumpSpeedMps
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
        /** Readings that passed the validity and accuracy rules (usable evidence), whatever the motion verdict. */
        private val USABLE = setOf(Verdict.ACCEPTED, Verdict.SUSPECT_PENDING, Verdict.SUSPECT_CONFIRMED, Verdict.SUSPECT_DISCARDED)
        /** States in which a v3 heartbeat may be sent: the service works (a broken state must never look like proof that tracking runs). */
        val HEARTBEAT_STATES = setOf(MotionState.INITIALIZING, MotionState.RESUMED, MotionState.MOVING, MotionState.STATIONARY_CANDIDATE, MotionState.STATIONARY_CONFIRMED)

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
object MotionStats {
    data class Summary(val count: Int, val medianMs: Long?, val p90Ms: Long?, val maxMs: Long?)

    fun intervals(elapsedMs: List<Long>): List<Long> = elapsedMs.sorted().zipWithNext { a, b -> b - a }

    fun summarize(deltas: List<Long>): Summary {
        if (deltas.isEmpty()) return Summary(0, null, null, null)
        val s = deltas.sorted()
        fun pct(p: Double) = s[min(s.size - 1, max(0, kotlin.math.ceil(p * s.size).toInt() - 1))]
        return Summary(s.size, pct(0.5), pct(0.9), s.last())
    }
}
