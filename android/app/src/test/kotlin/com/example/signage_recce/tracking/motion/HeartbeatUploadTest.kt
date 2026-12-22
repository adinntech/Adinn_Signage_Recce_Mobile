package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Phase 3e: stationary heartbeats are uploaded on their own. Before the fix a still phone wrote heartbeats to its local file but only a
 * recorded GPS point (or the network coming back) started an upload, so the server saw neither and alerted "Location Not Updated" after
 * 15 minutes. These tests drive the real [MotionCapture] engine with a deterministic clock and a model of the service wiring
 * (`motionHealth` -> append -> [CaptureTiming.heartbeatUploadDue] -> upload; alarm tick -> same check). Android scheduling, the file
 * store and HTTP are NOT covered here (physical device).
 */
class HeartbeatUploadTest {
    private var n = 0

    private fun p(tSec: Long, north: Double = 0.0): Observation {
        n++
        return Observation(
            eventId = "h$n", elapsedMs = tSec * 1000, wallMs = 1_700_000_000_000 + tSec * 1000,
            lat = 13.0 + north / 111_320.0, lng = 80.0, accuracy = 10.0, provider = "gps",
        )
    }

    /** The service decisions that matter here, without Android: a pending-heartbeat count, a retry flag and an upload counter. */
    private class Service(val mode: CaptureMode = CaptureMode.MOTION) {
        var pending = 0
        var retryScheduled = false
        var uploads = 0
        var uploading = false

        /** Mirrors TrackingService.upload() + uploader: one flush at a time; a flush sends every waiting heartbeat. */
        fun upload() {
            retryScheduled = false
            if (uploading) return // the uploader's running flag: a second call during a flush is skipped
            uploads++
            pending = 0
        }

        fun uploadPendingHeartbeats() {
            if (CaptureTiming.heartbeatUploadDue(mode, pending, retryScheduled)) upload()
        }

        /** motionHealth(): a heartbeat is appended to the local file, then sent on its own. */
        fun onTick(c: MotionCapture, elapsedMs: Long): Boolean {
            val t = c.onTick(elapsedMs)
            if (t.heartbeat) { pending++; uploadPendingHeartbeats() }
            return t.heartbeat
        }
    }

    /** Stationary at the origin until confirmed; returns the elapsed second of confirmation. */
    private fun confirmStop(c: MotionCapture, s: Service): Long {
        var t = 0L
        while (t <= 300) {
            c.onReading(p(t, north = (t % 60) / 10.0))
            s.onTick(c, t * 1000)
            if (c.machine.state == MotionState.STATIONARY_CONFIRMED) return t
            t += 30
        }
        throw AssertionError("stop was not confirmed")
    }

    @Test fun ruleIsMotionOnlyNeedsPendingHeartbeatsAndRespectsARetryBackoff() {
        assertTrue(CaptureTiming.heartbeatUploadDue(CaptureMode.MOTION, 1, retryScheduled = false))
        assertFalse(CaptureTiming.heartbeatUploadDue(CaptureMode.MOTION, 0, retryScheduled = false)) // nothing pending: no upload
        assertFalse(CaptureTiming.heartbeatUploadDue(CaptureMode.MOTION, 3, retryScheduled = true)) // the backoff retry sends them
        assertFalse(CaptureTiming.heartbeatUploadDue(CaptureMode.INTERVAL, 3, retryScheduled = false)) // INTERVAL unchanged
    }

    @Test fun heartbeatOnlyUploadAfterStationaryConfirmation() {
        val c = MotionCapture()
        val s = Service()
        val at = confirmStop(c, s)
        assertEquals(0, s.uploads) // confirmation itself sends nothing
        // 30 minutes still, ticks every 30 s and no reading recorded (no GPS point): every heartbeat leaves at once.
        var beats = 0
        var t = at
        while (t <= at + 30 * 60) { if (s.onTick(c, t * 1000)) beats++; t += 30 }
        assertEquals(6, beats)
        assertEquals(6, s.uploads)
        assertEquals(0, s.pending)
    }

    @Test fun pendingHeartbeatIsUploadedThroughTheAlarmPathOnceAndNotAgain() {
        val c = MotionCapture()
        val s = Service()
        val at = confirmStop(c, s)
        s.uploading = true // a flush was busy when the heartbeat was written (the CAS skipped it): it stays pending
        assertTrue(s.onTick(c, (at + 300) * 1000))
        assertEquals(1, s.pending)
        s.uploading = false
        // 5-minute alarm (Doze backstop): no new heartbeat due, but the waiting one leaves.
        assertFalse(c.onTick((at + 330) * 1000).heartbeat)
        s.uploadPendingHeartbeats()
        assertEquals(1, s.uploads)
        assertEquals(0, s.pending)
        // A second alarm with nothing pending makes no upload.
        s.uploadPendingHeartbeats()
        assertEquals(1, s.uploads)
    }

    @Test fun noUploadsWhileMovingWithoutHeartbeatsAndNoneDuringARetryBackoff() {
        val c = MotionCapture()
        val s = Service()
        // Moving north 60 m every 30 s for 10 minutes: no heartbeat, so this path never uploads (points use the existing upload).
        for (i in 0..20) { c.onReading(p(i * 30L, north = i * 60.0)); s.onTick(c, i * 30_000L) }
        assertEquals(0, s.uploads)
        // Stationary with a failed upload waiting for its backoff: heartbeats wait for that retry instead of resetting it.
        val c2 = MotionCapture()
        val s2 = Service()
        val at = confirmStop(c2, s2)
        s2.retryScheduled = true
        s2.onTick(c2, (at + 300) * 1000)
        assertEquals(0, s2.uploads)
        assertEquals(1, s2.pending)
        s2.upload() // the scheduled retry runs
        assertEquals(1, s2.uploads)
        assertEquals(0, s2.pending)
    }

    @Test fun intervalModeNeverUploadsForHeartbeats() {
        val s = Service(CaptureMode.INTERVAL)
        s.pending = 2
        s.uploadPendingHeartbeats()
        assertEquals(0, s.uploads)
    }
}
