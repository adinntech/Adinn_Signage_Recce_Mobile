package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.cos

/**
 * Phase 3b: capture-mode selection, mode-specific timing / interruption / alert rules, and the MOTION loop decisions the service
 * uses (record only on a recording outcome, heartbeat never a point). Deterministic clock, synthetic coordinates; Android scheduling
 * and real GPS are NOT covered here (physical device).
 */
class MotionCaptureTest {
    private val baseLat = 13.0
    private val baseLng = 80.0
    private var n = 0

    private fun p(tSec: Long, north: Double = 0.0, acc: Double = 10.0): Observation {
        n++
        return Observation(
            eventId = "c$n", elapsedMs = tSec * 1000, wallMs = 1_700_000_000_000 + tSec * 1000,
            lat = baseLat + north / 111_320.0, lng = baseLng, accuracy = acc, provider = "gps",
        )
    }

    /** Stationary at the origin until confirmed (30 s readings, <= 5 m jitter). Returns the confirmation elapsed ms. */
    private fun confirmStop(c: MotionCapture, fromSec: Long = 0L, north: Double = 0.0): Long {
        var t = fromSec
        while (t <= fromSec + 300) {
            c.onReading(p(t, north = north + (t % 60) / 10.0))
            c.onTick(t * 1000)
            if (c.machine.state == MotionState.STATIONARY_CONFIRMED) return t * 1000
            t += 30
        }
        throw AssertionError("stop was not confirmed")
    }

    // ---------------------------------------------------------------- mode selection / backward compatibility

    @Test fun intervalIsTheDefaultForMissingOrUnknownMode() {
        assertEquals(CaptureMode.INTERVAL, CaptureMode.parse(null))
        assertEquals(CaptureMode.INTERVAL, CaptureMode.parse(""))
        assertEquals(CaptureMode.INTERVAL, CaptureMode.parse("FAST"))
        assertEquals(CaptureMode.INTERVAL, CaptureMode.parse("INTERVAL"))
        assertEquals(CaptureMode.MOTION, CaptureMode.parse("MOTION"))
        assertEquals(CaptureMode.MOTION, CaptureMode.parse(" motion "))
    }

    @Test fun intervalModeKeepsTheOldIntervalAndItsSixtySecondFloor() {
        assertEquals(600_000L, CaptureTiming.intervalMs(CaptureMode.INTERVAL, 600_000L))
        assertEquals(60_000L, CaptureTiming.intervalMs(CaptureMode.INTERVAL, 10_000L)) // old coerceAtLeast(60_000) kept
        assertEquals(600_000L, CaptureTiming.alarmDelayMs(CaptureMode.INTERVAL, 600_000L))
    }

    @Test fun intervalModeInterruptionRuleIsUnchanged() {
        val iv = 600_000L
        assertEquals(iv * 2 + 60_000L, CaptureTiming.interruptionThresholdMs(CaptureMode.INTERVAL, iv))
        assertFalse(CaptureTiming.interrupted(CaptureMode.INTERVAL, 1_000_000L, 1_000_000L + 21 * 60_000L, iv))
        assertTrue(CaptureTiming.interrupted(CaptureMode.INTERVAL, 1_000_000L, 1_000_000L + 22 * 60_000L, iv))
        assertEquals(1_000_000L + iv, CaptureTiming.missedFromMs(CaptureMode.INTERVAL, 1_000_000L, iv))
        assertFalse(CaptureTiming.interrupted(CaptureMode.INTERVAL, 0L, 99_999_999L, iv)) // no previous tick: never
    }

    // ---------------------------------------------------------------- MOTION timing

    @Test fun motionMovingTargetIsThirtySecondsAndNotClampedToSixty() {
        assertEquals(30_000L, CaptureTiming.intervalMs(CaptureMode.MOTION, 600_000L))
        assertEquals(30_000L, CaptureTiming.intervalMs(CaptureMode.MOTION, 1_000L))
        assertEquals(30_000L, CaptureTiming.monitoringIntervalMs(Monitoring.HIGH_ACCURACY))
    }

    @Test fun motionStationaryTargetIsSixtySecondsLowPower() {
        assertEquals(60_000L, CaptureTiming.monitoringIntervalMs(Monitoring.LOW_POWER))
        assertEquals(0L, CaptureTiming.monitoringIntervalMs(Monitoring.NONE))
        assertEquals(300_000L, CaptureTiming.alarmDelayMs(CaptureMode.MOTION, 30_000L)) // backstop = one heartbeat
    }

    @Test fun motionInterruptionToleratesStationaryLowPowerAndHeartbeatGaps() {
        val iv = CaptureTiming.intervalMs(CaptureMode.MOTION, 600_000L)
        val t0 = 5_000_000L
        // The INTERVAL formula applied to 30 s would be 2 min: a normal 3-minute Doze delay must NOT be an interruption in MOTION.
        assertFalse(CaptureTiming.interrupted(CaptureMode.MOTION, t0, t0 + 3 * 60_000L, iv))
        assertFalse(CaptureTiming.interrupted(CaptureMode.MOTION, t0, t0 + 5 * 60_000L, iv)) // one heartbeat
        assertFalse(CaptureTiming.interrupted(CaptureMode.MOTION, t0, t0 + 11 * 60_000L, iv)) // two heartbeats + slack
        assertTrue(CaptureTiming.interrupted(CaptureMode.MOTION, t0, t0 + 11 * 60_000L + 1, iv))
        assertEquals(t0 + 60_000L, CaptureTiming.missedFromMs(CaptureMode.MOTION, t0, iv))
    }

    @Test fun alertInIntervalModeIsMeasuredFromTheLastStoredPointOnly() {
        val now = 10_000_000L
        val old = now - 16 * 60_000L
        assertTrue(CaptureTiming.captureAlertDue(CaptureMode.INTERVAL, now, 1L, old, now - 1_000L))
        assertFalse(CaptureTiming.captureAlertDue(CaptureMode.INTERVAL, now, 1L, now - 14 * 60_000L, 0L))
        assertTrue(CaptureTiming.captureAlertDue(CaptureMode.INTERVAL, now, now - 16 * 60_000L, 0L, 0L)) // no point since start
    }

    @Test fun alertInMotionModeIsNotRaisedForAStationaryPersonWithWorkingGps() {
        val now = 10_000_000L
        val oldFix = now - 60 * 60_000L // last stored point an hour ago (stopped since)
        assertFalse(CaptureTiming.captureAlertDue(CaptureMode.MOTION, now, 1L, oldFix, now - 60_000L))
        assertTrue(CaptureTiming.captureAlertDue(CaptureMode.MOTION, now, 1L, oldFix, now - 16 * 60_000L))
        assertFalse(CaptureTiming.captureAlertDue(CaptureMode.MOTION, now, now - 10 * 60_000L, 0L, 0L))
        assertTrue(CaptureTiming.captureAlertDue(CaptureMode.MOTION, now, now - 16 * 60_000L, 0L, 0L))
    }

    // ---------------------------------------------------------------- MOTION loop decisions

    @Test fun movingUsesThirtySecondHighAccuracyAndRecordsOnlyThroughTheGate() {
        val c = MotionCapture()
        val steps = (0..10).map { i -> c.onReading(p(i * 30L, north = i * 30L * 4.0)) } // 4 m/s, 120 m per reading
        assertTrue(steps.first().record)
        assertEquals("SCHEDULED", steps.first().captureReason)
        steps.forEach {
            assertEquals(Monitoring.HIGH_ACCURACY, it.monitoring)
            assertEquals(30_000L, it.intervalMs)
            assertEquals(it.record, it.outcome.record)
            if (!it.record) assertNull(it.captureReason)
        }
        assertEquals(c.machine.recordedCount, steps.count { it.record })
    }

    @Test fun driftAndPoorReadingsAreNeverRecorded() {
        val c = MotionCapture()
        assertTrue(c.onReading(p(0)).record)
        val drift = c.onReading(p(30, north = 20.0))
        assertTrue(drift.valid)
        assertFalse(drift.record)
        val poor = c.onReading(p(60, north = 400.0, acc = 120.0))
        assertFalse(poor.valid)
        assertFalse(poor.record)
        assertEquals(1, c.machine.recordedCount)
    }

    @Test fun stationaryConfirmationSwitchesToSixtySecondLowPower() {
        val c = MotionCapture()
        confirmStop(c)
        assertEquals(Monitoring.LOW_POWER, c.monitoring)
        assertEquals(60_000L, c.intervalMs)
    }

    @Test fun heartbeatOnTickNeverRecordsOrMovesAnyCoordinate() {
        val c = MotionCapture()
        val at = confirmStop(c)
        val recorded = c.machine.recordedCount
        val ref = c.machine.lastRecorded
        assertFalse(c.onTick(at + 299_000).heartbeat)
        // A usable low-power reading at the stop keeps GPS healthy (no recovery burst is due); the heartbeat alone must not switch GPS on.
        c.onReading(p((at + 240_000) / 1000, north = 2.0))
        val hb = c.onTick(at + 300_000)
        assertTrue(hb.heartbeat)
        assertEquals(Monitoring.LOW_POWER, hb.monitoring) // no high-accuracy GPS for a heartbeat
        assertEquals(recorded, c.machine.recordedCount)
        assertSame(ref, c.machine.lastRecorded)
        assertEquals(MotionState.STATIONARY_CONFIRMED, c.machine.state)
        assertFalse(c.onTick(at + 300_001).heartbeat) // exactly once per interval
        assertTrue(c.onTick(at + 600_000).heartbeat)
        assertEquals(recorded, c.machine.recordedCount)
    }

    @Test fun movementResumeRecordsTheFirstReadingFreshAndLabelsItResumed() {
        val c = MotionCapture()
        for (i in 0..4) c.onReading(p(i * 30L, north = i * 240.0))
        val before = c.machine.recordedCount
        c.interrupt(MotionState.GPS_UNAVAILABLE, "GPS_DISABLED")
        assertEquals(Monitoring.NONE, c.monitoring)
        c.resume()
        // 10 m from the last recorded point: still recorded, because after a gap nothing is measured across it.
        val first = c.onReading(p(600, north = 4 * 240.0 + 10.0))
        assertTrue(first.record)
        assertEquals("RESUMED", first.captureReason)
        assertEquals(before + 1, c.machine.recordedCount)
        val next = c.onReading(p(630, north = 4 * 240.0 + 130.0))
        assertTrue(next.record)
        assertEquals("SCHEDULED", next.captureReason)
    }

    @Test fun departureAfterAStopIsRecordedAndNeverUsesFastSampling() {
        val c = MotionCapture()
        val at = confirmStop(c) / 1000
        val steps = mutableListOf<MotionCapture.Step>()
        for (i in 1..8) steps += c.onReading(p(at + i * 30L, north = i * 120.0))
        assertTrue(steps.any { it.record })
        // Production never asks for the PoC 1 s rate, whatever the engine says about fast sampling.
        steps.forEach { assertTrue(it.intervalMs == 30_000L || it.intervalMs == 60_000L) }
        assertEquals(MotionState.MOVING, c.machine.state)
    }

    @Test fun backendStateNamesAreTheServerVocabulary() {
        val c = MotionCapture()
        assertEquals("INITIALIZING", c.backendState())
        confirmStop(c)
        assertEquals("STATIONARY", c.backendState())
        c.interrupt(MotionState.INTERRUPTED, "TEST")
        assertEquals("UNKNOWN", c.backendState())
    }
}
