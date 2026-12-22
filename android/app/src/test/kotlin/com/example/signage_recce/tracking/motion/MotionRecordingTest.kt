package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.cos
import kotlin.math.sin

/**
 * Phase 3 additions: the recording gate (>= 50 m from the LAST RECORDED point) and the status-only stationary heartbeat.
 * Deterministic clock (elapsed seconds) and synthetic coordinates: proves the rules only, not Android scheduling or real GPS noise.
 */
class MotionRecordingTest {
    private val baseLat = 13.0
    private val baseLng = 80.0
    private var n = 0

    private fun p(tSec: Long, north: Double = 0.0, east: Double = 0.0, acc: Double = 10.0): Observation {
        n++
        return Observation(
            eventId = "r$n", elapsedMs = tSec * 1000, wallMs = 1_700_000_000_000 + tSec * 1000,
            lat = baseLat + north / 111_320.0,
            lng = baseLng + east / (111_320.0 * cos(Math.toRadians(baseLat))),
            accuracy = acc, provider = "gps",
        )
    }

    /** Stationary at the origin (<= 5 m jitter every 30 s) until confirmed; returns the elapsed ms of the confirmation. */
    private fun confirmStop(m: MotionStateMachine): Long {
        for (t in 0L..180L step 30L) {
            m.onObservation(p(t, north = (t % 60) / 10.0))
            if (m.state == MotionState.STATIONARY_CONFIRMED) return t * 1000
        }
        throw AssertionError("stop was not confirmed")
    }

    /** Straight movement at `speedMps`, one reading per 30 s, over `metres`; returns the recorded outcomes. */
    private fun replay(m: MotionStateMachine, speedMps: Double, metres: Double): List<Outcome> {
        val out = mutableListOf<Outcome>()
        var t = 0L
        while (speedMps * t <= metres) {
            out += m.onObservation(p(t, north = speedMps * t))
            t += 30
        }
        return out.filter { it.record }
    }

    // ---------------------------------------------------------------- heartbeat

    @Test fun heartbeatIsNotDueBeforeFiveMinutes() {
        val m = MotionStateMachine()
        val at = confirmStop(m)
        assertFalse(m.heartbeatDue(at))
        assertFalse(m.heartbeatDue(at + 299_999))
    }

    @Test fun heartbeatBecomesDueExactlyAtTheFiveMinuteBoundary() {
        val m = MotionStateMachine()
        val at = confirmStop(m)
        assertTrue(m.heartbeatDue(at + 300_000))
        assertTrue(m.heartbeatDue(at + 400_000))
    }

    @Test fun heartbeatIsNeverDueWhileMovingOrBeforeAnyStop() {
        val m = MotionStateMachine()
        assertFalse(m.heartbeatDue(0))
        for (i in 0 until 12) m.onObservation(p(i * 30L, north = i * 100.0))
        assertEquals(MotionState.MOVING, m.state)
        assertFalse(m.heartbeatDue(10_000_000))
        assertFalse(m.markHeartbeat(10_000_000))
    }

    @Test fun heartbeatCreatesNoPointAndChangesNoCoordinateOrState() {
        val m = MotionStateMachine()
        val at = confirmStop(m)
        val recorded = m.recordedCount
        val ref = m.lastRecorded
        val state = m.state
        repeat(20) { i ->
            val now = at + 300_000L * (i + 1)
            m.heartbeatDue(now)
            m.markHeartbeat(now)
        }
        assertEquals(recorded, m.recordedCount)
        assertSame(ref, m.lastRecorded)
        assertEquals(ref!!.lat, m.lastRecorded!!.lat, 0.0)
        assertEquals(ref.lng, m.lastRecorded!!.lng, 0.0)
        assertEquals(state, m.state)
    }

    @Test fun markingAHeartbeatRestartsTheIntervalAndAnEarlyMarkIsIgnored() {
        val m = MotionStateMachine()
        val at = confirmStop(m)
        assertFalse(m.markHeartbeat(at + 100_000)) // not due: ignored, clock unchanged
        assertTrue(m.heartbeatDue(at + 300_000))
        assertTrue(m.markHeartbeat(at + 310_000))
        assertFalse(m.heartbeatDue(at + 310_000 + 299_999))
        assertTrue(m.heartbeatDue(at + 310_000 + 300_000))
    }

    @Test fun leavingTheStopClearsTheHeartbeatAndANewStopStartsItsOwnClock() {
        val m = MotionStateMachine()
        val at = confirmStop(m)
        m.onObservation(p(at / 1000 + 30, north = 120.0)) // suspect (departure needs a second reading)
        m.onObservation(p(at / 1000 + 60, north = 150.0)) // confirmed: moving again
        assertEquals(MotionState.MOVING, m.state)
        assertFalse(m.heartbeatDue(at + 1_000_000))
        val m2 = MotionStateMachine()
        val at2 = confirmStop(m2)
        m2.interrupt(MotionState.INTERRUPTED, "TEST")
        assertFalse(m2.heartbeatDue(at2 + 600_000))
    }

    // ---------------------------------------------------------------- recording gate

    @Test fun fiftyMetresIsMeasuredFromTheLastRecordedPointNotFromEveryReading() {
        val m = MotionStateMachine()
        assertTrue(m.onObservation(p(0)).record)
        val a = m.onObservation(p(30, north = 30.0))
        val b = m.onObservation(p(60, north = 49.0))
        val c = m.onObservation(p(90, north = 60.0))
        assertFalse(a.record); assertFalse(b.record)
        assertEquals(49.0, b.distFromRecordedM!!, 0.5)
        assertTrue(c.record)
        assertEquals(60.0, c.distFromRecordedM!!, 0.5) // from the start point, not from the 49 m reading
        assertEquals(2, m.recordedCount)
    }

    @Test fun thresholdIsNotMeasuredFromTheSessionStartAfterTheFirstMovementPoint() {
        val m = MotionStateMachine()
        m.onObservation(p(0))
        assertTrue(m.onObservation(p(30, north = 60.0)).record)
        val r = m.onObservation(p(60, north = 100.0)) // 100 m from start, only 40 m from the last recorded point
        assertFalse(r.record)
        assertEquals(40.0, r.distFromRecordedM!!, 0.5)
    }

    @Test fun poorAccuracyReadingsNeverMoveTheRecordedReference() {
        val m = MotionStateMachine()
        m.onObservation(p(0))
        val bad = m.onObservation(p(30, north = 200.0, acc = 80.0))
        assertEquals(Verdict.REJECTED_POOR_ACCURACY, bad.verdict)
        assertFalse(bad.record)
        val good = m.onObservation(p(60, north = 55.0))
        assertTrue(good.record)
        assertEquals(55.0, good.distFromRecordedM!!, 0.5)
    }

    @Test fun anImpossibleJumpIsNotRecordedAndDoesNotMoveTheReference() {
        val m = MotionStateMachine()
        m.onObservation(p(0))
        val jump = m.onObservation(p(30, north = 5_000.0))
        assertEquals(Verdict.SUSPECT_PENDING, jump.verdict)
        assertFalse(jump.record)
        val back = m.onObservation(p(60, north = 20.0))
        assertEquals(Verdict.SUSPECT_DISCARDED, back.verdict)
        assertFalse(back.record)
        assertEquals(1, m.recordedCount)
        assertEquals(baseLat, m.lastRecorded!!.lat, 1e-9)
    }

    @Test fun driftInsideTheStopIsNeverRecorded() {
        val m = MotionStateMachine()
        val at = confirmStop(m) / 1000
        val before = m.recordedCount
        for (i in 1..20) m.onObservation(p(at + i * 60L, north = (i % 5) * 4.0, east = (i % 3) * 5.0)) // <= ~25 m jitter
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        assertEquals(before, m.recordedCount)
    }

    @Test fun stationaryNeedsRadiusDurationAndThreeSupportingReadings() {
        val m = MotionStateMachine()
        m.onObservation(p(0))
        m.onObservation(p(30, north = 5.0)) // candidate, 2 supporting readings
        m.onTick(60_000)
        assertEquals(MotionState.STATIONARY_CANDIDATE, m.state) // too early
        m.onObservation(p(60, north = 3.0)) // 3 supporting readings, 60 s
        assertEquals(MotionState.STATIONARY_CANDIDATE, m.state)
        m.onObservation(p(90, north = 6.0))
        assertEquals(MotionState.STATIONARY_CANDIDATE, m.state) // 90 s < 2 min
        m.onObservation(p(120, north = 4.0))
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state) // 2 min since the anchor, >= 3 readings, inside 25 m
        val far = MotionStateMachine()
        far.onObservation(p(0))
        far.onObservation(p(30, north = 20.0))
        far.onObservation(p(60, north = 40.0)) // 40 m from the anchor: outside 25 m (band reading), never evidence
        assertTrue(far.state != MotionState.STATIONARY_CONFIRMED)
    }

    @Test fun movementResumesAfterAStopAndTheDeparturePointIsRecorded() {
        val m = MotionStateMachine()
        val at = confirmStop(m) / 1000
        val first = m.onObservation(p(at + 60, north = 120.0))
        assertEquals(Verdict.SUSPECT_PENDING, first.verdict)
        assertFalse(first.record)
        val second = m.onObservation(p(at + 90, north = 150.0))
        assertEquals(MotionState.MOVING, m.state)
        assertTrue(second.record)
        assertEquals(Monitoring.HIGH_ACCURACY, m.monitoring)
    }

    @Test fun afterResumeTheFirstReadingIsRecordedFreshNeverAcrossTheGap() {
        val m = MotionStateMachine()
        m.onObservation(p(0))
        m.interrupt(MotionState.INTERRUPTED, "TEST")
        m.resume()
        assertNull(m.lastRecorded)
        val r = m.onObservation(p(600, north = 10.0))
        assertTrue(r.record)
        assertNull(r.distFromRecordedM)
    }

    // ---------------------------------------------------------------- 500 m replays (30 s monitoring + 50 m gate)

    @Test fun walkAtFiveKmhRecordsAboutEveryEightyFourMetres() {
        val rec = replay(MotionStateMachine(), 1.4, 500.0) // 42 m per reading, readings at 0..462 m
        assertEquals(6, rec.size) // start + 5 movement points (0, 84, 168, 252, 336, 420 m)
        rec.drop(1).forEach { assertEquals(84.0, it.distFromRecordedM!!, 1.0) }
    }

    @Test fun slowBikeRecordsEveryReading() {
        val rec = replay(MotionStateMachine(), 4.0, 500.0) // 120 m per reading
        assertEquals(5, rec.size) // start + 4
        rec.drop(1).forEach { assertEquals(120.0, it.distFromRecordedM!!, 1.0) }
    }

    @Test fun fasterBikeRecordsOnlyTwoMovementPointsPerFiveHundredMetres() {
        val rec = replay(MotionStateMachine(), 8.0, 500.0) // 240 m per reading
        assertEquals(3, rec.size) // start + 2
    }

    @Test fun curvedRoadKeepsEveryRecordedPointAtLeastFiftyMetresFromThePreviousOne() {
        val m = MotionStateMachine()
        val radius = 160.0 // quarter circle, about 251 m of road
        val rec = mutableListOf<Outcome>()
        for (i in 0..6) {
            val a = Math.toRadians(i * 15.0)
            rec += m.onObservation(p(i * 30L, north = radius * sin(a), east = radius * (1 - cos(a))))
        }
        val recorded = rec.filter { it.record }
        assertTrue(recorded.size >= 3)
        recorded.drop(1).forEach { assertTrue(it.distFromRecordedM!! >= 50.0) }
        assertEquals(MotionState.MOVING, m.state)
    }
}
