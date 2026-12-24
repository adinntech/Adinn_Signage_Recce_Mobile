package com.example.signage_recce.tracking.motion

/**
 * Capture mode of the ONE tracking service. INTERVAL is the default and keeps the 10-minute window capture exactly as before; MOTION
 * monitors continuously (30 s while moving, 60 s low-power while stationary) and records a point only through the [MotionStateMachine]
 * recording gate. Pure Kotlin (no Android types), so every rule here is unit tested on the JVM.
 */
enum class CaptureMode {
    INTERVAL, MOTION;

    companion object {
        /** Unknown / missing values (older app builds, older saved preferences) are INTERVAL: nothing changes for them. */
        fun parse(v: String?): CaptureMode = values().firstOrNull { it.name == v?.trim()?.uppercase() } ?: INTERVAL
    }
}

/** Timing rules per mode. INTERVAL values are the ones the service used before MOTION existed (unchanged). */
object CaptureTiming {
    /** INTERVAL: the 60 s floor the service always applied (protects the 60 s acquisition window). */
    const val INTERVAL_FLOOR_MS = 60_000L
    /** One INTERVAL acquisition window (same value as TrackingService.ACQ_MS). */
    const val INTERVAL_ACQ_MS = 60_000L
    /** Android may hold Handler / alarm work (Doze, maker battery managers) for several minutes even for a foreground service. */
    const val SCHEDULING_SLACK_MS = 60_000L
    /** Same 15-minute rule for both modes; only the evidence it is measured from differs (see [captureAlertDue]). */
    const val ALERT_AFTER_MS = 15 * 60_000L

    /**
     * The capture interval the service runs with. INTERVAL keeps the old clamp (requested, at least 60 s). MOTION ignores the requested
     * value: its moving target is the engine's 30 s (the 60 s floor would make 30 s impossible, so it is not applied to MOTION).
     */
    fun intervalMs(mode: CaptureMode, requestedMs: Long, cfg: MotionConfig = MotionConfig()): Long = when (mode) {
        CaptureMode.INTERVAL -> requestedMs.coerceAtLeast(INTERVAL_FLOOR_MS)
        CaptureMode.MOTION -> cfg.movingIntervalMs
    }

    /** Location request interval per monitoring level in MOTION (never the PoC 1 s fast sampling). 0 = no request. */
    fun monitoringIntervalMs(m: Monitoring, cfg: MotionConfig = MotionConfig()): Long = when (m) {
        Monitoring.HIGH_ACCURACY -> cfg.movingIntervalMs
        Monitoring.LOW_POWER -> cfg.lowPowerIntervalMs
        Monitoring.STATIONARY_SAMPLING -> cfg.stationarySampleMs ?: cfg.lowPowerIntervalMs
        Monitoring.NONE -> 0L
    }

    /**
     * How long the capture loop of the previous run may have been silent before one SERVICE_INTERRUPTED fault is reported.
     * INTERVAL: two intervals + one window (unchanged). MOTION: the loop writes its own tick every 60 s (moving and stationary), but a
     * stationary phone in Doze may only get the 5-minute heartbeat / alarm backstop: two heartbeats plus slack, so a normal stationary
     * period (or a held Handler) is never reported as an interruption.
     */
    fun interruptionThresholdMs(mode: CaptureMode, intervalMs: Long, cfg: MotionConfig = MotionConfig()): Long = when (mode) {
        CaptureMode.INTERVAL -> intervalMs * 2 + INTERVAL_ACQ_MS
        CaptureMode.MOTION -> cfg.heartbeatIntervalMs * 2 + SCHEDULING_SLACK_MS
    }

    /** When the first capture was really missed (start of the reported silent period). */
    fun missedFromMs(mode: CaptureMode, prevTickMs: Long, intervalMs: Long, cfg: MotionConfig = MotionConfig()): Long = when (mode) {
        CaptureMode.INTERVAL -> prevTickMs + intervalMs
        CaptureMode.MOTION -> prevTickMs + cfg.lowPowerIntervalMs // the slowest loop step: never earlier than a step could be late
    }

    fun interrupted(mode: CaptureMode, prevTickMs: Long, nowMs: Long, intervalMs: Long, cfg: MotionConfig = MotionConfig()): Boolean =
        prevTickMs > 0 && nowMs - prevTickMs > interruptionThresholdMs(mode, intervalMs, cfg)

    /** Alarm backstop delay: INTERVAL = its interval (unchanged); MOTION = one heartbeat (wakes a stationary phone at least that often). */
    fun alarmDelayMs(mode: CaptureMode, intervalMs: Long, cfg: MotionConfig = MotionConfig()): Long = when (mode) {
        CaptureMode.INTERVAL -> intervalMs
        CaptureMode.MOTION -> cfg.heartbeatIntervalMs
    }

    /**
     * "Location Not Updated" alert. INTERVAL measures from the last stored point (unchanged). MOTION stores no point while the person
     * stays in one place (drift is never recorded), so it measures from the last VALID reading: a stationary person with working GPS
     * is never alerted, a phone with no usable reading for 15 minutes still is. A service heartbeat only proves the service is alive,
     * never that GPS works, so it is NOT evidence here (approved rule: a fresh heartbeat must not hide a GPS monitoring stall).
     */
    fun captureAlertDue(mode: CaptureMode, nowMs: Long, startedMs: Long, lastFixMs: Long, lastObservedMs: Long): Boolean {
        val evidence = when (mode) {
            CaptureMode.INTERVAL -> lastFixMs
            CaptureMode.MOTION -> maxOf(lastFixMs, lastObservedMs)
        }
        val ref = if (evidence > 0) evidence else startedMs
        return ref > 0 && nowMs - ref > ALERT_AFTER_MS
    }

    /**
     * Phase 3e: should the service start an upload for stationary heartbeats on their own? A still phone records no GPS point, so
     * nothing else would send them and the server would alert after 15 minutes. MOTION only (INTERVAL / ON_DEMAND never write
     * heartbeats); never with nothing pending; and not while an upload retry is already scheduled, so the existing backoff stays in
     * charge (that retry sends the waiting heartbeats). Upload serialization (one flush at a time) stays in the uploader.
     */
    fun heartbeatUploadDue(mode: CaptureMode, pendingHeartbeats: Int, retryScheduled: Boolean): Boolean =
        mode == CaptureMode.MOTION && pendingHeartbeats > 0 && !retryScheduled
}

/**
 * Session Capture Period View: status-only "state notes" so the server knows WHEN the phone confirmed a state change (a still phone
 * stores no GPS point, so the point stream alone cannot show it). A note is a heartbeat-shaped record (eventId, time, motionState,
 * sessions; no coordinate, never a GPS point) and travels in the existing `heartbeats` upload, so older servers accept it unchanged.
 * Only CONFIRMED states are reported, from the existing state machine (no second algorithm): MOVING (validated departure / moving) and
 * STATIONARY (25 m held for the confirmation time). Candidate / initialising states are not a confirmed change; a repeated reading of the
 * same state never produces another note. An interruption (GPS off, permission denied, loop held back) sends NO note: a note travels
 * as a heartbeat, which the server counts as proof that tracking works, so it must never be sent for a broken state. It only clears the
 * last reported state, so the first confirmed state after it is reported again with its own time (the server shows the silence as
 * Unknown through its gap rule and the existing fault reports).
 */
object StateNotes {
    fun confirmed(state: MotionState): String? = when (state) {
        MotionState.MOVING -> "MOVING"
        MotionState.STATIONARY_CONFIRMED -> "STATIONARY"
        MotionState.INTERRUPTED, MotionState.GPS_UNAVAILABLE, MotionState.PERMISSION_DENIED,
        MotionState.INITIALIZING, MotionState.RESUMED, MotionState.STATIONARY_CANDIDATE -> null
    }

    /** Monitoring is broken: no note, and the next confirmed state must be reported again. */
    fun interrupted(state: MotionState): Boolean =
        state == MotionState.INTERRUPTED || state == MotionState.GPS_UNAVAILABLE || state == MotionState.PERMISSION_DENIED

    /**
     * The state to report now, or null when nothing changed since [lastReported] (or the state is not a confirmed one). MOVING needs a
     * VALIDATED movement ([movementValidated]): the machine also says MOVING right after its first fix (start, resume), before anything
     * has moved, and that must never show as a Movement period.
     */
    fun due(lastReported: String?, state: MotionState, movementValidated: Boolean): String? {
        val c = confirmed(state) ?: return null
        if (c == "MOVING" && !movementValidated) return null
        return if (c == lastReported) null else c
    }

    /** A reading proves movement when the 50 m / departure rules recorded it as a point, except the first fix of a run. */
    fun movementValidated(recorded: Boolean, reason: String): Boolean = recorded && reason != "FIRST_FIX" && reason != "RESUMED_FIRST_FIX"
}

/**
 * The MOTION loop decisions (no Android): every reading goes through the engine; only a recording outcome becomes a point. The timer
 * confirms a stop and produces the status-only heartbeat. A heartbeat is a Boolean decision here: it never carries or creates a
 * coordinate and never becomes a GPS fix.
 */
class MotionCapture(val cfg: MotionConfig = MotionConfig()) {
    val machine = MotionStateMachine(cfg)
    private var resumed = false

    data class Step(
        /** True only when this reading must be stored and uploaded as a point. */
        val record: Boolean,
        /** Backend enum value for the stored point (SCHEDULED | RESUMED), null when nothing is recorded. */
        val captureReason: String?,
        /** True for a usable reading (location evidence for the status screen / alerts), even when it is not recorded. */
        val valid: Boolean,
        val monitoring: Monitoring,
        val intervalMs: Long,
        val outcome: Outcome,
    )

    /** [recovering] = a temporary HIGH_ACCURACY GPS recovery burst runs (stationary, no usable low-power reading for 5 min). */
    data class Tick(val heartbeat: Boolean, val transition: String?, val monitoring: Monitoring, val intervalMs: Long, val recovering: Boolean = false)

    val monitoring: Monitoring get() = machine.monitoring
    val intervalMs: Long get() = CaptureTiming.monitoringIntervalMs(machine.monitoring, cfg)

    fun onReading(o: Observation): Step {
        val r = machine.onObservation(o)
        val valid = r.verdict == Verdict.ACCEPTED || r.verdict == Verdict.SUSPECT_CONFIRMED || r.verdict == Verdict.SUSPECT_DISCARDED
        val reason = if (!r.record) null else if (resumed) "RESUMED" else "SCHEDULED"
        if (r.record) resumed = false
        // fastSampling (PoC 1 s) is deliberately ignored: a suspected departure is checked at the normal 30 s HIGH_ACCURACY rate.
        return Step(r.record, reason, valid, r.monitoring, CaptureTiming.monitoringIntervalMs(r.monitoring, cfg), r)
    }

    /** Timer hook (service health tick). The heartbeat is marked here so a due heartbeat is reported exactly once per interval. */
    fun onTick(nowElapsedMs: Long): Tick {
        val t = machine.onTick(nowElapsedMs)
        val hb = machine.markHeartbeat(nowElapsedMs)
        return Tick(hb, t, machine.monitoring, intervalMs, machine.recovering)
    }

    fun interrupt(kind: MotionState, reason: String): String = machine.interrupt(kind, reason)

    /** Monitoring possible again: the next recorded point is labelled RESUMED and measured fresh (never across the gap). */
    fun resume(): String {
        resumed = true
        return machine.resume()
    }

    /** Backend motionState vocabulary (informational; not sent in this phase). */
    fun backendState(): String = when (machine.state) {
        MotionState.INITIALIZING, MotionState.RESUMED -> "INITIALIZING"
        MotionState.MOVING -> "MOVING"
        MotionState.STATIONARY_CANDIDATE -> "STATIONARY_CANDIDATE"
        MotionState.STATIONARY_CONFIRMED -> "STATIONARY"
        else -> "UNKNOWN"
    }
}

/**
 * Phase 3e diagnostics: what the MOTION loop decided for ONE reading (status screen only; never uploaded, never carries a coordinate).
 * ACCEPTED = stored as a point. LOW_ACCURACY / JUMP = rejected readings. BELOW_50M / STATIONARY / VALIDATION_PENDING = usable but not
 * stored (the approved movement rules). `null` = the reading was not judged (duplicate, out of order, monitoring stopped): not counted.
 */
enum class Decision {
    ACCEPTED, BELOW_50M, LOW_ACCURACY, JUMP, STATIONARY, VALIDATION_PENDING;

    val rejected: Boolean get() = this == LOW_ACCURACY || this == JUMP

    companion object {
        /** Read-only view of an executed [MotionCapture.Step]; it never changes the decision the engine made. */
        fun of(step: MotionCapture.Step): Decision? {
            if (step.record) return ACCEPTED
            val o = step.outcome
            return when (o.verdict) {
                Verdict.REJECTED_POOR_ACCURACY, Verdict.REJECTED_INVALID -> LOW_ACCURACY
                // A far reading held for a second check: leaving a stop = departure validation; otherwise an implied speed jump.
                Verdict.SUSPECT_PENDING -> if (o.reason == "DEPARTURE_NEEDS_SECOND_READING") VALIDATION_PENDING else JUMP
                Verdict.ACCEPTED, Verdict.SUSPECT_CONFIRMED, Verdict.SUSPECT_DISCARDED ->
                    if (o.state == MotionState.STATIONARY_CANDIDATE || o.state == MotionState.STATIONARY_CONFIRMED) STATIONARY else BELOW_50M
                Verdict.REJECTED_OUT_OF_ORDER, Verdict.DUPLICATE, Verdict.IGNORED_NO_MONITORING -> null
            }
        }
    }
}
