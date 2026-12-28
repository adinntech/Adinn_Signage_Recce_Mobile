package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.cos

/**
 * Tracking config v4: 10 s readings moving and stationary, movement beyond exactly 25 m, raw evidence. Deterministic clock and synthetic
 * coordinates; real GPS noise, Doze and battery are NOT covered here (device testing).
 */
class MotionV4Test {
    private val baseLat = 9.9948625
    private val baseLng = 78.0393906
    private var n = 0
    private fun p(tSec: Long, north: Double = 0.0, acc: Double = 8.0, east: Double = 0.0) = Observation(
        "f${n++}", tSec * 1000, 1_700_000_000_000 + tSec * 1000, baseLat + north / 111_194.9, baseLng + east / (111_194.9 * cos(Math.toRadians(baseLat))), acc, "gps",
    )
    private fun confirmed(): Pair<MotionStateMachine, Long> {
        val m = MotionStateMachine(MotionConfig.v4())
        for (t in 0L..300L step 10L) { m.onObservation(p(t, north = (t % 30) / 10.0)); if (m.state == MotionState.STATIONARY_CONFIRMED) return m to t }
        throw AssertionError("stop was not confirmed")
    }

    @Test fun profileValuesAndOlderVersionsUnchanged() {
        val c = MotionConfig.forVersion(4)
        assertEquals(10_000L, c.movingIntervalMs); assertEquals(10_000L, c.stationarySampleMs)
        assertEquals(25.0, c.movementThresholdM, 0.0); assertEquals(0.0, c.departureMarginM, 0.0); assertEquals(25.0, c.stationaryRadiusM, 0.0)
        assertEquals(120_000L, c.stationaryConfirmMs); assertEquals(120_000L, c.stayUpdateMs); assertEquals(300_000L, c.heartbeatIntervalMs)
        assertNull(c.evaluationIntervalMs); assertTrue(c.rawEvidence)
        val v3 = MotionConfig.forVersion(3)
        assertEquals(10.0, v3.departureMarginM, 0.0); assertEquals(30_000L, v3.stationarySampleMs); assertEquals(30_000L, v3.evaluationIntervalMs); assertFalse(v3.rawEvidence)
        assertFalse(MotionConfig.forVersion(2).rawEvidence); assertFalse(MotionConfig.forVersion(1).rawEvidence)
    }

    @Test fun stopIsConfirmedAfterTwoMinutes() { assertEquals(120L, confirmed().second) }

    @Test fun jitterInside25mStaysStationaryAndRecordsNothing() {
        val (m, t0) = confirmed()
        for (i in 1..60) {
            val r = m.onObservation(p(t0 + i * 10, north = if (i % 2 == 0) 20.0 else -18.0))
            assertFalse(r.record); assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        }
    }

    @Test fun twoReadingsBeyond25mAreMovement() {
        val (m, t) = confirmed()
        assertEquals(Verdict.SUSPECT_PENDING, m.onObservation(p(t + 10, north = 28.0)).verdict)
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
        val r = m.onObservation(p(t + 20, north = 34.0)) // v3 would still call this stationary (35 m)
        assertEquals(MotionState.MOVING, m.state); assertTrue(r.record)
        val v3 = MotionStateMachine(MotionConfig.v3())
        for (s in 0L..200L step 10L) v3.onObservation(p(s))
        v3.onObservation(p(210, north = 28.0)); v3.onObservation(p(220, north = 34.0))
        assertEquals(MotionState.STATIONARY_CONFIRMED, v3.state)
    }

    @Test fun oneSpikeIsNotMovement() {
        val (m, t) = confirmed()
        m.onObservation(p(t + 10, north = 60.0))
        assertEquals(Verdict.SUSPECT_DISCARDED, m.onObservation(p(t + 20, north = 2.0)).verdict)
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
    }

    @Test fun poorAccuracyNeverMovesTheState() {
        val (m, t) = confirmed()
        m.onObservation(p(t + 10, north = 40.0, acc = 45.0)); m.onObservation(p(t + 20, north = 41.0, acc = 45.0)) // closer than its own error
        m.onObservation(p(t + 30, north = 90.0, acc = 80.0)); m.onObservation(p(t + 40, north = 95.0, acc = 80.0))
        assertEquals(MotionState.STATIONARY_CONFIRMED, m.state)
    }

    @Test fun drivingRecordsEveryTenSecondReading() {
        val m = MotionStateMachine(MotionConfig.v4())
        var points = 0
        for (i in 0..60) if (m.onObservation(p(i * 10L, north = i * 111.0)).record) points++ // 40 km/h for 10 minutes
        assertEquals(61, points)
    }

    @Test fun slowWalkIsStillRecorded() {
        val m = MotionStateMachine(MotionConfig.v4())
        var points = 0
        for (i in 0..60) if (m.onObservation(p(i * 10L, north = i * 12.0)).record) points++ // 720 m on foot
        assertTrue("points $points", points >= 20)
        assertNotEquals(MotionState.STATIONARY_CONFIRMED, m.state)
    }

    @Test fun twoHourStopGives720ReadingsAnd12Checkpoints() {
        val f = ReadingFilter(10_000L, 50.0)
        val m = MotionStateMachine(MotionConfig.v4())
        val cp = CheckpointScheduler()
        var raw = 0; val seqs = ArrayList<Int>(); var start = -1L
        var t = 0L
        while (start < 0 || t < start + 7_200) {
            t += 10
            // GPS and network both answer every 10 s: one reading is kept.
            for ((gps, off) in listOf(true to 0L, false to 1_500L)) {
                if (!f.pass(t * 1000 + off, 10.0, gps)) continue
                val o = p(t, north = (t % 50) / 10.0)
                m.onObservation(o)
                if (m.state != MotionState.STATIONARY_CONFIRMED) continue
                if (start < 0) { start = t; cp.begin("ep-1", o.wallMs) }
                raw++
                cp.onReading(o.wallMs, o.lat, o.lng, o.accuracy, o.provider).forEach { assertTrue(it is CheckpointScheduler.Emit.Captured); seqs += it.seq }
            }
        }
        assertEquals(721, raw) // both ends of the two hours
        assertEquals((1..12).toList(), seqs)
    }

    @Test fun filterUsesNetworkOnlyWhenGpsIsSilentAndPassesWeakReadingsOnlyWithoutGoodOnes() {
        val f = ReadingFilter(10_000L, 50.0)
        assertTrue(f.pass(0, 10.0, true)); assertFalse(f.pass(1_000, 20.0, false)); assertFalse(f.pass(2_000, 10.0, true))
        assertTrue(f.pass(9_500, 10.0, true)); assertFalse(f.pass(20_000, 20.0, false)); assertFalse(f.pass(21_000, 90.0, true))
        assertTrue(f.pass(36_000, 20.0, false)) // GPS silent for more than 25 s
        assertFalse(f.pass(40_000, 20.0, false)); assertTrue(f.pass(46_000, 20.0, false))
        assertTrue(f.pass(75_000, 90.0, true)); assertFalse(f.pass(76_000, 95.0, false)); assertTrue(f.pass(77_000, 12.0, true))
    }
}
