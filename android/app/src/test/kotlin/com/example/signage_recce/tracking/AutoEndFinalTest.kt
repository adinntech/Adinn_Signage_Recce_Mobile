package com.example.signage_recce.tracking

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
    @Test fun aReadingTakenBeforeTheWindowOpenedIsNotFresh() {
        assertFalse(OnDemandCapture.isFresh(readingElapsedNanos = 99L, windowStartNanos = 100L)) // an old cached point is never labelled fresh
        assertTrue(OnDemandCapture.isFresh(readingElapsedNanos = 100L, windowStartNanos = 100L))
    }
}
