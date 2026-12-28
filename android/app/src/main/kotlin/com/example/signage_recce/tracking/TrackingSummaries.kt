package com.example.signage_recce.tracking

import android.content.Context
import java.io.File

/**
 * Phase 4: one stationary summary per confirmed stop (built by [com.example.signage_recce.tracking.motion.StationarySummaryBuilder]).
 * Kept per person, encrypted at rest like the GPS queue, sequence-numbered, and removed only after the server answered for it. Sent
 * only to a server that announced `stationarySummaryUpload`; until then they wait here (bounded: at the limit a new summary is refused,
 * stored ones are never dropped). The raw stationary readings themselves stay in [TrackingStationarySamples].
 */
object TrackingSummaries : EvidenceQueue("summary", 500) {
    const val MAX_KEPT = 500
}

/**
 * Stationary checkpoints (config v3): one record per 10-minute boundary of a confirmed stop, built by
 * [com.example.signage_recce.tracking.motion.CheckpointScheduler]. Same rules as the summaries: per person, encrypted, sequence-numbered,
 * removed only after the server answered, sent only to a server that announced `stationaryCheckpointUpload`.
 */
object TrackingCheckpoints : EvidenceQueue("checkpoint", 2000)

/** Encrypted, sequence-numbered evidence file per person (one JSON record per line); shared by summaries and checkpoints. */
open class EvidenceQueue(private val prefix: String, private val maxKept: Int) {
    private val lock = Any()
    private val safe = Regex("[^A-Za-z0-9_-]")

    private fun dir(ctx: Context) = File(ctx.filesDir, "tracking_native").also { it.mkdirs() }
    private fun fileIn(dir: File, user: String) = File(dir.also { it.mkdirs() }, "${prefix}_${user.replace(safe, "_")}.jsonl")
    private fun heldIn(dir: File, user: String) = File(dir.also { it.mkdirs() }, "${prefix}_${user.replace(safe, "_")}.held.jsonl")

    fun append(ctx: Context, user: String, jsonLine: String): Boolean { TrackingCrypto.ensure(); return appendIn(dir(ctx), user, jsonLine) }

    internal fun appendIn(dir: File, user: String, jsonLine: String): Boolean = synchronized(lock) {
        if (user.isEmpty()) return true
        val f = fileIn(dir, user)
        try {
            val n = if (f.exists()) f.useLines { s -> s.count { it.isNotBlank() } } else 0
            if (n >= maxKept) return false
            f.appendText(TrackingCrypto.seal(TrackingSequence.stamp(dir, user, jsonLine.replace("\n", " "))) + "\n")
            true
        } catch (_: Exception) { false }
    }

    fun take(ctx: Context, user: String, max: Int): List<String> { TrackingCrypto.ensure(); return takeIn(dir(ctx), user, max) }

    /** Oldest [max] summaries as plain JSON (copies); a line that cannot be opened is moved to the held file (never deleted). */
    internal fun takeIn(dir: File, user: String, max: Int): List<String> = synchronized(lock) {
        val f = fileIn(dir, user)
        if (!f.exists()) return emptyList()
        val raw = f.useLines { s -> s.filter { it.isNotBlank() }.take(max).toList() }
        val bad = raw.filter { TrackingCrypto.open(it) == null }
        if (bad.isNotEmpty()) moveIn(dir, user, bad.toSet())
        raw.mapNotNull { TrackingCrypto.open(it) }
    }

    fun remove(ctx: Context, user: String, eventIds: Set<String>) = removeIn(dir(ctx), user, eventIds)

    internal fun removeIn(dir: File, user: String, eventIds: Set<String>) = synchronized(lock) {
        if (eventIds.isEmpty()) return
        val f = fileIn(dir, user)
        if (!f.exists()) return
        rewrite(f, f.readLines().filter { it.isNotBlank() && TrackingCrypto.idOf(it) !in eventIds })
    }

    /** Summaries the server refused as a whole: kept aside (evidence), never retried forever and never deleted. */
    fun hold(ctx: Context, user: String, eventIds: Set<String>) = synchronized(lock) {
        val d = dir(ctx)
        val f = fileIn(d, user)
        if (!f.exists()) return
        moveIn(d, user, f.readLines().filter { it.isNotBlank() && TrackingCrypto.idOf(it) in eventIds }.toSet())
    }

    private fun moveIn(dir: File, user: String, lines: Set<String>) {
        if (lines.isEmpty()) return
        val f = fileIn(dir, user)
        try {
            heldIn(dir, user).appendText(lines.joinToString("\n") + "\n")
            rewrite(f, f.readLines().filter { it.isNotBlank() && it !in lines })
        } catch (_: Exception) {}
    }

    private fun rewrite(f: File, keep: List<String>) {
        try {
            val tmp = File(f.path + ".tmp")
            tmp.writeText(if (keep.isEmpty()) "" else keep.joinToString("\n") + "\n")
            if (!tmp.renameTo(f)) { f.delete(); tmp.renameTo(f) }
        } catch (_: Exception) {}
    }

    fun count(ctx: Context, user: String): Int = synchronized(lock) {
        val f = fileIn(dir(ctx), user)
        if (!f.exists()) 0 else f.useLines { s -> s.count { it.isNotBlank() } }
    }
}
