package com.example.signage_recce.tracking

import android.annotation.SuppressLint
import android.content.Context
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.time.Instant
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Operations asked for an extra ("Current Location") reading. Runs INSIDE the existing tracking service: it only polls the server
 * (tracking grant, never a login token), takes one fresh reading and puts it in the same per-person [TrackingInbox] queue, so the same
 * uploader / hand-over / offline rules apply. It never touches the periodic schedule: no tick, alarm, interval, lastFixAt or fault
 * state of [TrackingService] is read or changed here, and a periodic acquisition window can run at the same moment (separate listener).
 */
class OnDemandCapture(private val ctx: Context, private val host: Host) {
    interface Host {
        fun user(): String
        fun baseUrl(): String
        fun grant(): String
        fun deviceId(): String
        fun sessions(): JSONArray
        /** Stored in the inbox + upload kicked off by the service. */
        fun enqueue(line: String)
    }

    private val handler = Handler(Looper.getMainLooper())
    private val exec = Executors.newSingleThreadExecutor()
    private val polling = AtomicBoolean(false)
    private var listener: LocationListener? = null
    private var best: Location? = null
    private var windowStartNanos = 0L
    private var current: String? = null
    private var wake: PowerManager.WakeLock? = null
    private val finish = Runnable { finishWindow() }

    /** One poll. Called by the service every [POLL_MS] while a grant and an active session exist. */
    fun poll() {
        if (current != null || host.grant().isEmpty() || host.baseUrl().isEmpty() || host.sessions().length() == 0) return
        if (!polling.compareAndSet(false, true)) return
        val user = host.user(); val base = host.baseUrl().trimEnd('/'); val grant = host.grant()
        exec.execute {
            try {
                val (code, text) = http("GET", "$base/recce/tracking/capture-requests", grant, null)
                if (code !in 200..299) { finalFromCache(user); return@execute }
                val data = JSONObject(text).getJSONObject("data")
                val list = data.optJSONArray("requests") ?: return@execute
                // Automatic End (additive, only a server that has it answers `autoEnd`): ONE final reading just before the cutoff.
                // Remembering the server also lets the uploader send the new capture reason only to a server that knows it.
                val ae = data.optJSONObject("autoEnd")
                val prefs = ctx.getSharedPreferences(TrackingService.PREFS, Context.MODE_PRIVATE)
                if (ae != null) {
                    val cutoff = parseTime(ae.optString("at")); val lead = ae.optLong("leadSeconds", 90L) * 1000L
                    // Phase 2 (2026-12-26): the cutoff and lead are remembered, so a phone that is OFFLINE near the cutoff still takes the
                    // same one final reading (finalFromCache). Only the server's own values are kept; nothing is computed from the phone clock.
                    prefs.edit().putString(PREF_FINAL_SERVER, base).putLong(PREF_FINAL_CUTOFF, cutoff).putLong(PREF_FINAL_LEAD, lead).apply()
                    if (user == host.user() && finalDue(cutoff, lead, System.currentTimeMillis(), handledIds())) {
                        handler.post { begin(Pick("$FINAL_PREFIX$cutoff", "", cutoff)) }
                        return@execute
                    }
                } else {
                    // The server answered without `autoEnd` (switched off): the remembered cutoff is forgotten.
                    prefs.edit().remove(PREF_FINAL_CUTOFF).remove(PREF_FINAL_LEAD).apply()
                }
                for (i in 0 until list.length()) {
                    val r = list.getJSONObject(i)
                    val pick = Pick(r.optString("id"), r.optString("sessionId"), parseTime(r.optString("expiresAt")))
                    if (user != host.user()) return@execute // another person signed in meanwhile
                    if (decide(pick, System.currentTimeMillis(), host.sessions(), handledIds()) == Decision.CAPTURE) {
                        handler.post { sessionById[pick.id] = pick.sessionId; begin(pick) }
                        return@execute
                    }
                }
            } catch (_: Exception) {
                // offline / server down: nothing is pretended; the request simply expires on the server
                finalFromCache(user)
            } finally {
                polling.set(false)
            }
        }
    }

    /**
     * Offline near the automatic End: the last cutoff the SERVER sent (rolled forward by whole days, the cutoff is a fixed daily time)
     * decides whether the one final reading is due now. Same event id ("autoend:<cutoff>") as the online path, so it is taken at most
     * once and the server stores it at most once. The reading waits in the inbox with its own capture time until the phone is online.
     */
    private fun finalFromCache(user: String) {
        try {
            val prefs = ctx.getSharedPreferences(TrackingService.PREFS, Context.MODE_PRIVATE)
            val now = System.currentTimeMillis()
            val cutoff = nextCachedCutoff(prefs.getLong(PREF_FINAL_CUTOFF, 0L), now)
            val lead = prefs.getLong(PREF_FINAL_LEAD, 0L)
            if (user == host.user() && finalDue(cutoff, lead, now, handledIds())) handler.post { begin(Pick("$FINAL_PREFIX$cutoff", "", cutoff)) }
        } catch (_: Exception) {}
    }

    @SuppressLint("MissingPermission", "WakelockTimeout")
    private fun begin(r: Pick) {
        if (current != null) return
        remember(r.id)
        ack(r.id, "CAPTURING", null)
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val perm = androidx.core.content.ContextCompat.checkSelfPermission(ctx, android.Manifest.permission.ACCESS_FINE_LOCATION) == android.content.pm.PackageManager.PERMISSION_GRANTED ||
            androidx.core.content.ContextCompat.checkSelfPermission(ctx, android.Manifest.permission.ACCESS_COARSE_LOCATION) == android.content.pm.PackageManager.PERMISSION_GRANTED
        if (!perm) { ack(r.id, "FAILED", "PERMISSION_DENIED"); return }
        val on = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER).filter { try { lm.allProviders.contains(it) && lm.isProviderEnabled(it) } catch (_: Exception) { false } }
        if (on.isEmpty()) { ack(r.id, "FAILED", "LOCATION_DISABLED"); return }
        current = r.id
        best = null
        windowStartNanos = SystemClock.elapsedRealtimeNanos()
        try { wake = (ctx.getSystemService(Context.POWER_SERVICE) as PowerManager).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "adinn:gps-ondemand").apply { acquire(WINDOW_MS + 10_000L) } } catch (_: Exception) {}
        val l = object : LocationListener {
            override fun onLocationChanged(loc: Location) = consider(loc)
            override fun onProviderEnabled(provider: String) {}
            override fun onProviderDisabled(provider: String) {}
            @Deprecated("Deprecated in Java") override fun onStatusChanged(p: String?, s: Int, e: android.os.Bundle?) {}
        }
        listener = l
        try {
            for (p in on) lm.requestLocationUpdates(p, 1000L, 0f, l, Looper.getMainLooper())
        } catch (_: SecurityException) { cleanup(lm); ack(r.id, "FAILED", "PERMISSION_DENIED"); return }
        catch (_: Exception) { cleanup(lm); ack(r.id, "FAILED", "UNKNOWN"); return }
        handler.postDelayed(finish, WINDOW_MS)
    }

    private fun consider(l: Location) {
        if (current == null) return
        if (!l.latitude.isFinite() || !l.longitude.isFinite() || (l.latitude == 0.0 && l.longitude == 0.0) || !l.hasAccuracy()) return
        if (!isFresh(l.elapsedRealtimeNanos, windowStartNanos)) return // a reading taken before the request started is not "current"
        val b = best
        if (b == null || l.accuracy < b.accuracy) best = l
        if (l.provider == LocationManager.GPS_PROVIDER && l.accuracy <= GOOD_M) { handler.removeCallbacks(finish); handler.post(finish) }
    }

    private fun finishWindow() {
        val id = current ?: return
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val l = best
        cleanup(lm)
        if (l == null) { ack(id, "FAILED", "CAPTURE_TIMEOUT"); return }
        if (id.startsWith(FINAL_PREFIX)) { enqueueFinal(id, l); return }
        val o = JSONObject()
            .put("eventId", "ondemand:$id")
            .put("capturedAt", Instant.ofEpochMilli(if (l.time > 0) l.time else System.currentTimeMillis()).toString())
            .put("lat", l.latitude).put("lng", l.longitude).put("accuracy", l.accuracy.toDouble())
            .put("source", "ON_DEMAND").put("captureRequestId", id)
            .put("sessionIds", JSONArray().put(sessionOf(id)))
            .put("captureReason", "ON_DEMAND")
        l.provider?.let { o.put("provider", it.take(30)) }
        o.put("mock", if (Build.VERSION.SDK_INT >= 31) l.isMock else @Suppress("DEPRECATION") l.isFromMockProvider)
        host.enqueue(o.toString()) // persisted before any upload; offline keeps it with its own capture time
    }

    /**
     * The last reading before the automatic End: a normal periodic reading (own capture time, accuracy, mock flag) for every active
     * session, persisted in the inbox before any upload. A reading that is not fresh never gets here (see [isFresh]); with none, nothing
     * is sent and the server uses the last valid reading or reports it unavailable.
     */
    private fun enqueueFinal(id: String, l: Location) {
        val ids = host.sessions()
        if (ids.length() == 0) return
        val o = JSONObject()
            .put("eventId", id)
            .put("capturedAt", Instant.ofEpochMilli(if (l.time > 0) l.time else System.currentTimeMillis()).toString())
            .put("lat", l.latitude).put("lng", l.longitude).put("accuracy", l.accuracy.toDouble())
            .put("source", "PERIODIC").put("sessionIds", ids)
            .put("captureReason", "AUTO_END_FINAL")
        l.provider?.let { o.put("provider", it.take(30)) }
        o.put("mock", if (Build.VERSION.SDK_INT >= 31) l.isMock else @Suppress("DEPRECATION") l.isFromMockProvider)
        host.enqueue(o.toString())
    }

    private val sessionById = mutableMapOf<String, String>()
    private fun sessionOf(id: String) = sessionById.remove(id) ?: ""

    private fun cleanup(lm: LocationManager) {
        handler.removeCallbacks(finish)
        listener?.let { try { lm.removeUpdates(it) } catch (_: Exception) {} }
        listener = null
        try { wake?.let { if (it.isHeld) it.release() } } catch (_: Exception) {}
        wake = null
        current = null
    }

    fun stop() {
        handler.removeCallbacks(finish)
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        listener?.let { try { lm.removeUpdates(it) } catch (_: Exception) {} }
        listener = null
        try { wake?.let { if (it.isHeld) it.release() } } catch (_: Exception) {}
        wake = null
        current = null
        exec.shutdown()
    }

    /** Failure / progress report. Best effort: an offline phone cannot report, and the request then expires on the server. */
    private fun ack(id: String, state: String, reason: String?) {
        if (id.startsWith(FINAL_PREFIX)) return // not an Operations request: nothing to report to
        val base = host.baseUrl().trimEnd('/'); val grant = host.grant()
        if (base.isEmpty() || grant.isEmpty()) return
        val body = JSONObject().put("state", state).apply { if (reason != null) put("reason", reason) }.toString()
        try { exec.execute { try { http("POST", "$base/recce/tracking/capture-requests/$id/ack", grant, body) } catch (_: Exception) {} } } catch (_: Exception) {}
    }

    private fun handledIds(): List<String> {
        val a = try { JSONArray(ctx.getSharedPreferences(TrackingService.PREFS, Context.MODE_PRIVATE).getString("odHandled", "[]")) } catch (_: Exception) { JSONArray() }
        return (0 until a.length()).map { a.getString(it) }
    }

    private fun remember(id: String) {
        val keep = (handledIds() + id).takeLast(30)
        ctx.getSharedPreferences(TrackingService.PREFS, Context.MODE_PRIVATE).edit().putString("odHandled", JSONArray(keep).toString()).apply()
    }

    private fun http(method: String, url: String, grant: String, body: String?): Pair<Int, String> {
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.requestMethod = method
            c.connectTimeout = 15_000
            c.readTimeout = 20_000
            c.setRequestProperty("Authorization", "Bearer $grant")
            if (body != null) { c.doOutput = true; c.setRequestProperty("Content-Type", "application/json"); c.outputStream.use { it.write(body.toByteArray()) } }
            val code = c.responseCode
            val text = (if (code in 200..299) c.inputStream else c.errorStream)?.bufferedReader()?.use { it.readText() } ?: ""
            return code to text
        } finally { c.disconnect() }
    }

    private fun parseTime(s: String): Long = try { Instant.parse(s).toEpochMilli() } catch (_: Exception) { 0L }

    data class Pick(val id: String, val sessionId: String, val expiresAtMs: Long)
    enum class Decision { CAPTURE, EXPIRED, UNKNOWN_SESSION, DUPLICATE, INVALID }

    companion object {
        const val POLL_MS = 45_000L
        const val WINDOW_MS = 25_000L
        const val GOOD_M = 20f
        const val FINAL_PREFIX = "autoend:"
        const val PREF_FINAL_SERVER = "autoEndFinalServer"
        const val PREF_FINAL_CUTOFF = "autoEndFinalCutoffMs"
        const val PREF_FINAL_LEAD = "autoEndFinalLeadMs"
        private const val DAY_MS = 86_400_000L

        /** Pure rule (unit-testable): the first cutoff after [nowMs] at the same daily time as the cutoff the server last sent; 0 = none. */
        @JvmStatic fun nextCachedCutoff(cachedMs: Long, nowMs: Long): Long {
            if (cachedMs <= 0L) return 0L
            if (cachedMs > nowMs) return cachedMs
            return cachedMs + ((nowMs - cachedMs) / DAY_MS + 1) * DAY_MS
        }
        /** The reading window (25 s) must end before the cutoff, so a poll later than this before the cutoff takes none. */
        const val FINAL_MIN_LEFT_MS = 30_000L

        /** Pure rule (unit-testable): is the one final reading before this cutoff due now (inside the lead, not yet taken)? */
        @JvmStatic fun finalDue(cutoffMs: Long, leadMs: Long, nowMs: Long, handled: List<String>): Boolean =
            cutoffMs > 0L && leadMs > 0L && nowMs >= cutoffMs - leadMs && nowMs < cutoffMs - FINAL_MIN_LEFT_MS && "$FINAL_PREFIX$cutoffMs" !in handled

        /** Pure rule (unit-testable): may this request be executed now? Never an expired, repeated, foreign-session or malformed one. */
        @JvmStatic fun decide(r: Pick, nowMs: Long, sessions: JSONArray, handled: List<String>): Decision {
            if (r.id.isEmpty() || r.sessionId.isEmpty() || r.expiresAtMs <= 0L) return Decision.INVALID
            if (r.id in handled) return Decision.DUPLICATE
            if (r.expiresAtMs <= nowMs) return Decision.EXPIRED
            for (i in 0 until sessions.length()) if (sessions.optString(i) == r.sessionId) return Decision.CAPTURE
            return Decision.UNKNOWN_SESSION
        }

        /** A reading counts only when it was taken after the capture window opened (monotonic clock: immune to wall-clock changes). */
        @JvmStatic fun isFresh(readingElapsedNanos: Long, windowStartNanos: Long) = readingElapsedNanos >= windowStartNanos
    }
}
