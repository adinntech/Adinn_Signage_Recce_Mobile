package com.example.signage_recce.tracking

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The one final reading before the automatic End: when it is due, never twice, never from an old reading, never for a foreign session. */
class AutoEndFinalTest {
    private val cutoff = 1_000_000_000L
    private val lead = 90_000L

    @Test fun notDueBeforeTheLeadWindow() = assertFalse(OnDemandCapture.finalDue(cutoff, lead, cutoff - lead - 1, emptyList()))
    @Test fun dueInsideTheLeadWindow() {
        assertTrue(OnDemandCapture.finalDue(cutoff, lead, cutoff - lead, emptyList()))
        assertTrue(OnDemandCapture.finalDue(cutoff, lead, cutoff - 31_000, emptyList()))
    }
    @Test fun notDueWhenTheReadingWindowCouldNotEndBeforeTheCutoff() {
        assertFalse(OnDemandCapture.finalDue(cutoff, lead, cutoff - 29_000, emptyList()))
        assertFalse(OnDemandCapture.finalDue(cutoff, lead, cutoff + 1, emptyList()))
    }
    @Test fun neverTakenTwiceForTheSameCutoff() {
        val handled = listOf("${OnDemandCapture.FINAL_PREFIX}$cutoff")
        assertFalse(OnDemandCapture.finalDue(cutoff, lead, cutoff - 60_000, handled))
        assertTrue(OnDemandCapture.finalDue(cutoff + 86_400_000L, lead, cutoff + 86_400_000L - 60_000, handled)) // the next day is a new cutoff
    }
    @Test fun invalidServerValuesAreIgnored() {
        assertFalse(OnDemandCapture.finalDue(0L, lead, 5L, emptyList()))
        assertFalse(OnDemandCapture.finalDue(cutoff, 0L, cutoff - 60_000, emptyList()))
    }
    // Phase 2: offline near the cutoff, the last cutoff the server sent is reused (same daily time), never invented.
    @Test fun noCachedCutoffMeansNoOfflineFinalReading() = assertEquals(0L, OnDemandCapture.nextCachedCutoff(0L, cutoff))
    @Test fun aFutureCachedCutoffIsUsedAsIs() = assertEquals(cutoff, OnDemandCapture.nextCachedCutoff(cutoff, cutoff - 60_000))
    @Test fun aPastCachedCutoffRollsToTheSameTimeOnALaterDay() {
        val day = 86_400_000L
        assertEquals(cutoff + day, OnDemandCapture.nextCachedCutoff(cutoff, cutoff))
        assertEquals(cutoff + day, OnDemandCapture.nextCachedCutoff(cutoff, cutoff + 1))
        assertEquals(cutoff + 3 * day, OnDemandCapture.nextCachedCutoff(cutoff, cutoff + 2 * day + 5))
    }
    @Test fun offlineFinalIsDueOnlyInsideTheSameWindowAndOnlyOnce() {
        val day = 86_400_000L
        val now = cutoff + 2 * day - 60_000 // two days offline, 60 s before that day's cutoff
        val c = OnDemandCapture.nextCachedCutoff(cutoff, now)
        assertTrue(OnDemandCapture.finalDue(c, lead, now, emptyList()))
        assertFalse(OnDemandCapture.finalDue(c, lead, now, listOf("${OnDemandCapture.FINAL_PREFIX}$c")))
        assertFalse(OnDemandCapture.finalDue(OnDemandCapture.nextCachedCutoff(cutoff, cutoff + day - lead - 1_000), lead, cutoff + day - lead - 1_000, emptyList()))
    }
    @Test fun aReadingTakenBeforeTheWindowOpenedIsNotFresh() {
        assertFalse(OnDemandCapture.isFresh(readingElapsedNanos = 99L, windowStartNanos = 100L)) // an old cached point is never labelled fresh
        assertTrue(OnDemandCapture.isFresh(readingElapsedNanos = 100L, windowStartNanos = 100L))
    }
}
