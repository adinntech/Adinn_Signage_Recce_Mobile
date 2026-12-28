package com.example.signage_recce.tracking

import org.json.JSONArray
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import java.nio.file.Files

/** Stationary sample retention: removed only when older than 30 days AND covered by an acknowledged stop summary. */
class StationaryRetentionTest {
    @After fun reset() { TrackingCrypto.installForTests(null) }

    private val day = 24L * 60 * 60 * 1000

    @Test fun keepsUnackedAndRecentRemovesOnlyOldAcked() {
        TrackingCrypto.installForTests(null)
        val dir = Files.createTempDirectory("stret").toFile()
        val now = 100 * day
        for ((i, age) in listOf(40L, 35L, 31L, 10L).withIndex()) {
            assertEquals(TrackingStationarySamples.Append.SAVED, TrackingStationarySamples.appendIn(dir, "u1", "e$i", now - age * day, 9.9, 78.1, 8.0, "gps", JSONArray()))
        }
        assertEquals("no acknowledgement yet: nothing removed", 0, TrackingStationarySamples.pruneIn(dir, "u1", now))
        TrackingStationarySamples.noteAckedIn(dir, "u1", now - 36 * day)
        assertEquals("only the 40-day sample is old AND acked", 1, TrackingStationarySamples.pruneIn(dir, "u1", now))
        TrackingStationarySamples.noteAckedIn(dir, "u1", now - 50 * day) // never moves backwards
        TrackingStationarySamples.noteAckedIn(dir, "u1", now - 1 * day)
        assertEquals("35 and 31 days go; the 10-day sample stays (retention)", 2, TrackingStationarySamples.pruneIn(dir, "u1", now))
        assertEquals(1, TrackingStationarySamples.countIn(dir, "u1"))
        assertEquals("other person's file untouched", 0, TrackingStationarySamples.pruneIn(dir, "u2", now))
    }
}
