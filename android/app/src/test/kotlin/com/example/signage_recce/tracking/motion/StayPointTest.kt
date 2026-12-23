package com.example.signage_recce.tracking.motion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Leaving a long stop: the last REAL reading at the stop is handed out with the departure point, so the route has the place the person
 * left from. First fix while stationary, no duplicates while still, thresholds unchanged. Synthetic coordinates, deterministic clock.
 */
class StayPointTest {
    private var n = 0
    private fun p(tSec: Long, north: Double = 0.0, acc: Double = 10.0) = Observation(
        eventId = "s${++n}", elapsedMs = tSec * 1000, wallMs = 1_700_000_000_000 + tSec * 1000,
        lat = 13.0 + north / 111_320.0, lng = 80.0, accuracy = acc, provider = "gps",
    )

    /** Still at the office, one reading a minute until [untilSec]; returns every outcome. */
    private fun still(m: MotionStateMachine, untilSec: Long) = (0L..untilSec step 60L).map { m.onObservation(p(it, north = (it % 120) / 30.0)) }

    @Test fun startWhileStationaryRecordsTheFirstValidReadingWithoutAnyMovement() {
        val m = MotionStateMachine()
        assertEquals(Verdict.REJECTED_POOR_ACCURACY, m.onObservation(p(0, acc = 120.0)).verdict)
        assertTrue(m.onObservation(p(30)).record)
        assertEquals(1, m.recordedCount)
    }

    @Test fun aLongStayRecordsNothingWhileStillThenOneStayPointWithTheDeparture() {
        val m = MotionStateMachine()
        val out = still(m, 1980) // 33 min, as in the reported session
        assertEquals("only the first reading while still", 1, out.count { it.record })
        assertTrue(out.all { it.stayPoint == null })
        val lastStill = "s$n"
        val suspect = m.onObservation(p(2010, north = 200.0))
        assertNull(suspect.stayPoint)
        val go = m.onObservation(p(2040, north = 400.0))
        assertTrue(go.record)
        val stay = go.stayPoint
        assertNotNull(stay)
        assertEquals("the real last reading at the stop, untouched", lastStill, stay!!.eventId)
        assertEquals(1980_000L, stay.elapsedMs)
        assertEquals("the 50 m reference is the departure point", go.distFromRecordedM!!, 400.0, 6.0)
        assertEquals(2, m.recordedCount)
        assertNull("not repeated while moving", m.onObservation(p(2070, north = 600.0)).stayPoint)
    }

    @Test fun aShortStopAddsNoStayPoint() {
        val m = MotionStateMachine()
        still(m, 180)
        m.onObservation(p(210, north = 200.0))
        val go = m.onObservation(p(240, north = 400.0))
        assertTrue(go.record)
        assertNull(go.stayPoint)
    }

    @Test fun aStrayReadingDuringAStayAddsNothing() {
        val m = MotionStateMachine()
        still(m, 1200)
        m.onObservation(p(1230, north = 200.0))
        val back = m.onObservation(p(1260, north = 3.0))
        assertEquals(Verdict.SUSPECT_DISCARDED, back.verdict)
        assertNull(back.stayPoint)
        assertEquals(1, m.recordedCount)
    }

    @Test fun theNextLongStayGetsItsOwnStayPoint() {
        val m = MotionStateMachine()
        still(m, 600)
        m.onObservation(p(630, north = 200.0))
        assertNotNull(m.onObservation(p(660, north = 400.0)).stayPoint)
        for (t in 690L..1500L step 60L) m.onObservation(p(t, north = 600.0))
        val last = "s$n"
        m.onObservation(p(1530, north = 800.0))
        assertEquals(last, m.onObservation(p(1560, north = 1000.0)).stayPoint?.eventId)
    }
}
