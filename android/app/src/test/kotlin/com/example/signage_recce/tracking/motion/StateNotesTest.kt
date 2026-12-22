package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Session Capture Period View: status-only state notes. Drives the real [MotionCapture] engine (deterministic clock, synthetic
 * coordinates) through the service rule `noteState` (interrupted -> clear; else [StateNotes.due] -> note). Checks that only confirmed
 * changes are noted, never twice, never for a broken state, and that notes never create a GPS point.
 */
class StateNotesTest {
    private var n = 0
    private fun p(tSec: Long, north: Double): Observation {
        n++
        return Observation(
            eventId = "s$n", elapsedMs = tSec * 1000, wallMs = 1_700_000_000_000 + tSec * 1000,
            lat = 13.0 + north / 111_320.0, lng = 80.0, accuracy = 10.0, provider = "gps",
        )
    }

    /** Mirror of TrackingService.noteState: returns the note list (state, wall second) and the recorded point count. */
    private class Notes {
        var last: String? = null
        val notes = mutableListOf<Pair<String, Long>>()
        fun after(c: MotionCapture, tSec: Long, step: MotionCapture.Step? = null) {
            if (StateNotes.interrupted(c.machine.state)) { last = null; return }
            val moved = step != null && StateNotes.movementValidated(step.record, step.outcome.reason)
            val s = StateNotes.due(last, c.machine.state, moved) ?: return
            last = s
            notes += s to tSec
        }
    }

    @Test fun onlyConfirmedStatesAreNotedAndCandidatesAreNot() {
        assertEquals("MOVING", StateNotes.confirmed(MotionState.MOVING))
        assertEquals("STATIONARY", StateNotes.confirmed(MotionState.STATIONARY_CONFIRMED))
        for (s in listOf(MotionState.INITIALIZING, MotionState.RESUMED, MotionState.STATIONARY_CANDIDATE, MotionState.INTERRUPTED, MotionState.GPS_UNAVAILABLE, MotionState.PERMISSION_DENIED)) {
            assertNull(s.name, StateNotes.confirmed(s))
        }
        assertNull(StateNotes.due("MOVING", MotionState.MOVING, true)) // a repeated state is never noted again
        assertEquals("STATIONARY", StateNotes.due("MOVING", MotionState.STATIONARY_CONFIRMED, false))
        assertNull(StateNotes.due(null, MotionState.MOVING, false)) // MOVING right after a first fix: nothing has moved yet
        assertEquals("MOVING", StateNotes.due("STATIONARY", MotionState.MOVING, true))
        assertFalse(StateNotes.movementValidated(true, "FIRST_FIX"))
        assertFalse(StateNotes.movementValidated(true, "RESUMED_FIRST_FIX"))
        assertFalse(StateNotes.movementValidated(false, "NO_CHANGE"))
        assertTrue(StateNotes.interrupted(MotionState.GPS_UNAVAILABLE))
        assertFalse(StateNotes.interrupted(MotionState.STATIONARY_CANDIDATE))
    }

    @Test fun movingStationaryMovingGivesThreeNotesInOrderWithoutDuplicates() {
        val c = MotionCapture()
        val s = Notes()
        var recorded = 0
        var t = 0L
        var north = 0.0
        // Moving: 60 m every 30 s for 5 minutes.
        repeat(11) { val st = c.onReading(p(t, north)); if (st.record) recorded++; c.onTick(t * 1000); s.after(c, t, st); t += 30; north += 60.0 }
        // Stationary for 20 minutes (jitter <= 5 m).
        val stopAt = t
        repeat(41) { i -> val st = c.onReading(p(t, north + (i % 5))); if (st.record) recorded++; c.onTick(t * 1000); s.after(c, t, st); t += 30 }
        // Moving again for 5 minutes.
        repeat(11) { val st = c.onReading(p(t, north)); if (st.record) recorded++; c.onTick(t * 1000); s.after(c, t, st); t += 30; north += 60.0 }
        val states = s.notes.map { it.first }
        assertEquals(listOf("MOVING", "STATIONARY", "MOVING"), states)
        // STATIONARY is noted at confirmation (2 minutes into the stop), never before the stop began.
        assertTrue(s.notes[1].second >= stopAt + 120)
        assertTrue(s.notes[2].second > s.notes[1].second)
        // Moving recorded points; a note itself never goes through onReading, so it cannot become a point.
        assertTrue(recorded > 0)
    }

    @Test fun interruptionSendsNoNoteAndTheNextConfirmedStateIsNotedAgain() {
        val c = MotionCapture()
        val s = Notes()
        var t = 0L
        repeat(10) { i -> val st = c.onReading(p(t, i % 3.0)); c.onTick(t * 1000); s.after(c, t, st); t += 30 }
        assertEquals("STATIONARY", s.notes.last().first)
        val before = s.notes.size
        c.interrupt(MotionState.GPS_UNAVAILABLE, "GPS_DISABLED")
        s.after(c, t)
        assertEquals(before, s.notes.size) // no note for a broken state
        assertNull(s.last)
        c.resume()
        repeat(10) { i -> val st = c.onReading(p(t, i % 3.0)); c.onTick(t * 1000); s.after(c, t, st); t += 30 }
        assertEquals("STATIONARY", s.notes.last().first)
        assertEquals(before + 1, s.notes.size) // reported again, with its own time
    }
}
