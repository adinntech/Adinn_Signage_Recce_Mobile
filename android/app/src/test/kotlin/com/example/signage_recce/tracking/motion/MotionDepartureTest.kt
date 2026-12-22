package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.cos

/**
 * Phase 3b approved correction: leaving a confirmed stop at 30 s sampling. The original "second reading within 50 m of the suspect"
 * rule is kept; an outward progression from the stationary anchor may also confirm. Deterministic clock and synthetic coordinates
 * (north/east metres from the stop); real GPS noise and Android scheduling are NOT covered here.
 */
class MotionDepartureTest {
    private val baseLat = 13.0
    private val baseLng = 80.0
    private var n = 0

    private fun p(tSec: Long, north: Double = 0.0, east: Double = 0.0, acc: Double = 10.0): Observation {
        n++
        return Observation(
            eventId = "d$n", elapsedMs = tSec * 1000, wallMs = 1_700_000_000_000 + tSec * 1000,
            lat = baseLat + north / 111_320.0,
            lng = baseLng + east / (111_320.0 * cos(Math.toRadians(baseLat))),
            accuracy = acc, provider = "gps",
        )
    }

    /** Stationary at the origin until confirmed; returns the confirmation time in seconds. */
    private fun stop(m: MotionStateMachine): Long {
        for (t in 0L..300L step 30L) {
            m.onObservation(p(t, north = (t % 60) / 10.0))
            if (m.state == MotionState.STATIONARY_CONFIRMED) return t
        }
        throw AssertionError("stop was not confirmed")
    }

    /** Leaves the stop northwards at [speed] m/s, one reading per 30 s; returns all outcomes. */
    private fun depart(m: MotionStateMachine, at: Long, speed: Double, readings: Int = 6): List<Outcome> =
        (1..readings).map { i -> m.onObservation(p(at + i * 30L, north = speed * 30.0 * i)) }

    private fun assertDepartedOnce(m: MotionStateMachine, out: List<Outcome>, recordedBefore: Int) {
        assertEquals(MotionState.MOVING, m.state)
        val confirm = out.indexOfFirst { it.verdict == Verdict.SUSPECT_CONFIRMED }
        assertTrue("departure confirmed", confirm >= 0)
        assertTrue("the confirming reading is recorded", out[confirm].record)
        assertEquals("departure recorded exactly once", 1, out.take(confirm + 1).count { it.record })
        assertFalse("the suspect itself is never recorded", out[confirm - 1].record)
        assertEquals(recordedBefore + out.count { it.record }, m.recordedCount)
    }

    @Test fun walkingDepartureIsConfirmedByTheOriginalRule() {
        val m = MotionStateMachine()
        val at = stop(m)
        val before = m.recordedCount
        val out = depart(m, at, 1.4, 8)
        assertDepartedOnce(m, out, before)
        // walking: suspect and confirming reading are 42 m apart (original "within 50 m" rule)
        val c = out.first { it.verdict == Verdict.SUSPECT_CONFIRMED }
        assertTrue(c.reason.startsWith("SUSPECT_"))
    }

    @Test fun slowBikeDepartureIsConfirmed() {
        val m = MotionStateMachine()
        val at = stop(m)
        val before = m.recordedCount
        assertDepartedOnce(m, depart(m, at, 4.0), before)
    }

    @Test fun fasterBikeAndCarDeparturesAreConfirmed() {
        for (speed in listOf(8.0, 15.0)) {
            val m = MotionStateMachine()
            val at = stop(m)
            val before = m.recordedCount
            assertDepartedOnce(m, depart(m, at, speed), before)
        }
    }

    @Test fun departureNeedsOutwardProgressionFromTheAnchorNotJustDistanceBetweenReadings() {
        val m = MotionStateMachine()
        val at = stop(m)
        assertEquals(Verdict.SUSPECT_PENDING, m.onObservation(p(at + 30, north = 100.0)).verdict)
        // 141 m from the suspect but the same 100 m from the anchor: moving around the stop, not away from it.
        val side = m.onObservation(p(at + 60, east = 100.0))
        assertFalse(side.verdict == Verdict.SUSPECT_CONFIRMED)
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        assertFalse(side.record)
    }

    @Test fun stationaryDriftNeverConfirmsADeparture() {
        val m = MotionStateMachine()
        val at = stop(m)
        val recorded = m.recordedCount
        // Low-power fixes bouncing 55..95 m around the stop in changing directions (accuracy 40 m).
        val drift = listOf(60.0 to 0.0, 0.0 to 70.0, -55.0 to 0.0, 0.0 to -80.0, 65.0 to 30.0, -40.0 to -70.0, 95.0 to 0.0, 0.0 to 90.0)
        val out = drift.mapIndexed { i, (no, ea) -> m.onObservation(p(at + (i + 1) * 60L, north = no, east = ea, acc = 40.0)) }
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        assertTrue(out.none { it.verdict == Verdict.SUSPECT_CONFIRMED })
        assertTrue("repeated suspects", out.count { it.verdict == Verdict.SUSPECT_PENDING } >= 2)
        assertEquals(recorded, m.recordedCount)
        assertTrue(out.none { it.record })
    }

    @Test fun poorAccuracyReadingsAreRejectedAndNeverStartADeparture() {
        val m = MotionStateMachine()
        val at = stop(m)
        val recorded = m.recordedCount
        val out = (1..4).map { i -> m.onObservation(p(at + i * 30L, north = 150.0 * i, acc = 60.0)) }
        assertTrue(out.all { it.verdict == Verdict.REJECTED_POOR_ACCURACY })
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        assertEquals(recorded, m.recordedCount)
    }

    @Test fun suddenJumpPairIsNotADeparture() {
        val m = MotionStateMachine()
        val at = stop(m)
        val recorded = m.recordedCount
        // 5 km away in 30 s (167 m/s), then 200 m further: the pair agrees with itself, but the jump from the stop is impossible.
        m.onObservation(p(at + 30, north = 5_000.0))
        val second = m.onObservation(p(at + 60, north = 5_200.0))
        assertFalse(second.verdict == Verdict.SUSPECT_CONFIRMED)
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        assertEquals(recorded, m.recordedCount)
    }

    @Test fun suspectToCurrentFasterThanFiftyFiveMetresPerSecondIsRejected() {
        val m = MotionStateMachine()
        val at = stop(m)
        assertEquals(Verdict.SUSPECT_PENDING, m.onObservation(p(at + 30, north = 200.0)).verdict) // 6.7 m/s: plausible suspect
        val tooFast = m.onObservation(p(at + 60, north = 200.0 + 1_800.0)) // 60 m/s outward
        assertFalse(tooFast.verdict == Verdict.SUSPECT_CONFIRMED)
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        assertFalse(tooFast.record)
    }

    @Test fun expiredSuspectDoesNotConfirm() {
        val m = MotionStateMachine()
        val at = stop(m)
        m.onObservation(p(at + 30, north = 120.0))
        val late = m.onObservation(p(at + 30 + 121, north = 360.0)) // > 120 s suspect window
        assertFalse(late.verdict == Verdict.SUSPECT_CONFIRMED)
    }

    @Test fun heartbeatIsUnaffectedByDiscardedDepartureSuspects() {
        val m = MotionStateMachine()
        val atMs = stop(m) * 1000
        val recorded = m.recordedCount
        m.onObservation(p(atMs / 1000 + 60, north = 90.0, acc = 40.0))
        m.onObservation(p(atMs / 1000 + 120, east = 80.0, acc = 40.0))
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        assertTrue(m.heartbeatDue(atMs + 300_000))
        assertTrue(m.markHeartbeat(atMs + 300_000))
        assertEquals(recorded, m.recordedCount)
    }

    @Test fun afterDepartureTheFiftyMetreGateAppliesFromTheLastRecordedPoint() {
        val m = MotionStateMachine()
        val at = stop(m)
        val out = depart(m, at, 8.0, 10)
        assertEquals(MotionState.MOVING, m.state)
        val recordedNorth = mutableListOf(0.0)
        out.forEachIndexed { i, o -> if (o.record) recordedNorth += 240.0 * (i + 1) }
        recordedNorth.zipWithNext { a, b -> assertTrue(b - a >= 50.0) }
        // every reading after the confirmation is 240 m on: each one passes the gate exactly once
        val confirm = out.indexOfFirst { it.verdict == Verdict.SUSPECT_CONFIRMED }
        assertTrue(out.drop(confirm).all { it.record })
    }

    @Test fun productionLoopNeverAsksForOneSecondSamplingDuringADeparture() {
        val c = MotionCapture()
        var t = 0L
        while (c.machine.state != MotionState.STATIONARY_CONFIRMED) { c.onReading(p(t, north = (t % 60) / 10.0)); c.onTick(t * 1000); t += 30 }
        val steps = (1..6).map { i -> c.onReading(p(t + i * 30L, north = 240.0 * i)) }
        assertTrue(steps.all { it.intervalMs == 30_000L || it.intervalMs == 60_000L })
        assertEquals(1, steps.count { it.record && it.outcome.verdict == Verdict.SUSPECT_CONFIRMED })
    }
}
