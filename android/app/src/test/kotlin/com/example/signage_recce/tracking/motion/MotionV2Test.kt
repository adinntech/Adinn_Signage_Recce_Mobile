package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.cos

/**
 * Tracking config v2 (approved 2026-12-24): 25 m movement threshold, 25 m / 2 min stationary radius with a departure margin
 * (hysteresis), 20 s GPS + network stationary sampling, stationary samples kept local. Deterministic clock and synthetic coordinates;
 * real GPS noise, battery and Android scheduling are NOT covered here (device testing).
 */
class MotionV2Test {
    private val baseLat = 9.9948625
    private val baseLng = 78.0393906
    private var n = 0

    private fun p(tSec: Long, north: Double = 0.0, east: Double = 0.0, acc: Double = 8.0): Observation {
        n++
        return Observation(
            eventId = "v$n", elapsedMs = tSec * 1000, wallMs = 1_700_000_000_000 + tSec * 1000,
            lat = baseLat + north / 111_320.0,
            lng = baseLng + east / (111_320.0 * cos(Math.toRadians(baseLat))),
            accuracy = acc, provider = "gps",
        )
    }

    /** Stationary at the origin (small jitter) until confirmed; returns the confirmation time. */
    private fun stop(m: MotionStateMachine): Long {
        for (t in 0L..400L step 20L) {
            m.onObservation(p(t, north = (t % 40) / 10.0))
            m.onTick(t * 1000)
            if (m.state == MotionState.STATIONARY_CONFIRMED) return t
        }
        throw AssertionError("stop was not confirmed")
    }

    @Test fun v1DefaultsAreUnchanged() {
        val c = MotionConfig()
        assertEquals(50.0, c.movementThresholdM, 0.0)
        assertEquals(0.0, c.departureMarginM, 0.0)
        assertNull(c.stationarySampleMs)
        assertFalse(c.sampling)
        assertEquals(c, MotionConfig.forVersion(1))
        assertEquals(c, MotionConfig.forVersion(0))
    }

    @Test fun v2ProfileValues() {
        val c = MotionConfig.forVersion(2)
        assertEquals(25.0, c.movementThresholdM, 0.0)
        assertEquals(25.0, c.stationaryRadiusM, 0.0)
        assertEquals(120_000L, c.stationaryConfirmMs)
        assertEquals(30_000L, c.movingIntervalMs)
        assertEquals(20_000L, c.stationarySampleMs)
        assertEquals(600_000L, c.stayUpdateMs)
        assertTrue(c.sampling)
    }

    @Test fun stationaryUsesGpsSamplingEvery20sAndKeepsSamplesLocal() {
        val m = MotionStateMachine(MotionConfig.v2())
        val at = stop(m)
        assertEquals(Monitoring.STATIONARY_SAMPLING, m.monitoring)
        assertEquals(20_000L, CaptureTiming.monitoringIntervalMs(m.monitoring, m.cfg))
        val recorded = m.recordedCount
        val outs = (1..30).map { i -> m.onObservation(p(at + i * 20L, north = (i % 3) * 4.0, east = (i % 2) * 5.0)) }
        assertTrue("every in-radius reading is a local stationary sample", outs.all { it.stationarySample && !it.record })
        assertEquals("nothing recorded while still", recorded, m.recordedCount)
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
    }

    @Test fun v1HasNoStationarySamples() {
        val m = MotionStateMachine()
        val at = stop(m)
        assertEquals(Monitoring.LOW_POWER, m.monitoring)
        val o = m.onObservation(p(at + 60, north = 3.0))
        assertFalse(o.stationarySample)
    }

    @Test fun singleDriftReadingBeyond25mDoesNotDepart() {
        val m = MotionStateMachine(MotionConfig.v2())
        val at = stop(m)
        // 30 m: inside threshold + margin (35 m), no suspect, still stationary.
        val a = m.onObservation(p(at + 20, north = 30.0))
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        assertFalse(a.record)
        // 45 m jump, then back at the stop: suspect dropped, never movement.
        val b = m.onObservation(p(at + 40, north = 45.0))
        assertEquals(Verdict.SUSPECT_PENDING, b.verdict)
        m.onObservation(p(at + 60, north = 2.0))
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        assertEquals(stopRecorded(m), m.recordedCount)
    }

    private fun stopRecorded(m: MotionStateMachine) = 1 // only the first fix of the run was recorded

    @Test fun poorAccuracyFarReadingIsNotMovement() {
        val m = MotionStateMachine(MotionConfig.v2())
        val at = stop(m)
        val o = m.onObservation(p(at + 20, north = 60.0, acc = 70.0))
        assertEquals(Verdict.REJECTED_POOR_ACCURACY, o.verdict)
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
    }

    @Test fun walkingDepartureIsDetectedWithTwoOutwardReadings() {
        val m = MotionStateMachine(MotionConfig.v2())
        val at = stop(m)
        val before = m.recordedCount
        m.onObservation(p(at + 20, north = 40.0))
        val o = m.onObservation(p(at + 50, north = 80.0))
        assertEquals(Verdict.SUSPECT_CONFIRMED, o.verdict)
        assertEquals(MotionState.MOVING, m.state)
        assertTrue(o.record)
        assertEquals(before + 1, m.recordedCount)
        assertEquals(Monitoring.HIGH_ACCURACY, m.monitoring)
    }

    @Test fun bikeDepartureIsDetectedWithoutATimeRule() {
        val m = MotionStateMachine(MotionConfig.v2())
        val at = stop(m)
        m.onObservation(p(at + 30, north = 240.0))
        val o = m.onObservation(p(at + 60, north = 480.0))
        assertEquals(MotionState.MOVING, m.state)
        assertTrue(o.record)
    }

    @Test fun movingRecordsAPointEvery25m() {
        val m = MotionStateMachine(MotionConfig.v2())
        val outs = (0..10).map { i -> m.onObservation(p(i * 30L, north = i * 42.0)) } // walking 1.4 m/s
        val recorded = outs.filter { it.record }
        assertEquals(11, recorded.size)
        recorded.zipWithNext().forEach { (a, b) -> assertTrue((b.distFromRecordedM ?: 0.0) >= 25.0) }
    }

    @Test fun candidateSurvivesOneBandReadingButNotTwo() {
        val m = MotionStateMachine(MotionConfig.v2())
        m.onObservation(p(0)); m.onObservation(p(20, north = 3.0))
        assertEquals(MotionState.STATIONARY_CANDIDATE, m.state)
        m.onObservation(p(40, north = 30.0)) // band 25..35 m: one strike
        assertEquals(MotionState.STATIONARY_CANDIDATE, m.state)
        m.onObservation(p(60, north = 31.0)) // second strike ends the candidate
        assertEquals(MotionState.MOVING, m.state)
    }

    @Test fun invalidV2ValuesAreRefused() {
        try { MotionConfig(stationarySampleMs = 1_000L); throw AssertionError("expected refusal") } catch (_: IllegalArgumentException) {}
        try { MotionConfig(departureMarginM = -1.0); throw AssertionError("expected refusal") } catch (_: IllegalArgumentException) {}
    }
}
