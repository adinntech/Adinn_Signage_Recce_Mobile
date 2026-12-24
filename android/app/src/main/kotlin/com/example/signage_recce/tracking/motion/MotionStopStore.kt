package com.example.signage_recce.tracking.motion

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs

/**
 * F1: keeps a CONFIRMED stop across a service / process restart. Pure (no Android types): encode -> String, decode -> snapshot or a
 * reason it was refused. Only a confirmed stop is ever saved; every other state restarts fresh. A saved stop is used only when the same
 * person, phone, session set and tracking configuration are still running, on the same boot (elapsed clock comparable) and not older
 * than [MAX_AGE_MS] (the existing 30-minute GPS-gap rule). Even then the engine waits for a fresh accurate reading at the stop.
 */
object MotionStopStore {
    const val FORMAT = 1
    const val MAX_AGE_MS = 30L * 60_000L
    /** Two wall-minus-elapsed values farther apart than this mean a reboot (or a large wall-clock change): never restored. */
    const val BOOT_TOLERANCE_MS = 120_000L

    data class Identity(val user: String, val deviceId: String, val sessions: List<String>, val configVersion: Int) {
        val sessionsKey: String get() = sessions.filter { it.isNotEmpty() }.distinct().sorted().joinToString(",")
        val usable: Boolean get() = user.isNotEmpty() && deviceId.isNotEmpty() && sessionsKey.isNotEmpty()
    }

    sealed class Result {
        data class Restored(val snapshot: MotionStateMachine.StopSnapshot) : Result()
        data class Refused(val reason: String) : Result()
    }

    fun sessionsOf(a: JSONArray): List<String> = (0 until a.length()).mapNotNull { a.optString(it, "").takeIf { s -> s.isNotEmpty() } }

    /** [seenElapsedMs]: monotonic time of the newest reading that confirmed the person is still at the stop. */
    fun encode(s: MotionStateMachine.StopSnapshot, id: Identity, seenElapsedMs: Long, wallNowMs: Long, elapsedNowMs: Long): String =
        JSONObject()
            .put("format", FORMAT).put("user", id.user).put("deviceId", id.deviceId).put("sessions", id.sessionsKey)
            .put("configVersion", id.configVersion)
            .put("anchor", obs(s.anchor)).put("lastRecorded", obs(s.lastRecorded)).put("since", s.sinceElapsedMs)
            .put("seen", seenElapsedMs).put("bootWall", wallNowMs - elapsedNowMs).put("savedWall", wallNowMs)
            .toString()

    fun decode(raw: String?, id: Identity, wallNowMs: Long, elapsedNowMs: Long): Result {
        if (raw.isNullOrEmpty()) return Result.Refused("NONE")
        if (!id.usable) return Result.Refused("NO_IDENTITY")
        val j = try { JSONObject(raw) } catch (_: Exception) { return Result.Refused("CORRUPT") }
        return try {
            if (j.getInt("format") != FORMAT) return Result.Refused("FORMAT")
            if (j.getString("user") != id.user) return Result.Refused("USER_MISMATCH")
            if (j.getString("deviceId") != id.deviceId) return Result.Refused("DEVICE_MISMATCH")
            if (j.getString("sessions") != id.sessionsKey) return Result.Refused("SESSION_MISMATCH")
            if (j.getInt("configVersion") != id.configVersion) return Result.Refused("CONFIG_MISMATCH")
            if (abs(j.getLong("bootWall") - (wallNowMs - elapsedNowMs)) > BOOT_TOLERANCE_MS) return Result.Refused("REBOOT")
            val anchor = readObs(j.getJSONObject("anchor"))
            val rec = readObs(j.getJSONObject("lastRecorded"))
            val since = j.getLong("since")
            val seen = j.getLong("seen")
            if (since < 0 || since > seen || seen < anchor.elapsedMs || seen > elapsedNowMs || anchor.elapsedMs > elapsedNowMs)
                return Result.Refused("CORRUPT")
            if (elapsedNowMs - seen > MAX_AGE_MS) return Result.Refused("STALE")
            Result.Restored(MotionStateMachine.StopSnapshot(anchor, rec, since))
        } catch (_: Exception) {
            Result.Refused("CORRUPT")
        }
    }

    private fun obs(o: Observation) = JSONObject().put("id", o.eventId).put("e", o.elapsedMs).put("w", o.wallMs)
        .put("lat", o.lat).put("lng", o.lng).put("acc", o.accuracy).put("p", o.provider)

    private fun readObs(j: JSONObject): Observation {
        val o = Observation(j.getString("id"), j.getLong("e"), j.getLong("w"), j.getDouble("lat"), j.getDouble("lng"), j.getDouble("acc"), j.getString("p"))
        require(o.eventId.isNotEmpty() && o.lat.isFinite() && o.lng.isFinite() && o.lat in -90.0..90.0 && o.lng in -180.0..180.0 && o.accuracy >= 0)
        return o
    }
}

/**
 * F1 save policy (testable, no Android types). Called on the main thread for every judged reading; writes run on the disk lane.
 * - A save is re-tried on the NEXT reading (not after 5 minutes) when the disk lane refused it (full / stopping) or the write failed.
 * - [stop] bumps a generation: a save still waiting in the lane when tracking stops is dropped, so it can never re-create a stop
 *   after the stop removed it.
 * Counters are diagnostics only.
 */
class StopSaver(
    private val submit: (() -> Unit) -> Boolean,
    private val store: (String?) -> Boolean,
    private val refreshMs: Long = 5L * 60_000L,
) {
    private var key: String? = null
    private var at = 0L
    private val gen = java.util.concurrent.atomic.AtomicInteger()
    private val failed = java.util.concurrent.atomic.AtomicBoolean(false)
    var refused = 0; private set
    val writeFailures = java.util.concurrent.atomic.AtomicInteger()

    fun onReading(snap: MotionStateMachine.StopSnapshot?, elapsedMs: Long, encode: (MotionStateMachine.StopSnapshot) -> String) {
        if (failed.getAndSet(false)) key = null
        if (snap == null) {
            if (key == null) return
            enqueue(null) { key = null }
            return
        }
        val k = "${snap.anchor.eventId}|${snap.lastRecorded.eventId}|${snap.sinceElapsedMs}"
        if (k == key && key != ADOPTED && elapsedMs - at < refreshMs) return
        val raw = encode(snap)
        key = k; at = elapsedMs
        enqueue(raw) {}
    }

    private fun enqueue(raw: String?, onQueued: () -> Unit) {
        val g = gen.get()
        val ok = submit {
            if (g != gen.get()) return@submit // tracking stopped meanwhile: never write an old stop back
            if (!store(raw)) { writeFailures.incrementAndGet(); failed.set(true) }
        }
        if (ok) onQueued() else { refused++; key = if (raw == null) key else null }
    }

    /**
     * A stored stop was offered to a new engine and is kept on disk until the engine decides: if the first reading is elsewhere the
     * next [onReading] clears it; if the stop continues it is re-saved. A process death in between keeps the stored stop.
     */
    fun adoptStored() { key = ADOPTED; at = 0L }

    /** Tracking stops: queued saves are void; the caller removes the stored stop. */
    fun stop() { gen.incrementAndGet(); key = null; at = 0L }

    private companion object { const val ADOPTED = "\u0000adopted" }
}
