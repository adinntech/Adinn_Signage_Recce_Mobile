package com.example.signage_recce.tracking

import org.json.JSONObject
import java.io.File
import java.util.UUID

/**
 * Phase 4: every GPS point, fault and stationary summary written to the phone queue gets a monotonic sequence number in its stream
 * (one stream per person on this install). The server records which numbers it received, so a hole (a record lost on the phone or
 * refused) is visible instead of silent. Heartbeats carry no number: they are status only and may be dropped by design.
 * State is one small file per person; the counter is also kept in memory, so a failed write never hands out a number twice in a run.
 */
object TrackingSequence {
    private val lock = Any()
    private val safe = Regex("[^A-Za-z0-9_-]")
    private val mem = HashMap<String, Pair<String, Long>>() // path -> (streamId, last issued)

    private fun file(dir: File, user: String) = File(dir.also { it.mkdirs() }, "seq_${user.replace(safe, "_")}.json")

    private fun state(f: File): Pair<String, Long> = mem.getOrPut(f.path) {
        try {
            val o = JSONObject(f.readText())
            val id = o.optString("streamId")
            if (id.length in 4..80) id to o.optLong("last", 0L) else null
        } catch (_: Exception) { null } ?: ("st-" + UUID.randomUUID().toString().replace("-", "").take(24) to 0L)
    }

    /** Adds `streamId` + `seq` to a JSON line that has none yet. A line that is not JSON is returned unchanged. */
    fun stamp(dir: File, user: String, jsonLine: String): String = synchronized(lock) {
        if (user.isEmpty()) return jsonLine
        val o = try { JSONObject(jsonLine) } catch (_: Exception) { return jsonLine }
        if (o.has("seq")) return jsonLine
        val f = file(dir, user)
        val (id, last) = state(f)
        val next = last + 1
        mem[f.path] = id to next
        try {
            val tmp = File(f.path + ".tmp")
            tmp.writeText(JSONObject().put("streamId", id).put("last", next).toString())
            if (!tmp.renameTo(f)) { f.delete(); tmp.renameTo(f) }
        } catch (_: Exception) { /* kept in memory; the record itself is what matters */ }
        o.put("streamId", id).put("seq", next).toString()
    }

    /** Stream id and the highest number issued so far (0 = none yet). */
    fun current(dir: File, user: String): Pair<String, Long> = synchronized(lock) { state(file(dir, user)) }
}
