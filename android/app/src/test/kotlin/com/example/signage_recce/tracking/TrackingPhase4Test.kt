package com.example.signage_recce.tracking

import com.example.signage_recce.tracking.motion.EvaluationWindow
import com.example.signage_recce.tracking.motion.MotionConfig
import com.example.signage_recce.tracking.motion.MotionState
import com.example.signage_recce.tracking.motion.MotionStateMachine
import com.example.signage_recce.tracking.motion.Observation
import com.example.signage_recce.tracking.motion.StationarySummaryBuilder
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.Base64
import kotlin.math.cos

/**
 * Phases 4 and 6 on the phone: stream sequence numbers, encryption at rest (a test cipher stands in for the Android Keystore, which
 * does not exist on the JVM), stop summaries, the v3 movement window and v3 heartbeats. Real Keystore, GPS and Android scheduling are
 * NOT covered here (device testing).
 */
class TrackingPhase4Test {
    private fun tmpDir(): File = Files.createTempDirectory("trk4").toFile()

    /** Reversible test cipher (NOT encryption): proves the sealed form, the plain read path and the never-decrypt removal path. */
    private class TestCipher(private val tag: String = "k1") : LineCipher {
        override fun seal(plain: String): String = Base64.getEncoder().encodeToString((tag + plain).toByteArray())
        override fun open(sealed: String): String {
            val s = String(Base64.getDecoder().decode(sealed))
            require(s.startsWith(tag)) { "other key" }
            return s.substring(tag.length)
        }
    }

    @After fun noCipher() = TrackingCrypto.installForTests(null)

    private fun fix(id: String) = JSONObject().put("eventId", id).put("capturedAt", "2026-12-28T10:00:00Z").put("lat", 9.99).put("lng", 78.03).put("accuracy", 8.0).put("sessionIds", JSONArray().put("s1")).toString()

    @Test fun sequenceIsMonotonicPerPersonAndKeptInItsOwnStream() {
        TrackingCrypto.installForTests(null)
        val d = tmpDir()
        repeat(3) { TrackingInbox.appendIn(d, "u1", fix("a$it")) }
        TrackingInbox.appendIn(d, "u2", fix("b0"))
        val u1 = TrackingInbox.takeIn(d, "u1", 10).map { JSONObject(it) }
        assertEquals(listOf(1L, 2L, 3L), u1.map { it.getLong("seq") })
        assertEquals(1, u1.map { it.getString("streamId") }.toSet().size)
        val u2 = JSONObject(TrackingInbox.takeIn(d, "u2", 1).single())
        assertEquals(1L, u2.getLong("seq"))
        assertFalse(u2.getString("streamId") == u1[0].getString("streamId"))
        assertEquals(3L, TrackingSequence.current(d, "u1").second)
        // the counter is on disk too (a restart continues after it)
        assertEquals(3L, JSONObject(File(d, "seq_u1.json").readText()).getLong("last"))
    }

    @Test fun aLineThatAlreadyHasANumberKeepsIt() {
        val d = tmpDir()
        val stamped = TrackingSequence.stamp(d, "u3", JSONObject(fix("x")).put("seq", 41).put("streamId", "st-old1").toString())
        assertEquals(41L, JSONObject(stamped).getLong("seq"))
        assertEquals("not json", TrackingSequence.stamp(d, "u3", "not json"))
    }

    @Test fun linesAreSealedAtRestReadPlainAndRemovedWithoutDecrypting() {
        TrackingCrypto.installForTests(TestCipher())
        val d = tmpDir()
        TrackingInbox.appendIn(d, "u1", fix("e-1"))
        TrackingInbox.appendIn(d, "u1", fix("e-2"))
        val raw = File(d, "inbox_u1.jsonl").readLines().filter { it.isNotBlank() }
        assertTrue(raw.all { it.startsWith("e1|e-") })
        assertFalse(raw.any { it.contains("78.03") }) // no coordinate in clear text
        val plain = TrackingInbox.takeIn(d, "u1", 10)
        assertEquals(listOf("e-1", "e-2"), plain.map { JSONObject(it).getString("eventId") })
        assertEquals(78.03, JSONObject(plain[0]).getDouble("lng"), 0.0)
        // removal reads only the clear event id: works even when the key is gone
        TrackingCrypto.installForTests(null)
        TrackingInbox.removeIn(d, "u1", setOf("e-1"))
        assertEquals(1, TrackingInbox.countIn(d, "u1"))
    }

    @Test fun plainLinesOfOlderBuildsStayReadableAndAreNeverRewritten() {
        val d = tmpDir()
        val legacy = fix("old-1")
        File(d, "inbox_u5.jsonl").writeText(legacy + "\n")
        TrackingCrypto.installForTests(TestCipher())
        TrackingInbox.appendIn(d, "u5", fix("new-1"))
        val lines = File(d, "inbox_u5.jsonl").readLines().filter { it.isNotBlank() }
        assertEquals(legacy, lines[0])
        assertTrue(lines[1].startsWith("e1|new-1|"))
        assertEquals(listOf("old-1", "new-1"), TrackingInbox.takeIn(d, "u5", 10).map { JSONObject(it).getString("eventId") })
    }

    @Test fun aLineThatCannotBeOpenedIsMovedToHeldNeverHandedOverOrLost() {
        val d = tmpDir()
        TrackingCrypto.installForTests(TestCipher("k-old"))
        TrackingInbox.appendIn(d, "u6", fix("lost-key"))
        TrackingCrypto.installForTests(TestCipher("k-new"))
        TrackingInbox.appendIn(d, "u6", fix("fine"))
        val handed = TrackingInbox.drainIn(d, "u6")
        assertEquals(listOf("fine"), handed.map { JSONObject(it).getString("eventId") })
        val held = File(d, "inbox_u6.held.jsonl").readText()
        assertTrue(held.contains("e1|lost-key|"))
        assertTrue(held.contains("UNREADABLE"))
    }

    @Test fun heldRecordsStayEncrypted() {
        TrackingCrypto.installForTests(TestCipher())
        val d = tmpDir()
        TrackingInbox.appendIn(d, "u7", fix("r-1"))
        TrackingInbox.holdIn(d, "u7", TrackingInbox.takeIn(d, "u7", 10), "REFUSED_422")
        val held = File(d, "inbox_u7.held.jsonl").readLines().filter { it.isNotBlank() }
        assertTrue(held.single().startsWith("e1|r-1|"))
        assertEquals("REFUSED_422", JSONObject(TrackingCrypto.open(held.single())!!).getString("heldReason"))
        assertEquals(0, TrackingInbox.countIn(d, "u7"))
    }

    @Test fun summariesAreNumberedSealedAndRemovedOnlyByTheirId() {
        TrackingCrypto.installForTests(TestCipher())
        val d = tmpDir()
        assertTrue(TrackingSummaries.appendIn(d, "u8", JSONObject().put("eventId", "dev-sm-1").put("observations", 5).toString()))
        TrackingInbox.appendIn(d, "u8", fix("p-1"))
        val s = JSONObject(TrackingSummaries.takeIn(d, "u8", 5).single())
        assertEquals(1L, s.getLong("seq")) // summaries and points share the person's stream
        assertEquals(2L, JSONObject(TrackingInbox.takeIn(d, "u8", 1).single()).getLong("seq"))
        TrackingSummaries.removeIn(d, "u8", setOf("other"))
        assertEquals(1, TrackingSummaries.takeIn(d, "u8", 5).size)
        TrackingSummaries.removeIn(d, "u8", setOf("dev-sm-1"))
        assertTrue(TrackingSummaries.takeIn(d, "u8", 5).isEmpty())
    }

    @Test fun capabilitiesAreReadOnlyFromKnownTrueFlags() {
        val caps = TrackingCapabilities.parse(JSONObject().put("heartbeatGps", true).put("streamSeq", true).put("recovery", false).put("somethingNew", true))
        assertEquals(setOf("heartbeatGps", "streamSeq"), caps)
        assertTrue(TrackingCapabilities.parse(JSONObject()).isEmpty())
    }

    /* ------------------------------------------------ summaries ------------------------------------------------ */

    private val baseLat = 9.9948625
    private val baseLng = 78.0393906
    private fun obs(t: Long, north: Double = 0.0, acc: Double = 8.0) = Observation("o$t", t * 1000, 1_700_000_000_000 + t * 1000, baseLat + north / 111_320.0, baseLng, acc, "gps")

    @Test fun summaryAnchorIsTheMostAccurateRealReading() {
        val b = StationarySummaryBuilder(1_700_000_000_000, JSONArray().put("s1"))
        b.add(obs(0, 0.0, 12.0), true)
        b.add(obs(30, 6.0, 5.0), true)
        b.add(obs(60, 2.0, 20.0), true)
        b.add(obs(90, 400.0, 900.0), false) // poor reading: counted, never the anchor
        val j = b.build("dev-sm-x", 1_700_000_090_000, "DEPARTED", 3)!!
        assertEquals(4, j.getInt("observations"))
        assertEquals(3, j.getInt("usableObservations"))
        assertEquals(5.0, j.getJSONObject("anchor").getDouble("accuracy"), 0.0)
        assertEquals(baseLat + 6.0 / 111_320.0, j.getJSONObject("anchor").getDouble("lat"), 1e-9)
        assertEquals(12.0, j.getDouble("accuracyP50M"), 0.0)
        assertEquals(6.0, j.getDouble("maxSpreadM"), 0.2)
        assertEquals("DEPARTED", j.getString("endReason"))
        assertTrue(j.getString("endReason") in StationarySummaryBuilder.END_REASONS)
    }

    @Test fun noUsableReadingMeansNoSummary() {
        val b = StationarySummaryBuilder(0, JSONArray().put("s1"))
        b.add(obs(0, 0.0, 900.0), false)
        assertNull(b.build("x", 10, "SESSION_ENDED", 3))
    }

    /* ------------------------------------------------ config v3 ------------------------------------------------ */

    @Test fun v3ProfileMatchesTheApprovedValuesAndOlderVersionsAreUnchanged() {
        val c = MotionConfig.forVersion(3)
        assertEquals(10_000L, c.movingIntervalMs)
        assertEquals(30_000L, c.evaluationIntervalMs)
        assertEquals(25.0, c.movementThresholdM, 0.0)
        assertEquals(10.0, c.departureMarginM, 0.0)
        assertEquals(25.0, c.stationaryRadiusM, 0.0)
        assertEquals(30_000L, c.stationarySampleMs)
        assertEquals(120_000L, c.stayUpdateMs)
        assertEquals(300_000L, c.heartbeatIntervalMs)
        assertTrue(c.heartbeatAllStates)
        assertEquals(MotionConfig.v2(), MotionConfig.forVersion(2))
        assertEquals(MotionConfig(), MotionConfig.forVersion(1))
        assertNull(MotionConfig.forVersion(2).evaluationIntervalMs)
        assertFalse(MotionConfig.forVersion(2).heartbeatAllStates)
        assertEquals(MotionConfig.v3(), MotionConfig.forVersion(7)) // a newer server version falls back to the newest known profile
    }

    @Test fun windowJudgesTheMostAccurateReadingOncePer30Seconds() {
        val w = EvaluationWindow<Observation>(30_000L, { it.accuracy }, { it.elapsedMs })
        assertNull(w.offer(obs(0, acc = 15.0)))
        assertNull(w.offer(obs(10, acc = 6.0)))
        assertNull(w.offer(obs(20, acc = 9.0)))
        val best = w.offer(obs(30, acc = 12.0))
        assertNotNull(best)
        assertEquals("o10", best!!.eventId)
        assertNull(w.offer(obs(40, acc = 3.0))) // a new window starts
    }

    private fun far(t: Long, metres: Double) = Observation("m$t", t * 1000, 1_700_000_000_000 + t * 1000, baseLat + metres / 111_320.0, baseLng + 0.0 / (111_320.0 * cos(Math.toRadians(baseLat))), 6.0, "gps")

    @Test fun v3HeartbeatRunsWhileMovingButV2OnlyWhileStationary() {
        val v3 = MotionStateMachine(MotionConfig.v3())
        val v2 = MotionStateMachine(MotionConfig.v2())
        for (t in 0L..330L step 30L) {
            v3.onObservation(far(t, t * 3.0))
            v2.onObservation(far(t, t * 3.0))
        }
        assertEquals(MotionState.MOVING, v3.state)
        assertTrue(v3.heartbeatDue(330_000))
        assertFalse(v2.heartbeatDue(330_000))
        assertTrue(v3.markHeartbeat(330_000))
        assertFalse(v3.heartbeatDue(331_000))
    }

    @Test fun v3HeartbeatIsNeverSentForABrokenState() {
        val m = MotionStateMachine(MotionConfig.v3())
        m.onObservation(far(0, 0.0))
        m.interrupt(MotionState.GPS_UNAVAILABLE, "GPS_DISABLED")
        assertFalse(m.heartbeatDue(600_000))
    }
}
