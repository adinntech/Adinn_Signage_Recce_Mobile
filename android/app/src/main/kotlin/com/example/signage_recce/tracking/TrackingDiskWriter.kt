package com.example.signage_recce.tracking

import java.util.ArrayDeque
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * Takes the tracking service's disk writes off the Android main thread (where location callbacks run). ONE worker thread does every
 * write; callers only put work in memory and return, so NO caller ever does disk I/O, even when the writer is far behind.
 *
 * Two bounded in-memory lanes, both drained by the same worker:
 * - **Queue records** (GPS points, faults, on-demand answers: [appendRecord]): kept strictly in submission order. A record that cannot be
 *   written (disk full / IO error) stays at the head and is retried before anything newer. At most [recordLimit] records wait. Only
 *   when that limit is reached (the disk has been failing for a long time) is the OLDEST waiting record given up; every such loss is
 *   counted and its event id kept ([Health.lostCount], [Health.firstLostId], [Health.lastLostId]) so it is reported, never silent.
 * - **Local jobs** (stationary samples, heartbeat notes: [submit]): local evidence / status only, never GPS queue records. When
 *   [jobLimit] jobs wait, a new one is refused and counted ([Health.skippedJobs]); it is never run on the caller.
 *
 * The worker catches every Throwable: a storage failure never crashes the service. [onHealth] is called (on the worker) whenever the
 * storage state changes, so the service can show it in the status.
 *
 * Process death: records still waiting in memory are lost with the process (Android gives no chance to write them). [shutdown] reports
 * how many were still waiting when it gave up, so a normal stop never hides a loss.
 */
class TrackingDiskWriter(
    private val recordLimit: Int = 1000,
    private val jobLimit: Int = 200,
    private val onHealth: (Health) -> Unit = {},
) {
    data class Health(
        val ok: Boolean,
        val waiting: Int,
        val lostCount: Int,
        val firstLostId: String?,
        val lastLostId: String?,
        val skippedJobs: Int,
    )

    private class Rec(val user: String, val line: String, val write: (String, String) -> Boolean, val then: () -> Unit)

    private val lock = ReentrantLock()
    private val wake = lock.newCondition()
    private val records = ArrayDeque<Rec>()
    private val jobs = ArrayDeque<() -> Unit>()
    /** The record the worker is writing now (never evicted while in flight, so a written record is never also counted as lost). */
    private var inFlight: Rec? = null
    private var stopping = false
    private var failing = false
    private var lostCount = 0
    private var firstLostId: String? = null
    private var lastLostId: String? = null
    private var skippedJobs = 0
    private var lastReported: Health? = null

    private val worker = Thread({ loop() }, "tracking-disk").apply { isDaemon = true; start() }

    /** Local job (sample / heartbeat note). False = refused (writer full or stopped); counted, never run on the caller. */
    fun submit(job: () -> Unit): Boolean = lock.withLock {
        if (stopping || jobs.size >= jobLimit) { if (!stopping) skippedJobs++; return false }
        jobs.addLast(job)
        wake.signal()
        true
    }

    /**
     * Queue record: written through [write] (true = stored) in submission order, then [then] runs on the worker. Never blocks and never
     * writes on the caller. False only after [shutdown].
     */
    fun appendRecord(user: String, line: String, write: (user: String, line: String) -> Boolean, then: () -> Unit = {}): Boolean = lock.withLock {
        if (stopping) return false
        records.addLast(Rec(user, line, write, then))
        while (records.size > recordLimit) {
            val head = records.pollFirst()!!
            if (head === inFlight) { noteLost(records.pollFirst()!!); records.addFirst(head) } else noteLost(head)
        }
        wake.signal()
        true
    }

    private fun noteLost(r: Rec) {
        lostCount++
        val id = eventIdOf(r.line)
        if (firstLostId == null) firstLostId = id
        lastLostId = id
    }

    private fun loop() {
        while (true) {
            var rec: Rec? = null
            var job: (() -> Unit)? = null
            lock.withLock {
                while (records.isEmpty() && jobs.isEmpty() && !stopping) wake.await()
                if (records.isEmpty() && jobs.isEmpty() && stopping) return
                rec = records.peekFirst()
                inFlight = rec
                if (rec == null) job = jobs.pollFirst()
            }
            rec?.let { r ->
                val ok = try { r.write(r.user, r.line) } catch (_: Throwable) { false }
                lock.withLock {
                    inFlight = null
                    if (ok) { if (records.peekFirst() === r) records.pollFirst() } else failing = true
                    if (ok && records.isEmpty()) failing = false
                }
                if (ok) try { r.then() } catch (_: Throwable) {}
                report()
                if (!ok) {
                    // The head record could not be written: run local jobs meanwhile, then wait before the next try (no busy loop).
                    drainJobsOnce()
                    lock.withLock { if (!stopping) wake.await(RETRY_MS, TimeUnit.MILLISECONDS) else if (failing) return }
                }
            }
            job?.let { try { it() } catch (_: Throwable) {} }
        }
    }

    private fun drainJobsOnce() {
        while (true) {
            val j = lock.withLock { jobs.pollFirst() } ?: return
            try { j() } catch (_: Throwable) {}
        }
    }

    fun health(): Health = lock.withLock { Health(!failing, records.size, lostCount, firstLostId, lastLostId, skippedJobs) }

    private fun report() {
        val h = health()
        if (h == lastReported) return
        lastReported = h
        try { onHealth(h) } catch (_: Throwable) {}
    }

    /**
     * Stops taking work and lets the worker finish what waits (bounded by [waitMs]). Returns the number of queue records that were
     * NOT written (still in memory: lost with this process unless the disk works again before it ends). 0 = nothing was lost.
     */
    fun shutdown(waitMs: Long = 2_000L): Int {
        lock.withLock { stopping = true; wake.signalAll() }
        try { worker.join(waitMs) } catch (_: InterruptedException) {}
        val left = lock.withLock { records.size }
        report()
        return left
    }

    internal fun waitingCount(): Int = lock.withLock { records.size }

    companion object {
        const val RETRY_MS = 5_000L
        private val idRx = Regex("\"eventId\"\\s*:\\s*\"([^\"]*)\"")
        /** Event id of a queue line without parsing JSON (diagnostics only). */
        fun eventIdOf(line: String): String? = idRx.find(line)?.groupValues?.get(1)
    }
}
