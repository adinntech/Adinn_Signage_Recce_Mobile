package com.example.signage_recce.tracking.motion

/**
 * Stationary checkpoints (config v3, approved 2026-12-28): while a confirmed stop lasts, ONE checkpoint per 10-minute boundary of that
 * stop (episode-relative: start + 10 min, + 20 min, ...), so Operations see a still person without waiting for movement.
 *
 * Independent of the other stationary mechanisms, which stay as they are: raw 30 s samples (kept on the phone), the 2-minute
 * re-evaluation, the 2-minute STAY_UPDATE point and the summary sent at departure.
 *
 * Rules (pure, wall clock only, no Android types so it can be unit-tested):
 * - A boundary is CAPTURED by the first valid real reading at or after it and before the next boundary (accuracy <= [maxAccuracyM],
 *   finite, not 0,0). Its own time / coordinate / accuracy are kept; nothing is averaged, reused or invented.
 * - [pendingGraceMs] after a boundary without such a reading, ONE PENDING record is emitted (reason GPS_WEAK when readings came but were
 *   too inaccurate, else NO_GPS). A later valid reading in the same window still captures that boundary (same sequence number; the
 *   server turns PENDING into CAPTURED). A window that closes without a reading stays PENDING (= missed).
 * - Sequence numbers rise by one per boundary; a retry never creates a second record (the server keys on episode + sequence).
 * - The state survives a process death through [encode] / [decode].
 */
class CheckpointScheduler(
    val intervalMs: Long = INTERVAL_MS,
    val maxAccuracyM: Double = 50.0,
    val pendingGraceMs: Long = 60_000L,
) {
    data class State(val episodeId: String, val startMs: Long, val seq: Int, val pendingSent: Boolean, val captured: Boolean, val weakSeen: Boolean)

    sealed class Emit {
        abstract val episodeId: String
        abstract val seq: Int
        abstract val scheduledAt: Long
        data class Captured(override val episodeId: String, override val seq: Int, override val scheduledAt: Long, val capturedAt: Long, val lat: Double, val lng: Double, val accuracy: Double, val provider: String) : Emit()
        data class Pending(override val episodeId: String, override val seq: Int, override val scheduledAt: Long, val reason: String) : Emit()
    }

    var state: State? = null
        private set

    val active: Boolean get() = state != null

    /** Boundary time of the current sequence number (null when no stop is running). */
    fun nextDueAt(): Long? = state?.let { it.startMs + it.seq * intervalMs }

    /** A confirmed stop starts (or continues after a restart: the same episode keeps its schedule). */
    fun begin(episodeId: String, startMs: Long) {
        if (state?.episodeId == episodeId) return
        state = State(episodeId, startMs, 1, pendingSent = false, captured = false, weakSeen = false)
    }

    /** The stop ended (departure, session end, interruption): no further boundary is scheduled. Records already made stay queued. */
    fun end() { state = null }

    /** A reading taken while the stop is confirmed. */
    fun onReading(wallMs: Long, lat: Double, lng: Double, accuracy: Double, provider: String): List<Emit> {
        val out = advance(wallMs).toMutableList()
        val s = state ?: return out
        val due = s.startMs + s.seq * intervalMs
        if (wallMs < due || wallMs >= due + intervalMs || s.captured) return out
        if (valid(lat, lng, accuracy)) {
            out += Emit.Captured(s.episodeId, s.seq, due, wallMs, lat, lng, accuracy, provider)
            state = s.copy(captured = true)
        } else if (!s.weakSeen) {
            state = s.copy(weakSeen = true)
        }
        return out
    }

    /** Clock tick (also when no reading arrives at all). */
    fun onTick(nowMs: Long): List<Emit> = advance(nowMs)

    private fun advance(nowMs: Long): List<Emit> {
        val out = mutableListOf<Emit>()
        var s = state ?: return out
        var guard = 0
        // Windows that closed: an unanswered boundary gets its PENDING record (once), then the next boundary starts.
        while (nowMs >= s.startMs + (s.seq + 1) * intervalMs && guard++ < MAX_CATCH_UP) {
            if (!s.captured && !s.pendingSent) out += pending(s)
            s = s.copy(seq = s.seq + 1, pendingSent = false, captured = false, weakSeen = false)
        }
        if (guard >= MAX_CATCH_UP) {
            // After a very long pause (process dead for many hours) the schedule jumps to the current window instead of a burst.
            val n = ((nowMs - s.startMs) / intervalMs).toInt().coerceAtLeast(1)
            s = s.copy(seq = n, pendingSent = false, captured = false, weakSeen = false)
        }
        val due = s.startMs + s.seq * intervalMs
        if (!s.captured && !s.pendingSent && nowMs >= due + pendingGraceMs) {
            out += pending(s)
            s = s.copy(pendingSent = true)
        }
        state = s
        return out
    }

    private fun pending(s: State) = Emit.Pending(s.episodeId, s.seq, s.startMs + s.seq * intervalMs, if (s.weakSeen) "GPS_WEAK" else "NO_GPS")

    private fun valid(lat: Double, lng: Double, accuracy: Double) =
        lat.isFinite() && lng.isFinite() && accuracy.isFinite() && accuracy >= 0 && accuracy <= maxAccuracyM && !(lat == 0.0 && lng == 0.0)

    fun encode(): String? = state?.let { "${it.episodeId}|${it.startMs}|${it.seq}|${it.pendingSent}|${it.captured}|${it.weakSeen}" }

    fun decode(text: String?) {
        val p = text?.split('|') ?: run { state = null; return }
        state = if (p.size == 6) runCatching { State(p[0], p[1].toLong(), p[2].toInt(), p[3].toBoolean(), p[4].toBoolean(), p[5].toBoolean()) }.getOrNull() else null
    }

    companion object {
        /** Approved WebApp checkpoint interval (independent of the 2-minute STAY_UPDATE and re-evaluation). */
        const val INTERVAL_MS = 600_000L
        /** Config versions that produce checkpoints; v1 / v2 sessions keep their original rules. */
        const val MIN_CONFIG_VERSION = 3
        private const val MAX_CATCH_UP = 144
    }
}
