package com.example.signage_recce.tracking.motion

import com.example.signage_recce.tracking.TrackingCheckpoints
import com.example.signage_recce.tracking.TrackingSummaries
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.file.Files

/** Stationary checkpoints (config v3): 10-minute episode-relative boundaries, pending / captured, restart, and the local queue. */
class CheckpointSchedulerTest {
    private val min = 60_000L
    private val t0 = 1_800_000_000_000L
    private fun s() = CheckpointScheduler().also { it.begin("ep-1", t0) }

    @Test fun `first checkpoint at start plus 10 minutes, then every 10 minutes`() {
        val c = s()
        assertTrue(c.onReading(t0 + 9 * min, 9.9, 78.1, 10.0, "gps").isEmpty()) // before the boundary: nothing
        val e1 = c.onReading(t0 + 10 * min + 30_000, 9.9, 78.1, 10.0, "gps").single() as CheckpointScheduler.Emit.Captured
        assertEquals(1, e1.seq); assertEquals(t0 + 10 * min, e1.scheduledAt); assertEquals(t0 + 10 * min + 30_000, e1.capturedAt)
        assertTrue(c.onReading(t0 + 11 * min, 9.9, 78.1, 10.0, "gps").isEmpty()) // one per boundary
        val e2 = c.onReading(t0 + 20 * min + 10_000, 9.9, 78.1, 12.0, "gps").single() as CheckpointScheduler.Emit.Captured
        val e3 = c.onReading(t0 + 30 * min + 10_000, 9.9, 78.1, 12.0, "gps").single() as CheckpointScheduler.Emit.Captured
        assertEquals(listOf(2, 3), listOf(e2.seq, e3.seq))
        assertEquals(listOf(t0 + 20 * min, t0 + 30 * min), listOf(e2.scheduledAt, e3.scheduledAt))
    }

    @Test fun `no valid reading at the boundary gives one pending, a later valid reading in the window captures the same boundary`() {
        val c = s()
        assertTrue(c.onReading(t0 + 10 * min + 5_000, 9.9, 78.1, 120.0, "network").isEmpty()) // too inaccurate: never captured
        val p = c.onTick(t0 + 11 * min).single() as CheckpointScheduler.Emit.Pending
        assertEquals(1, p.seq); assertEquals("GPS_WEAK", p.reason); assertEquals(t0 + 10 * min, p.scheduledAt)
        assertTrue(c.onTick(t0 + 12 * min).isEmpty()) // pending only once
        val cap = c.onReading(t0 + 14 * min, 9.9, 78.1, 20.0, "gps").single() as CheckpointScheduler.Emit.Captured
        assertEquals(1, cap.seq); assertEquals(t0 + 10 * min, cap.scheduledAt); assertEquals(t0 + 14 * min, cap.capturedAt)
    }

    @Test fun `no reading at all is NO_GPS and a closed window stays pending and the next boundary gets its own number`() {
        val c = s()
        val first = c.onTick(t0 + 10 * min + 61_000).single() as CheckpointScheduler.Emit.Pending
        assertEquals("NO_GPS", first.reason)
        // 25 minutes in: window 1 closed (already pending, nothing more), boundary 2 passed without reading -> pending 2.
        val later = c.onTick(t0 + 25 * min)
        assertEquals(listOf(2), later.map { it.seq })
        val cap = c.onReading(t0 + 30 * min + 1_000, 9.9, 78.1, 10.0, "gps").single()
        assertEquals(3, cap.seq)
    }

    @Test fun `invalid coordinates are never a checkpoint`() {
        val c = s()
        assertTrue(c.onReading(t0 + 10 * min + 1_000, 0.0, 0.0, 5.0, "gps").isEmpty())
        assertTrue(c.onReading(t0 + 10 * min + 2_000, Double.NaN, 78.1, 5.0, "gps").isEmpty())
        assertTrue(c.onReading(t0 + 10 * min + 3_000, 9.9, 78.1, 50.1, "gps").isEmpty())
        assertTrue(c.onReading(t0 + 10 * min + 4_000, 9.9, 78.1, 50.0, "gps").single() is CheckpointScheduler.Emit.Captured)
    }

    @Test fun `end closes the schedule and a new stop starts again from seq 1`() {
        val c = s()
        c.onReading(t0 + 10 * min + 1_000, 9.9, 78.1, 10.0, "gps")
        c.end()
        assertFalse(c.active)
        assertTrue(c.onTick(t0 + 40 * min).isEmpty())
        c.begin("ep-2", t0 + 50 * min)
        assertEquals(t0 + 60 * min, c.nextDueAt())
    }

    @Test fun `state survives a process death and the same episode keeps its schedule`() {
        val c = s()
        c.onReading(t0 + 10 * min + 1_000, 9.9, 78.1, 10.0, "gps")
        val saved = c.encode()
        val r = CheckpointScheduler()
        r.decode(saved)
        r.begin("ep-1", t0 + 99 * min) // same episode: schedule unchanged
        assertTrue(r.onReading(t0 + 15 * min, 9.9, 78.1, 10.0, "gps").isEmpty()) // boundary 1 already captured: no duplicate
        assertEquals(2, r.onReading(t0 + 20 * min + 1, 9.9, 78.1, 10.0, "gps").single().seq)
        val bad = CheckpointScheduler(); bad.decode("garbage"); assertNull(bad.state)
    }

    @Test fun `a very long pause jumps to the current window instead of a burst`() {
        val c = s()
        val out = c.onTick(t0 + 48 * 60 * min)
        assertTrue(out.size <= 145)
        assertTrue(c.nextDueAt()!! <= t0 + 48 * 60 * min + 10 * min)
    }

    @Test fun `existing v3 rules are unchanged by the checkpoint`() {
        val v3 = MotionConfig.v3()
        assertEquals(120_000L, v3.stayUpdateMs) // STAY_UPDATE stays at 2 minutes
        assertEquals(30_000L, v3.stationarySampleMs) // raw stationary capture stays at 30 s
        assertEquals(25.0, v3.movementThresholdM, 0.0)
        assertEquals(600_000L, CheckpointScheduler.INTERVAL_MS)
        assertEquals(3, CheckpointScheduler.MIN_CONFIG_VERSION)
        assertEquals(50.0, MotionConfig().movementThresholdM, 0.0) // v1 untouched
    }

    @Test fun `checkpoint queue is separate from summaries, keeps order and removes only acknowledged ids`() {
        val dir = Files.createTempDirectory("cp").toFile()
        try {
            assertTrue(TrackingCheckpoints.appendIn(dir, "u1", JSONObject().put("eventId", "cp-a").put("checkpointSeq", 1).toString()))
            assertTrue(TrackingCheckpoints.appendIn(dir, "u1", JSONObject().put("eventId", "cp-b").put("checkpointSeq", 2).toString()))
            assertTrue(TrackingSummaries.takeIn(dir, "u1", 10).isEmpty())
            val taken = TrackingCheckpoints.takeIn(dir, "u1", 10).map { JSONObject(it).getString("eventId") }
            assertEquals(listOf("cp-a", "cp-b"), taken)
            TrackingCheckpoints.removeIn(dir, "u1", setOf("cp-a"))
            assertEquals(listOf("cp-b"), TrackingCheckpoints.takeIn(dir, "u1", 10).map { JSONObject(it).getString("eventId") })
            assertTrue(TrackingCheckpoints.takeIn(dir, "u2", 10).isEmpty())
        } finally { dir.deleteRecursively() }
    }
}
