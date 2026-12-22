package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Phase 3e: the diagnostic [Decision] is a read-only label of what the engine really did with each reading. These tests replay the
 * engine (same rules, no change) and check the label; they never assert a new movement rule. Real GPS / Android scheduling: device only.
 */
class MotionDiagnosticsTest {
    private var n = 0

    private fun p(tSec: Long, north: Double = 0.0, acc: Double = 10.0): Observation {
        n++
        return Observation(
            eventId = "d$n", elapsedMs = tSec * 1000, wallMs = 1_700_000_000_000 + tSec * 1000,
            lat = 13.0 + north / 111_320.0, lng = 80.0, accuracy = acc, provider = "gps",
        )
    }

    @Test fun firstReadingIsAcceptedAndStored() {
        val c = MotionCapture()
        val s = c.onReading(p(0))
        assertTrue(s.record)
        assertEquals(Decision.ACCEPTED, Decision.of(s))
    }

    @Test fun smallMoveIsBelowFiftyMetresAndNotStored() {
        val c = MotionCapture()
        c.onReading(p(0))
        val s = c.onReading(p(30, north = 30.0))
        assertFalse(s.record)
        assertEquals(Decision.BELOW_50M, Decision.of(s))
        assertEquals(30.0, s.outcome.distFromRecordedM!!, 1.0)
    }

    @Test fun moveOfSeventyMetresIsAcceptedWithItsDistance() {
        val c = MotionCapture()
        c.onReading(p(0))
        val s = c.onReading(p(30, north = 70.0))
        assertTrue(s.record)
        assertEquals(Decision.ACCEPTED, Decision.of(s))
        assertEquals(70.0, s.outcome.distFromRecordedM!!, 1.0)
    }

    @Test fun poorAccuracyIsLowAccuracyAndRejected() {
        val c = MotionCapture()
        c.onReading(p(0))
        val s = c.onReading(p(30, north = 80.0, acc = 120.0))
        assertFalse(s.record)
        val d = Decision.of(s)
        assertEquals(Decision.LOW_ACCURACY, d)
        assertTrue(d!!.rejected)
    }

    @Test fun impossibleSpeedIsAJumpAndRejected() {
        val c = MotionCapture()
        c.onReading(p(0))
        val s = c.onReading(p(30, north = 5_000.0)) // 5 km in 30 s
        assertFalse(s.record)
        val d = Decision.of(s)
        assertEquals(Decision.JUMP, d)
        assertTrue(d!!.rejected)
    }

    @Test fun readingsInsideTheStopAreStationaryAndDepartureWaitsForValidation() {
        val c = MotionCapture()
        var t = 0L
        var last: MotionCapture.Step? = null
        while (c.machine.state != MotionState.STATIONARY_CONFIRMED && t <= 300) {
            last = c.onReading(p(t, north = (t % 60) / 10.0))
            c.onTick(t * 1000)
            t += 30
        }
        assertEquals(MotionState.STATIONARY_CONFIRMED, c.machine.state)
        val inside = c.onReading(p(t, north = 4.0))
        assertEquals(Decision.STATIONARY, Decision.of(inside))
        assertFalse(Decision.STATIONARY.rejected)
        val away = c.onReading(p(t + 30, north = 90.0))
        assertFalse(away.record)
        assertEquals(Decision.VALIDATION_PENDING, Decision.of(away))
        assertFalse(Decision.VALIDATION_PENDING.rejected)
        // last reading before confirmation was judged too (never null for a normal reading)
        assertTrue(last != null && Decision.of(last) != null)
    }

    @Test fun duplicateOrOutOfOrderReadingsAreNotCounted() {
        val c = MotionCapture()
        val a = p(60)
        c.onReading(a)
        assertNull(Decision.of(c.onReading(a))) // same elapsed and coordinates
        assertNull(Decision.of(c.onReading(p(10)))) // older than the last seen
    }
}
