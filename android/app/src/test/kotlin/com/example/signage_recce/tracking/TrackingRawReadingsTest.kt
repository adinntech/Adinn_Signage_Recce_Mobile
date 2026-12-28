package com.example.signage_recce.tracking

import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** Config v4 raw reading store: order, sealing, running stop held back, acknowledgement, limits. Synthetic data. */
class TrackingRawReadingsTest {
    private val rot = object : LineCipher { // test cipher only: proves lines are sealed on disk and opened on read
        override fun seal(plain: String) = java.util.Base64.getEncoder().encodeToString(plain.toByteArray())
        override fun open(sealed: String) = String(java.util.Base64.getDecoder().decode(sealed))
    }
    @Before fun on() = TrackingCrypto.installForTests(rot)
    @After fun off() = TrackingCrypto.installForTests(null)
    private fun dir(): File = Files.createTempDirectory("raw").toFile()
    private fun line(id: String, ep: String?, n: Int) = JSONObject().put("eventId", id).put("lat", 9.9).apply { if (ep != null) put("episodeId", ep).put("episodeSeq", n) }.toString()
    private fun ids(l: List<String>) = l.map { JSONObject(it).getString("eventId") }

    @Test fun keepsOrderAcrossSegmentsSealedAndRemovesOnlyAnsweredOnes() {
        val d = dir()
        for (i in 1..1200) assertEquals(TrackingStationarySamples.Append.SAVED, TrackingRawReadings.appendIn(d, "u", line("e$i", "ep", i)))
        assertEquals(1200, TrackingRawReadings.countIn(d, "u"))
        assertEquals(3, d.listFiles()!!.size)
        assertTrue(d.listFiles()!!.all { f -> f.readLines().all { it.startsWith("e1|") && !it.contains("lat") } })
        val first = ids(TrackingRawReadings.takeIn(d, "u", 100, null))
        assertEquals((1..100).map { "e$it" }, first)
        TrackingRawReadings.removeIn(d, "u", first.toSet() - "e50")
        assertEquals(1101, TrackingRawReadings.countIn(d, "u"))
        assertEquals("e50", ids(TrackingRawReadings.takeIn(d, "u", 1, null)).single())
        while (true) { val b = ids(TrackingRawReadings.takeIn(d, "u", 100, null)); if (b.isEmpty()) break; TrackingRawReadings.removeIn(d, "u", b.toSet()) }
        assertEquals(0, TrackingRawReadings.countIn(d, "u"))
        assertEquals(TrackingStationarySamples.Append.SAVED, TrackingRawReadings.appendIn(d, "u", line("again", null, 0)))
    }

    @Test fun readingsOfTheRunningStopStayOnThePhone() {
        val d = dir()
        TrackingRawReadings.appendIn(d, "u", line("a1", "ep-1", 1)); TrackingRawReadings.appendIn(d, "u", line("m1", null, 0)); TrackingRawReadings.appendIn(d, "u", line("b1", "ep-2", 1))
        assertEquals(listOf("a1", "m1"), ids(TrackingRawReadings.takeIn(d, "u", 100, "ep-2")))
        assertEquals(listOf("a1", "m1", "b1"), ids(TrackingRawReadings.takeIn(d, "u", 100, null)))
        assertEquals(1, TrackingRawReadings.lastSeqIn(d, "u", "ep-2")); assertEquals(0, TrackingRawReadings.lastSeqIn(d, "u", "ep-1"))
    }

    @Test fun fullStoreRefusesTheNewReadingAndKeepsOldOnes() {
        val d = dir()
        repeat(3) { TrackingRawReadings.appendIn(d, "u", line("e$it", null, 0), maxKept = 3) }
        assertEquals(TrackingStationarySamples.Append.FULL, TrackingRawReadings.appendIn(d, "u", line("e9", null, 0), maxKept = 3))
        assertEquals(listOf("e0", "e1", "e2"), ids(TrackingRawReadings.takeIn(d, "u", 10, null)))
    }

    @Test fun damagedLineAndRefusedBatchAreKeptAside() {
        val d = dir()
        TrackingRawReadings.appendIn(d, "u", line("ok", null, 0))
        d.listFiles()!!.single().appendText("e1|bad|%%%\n")
        TrackingRawReadings.appendIn(d, "u", line("ok2", null, 0))
        assertEquals(listOf("ok", "ok2"), ids(TrackingRawReadings.takeIn(d, "u", 10, null)))
        TrackingRawReadings.holdIn(d, "u", setOf("ok"))
        assertEquals(listOf("ok2"), ids(TrackingRawReadings.takeIn(d, "u", 10, null)))
        assertEquals(2, File(d, "raw_u.held.jsonl").readLines().size)
    }

    @Test fun peopleAreKeptApart() {
        val d = dir()
        TrackingRawReadings.appendIn(d, "u", line("x", null, 0)); TrackingRawReadings.appendIn(d, "u_2", line("y", null, 0))
        assertEquals(listOf("x"), ids(TrackingRawReadings.takeIn(d, "u", 10, null)))
    }

    @Test fun onlyNamedReadingsCountAsAnswered() {
        val t = """{"data":{"stationaryObservations":{"accepted":["a"],"duplicate":["b"],"rejected":[{"eventId":"c","reason":"TOO_OLD"}]}}}"""
        assertEquals(setOf("a", "b", "c"), TrackingUploader.answeredIds(t))
        assertTrue(TrackingUploader.answeredIds("""{"data":{}}""").isEmpty())
        assertFalse("x" in TrackingUploader.answeredIds("not json"))
    }
}
