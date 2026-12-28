package com.example.signage_recce.tracking

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Sends the native queue to the server from the service itself, so the web gets new points while the app screen is closed.
 * Authenticated with the scoped tracking permission (never the login tokens). One upload at a time; the queue keeps everything until
 * the server answered. The result is reported back through [Listener].
 */
class TrackingUploader(private val ctx: Context, private val listener: Listener) {
    interface Listener {
        /** Server answer: session ids it reports as no longer active. */
        fun onUploaded(ended: Set<String>)
        /** kind: NETWORK | SERVER | AUTH_EXPIRED | AUTH_REVOKED | ACCOUNT_INACTIVE | REFUSED */
        fun onFailed(kind: String)
    }

    private val exec = Executors.newSingleThreadExecutor()
    private val running = AtomicBoolean(false)

    /**
     * [evidenceOnly]: only stop summaries, checkpoints and raw readings (after End: the points themselves are handed to the app).
     * [openEpisode]: the stop that is still running; its raw readings stay on the phone.
     */
    fun flush(user: String, baseUrl: String, grant: String, deviceId: String, evidenceOnly: Boolean = false, openEpisode: () -> String? = { null }) {
        if (user.isEmpty() || baseUrl.isEmpty() || grant.isEmpty()) return
        if (!running.compareAndSet(false, true)) return
        exec.execute {
            try {
                var rounds = 0
                while (rounds++ < MAX_ROUNDS) {
                    // Capabilities the server announced in its last answer (per address). Unknown fields are never sent to an older server.
                    val caps = TrackingCapabilities.of(ctx, baseUrl)
                    val lines = if (evidenceOnly) emptyList() else TrackingInbox.take(ctx, user, BATCH)
                    // Heartbeats (status only) and stop summaries ride along with the last, partly filled batch: GPS points always go first.
                    val hbLines = if (!evidenceOnly && lines.size < BATCH) TrackingHeartbeats.take(ctx, user, HB_BATCH) else emptyList()
                    val sumLines = if (lines.size < BATCH && "stationarySummaryUpload" in caps) TrackingSummaries.take(ctx, user, SUMMARY_BATCH) else emptyList()
                    val cpLines = if (lines.size < BATCH && "stationaryCheckpointUpload" in caps) TrackingCheckpoints.take(ctx, user, SUMMARY_BATCH) else emptyList()
                    // Raw readings go last and in a request of their own: they never delay or endanger points, checkpoints or summaries.
                    val idle = lines.isEmpty() && hbLines.isEmpty() && sumLines.isEmpty() && cpLines.isEmpty()
                    val rawLines = if (idle && "stationaryRawUpload" in caps) TrackingRawReadings.take(ctx, user, RAW_BATCH, openEpisode()) else emptyList()
                    if (idle && rawLines.isEmpty()) break
                    val heartbeats = JSONArray()
                    val hbIds = mutableSetOf<String>()
                    // `gpsAt` only for a server that announced it (an older server refuses unknown fields: the whole batch would bounce).
                    val gpsField = "heartbeatGps" in caps
                    val readingFields = "heartbeatReading" in caps
                    val seqFields = "streamSeq" in caps
                    val finalSupported = ctx.getSharedPreferences(TrackingService.PREFS, Context.MODE_PRIVATE).getString(OnDemandCapture.PREF_FINAL_SERVER, "") == baseUrl
                    for (l in hbLines) {
                        val o = try { JSONObject(l) } catch (_: Exception) { null } ?: continue
                        hbIds += o.optString("eventId")
                        val h = JSONObject().put("eventId", o.getString("eventId")).put("at", o.getString("at")).put("motionState", o.getString("motionState")).put("sessionIds", o.getJSONArray("sessionIds"))
                        if (gpsField && o.has("gpsAt")) h.put("gpsAt", if (o.isNull("gpsAt")) JSONObject.NULL else o.getString("gpsAt"))
                        if (readingFields) {
                            if (o.has("lastReadingAt")) h.put("lastReadingAt", if (o.isNull("lastReadingAt")) JSONObject.NULL else o.getString("lastReadingAt"))
                            for (k in listOf("lastReadingAccuracyM", "gpsAccuracyM")) if (o.has(k)) h.put(k, if (o.isNull(k)) JSONObject.NULL else o.getDouble(k))
                            if (o.has("pending")) h.put("pending", o.getInt("pending"))
                        }
                        heartbeats.put(h)
                    }
                    val fixes = JSONArray()
                    val faults = JSONArray()
                    // Lines that cannot be read (damaged / other key) go to the held file: before, they stayed first in the queue and the
                    // loop sent an empty batch for them again and again.
                    val unreadable = ArrayList<String>()
                    for (l in lines) {
                        val o = try { JSONObject(l) } catch (_: Exception) { null }
                        if (o == null || o.optString("eventId").isEmpty()) { unreadable += l; continue }
                        try {
                            if (o.optString("kind") == "fault") {
                                val f = JSONObject().put("eventId", o.getString("eventId")).put("at", o.getString("at")).put("reason", o.getString("reason")).put("sessionIds", o.getJSONArray("sessionIds"))
                                if (seqFields) seqOf(o, f)
                                faults.put(f)
                            } else {
                                val f = JSONObject().put("eventId", o.getString("eventId")).put("capturedAt", o.getString("capturedAt"))
                                    .put("lat", o.getDouble("lat")).put("lng", o.getDouble("lng")).put("accuracy", o.getDouble("accuracy"))
                                    .put("source", if (o.optString("source") == "ON_DEMAND") "ON_DEMAND" else "PERIODIC").put("sessionIds", o.getJSONArray("sessionIds"))
                                if (o.optString("source") == "ON_DEMAND" && o.has("captureRequestId")) f.put("captureRequestId", o.getString("captureRequestId"))
                                for (k in listOf("provider", "captureReason")) if (o.has(k)) {
                                    // The final-reading reason is sent only to a server that announced the automatic End (older ones refuse unknown values).
                                    if (k == "captureReason" && o.getString(k) == "AUTO_END_FINAL" && !finalSupported) continue
                                    f.put(k, o.getString(k))
                                }
                                for (k in listOf("speed", "bearing")) if (o.has(k)) f.put(k, o.getDouble(k))
                                if (o.has("fixAgeMs")) f.put("fixAgeMs", o.getLong("fixAgeMs"))
                                if (o.has("mock")) f.put("mock", o.getBoolean("mock"))
                                // MOTION only (the service writes them only under a MOTION grant, so the server knows these fields).
                                for (k in listOf("captureMode", "motionState")) if (o.has(k)) f.put(k, o.getString(k))
                                if (seqFields) {
                                    seqOf(o, f)
                                    if (o.has("configVersion")) f.put("configVersion", o.getInt("configVersion"))
                                }
                                fixes.put(f)
                            }
                        } catch (_: Exception) { unreadable += l }
                    }
                    if (unreadable.isNotEmpty()) TrackingInbox.hold(ctx, user, unreadable, "UNREADABLE")
                    val summaries = JSONArray()
                    val sumIds = mutableSetOf<String>()
                    var sumToMs = 0L
                    for (l in sumLines) {
                        val o = try { JSONObject(l) } catch (_: Exception) { null } ?: continue
                        val id = o.optString("eventId").ifEmpty { null } ?: continue
                        sumIds += id
                        sumToMs = maxOf(sumToMs, runCatching { java.time.Instant.parse(o.optString("to")).toEpochMilli() }.getOrDefault(0L))
                        o.remove("kind")
                        if (!seqFields) { o.remove("seq"); o.remove("streamId") }
                        if ("stationaryRawUpload" !in caps) { o.remove("episodeId"); o.remove("rawCount") }
                        summaries.put(o)
                    }
                    val checkpoints = JSONArray()
                    val cpIds = mutableSetOf<String>()
                    for (l in cpLines) {
                        val o = try { JSONObject(l) } catch (_: Exception) { null } ?: continue
                        val id = o.optString("eventId").ifEmpty { null } ?: continue
                        cpIds += id
                        if (!seqFields) { o.remove("seq"); o.remove("streamId") }
                        if ("stationaryRawUpload" !in caps) o.remove("rawCount")
                        checkpoints.put(o)
                    }
                    val raw = JSONArray()
                    val rawIds = mutableSetOf<String>()
                    for (l in rawLines) { val o = JSONObject(l); rawIds += o.getString("eventId"); raw.put(o) }
                    if (fixes.length() == 0 && faults.length() == 0 && heartbeats.length() == 0 && summaries.length() == 0 && checkpoints.length() == 0 && raw.length() == 0) {
                        if (unreadable.isNotEmpty()) continue // only unreadable lines in this batch: they are held now, take the next ones
                        break
                    }
                    val body = JSONObject().put("fixes", fixes).put("faults", faults).put("deviceId", deviceId)
                    if (heartbeats.length() > 0) body.put("heartbeats", heartbeats)
                    if (summaries.length() > 0) body.put("stationarySummaries", summaries)
                    if (checkpoints.length() > 0) body.put("stationaryCheckpoints", checkpoints)
                    if (raw.length() > 0) body.put("stationaryObservations", raw)
                    val sentIds = lines.filter { it !in unreadable }.mapNotNull { try { JSONObject(it).optString("eventId").ifEmpty { null } } catch (_: Exception) { null } }.toSet()
                    if (seqFields) {
                        // pending = records still on the phone once this batch is taken (the server shows "pending sync" while > 0).
                        val (streamId, highest) = TrackingSequence.current(java.io.File(ctx.filesDir, "tracking_native"), user)
                        if (highest > 0) body.put("stream", JSONObject().put("id", streamId).put("highestSeq", highest).put("pending", maxOf(0, TrackingInbox.count(ctx, user) - sentIds.size)))
                    }
                    val (code, text) = post("${baseUrl.trimEnd('/')}/recce/tracking/device-fixes", grant, body.toString())
                    when {
                        code in 200..299 -> {
                            // Everything in a 200 answer is final for the server (taken, repeated, or refused one by one).
                            TrackingInbox.remove(ctx, user, sentIds)
                            TrackingHeartbeats.remove(ctx, user, hbIds)
                            TrackingSummaries.remove(ctx, user, sumIds)
                            TrackingCheckpoints.remove(ctx, user, cpIds)
                            // Only for an answer that names the readings (a server rolled back meanwhile would not have stored them).
                            if (rawIds.isNotEmpty()) TrackingRawReadings.remove(ctx, user, answered(text))
                            // Retention: raw stationary samples covered by an acknowledged summary may go after 30 days.
                            if (sumToMs > 0) TrackingStationarySamples.noteAcked(ctx, user, sumToMs)
                            TrackingStationarySamples.prune(ctx, user, System.currentTimeMillis())
                            val ended = mutableSetOf<String>()
                            try {
                                val data = JSONObject(text).getJSONObject("data")
                                TrackingCapabilities.note(ctx, baseUrl, data)
                                val list = data.optJSONArray("sessions") ?: JSONArray()
                                for (i in 0 until list.length()) { val s = list.getJSONObject(i); if (!s.optBoolean("active", true)) ended.add(s.optString("id")) }
                            } catch (_: Exception) {}
                            listener.onUploaded(ended)
                            if (rawIds.isNotEmpty() && answered(text).none { it in rawIds }) break // nothing taken: never loop on the same batch
                        }
                        code == 400 || code == 422 -> {
                            val sent = lines.filter { it !in unreadable }
                            if (sent.isNotEmpty()) TrackingInbox.hold(ctx, user, sent, "REFUSED_$code")
                            TrackingHeartbeats.remove(ctx, user, hbIds) // status only: a refused heartbeat is dropped, never retried forever
                            if (sumIds.isNotEmpty()) TrackingSummaries.hold(ctx, user, sumIds) // evidence: kept aside, never deleted
                            if (cpIds.isNotEmpty()) TrackingCheckpoints.hold(ctx, user, cpIds)
                            if (rawIds.isNotEmpty()) TrackingRawReadings.hold(ctx, user, rawIds)
                            listener.onFailed("REFUSED")
                        }
                        code == 401 -> { listener.onFailed(if (text.contains("GRANT_EXPIRED")) "AUTH_EXPIRED" else "AUTH_REVOKED"); break }
                        code == 403 -> { listener.onFailed("ACCOUNT_INACTIVE"); break }
                        else -> { listener.onFailed("SERVER"); break }
                    }
                }
            } catch (_: IOException) {
                listener.onFailed("NETWORK")
            } catch (_: Exception) {
                listener.onFailed("SERVER")
            } finally {
                running.set(false)
            }
        }
    }

    private fun post(url: String, grant: String, body: String): Pair<Int, String> {
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.requestMethod = "POST"
            c.connectTimeout = 20_000
            c.readTimeout = 30_000
            c.doOutput = true
            c.setRequestProperty("Content-Type", "application/json")
            c.setRequestProperty("Authorization", "Bearer $grant")
            c.outputStream.use { it.write(body.toByteArray()) }
            val code = c.responseCode
            val text = (if (code in 200..299) c.inputStream else c.errorStream)?.bufferedReader()?.use { it.readText() } ?: ""
            return code to text
        } finally {
            c.disconnect()
        }
    }

    /** Copies the queue position of a record (Phase 4), only when both values are valid for the server's strict body. */
    private fun seqOf(from: JSONObject, to: JSONObject) {
        val seq = from.optLong("seq", 0L)
        val id = from.optString("streamId")
        if (seq >= 1 && id.length in 4..80) to.put("seq", seq).put("streamId", id)
    }

    /** Event ids of the raw readings this answer is final for (stored, already there, or refused one by one). */
    private fun answered(text: String): Set<String> = answeredIds(text)

    fun shutdown() = exec.shutdown()

    companion object { const val BATCH = 100; const val HB_BATCH = 50; const val SUMMARY_BATCH = 20; const val RAW_BATCH = 100; const val MAX_ROUNDS = 1000; const val PREF_HB_GPS = "heartbeatGpsServer"

        internal fun answeredIds(text: String): Set<String> = try {
            val o = JSONObject(text).getJSONObject("data").getJSONObject("stationaryObservations")
            val ids = HashSet<String>()
            for (k in listOf("accepted", "duplicate")) o.optJSONArray(k)?.let { a -> for (i in 0 until a.length()) ids += a.getString(i) }
            o.optJSONArray("rejected")?.let { a -> for (i in 0 until a.length()) ids += a.getJSONObject(i).getString("eventId") }
            ids
        } catch (_: Exception) { emptySet() }
    }
}
