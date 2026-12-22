package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import kotlin.math.cos

/** JVM replay of the experimental rules. This proves the LOGIC only; it says nothing about Android scheduling or real GPS noise. */
class MotionStateMachineTest {
    private val baseLat = 13.0
    private val baseLng = 80.0
    private var n = 0

    private fun p(tSec: Long, north: Double = 0.0, east: Double = 0.0, acc: Double = 10.0, provider: String = "gps"): Observation {
        n++
        return Observation(
            eventId = "e$n", elapsedMs = tSec * 1000, wallMs = 1_700_000_000_000 + tSec * 1000,
            lat = baseLat + north / 111_320.0,
            lng = baseLng + east / (111_320.0 * cos(Math.toRadians(baseLat))),
            accuracy = acc, provider = provider,
        )
    }

    private fun machine(cfg: MotionConfig = MotionConfig()) = MotionStateMachine(cfg)

    /** Drives the machine to STATIONARY_CONFIRMED at (0,0) and returns the elapsed second at which it confirmed. */
    private fun confirmedAtOrigin(m: MotionStateMachine): Long {
        var confirmedAt = -1L
        for (t in 0L..180L step 30L) {
            val o = m.onObservation(p(t, north = (t % 60) / 10.0)) // up to 5 m of jitter
            if (o.transition?.endsWith("STATIONARY_CONFIRMED") == true && confirmedAt < 0) confirmedAt = t
        }
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        return confirmedAt
    }

    @Test fun movingKeepsMovingAndIntervalsAreMeasuredFromRealTimestamps() {
        val m = machine()
        val elapsed = mutableListOf<Long>()
        for (i in 0 until 10) {
            val o = p(i * 30L, north = i * 40.0)
            elapsed += o.elapsedMs
            val r = m.onObservation(o)
            assertEquals(Verdict.ACCEPTED, r.verdict)
        }
        assertEquals(MotionState.MOVING, m.state)
        val s = MotionStats.summarize(MotionStats.intervals(elapsed))
        assertEquals(9, s.count); assertEquals(30_000L, s.medianMs); assertEquals(30_000L, s.p90Ms)
    }

    @Test fun movementThresholdIsMeasuredFromTheLastAcceptedPoint() {
        val m = machine()
        m.onObservation(p(0))
        val below = m.onObservation(p(30, north = 49.0))
        val above = m.onObservation(p(60, north = 49.0 + 51.0))
        assertTrue(below.distFromAcceptedM!! < 50.0)
        assertTrue(above.distFromAcceptedM!! >= 50.0)
        assertEquals(MotionState.MOVING, m.state)
    }

    @Test fun stationaryNeedsTwoMinutesAndConfirmsAboutOnTime() {
        val m = machine()
        val at = confirmedAtOrigin(m)
        assertTrue("confirmed at ${at}s", at in 105L..135L)
        assertEquals(Monitoring.LOW_POWER, m.monitoring)
    }

    @Test fun aSingleReadingOrTooFewReadingsNeverConfirmStationary() {
        val m = machine()
        m.onObservation(p(0)); val r = m.onObservation(p(200)) // two readings only, far apart in time
        assertEquals(MotionState.STATIONARY_CANDIDATE, m.state)
        assertNull(r.transition?.takeIf { it.endsWith("CONFIRMED") })
        assertNull(m.onTick(200_000)) // timer cannot confirm with 2 supporting points either
    }

    @Test fun timerConfirmsEvenWhenReadingsAreSlowerThanTheTarget() {
        val m = machine()
        m.onObservation(p(0)); m.onObservation(p(45)); m.onObservation(p(90))
        assertNull(m.onTick(100_000))
        assertNotNull(m.onTick(120_000))
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
    }

    @Test fun timerRefusesToConfirmOnStaleEvidence() {
        val m = machine()
        m.onObservation(p(0)); m.onObservation(p(30)); m.onObservation(p(60))
        assertNull(m.onTick(300_000)) // last accepted reading is minutes old
        assertEquals(MotionState.STATIONARY_CANDIDATE, m.state)
    }

    @Test fun gpsJitterInsideTheMovementThresholdNeverFlipsAConfirmedStop() {
        val m = machine(); confirmedAtOrigin(m)
        var t = 240L
        val offsets = listOf(12.0, -20.0, 33.0, -41.0, 28.0, 45.0, -38.0)
        repeat(40) { i ->
            val r = m.onObservation(p(t, north = offsets[i % offsets.size], east = offsets[(i + 3) % offsets.size] / 2))
            assertNull("no transition expected: ${r.transition}", r.transition)
            assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
            t += 60
        }
    }

    @Test fun aSingleBandReadingDoesNotResetTheCandidateButTwoDo() {
        val m = machine()
        m.onObservation(p(0)); m.onObservation(p(30))
        assertEquals(MotionState.STATIONARY_CANDIDATE, m.state)
        m.onObservation(p(60, north = 35.0)) // between radius and threshold
        assertEquals(MotionState.STATIONARY_CANDIDATE, m.state)
        m.onObservation(p(90, north = 3.0)) // back inside: strikes cleared
        m.onObservation(p(120, north = 35.0)); m.onObservation(p(150, north = 36.0))
        assertEquals(MotionState.MOVING, m.state)
    }

    @Test fun departureFromAConfirmedStopNeedsASecondReadingThenResumesHighAccuracy() {
        val m = machine(); confirmedAtOrigin(m)
        val first = m.onObservation(p(240, north = 80.0))
        assertEquals(Verdict.SUSPECT_PENDING, first.verdict)
        assertTrue(first.fastSampling); assertEquals(Monitoring.HIGH_ACCURACY, first.monitoring)
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state) // not trusted yet
        val second = m.onObservation(p(250, north = 90.0))
        assertEquals(Verdict.SUSPECT_CONFIRMED, second.verdict)
        assertEquals(MotionState.MOVING, m.state)
        assertEquals(Monitoring.HIGH_ACCURACY, m.monitoring)
        assertEquals(250_000L, m.movementDetectedAtElapsedMs); assertEquals(240_000L, m.movementFirstEvidenceAtElapsedMs)
    }

    @Test fun aGlitchOutOfAConfirmedStopIsDiscardedAndTheStopSurvives() {
        val m = machine(); confirmedAtOrigin(m)
        assertEquals(Verdict.SUSPECT_PENDING, m.onObservation(p(240, north = 5_000.0)).verdict)
        val back = m.onObservation(p(300, north = 4.0))
        assertEquals(Verdict.SUSPECT_DISCARDED, back.verdict)
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        assertEquals(Monitoring.LOW_POWER, m.monitoring)
    }

    @Test fun anImpossibleJumpWhileMovingIsHeldNotTrusted() {
        val m = machine()
        m.onObservation(p(0)); m.onObservation(p(30, north = 40.0))
        val jump = m.onObservation(p(60, north = 12_000.0))
        assertEquals(Verdict.SUSPECT_PENDING, jump.verdict)
        val next = m.onObservation(p(90, north = 80.0))
        assertEquals(Verdict.SUSPECT_DISCARDED, next.verdict)
        assertEquals(MotionState.MOVING, m.state)
    }

    @Test fun poorAccuracyAndInvalidReadingsAreRejectedWithoutChangingState() {
        val m = machine()
        m.onObservation(p(0))
        assertEquals(Verdict.REJECTED_POOR_ACCURACY, m.onObservation(p(30, acc = 120.0)).verdict)
        val zero = Observation("z", 31_000, 0, 0.0, 0.0, 5.0, "gps")
        val nan = Observation("n", 32_000, 0, Double.NaN, 80.0, 5.0, "gps")
        val range = Observation("r", 33_000, 0, 91.0, 80.0, 5.0, "gps")
        val neg = Observation("g", 34_000, 0, 13.0, 80.0, -1.0, "gps")
        for (o in listOf(zero, nan, range, neg)) assertEquals(o.eventId, Verdict.REJECTED_INVALID, m.onObservation(o).verdict)
        assertEquals(MotionState.MOVING, m.state)
    }

    @Test fun outOfOrderAndDuplicateCallbacksAreNotAccepted() {
        val m = machine()
        m.onObservation(p(100))
        assertEquals(Verdict.REJECTED_OUT_OF_ORDER, m.onObservation(p(90)).verdict)
        val same = p(100)
        assertEquals(Verdict.DUPLICATE, m.onObservation(same).verdict)
    }

    @Test fun repeatedIdenticalCoordinatesAtNewTimesAreValidStationaryEvidence() {
        val m = machine()
        for (t in 0L..150L step 30L) assertEquals(Verdict.ACCEPTED, m.onObservation(p(t)).verdict)
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
    }

    @Test fun interruptionStopsMonitoringAndResumeNeverBridgesTheGap() {
        val m = machine()
        m.onObservation(p(0)); m.onObservation(p(30, north = 40.0))
        m.interrupt(MotionState.GPS_UNAVAILABLE, "PROVIDER_DISABLED")
        assertEquals(Monitoring.NONE, m.monitoring)
        assertEquals(Verdict.IGNORED_NO_MONITORING, m.onObservation(p(60, north = 80.0)).verdict)
        m.resume(); assertEquals(MotionState.RESUMED, m.state)
        val first = m.onObservation(p(3_600, north = 30_000.0)) // an hour later, 30 km away: a new start, not a jump
        assertEquals(Verdict.ACCEPTED, first.verdict); assertEquals("RESUMED_FIRST_FIX", first.reason)
        assertEquals(MotionState.MOVING, m.state)
    }

    @Test fun permissionDeniedIsItsOwnState() {
        val m = machine()
        m.onObservation(p(0)); m.interrupt(MotionState.PERMISSION_DENIED, "REVOKED")
        assertEquals(MotionState.PERMISSION_DENIED, m.state)
        assertEquals(Verdict.IGNORED_NO_MONITORING, m.onObservation(p(30)).verdict)
    }

    @Test fun stationaryRadiusAndMovementThresholdAreNotInterchangeable() {
        try { MotionConfig(stationaryRadiusM = 60.0, movementThresholdM = 50.0); fail("radius above threshold must be refused") } catch (_: IllegalArgumentException) {}
        for (radius in listOf(20.0, 25.0)) {
            val m = machine(MotionConfig(stationaryRadiusM = radius))
            m.onObservation(p(0)); m.onObservation(p(30, north = radius - 1))
            assertEquals(MotionState.STATIONARY_CANDIDATE, m.state)
            val m2 = machine(MotionConfig(stationaryRadiusM = radius))
            m2.onObservation(p(0)); m2.onObservation(p(30, north = radius + 2))
            assertEquals(MotionState.MOVING, m2.state)
        }
    }

    @Test fun percentileSummaryUsesNearestRank() {
        val s = MotionStats.summarize(listOf(30_000L, 30_000L, 31_000L, 32_000L, 120_000L, 30_500L, 30_100L, 30_200L, 30_300L, 30_400L))
        assertEquals(10, s.count); assertEquals(30_300L, s.medianMs); assertEquals(32_000L, s.p90Ms); assertEquals(120_000L, s.maxMs)
        assertEquals(MotionStats.Summary(0, null, null, null), MotionStats.summarize(emptyList()))
        assertFalse(MotionStats.intervals(listOf(5L, 1L, 3L)).any { it < 0 })
    }
}
