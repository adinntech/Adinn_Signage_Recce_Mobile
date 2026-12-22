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

    fun flush(user: String, baseUrl: String, grant: String, deviceId: String) {
        if (user.isEmpty() || baseUrl.isEmpty() || grant.isEmpty()) return
        if (!running.compareAndSet(false, true)) return
        exec.execute {
            try {
                while (true) {
                    val lines = TrackingInbox.take(ctx, user, BATCH)
                    // Heartbeats (status only) ride along with the last, partly filled batch: GPS points always go first.
                    val hbLines = if (lines.size < BATCH) TrackingHeartbeats.take(ctx, user, HB_BATCH) else emptyList()
                    if (lines.isEmpty() && hbLines.isEmpty()) break
                    val heartbeats = JSONArray()
                    val hbIds = mutableSetOf<String>()
                    // `gpsAt` only for a server that announced it (an older server refuses unknown fields: the whole batch would bounce).
                    val gpsField = gpsAtSupported(baseUrl)
                    val finalSupported = ctx.getSharedPreferences(TrackingService.PREFS, Context.MODE_PRIVATE).getString(OnDemandCapture.PREF_FINAL_SERVER, "") == baseUrl
                    for (l in hbLines) {
                        val o = try { JSONObject(l) } catch (_: Exception) { null } ?: continue
                        hbIds += o.optString("eventId")
                        val h = JSONObject().put("eventId", o.getString("eventId")).put("at", o.getString("at")).put("motionState", o.getString("motionState")).put("sessionIds", o.getJSONArray("sessionIds"))
                        if (gpsField && o.has("gpsAt")) h.put("gpsAt", if (o.isNull("gpsAt")) JSONObject.NULL else o.getString("gpsAt"))
                        heartbeats.put(h)
                    }
                    val fixes = JSONArray()
                    val faults = JSONArray()
                    for (l in lines) {
                        val o = try { JSONObject(l) } catch (_: Exception) { null } ?: continue
                        if (o.optString("kind") == "fault") {
                            faults.put(JSONObject().put("eventId", o.getString("eventId")).put("at", o.getString("at")).put("reason", o.getString("reason")).put("sessionIds", o.getJSONArray("sessionIds")))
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
                            fixes.put(f)
                        }
                    }
                    val body = JSONObject().put("fixes", fixes).put("faults", faults).put("deviceId", deviceId)
                    if (heartbeats.length() > 0) body.put("heartbeats", heartbeats)
                    val (code, text) = post("${baseUrl.trimEnd('/')}/recce/tracking/device-fixes", grant, body.toString())
                    when {
                        code in 200..299 -> {
                            // Everything in a 200 answer is final for the server (taken, repeated, or refused one by one).
                            TrackingInbox.remove(ctx, user, lines.mapNotNull { try { JSONObject(it).optString("eventId") } catch (_: Exception) { null } }.toSet())
                            TrackingHeartbeats.remove(ctx, user, hbIds)
                            val ended = mutableSetOf<String>()
                            try {
                                val data = JSONObject(text).getJSONObject("data")
                                noteGpsAtSupport(baseUrl, data.optBoolean("heartbeatGps", false))
                                val list = data.optJSONArray("sessions") ?: JSONArray()
                                for (i in 0 until list.length()) { val s = list.getJSONObject(i); if (!s.optBoolean("active", true)) ended.add(s.optString("id")) }
                            } catch (_: Exception) {}
                            listener.onUploaded(ended)
                        }
                        code == 400 || code == 422 -> {
                            if (lines.isNotEmpty()) TrackingInbox.hold(ctx, user, lines, "REFUSED_$code")
                            TrackingHeartbeats.remove(ctx, user, hbIds) // status only: a refused heartbeat is dropped, never retried forever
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

    /** The server this phone uploads to announced (in its last answer) that heartbeats may carry `gpsAt`. Kept per server address. */
    private fun gpsAtSupported(baseUrl: String): Boolean =
        ctx.getSharedPreferences(TrackingService.PREFS, Context.MODE_PRIVATE).getString(PREF_HB_GPS, null) == baseUrl.trimEnd('/')

    private fun noteGpsAtSupport(baseUrl: String, supported: Boolean) {
        val p = ctx.getSharedPreferences(TrackingService.PREFS, Context.MODE_PRIVATE)
        val key = baseUrl.trimEnd('/')
        val known = p.getString(PREF_HB_GPS, null)
        if (supported && known != key) p.edit().putString(PREF_HB_GPS, key).apply()
        else if (!supported && known == key) p.edit().remove(PREF_HB_GPS).apply() // the server was rolled back: stop sending the field
    }

    fun shutdown() = exec.shutdown()

    companion object { const val BATCH = 100; const val HB_BATCH = 50; const val PREF_HB_GPS = "heartbeatGpsServer" }
}
