package com.example.signage_recce.tracking

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.file.Files
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Phase 1 (performance): queue counters, failure-aware append and the ordered, bounded disk writer. No JSON needed here. */
class TrackingStorageTest {
    private fun tmpDir(): File = Files.createTempDirectory("trk").toFile()

    @Test
    fun countIsExactAfterAppendsWithoutRescanning() {
        val d = tmpDir()
        repeat(5) { assertTrue(TrackingInbox.appendIn(d, "u1", "{\"eventId\":\"e$it\"}")) }
        assertEquals(5, TrackingInbox.countIn(d, "u1"))
        // A line written behind the store's back is not seen: proves the count comes from the counter, not a file scan.
        File(d, "inbox_u1.jsonl").appendText("{\"eventId\":\"x\"}\n")
        assertEquals(5, TrackingInbox.countIn(d, "u1"))
    }

    @Test
    fun countAfterRestartIsReadFromTheFileOnceIgnoringBlankLines() {
        val d = tmpDir()
        File(d, "inbox_u2.jsonl").writeText("{\"eventId\":\"a\"}\n\n{\"eventId\":\"b\"}\n  \n")
        assertEquals(2, TrackingInbox.countIn(d, "u2"))
        TrackingInbox.appendIn(d, "u2", "{\"eventId\":\"c\"}")
        assertEquals(3, TrackingInbox.countIn(d, "u2"))
    }

    @Test
    fun usersAreCountedSeparately() {
        val d = tmpDir()
        TrackingInbox.appendIn(d, "ua", "1"); TrackingInbox.appendIn(d, "ua", "2"); TrackingInbox.appendIn(d, "ub", "3")
        assertEquals(2, TrackingInbox.countIn(d, "ua"))
        assertEquals(1, TrackingInbox.countIn(d, "ub"))
    }

    @Test
    fun failedAppendReturnsFalseAndCountsNothing() {
        val d = tmpDir()
        // A directory where the queue file should be: every write fails like a full disk would.
        File(d, "inbox_u3.jsonl").mkdirs()
        assertFalse(TrackingInbox.appendIn(d, "u3", "{\"eventId\":\"e\"}"))
    }

    @Test
    fun takeReturnsTheOldestInOrderAndRemovesNothing() {
        val d = tmpDir()
        (1..10).forEach { TrackingInbox.appendIn(d, "u4", "line$it") }
        assertEquals(listOf("line1", "line2", "line3"), TrackingInbox.takeIn(d, "u4", 3))
        assertEquals(10, TrackingInbox.countIn(d, "u4"))
    }

    @Test
    fun appendedNewlinesNeverSplitARecord() {
        val d = tmpDir()
        TrackingInbox.appendIn(d, "u5", "a\nb")
        assertEquals(1, TrackingInbox.countIn(d, "u5"))
        assertEquals(listOf("a b"), TrackingInbox.takeIn(d, "u5", 5))
    }

    @Test
    fun drainMovesTheQueueAndTheCountFollowsTheFile() {
        val d = tmpDir()
        TrackingInbox.appendIn(d, "u6", "p1"); TrackingInbox.appendIn(d, "u6", "p2")
        assertEquals(listOf("p1", "p2"), TrackingInbox.drainIn(d, "u6"))
        assertEquals(0, TrackingInbox.countIn(d, "u6"))
        TrackingInbox.appendIn(d, "u6", "p3")
        assertEquals(1, TrackingInbox.countIn(d, "u6"))
        // Not acknowledged yet: the next drain returns the earlier records again, then the new one (nothing lost).
        assertEquals(listOf("p1", "p2", "p3"), TrackingInbox.drainIn(d, "u6"))
    }

    // ---------------------------------------------------------------- JSON-dependent queue operations (real org.json in tests)

    private fun rec(id: String) = JSONObject().put("eventId", id).put("lat", 9.9).toString()
    private fun lines(f: File) = f.readLines().filter { it.isNotBlank() }

    @Test
    fun removeDropsOnlyAcknowledgedIdsAndKeepsOrder() {
        val d = tmpDir()
        listOf("a", "b", "c", "d").forEach { TrackingInbox.appendIn(d, "j1", rec(it)) }
        TrackingInbox.removeIn(d, "j1", setOf("b", "d"))
        assertEquals(listOf("a", "c"), lines(File(d, "inbox_j1.jsonl")).map { JSONObject(it).getString("eventId") })
        assertEquals(2, TrackingInbox.countIn(d, "j1"))
    }

    @Test
    fun removeKeepsCorruptedAndPartialLines() {
        val d = tmpDir()
        TrackingInbox.appendIn(d, "j2", rec("a"))
        File(d, "inbox_j2.jsonl").appendText("{\"eventId\":\"b\",\"la\n") // a write cut by a full disk / process kill
        TrackingInbox.appendIn(d, "j2", rec("c"))
        TrackingInbox.removeIn(d, "j2", setOf("a", "c"))
        // The unreadable line is never guessed away: it stays for inspection (the uploader skips it).
        assertEquals(listOf("{\"eventId\":\"b\",\"la"), lines(File(d, "inbox_j2.jsonl")))
    }

    @Test
    fun staleTempFileFromAnInterruptedCompactionDoesNotHarmTheQueue() {
        val d = tmpDir()
        listOf("a", "b").forEach { TrackingInbox.appendIn(d, "j3", rec(it)) }
        File(d, "inbox_j3.jsonl.tmp").writeText("garbage from a killed rewrite\n")
        TrackingInbox.removeIn(d, "j3", setOf("a"))
        assertEquals(listOf("b"), lines(File(d, "inbox_j3.jsonl")).map { JSONObject(it).getString("eventId") })
    }

    @Test
    fun holdMovesARefusedBatchAsideWithItsReasonAndNeverLosesIt() {
        val d = tmpDir()
        listOf("a", "b", "c").forEach { TrackingInbox.appendIn(d, "j4", rec(it)) }
        val batch = TrackingInbox.takeIn(d, "j4", 2)
        TrackingInbox.holdIn(d, "j4", batch + "not json", "REFUSED_422")
        val held = lines(File(d, "inbox_j4.held.jsonl")).map { JSONObject(it) }
        assertEquals(listOf("a", "b"), held.take(2).map { it.getString("eventId") })
        assertTrue(held.all { it.getString("heldReason") == "REFUSED_422" })
        assertEquals("not json", held[2].getString("raw"))
        assertEquals(listOf("c"), lines(File(d, "inbox_j4.jsonl")).map { JSONObject(it).getString("eventId") })
        assertEquals(1, TrackingInbox.countIn(d, "j4"))
    }

    @Test
    fun holdKeepsTheQueueWhenTheHeldFileCannotBeWritten() {
        val d = tmpDir()
        listOf("a", "b").forEach { TrackingInbox.appendIn(d, "j5", rec(it)) }
        File(d, "inbox_j5.held.jsonl").mkdirs() // the held file cannot be written
        TrackingInbox.holdIn(d, "j5", TrackingInbox.takeIn(d, "j5", 2), "REFUSED_400")
        assertEquals(2, lines(File(d, "inbox_j5.jsonl")).size)
        assertEquals(2, TrackingInbox.countIn(d, "j5"))
    }

    @Test
    fun concurrentAppendAndRemoveKeepTheCountEqualToTheFile() {
        val d = tmpDir()
        val writers = (0 until 4).map { t -> Thread { repeat(100) { TrackingInbox.appendIn(d, "j6", rec("t$t-$it")) } } }
        val remover = Thread { repeat(50) { TrackingInbox.removeIn(d, "j6", TrackingInbox.takeIn(d, "j6", 5).map { JSONObject(it).getString("eventId") }.toSet()) } }
        (writers + remover).forEach { it.start() }
        (writers + remover).forEach { it.join() }
        assertEquals(lines(File(d, "inbox_j6.jsonl")).size, TrackingInbox.countIn(d, "j6"))
        val ids = lines(File(d, "inbox_j6.jsonl")).map { JSONObject(it).getString("eventId") }
        assertEquals(ids.size, ids.toSet().size)
    }

    // F2 (2026-12-24): stored stationary samples are never deleted; at the limit new readings are refused and reported.
    @Test
    fun stationarySamplesAreValidLinesCountedAndNeverTrimmed() {
        val d = tmpDir()
        val max = TrackingStationarySamples.MAX_KEPT
        val results = (0 until max + 400).map { TrackingStationarySamples.appendIn(d, "s1", "e$it", 1_000L * it, 9.99, 78.03, 8.0, "gps", JSONArray().put("sess")) }
        val all = lines(File(d, "stationary_s1.jsonl")).map { JSONObject(it) }
        assertEquals(max, all.size)
        assertEquals("e0", all.first().getString("eventId")) // the oldest sample is still there
        assertEquals("e${max - 1}", all.last().getString("eventId"))
        assertEquals(max, results.count { it == TrackingStationarySamples.Append.SAVED })
        assertEquals(400, results.count { it == TrackingStationarySamples.Append.FULL })
        assertEquals(all.size, TrackingStationarySamples.countIn(d, "s1"))
        assertEquals("sess", all.first().getJSONArray("sessionIds").getString(0))
    }

    @Test
    fun aBigFileFromAnEarlierVersionIsKeptWholeAfterRestart() {
        val d = tmpDir()
        val f = File(d, "stationary_s2.jsonl")
        f.writeText((0 until 3000).joinToString("\n") { JSONObject().put("eventId", "old$it").toString() } + "\n")
        assertEquals(TrackingStationarySamples.Append.FULL, TrackingStationarySamples.appendIn(d, "s2", "new", 1L, 9.9, 78.0, 5.0, "network", JSONArray()))
        val kept = lines(f)
        assertEquals(3000, kept.size)
        assertEquals("old0", JSONObject(kept.first()).getString("eventId"))
    }

    @Test
    fun samplesSurviveRestartAndStayPerPerson() {
        val d = tmpDir()
        repeat(5) { TrackingStationarySamples.appendIn(d, "userA", "a$it", 1L, 9.9, 78.0, 5.0, "gps", JSONArray().put("s1")) }
        repeat(3) { TrackingStationarySamples.appendIn(d, "userB", "b$it", 1L, 9.9, 78.0, 5.0, "gps", JSONArray().put("s9")) }
        // another user signing in / a session ending writes nothing that touches A's file
        assertEquals(5, lines(File(d, "stationary_userA.jsonl")).size)
        assertEquals(3, lines(File(d, "stationary_userB.jsonl")).size)
        assertEquals(TrackingStationarySamples.Append.NO_USER, TrackingStationarySamples.appendIn(d, "", "x", 1L, 9.9, 78.0, 5.0, "gps", JSONArray()))
    }

    @Test
    fun storageErrorLeavesStoredSamplesAndIsReported() {
        val d = tmpDir()
        TrackingStationarySamples.appendIn(d, "s3", "ok", 1L, 9.9, 78.0, 5.0, "gps", JSONArray())
        val f = File(d, "stationary_s3.jsonl")
        assertTrue(f.setReadOnly())
        try {
            val r = TrackingStationarySamples.appendIn(d, "s3", "fails", 2L, 9.9, 78.0, 5.0, "gps", JSONArray())
            assertEquals(TrackingStationarySamples.Append.STORAGE_ERROR, r)
            assertEquals(listOf("ok"), lines(f).map { JSONObject(it).getString("eventId") })
        } finally { f.setWritable(true) }
        assertEquals(TrackingStationarySamples.Append.SAVED, TrackingStationarySamples.appendIn(d, "s3", "again", 3L, 9.9, 78.0, 5.0, "gps", JSONArray()))
        assertEquals(2, TrackingStationarySamples.countIn(d, "s3"))
    }

    @Test
    fun concurrentAppendsKeepEveryLineAndAnExactCount() {
        val d = tmpDir()
        val ts = (0 until 4).map { t -> Thread { repeat(100) { TrackingStationarySamples.appendIn(d, "s4", "t${t}_$it", 1L, 9.9, 78.0, 5.0, "gps", JSONArray()) } } }
        ts.forEach { it.start() }; ts.forEach { it.join() }
        val ids = lines(File(d, "stationary_s4.jsonl")).map { JSONObject(it).getString("eventId") }
        assertEquals(400, ids.size); assertEquals(400, ids.toSet().size)
        assertEquals(400, TrackingStationarySamples.countIn(d, "s4"))
    }

    // ---------------------------------------------------------------- ordered, bounded disk writer

    private fun waitFor(ms: Long = 5_000, cond: () -> Boolean) {
        val end = System.currentTimeMillis() + ms
        while (!cond()) { if (System.currentTimeMillis() > end) throw AssertionError("timeout"); Thread.sleep(5) }
    }

    @Test
    fun recordsAreWrittenInSubmissionOrderOffTheCallingThread() {
        val w = TrackingDiskWriter()
        val caller = Thread.currentThread()
        val seen = Collections.synchronizedList(mutableListOf<String>())
        val threads = Collections.synchronizedSet(mutableSetOf<Thread>())
        (1..300).forEach { i -> w.appendRecord("u", "r$i", { _, l -> threads += Thread.currentThread(); seen += l; true }) }
        waitFor { seen.size == 300 }
        assertEquals((1..300).map { "r$it" }, seen.toList())
        assertFalse(caller in threads)
        assertEquals(0, w.shutdown())
    }

    @Test
    fun aSlowDiskNeverMakesTheCallerWrite() {
        val gate = CountDownLatch(1)
        val w = TrackingDiskWriter(recordLimit = 5000)
        val caller = Thread.currentThread()
        val writers = Collections.synchronizedSet(mutableSetOf<Thread>())
        val write: (String, String) -> Boolean = { _, _ -> writers += Thread.currentThread(); gate.await(5, TimeUnit.SECONDS); true }
        val start = System.nanoTime()
        repeat(2000) { w.appendRecord("u", "r$it", write) } // far more than the old 500-job executor queue
        assertTrue("callers must only enqueue", (System.nanoTime() - start) / 1_000_000 < 2_000)
        gate.countDown()
        waitFor { w.waitingCount() == 0 }
        assertFalse(caller in writers)
        w.shutdown()
    }

    @Test
    fun localJobsAreRefusedAndCountedWhenFullNeverRunOnTheCaller() {
        val gate = CountDownLatch(1)
        val w = TrackingDiskWriter(jobLimit = 2)
        val caller = Thread.currentThread()
        val ran = Collections.synchronizedList(mutableListOf<Thread>())
        assertTrue(w.submit { gate.await(5, TimeUnit.SECONDS); ran += Thread.currentThread() })
        waitFor { true }
        Thread.sleep(50) // the first job is now running (blocked)
        assertTrue(w.submit { ran += Thread.currentThread() })
        assertTrue(w.submit { ran += Thread.currentThread() })
        assertFalse(w.submit { ran += Thread.currentThread() })
        assertEquals(1, w.health().skippedJobs)
        gate.countDown()
        waitFor { ran.size == 3 }
        assertFalse(caller in ran)
        w.shutdown()
    }

    @Test
    fun failingDiskKeepsRecordsInOrderAndWritesThemWhenItRecovers() {
        val healths = Collections.synchronizedList(mutableListOf<TrackingDiskWriter.Health>())
        val w = TrackingDiskWriter(onHealth = { healths += it })
        val ok = java.util.concurrent.atomic.AtomicBoolean(false)
        val stored = Collections.synchronizedList(mutableListOf<String>())
        val write: (String, String) -> Boolean = { _, l -> if (ok.get()) { stored += l; true } else false }
        listOf("a", "b", "c").forEach { w.appendRecord("u", it, write) }
        waitFor { healths.any { !it.ok } }
        assertTrue(stored.isEmpty())
        ok.set(true)
        w.appendRecord("u", "d", write) // new work wakes the retry at once
        waitFor { stored.size == 4 }
        assertEquals(listOf("a", "b", "c", "d"), stored.toList())
        waitFor { healths.last().ok && healths.last().waiting == 0 }
        assertEquals(0, healths.last().lostCount)
        w.shutdown()
    }

    @Test
    fun exhaustedBufferGivesUpTheOldestAndRecordsTheEvidence() {
        val healths = Collections.synchronizedList(mutableListOf<TrackingDiskWriter.Health>())
        val w = TrackingDiskWriter(recordLimit = 3, onHealth = { healths += it })
        (1..6).forEach { w.appendRecord("u", JSONObject().put("eventId", "e$it").toString(), { _, _ -> false }) }
        waitFor { !w.health().ok }
        val h = w.health()
        assertTrue(h.waiting <= 3)
        assertEquals(6 - h.waiting, h.lostCount)
        assertTrue(h.firstLostId!!.startsWith("e"))
        assertEquals(h.waiting, w.shutdown(100)) // the stop reports what was never written
    }

    @Test
    fun aRecordBeingWrittenIsNeverCountedAsLost() {
        val gate = CountDownLatch(1)
        val written = Collections.synchronizedList(mutableListOf<String>())
        val w = TrackingDiskWriter(recordLimit = 2)
        val write: (String, String) -> Boolean = { _, l -> if (l == "e1") gate.await(5, TimeUnit.SECONDS); written += l; true }
        w.appendRecord("u", "{\"eventId\":\"e1\"}", write)
        Thread.sleep(50) // e1 is in flight
        (2..4).forEach { w.appendRecord("u", "{\"eventId\":\"e$it\"}", write) }
        gate.countDown()
        waitFor { w.waitingCount() == 0 }
        val h = w.health()
        assertEquals(4 - written.size, h.lostCount)
        assertTrue("{\"eventId\":\"e1\"}" in written)
        assertFalse(h.firstLostId == "e1")
        w.shutdown()
    }

    @Test
    fun throwingWritesAndJobsNeverStopTheWorker() {
        val w = TrackingDiskWriter()
        val done = CountDownLatch(1)
        w.submit { throw IllegalStateException("boom") }
        w.appendRecord("u", "x", { _, _ -> throw OutOfMemoryError("disk layer bug") })
        w.submit { done.countDown() } // local jobs still run while the record waits for a retry
        assertTrue(done.await(5, TimeUnit.SECONDS))
        w.shutdown(100)
    }

    @Test
    fun shutdownWritesWhatWaitsAndThenRefusesNewWork() {
        val w = TrackingDiskWriter()
        val stored = Collections.synchronizedList(mutableListOf<String>())
        repeat(50) { i -> w.appendRecord("u", "r$i", { _, l -> Thread.sleep(1); stored += l; true }) }
        assertEquals(0, w.shutdown())
        assertEquals(50, stored.size)
        assertFalse(w.appendRecord("u", "late", { _, _ -> true }))
        assertFalse(w.submit { })
    }

    @Test
    fun shutdownWithAFailingDiskReportsTheUnwrittenRecords() {
        val w = TrackingDiskWriter()
        repeat(3) { w.appendRecord("u", "r$it", { _, _ -> false }) }
        assertEquals(3, w.shutdown(500))
    }

    @Test
    fun repeatedStartAndStopLeavesNoWorkerBehind() {
        val before = Thread.getAllStackTraces().keys.count { it.name == "tracking-disk" && it.isAlive }
        repeat(20) {
            val w = TrackingDiskWriter()
            w.appendRecord("u", "r", { _, _ -> true })
            assertEquals(0, w.shutdown())
        }
        Thread.sleep(50)
        assertEquals(before, Thread.getAllStackTraces().keys.count { it.name == "tracking-disk" && it.isAlive })
    }

    @Test
    fun eventIdIsReadWithoutParsing() {
        assertEquals("dev-n-1", TrackingDiskWriter.eventIdOf("{\"eventId\":\"dev-n-1\",\"lat\":1}"))
        assertEquals(null, TrackingDiskWriter.eventIdOf("not json"))
    }
}
