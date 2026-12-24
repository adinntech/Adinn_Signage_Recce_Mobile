package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** F1 save policy under a full / stopping disk lane, failed writes and a stop with saves still queued. */
class StopSaverTest {
    private fun o(id: String, e: Long) = Observation(id, e, e, 9.99, 78.03, 8.0, "gps")
    private val snap = MotionStateMachine.StopSnapshot(o("a", 1000), o("r", 500), 900)
    private val snap2 = MotionStateMachine.StopSnapshot(o("a2", 9000), o("r", 500), 8000)

    private class Lane(var accept: Boolean = true) {
        val q = ArrayDeque<() -> Unit>()
        fun submit(j: () -> Unit): Boolean { if (!accept) return false; q.addLast(j); return true }
        fun run() { while (q.isNotEmpty()) q.removeFirst()() }
    }

    private class Disk(var ok: Boolean = true) { var value: String? = null; var writes = 0
        fun store(raw: String?): Boolean { writes++; if (!ok) return false; value = raw; return true } }

    private fun saver(l: Lane, d: Disk) = StopSaver({ l.submit(it) }, { d.store(it) }, refreshMs = 300_000)

    @Test fun savedOnceThenOnlyOnRefresh() {
        val l = Lane(); val d = Disk(); val s = saver(l, d)
        s.onReading(snap, 1_000) { "S1" }; l.run()
        s.onReading(snap, 21_000) { "S1b" }; l.run()
        assertEquals("S1", d.value); assertEquals(1, d.writes)
        s.onReading(snap, 302_000) { "S1c" }; l.run()
        assertEquals("S1c", d.value)
    }

    @Test fun refusedByAFullLaneIsRetriedOnTheNextReading() {
        val l = Lane(accept = false); val d = Disk(); val s = saver(l, d)
        s.onReading(snap, 1_000) { "S1" }
        assertEquals(1, s.refused); assertNull(d.value)
        l.accept = true
        s.onReading(snap, 21_000) { "S1" }; l.run() // 20 s later, not 5 min
        assertEquals("S1", d.value)
    }

    @Test fun failedWriteIsRetriedOnTheNextReading() {
        val l = Lane(); val d = Disk(ok = false); val s = saver(l, d)
        s.onReading(snap, 1_000) { "S1" }; l.run()
        assertEquals(1, s.writeFailures.get())
        d.ok = true
        s.onReading(snap, 21_000) { "S1" }; l.run()
        assertEquals("S1", d.value)
    }

    @Test fun stopVoidsSavesStillQueued() {
        val l = Lane(); val d = Disk(); val s = saver(l, d)
        s.onReading(snap, 1_000) { "S1" }
        s.stop() // tracking stops before the lane ran the save
        l.run()
        assertNull(d.value); assertEquals(0, d.writes)
    }

    @Test fun leavingTheStopClearsAndAChangedStopIsSavedAtOnce() {
        val l = Lane(); val d = Disk(); val s = saver(l, d)
        s.onReading(snap, 1_000) { "S1" }; l.run()
        s.onReading(snap2, 9_000) { "S2" }; l.run()
        assertEquals("S2", d.value)
        s.onReading(null, 10_000) { "x" }; l.run()
        assertNull(d.value)
        s.onReading(null, 11_000) { "x" }; l.run()
        assertEquals(3, d.writes) // no repeated clears
    }

    @Test fun refusedClearIsRetried() {
        val l = Lane(); val d = Disk(); val s = saver(l, d)
        s.onReading(snap, 1_000) { "S1" }; l.run()
        l.accept = false
        s.onReading(null, 2_000) { "x" }
        l.accept = true
        s.onReading(null, 3_000) { "x" }; l.run()
        assertNull(d.value)
    }

    @Test fun adoptedStoredStopIsKeptUntilDecidedThenResavedOrCleared() {
        val l = Lane(); val d = Disk().apply { value = "OLD" }; val s = saver(l, d)
        s.adoptStored()
        s.onReading(snap, 1_000) { "S1" }; l.run()
        assertEquals("S1", d.value) // continued stop re-saved immediately
        val s2 = saver(l, d); s2.adoptStored()
        s2.onReading(null, 2_000) { "x" }; l.run()
        assertNull(d.value) // first reading elsewhere: stored stop cleared
    }
}
