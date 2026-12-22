package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * GPS recovery (approved: 5 minutes): a confirmed stop runs LOW_POWER (network / passive only). When no usable reading (accuracy within
 * 50 m) arrives for 5 minutes, ONE temporary HIGH_ACCURACY burst (2 min max) is started so a departure can still be seen. The 25 m /
 * 2 min stop confirmation and the validated 50 m departure rules are unchanged. Also: a service heartbeat is never GPS evidence for the
 * "Location Not Updated" alert. Deterministic JVM replay; Android scheduling and real GPS are not covered (physical device).
 */
class GpsRecoveryTest {
    private val baseLat = 13.0
    private val baseLng = 80.0
    private var n = 0

    private fun p(tSec: Long, north: Double = 0.0, acc: Double = 10.0, provider: String = "gps"): Observation {
        n++
        return Observation(
            eventId = "r$n", elapsedMs = tSec * 1000, wallMs = 1_700_000_000_000 + tSec * 1000,
            lat = baseLat + north / 111_320.0, lng = baseLng, accuracy = acc, provider = provider,
        )
    }

    /** Stationary at the origin until confirmed (30 s readings, <= 5 m jitter). Returns the confirmation second. */
    private fun confirmStop(c: MotionCapture): Long {
        var t = 0L
        while (t <= 300) {
            c.onReading(p(t, north = (t % 60) / 10.0))
            c.onTick(t * 1000)
            if (c.machine.state == MotionState.STATIONARY_CONFIRMED) return t
            t += 30
        }
        throw AssertionError("stop was not confirmed")
    }

    /** Ticks every 30 s from [fromSec] to [toSec]; a cell fix (accuracy 800 m, rejected) every 60 s, as LOW_POWER gives indoors. */
    private fun stallUntil(c: MotionCapture, fromSec: Long, toSec: Long): List<MotionCapture.Tick> {
        val ticks = mutableListOf<MotionCapture.Tick>()
        var t = fromSec
        while (t <= toSec) {
            if (t % 60 == 0L) assertFalse(c.onReading(p(t, north = 300.0, acc = 800.0, provider = "network")).valid)
            ticks += c.onTick(t * 1000)
            t += 30
        }
        return ticks
    }

    @Test fun noRecoveryBeforeFiveMinutesWithoutAUsableReading() {
        val c = MotionCapture()
        val at = confirmStop(c)
        val ticks = stallUntil(c, at + 30, at + 270)
        ticks.forEach { assertEquals(Monitoring.LOW_POWER, it.monitoring); assertFalse(it.recovering) }
        assertEquals(0, c.machine.recoveryBursts)
    }

    @Test fun fiveMinutesWithoutAUsableReadingStartsOneTemporaryHighAccuracyBurst() {
        val c = MotionCapture()
        val at = confirmStop(c)
        stallUntil(c, at + 30, at + 270)
        val t = c.onTick((at + 300) * 1000)
        assertTrue(t.transition!!.startsWith("LOW_POWER->RECOVERY_BURST"))
        assertTrue(t.recovering)
        assertEquals(Monitoring.HIGH_ACCURACY, t.monitoring)
        assertEquals(30_000L, t.intervalMs) // the moving rate, never the PoC 1 s rate
        assertEquals(MotionState.STATIONARY_CONFIRMED, c.machine.state) // recovery is a monitoring level, not a state change
        assertEquals(1, c.machine.recoveryBursts)
    }

    @Test fun burstEndsAfterTwoMinutesWithoutAReadingAndTheNextWaitsAFullInterval() {
        val c = MotionCapture()
        val at = confirmStop(c)
        stallUntil(c, at + 30, at + 300)
        assertTrue(c.machine.recovering)
        val during = stallUntil(c, at + 330, at + 390)
        during.forEach { assertEquals(Monitoring.HIGH_ACCURACY, it.monitoring) }
        val end = c.onTick((at + 420) * 1000)
        assertEquals("RECOVERY_BURST_ENDED(NO_USABLE_READING)", end.transition)
        assertEquals(Monitoring.LOW_POWER, end.monitoring)
        assertFalse(end.recovering)
        // Not continuous: low power again for a full 5 minutes before the next burst.
        stallUntil(c, at + 450, at + 690).forEach { assertEquals(Monitoring.LOW_POWER, it.monitoring) }
        assertTrue(c.onTick((at + 720) * 1000).recovering)
        assertEquals(2, c.machine.recoveryBursts)
    }

    @Test fun usableReadingAtTheStopEndsTheBurstAndKeepsTheStop() {
        val c = MotionCapture()
        val at = confirmStop(c)
        stallUntil(c, at + 30, at + 300)
        val recorded = c.machine.recordedCount
        val s = c.onReading(p(at + 330, north = 3.0, acc = 6.0))
        assertTrue(s.valid)
        assertFalse(s.record) // jitter inside the stop is never a point
        assertEquals(MotionState.STATIONARY_CONFIRMED, c.machine.state)
        assertEquals(Monitoring.LOW_POWER, s.monitoring)
        assertFalse(c.machine.recovering)
        assertEquals(recorded, c.machine.recordedCount)
    }

    @Test fun karthiScenarioDepartureAfterAStallIsDetectedByTheBurst() {
        val c = MotionCapture()
        val at = confirmStop(c)
        // Walked away while LOW_POWER only produced rejected cell fixes.
        stallUntil(c, at + 30, at + 300)
        assertEquals(Monitoring.HIGH_ACCURACY, c.monitoring)
        // First GPS reading of the burst: 500 m away. A departure still needs a second reading (unchanged rule).
        val first = c.onReading(p(at + 330, north = 500.0, acc = 8.0))
        assertEquals(Verdict.SUSPECT_PENDING, first.outcome.verdict)
        assertEquals(Monitoring.HIGH_ACCURACY, first.monitoring)
        assertFalse(first.record)
        val second = c.onReading(p(at + 360, north = 540.0, acc = 8.0))
        assertEquals(Verdict.SUSPECT_CONFIRMED, second.outcome.verdict)
        assertEquals(MotionState.MOVING, c.machine.state)
        assertTrue(second.record) // >= 50 m from the last recorded point: a real point again
        assertEquals(Monitoring.HIGH_ACCURACY, second.monitoring)
        assertFalse(c.machine.recovering)
    }

    @Test fun regularUsableLowPowerReadingsNeverStartABurst() {
        val c = MotionCapture()
        val at = confirmStop(c)
        var t = at + 30
        while (t <= at + 1200) {
            if (t % 60 == 0L) assertTrue(c.onReading(p(t, north = 4.0, acc = 25.0, provider = "network")).valid)
            val tick = c.onTick(t * 1000)
            assertEquals(Monitoring.LOW_POWER, tick.monitoring)
            t += 30
        }
        assertEquals(0, c.machine.recoveryBursts)
    }

    @Test fun interruptionClearsARunningBurstAndResumeStartsFresh() {
        val c = MotionCapture()
        val at = confirmStop(c)
        stallUntil(c, at + 30, at + 300)
        assertTrue(c.machine.recovering)
        c.interrupt(MotionState.GPS_UNAVAILABLE, "GPS_DISABLED")
        assertFalse(c.machine.recovering)
        assertEquals(Monitoring.NONE, c.monitoring)
        c.resume()
        assertNull(c.onTick((at + 330) * 1000).transition)
        assertFalse(c.machine.recovering)
    }

    @Test fun heartbeatsKeepComingDuringAStallButNeverHideTheGpsAlert() {
        val c = MotionCapture()
        val at = confirmStop(c)
        val lastUsableMs = 1_700_000_000_000 + at * 1000
        val heartbeats = stallUntil(c, at + 30, at + 16 * 60).count { it.heartbeat }
        assertTrue("the service stays alive and keeps sending heartbeats", heartbeats >= 3)
        val now = 1_700_000_000_000 + (at + 16 * 60) * 1000
        // Evidence = last stored point / last usable reading only; heartbeats are not an argument.
        assertTrue(CaptureTiming.captureAlertDue(CaptureMode.MOTION, now, 1L, lastUsableMs, lastUsableMs))
        assertFalse(CaptureTiming.captureAlertDue(CaptureMode.MOTION, now, 1L, lastUsableMs, now - 60_000L))
    }

    @Test fun stationaryConfirmationAndDepartureRulesAreUnchanged() {
        val cfg = MotionConfig()
        assertEquals(25.0, cfg.stationaryRadiusM, 0.0)
        assertEquals(120_000L, cfg.stationaryConfirmMs)
        assertEquals(50.0, cfg.movementThresholdM, 0.0)
        assertEquals(50.0, cfg.maxAccuracyM, 0.0)
        assertEquals(300_000L, cfg.lowPowerRecoveryMs)
        assertEquals(120_000L, cfg.recoveryBurstMs)
    }
}
