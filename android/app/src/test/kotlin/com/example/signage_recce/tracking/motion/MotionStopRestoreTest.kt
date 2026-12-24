package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.cos

/** F1: a confirmed stop survives a service restart; everything else restarts fresh. Deterministic clock, synthetic coordinates. */
class MotionStopRestoreTest {
    private val baseLat = 9.9948625
    private val baseLng = 78.0393906
    private var n = 0
    private val id = MotionStopStore.Identity("u1", "dev1", listOf("s2", "s1"), 2)
    private val wall0 = 1_700_000_000_000L

    private fun p(tSec: Long, north: Double = 0.0, acc: Double = 8.0): Observation {
        n++
        return Observation("r$n", tSec * 1000, wall0 + tSec * 1000, baseLat + north / 111_320.0,
            baseLng + 0.0 / (111_320.0 * cos(Math.toRadians(baseLat))), acc, "gps")
    }

    private fun confirmedStop(): Pair<MotionStateMachine, Long> {
        val m = MotionStateMachine(MotionConfig.v2())
        for (t in 0L..400L step 20L) {
            m.onObservation(p(t, north = (t % 40) / 10.0)); m.onTick(t * 1000)
            if (m.state == MotionState.STATIONARY_CONFIRMED) return m to t
        }
        throw AssertionError("not confirmed")
    }

    private fun roundTrip(m: MotionStateMachine, t: Long, nowSec: Long = t + 60, wallShift: Long = 0L, other: MotionStopStore.Identity = id) =
        MotionStopStore.decode(MotionStopStore.encode(m.stopSnapshot()!!, id, t * 1000, wall0 + t * 1000, t * 1000), other,
            wall0 + nowSec * 1000 + wallShift, nowSec * 1000)

    @Test fun movingStateHasNoSnapshot() {
        val m = MotionStateMachine(MotionConfig.v2())
        m.onObservation(p(0)); m.onObservation(p(30, north = 200.0))
        assertNull(m.stopSnapshot())
    }

    @Test fun stationaryRestoreContinuesTheStopWithoutANewPoint() {
        val (m, t) = confirmedStop()
        val r = roundTrip(m, t) as MotionStopStore.Result.Restored
        val fresh = MotionStateMachine(MotionConfig.v2())
        assertTrue(fresh.restoreStop(r.snapshot))
        val o = fresh.onObservation(p(t + 60, north = 3.0))
        assertEquals("RESTORED_STOP", o.reason)
        assertFalse(o.record)
        assertEquals(MotionState.STATIONARY_CONFIRMED, fresh.state)
        assertEquals(m.stationarySinceElapsedMs, fresh.stationarySinceElapsedMs)
    }

    @Test fun restoredButMovedAwayStartsFresh() {
        val (m, t) = confirmedStop()
        val r = roundTrip(m, t) as MotionStopStore.Result.Restored
        val fresh = MotionStateMachine(MotionConfig.v2())
        fresh.restoreStop(r.snapshot)
        val o = fresh.onObservation(p(t + 60, north = 300.0))
        assertEquals("FIRST_FIX", o.reason)
        assertTrue(o.record)
        assertEquals(MotionState.MOVING, fresh.state)
    }

    @Test fun poorAccuracyFirstReadingDoesNotDecide() {
        val (m, t) = confirmedStop()
        val r = roundTrip(m, t) as MotionStopStore.Result.Restored
        val fresh = MotionStateMachine(MotionConfig.v2())
        fresh.restoreStop(r.snapshot)
        fresh.onObservation(p(t + 30, acc = 500.0))
        assertTrue(fresh.restorePending)
        assertEquals("RESTORED_STOP", fresh.onObservation(p(t + 60)).reason)
    }

    @Test fun gpsUnavailableDropsTheRestoredStop() {
        val (m, t) = confirmedStop()
        val r = roundTrip(m, t) as MotionStopStore.Result.Restored
        val fresh = MotionStateMachine(MotionConfig.v2())
        fresh.restoreStop(r.snapshot)
        fresh.interrupt(MotionState.GPS_UNAVAILABLE, "GPS_DISABLED"); fresh.resume()
        assertFalse(fresh.restorePending)
        assertEquals("RESUMED_FIRST_FIX", fresh.onObservation(p(t + 60)).reason)
    }

    @Test fun restoreOnlyOnANewEngine() {
        val (m, t) = confirmedStop()
        val r = roundTrip(m, t) as MotionStopStore.Result.Restored
        assertFalse(m.restoreStop(r.snapshot))
    }

    @Test fun refusals() {
        val (m, t) = confirmedStop()
        fun reason(x: MotionStopStore.Result) = (x as MotionStopStore.Result.Refused).reason
        assertEquals("STALE", reason(roundTrip(m, t, nowSec = t + 31 * 60)))
        assertEquals("REBOOT", reason(roundTrip(m, t, wallShift = 10 * 60_000L)))
        assertEquals("USER_MISMATCH", reason(roundTrip(m, t, other = id.copy(user = "u2"))))
        assertEquals("DEVICE_MISMATCH", reason(roundTrip(m, t, other = id.copy(deviceId = "dev2"))))
        assertEquals("SESSION_MISMATCH", reason(roundTrip(m, t, other = id.copy(sessions = listOf("s1")))))
        assertEquals("CONFIG_MISMATCH", reason(roundTrip(m, t, other = id.copy(configVersion = 1))))
        assertEquals("CORRUPT", reason(MotionStopStore.decode("{not json", id, wall0, 0)))
        assertEquals("CORRUPT", reason(MotionStopStore.decode("{\"format\":1,\"user\":\"u1\"}", id, wall0, 0)))
        assertEquals("NONE", reason(MotionStopStore.decode(null, id, wall0, 0)))
        // session order does not matter
        assertTrue(roundTrip(m, t, other = id.copy(sessions = listOf("s1", "s2"))) is MotionStopStore.Result.Restored)
    }
}
