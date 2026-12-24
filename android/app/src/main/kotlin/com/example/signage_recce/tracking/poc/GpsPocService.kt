package com.example.signage_recce.tracking.poc

import android.Manifest
import android.annotation.SuppressLint
import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import androidx.core.app.NotificationCompat
import com.example.signage_recce.R
import com.example.signage_recce.tracking.motion.Monitoring
import com.example.signage_recce.tracking.motion.MotionConfig
import com.example.signage_recce.tracking.motion.MotionState
import com.example.signage_recce.tracking.motion.MotionStateMachine
import com.example.signage_recce.tracking.motion.MotionStats
import com.example.signage_recce.tracking.motion.Observation
import org.json.JSONObject
import java.io.BufferedWriter
import java.io.File
import java.io.FileWriter
import java.util.UUID

/**
 * PHASE 2 PROOF OF CONCEPT, TEST ONLY. Not part of production tracking and not reachable from the release app: the service is declared
 * (exported, so adb can start it) only in android/app/src/debug/AndroidManifest.xml. It never touches TrackingService, TrackingInbox,
 * TrackingUploader, the tracking grant or any HTTP endpoint; it has no network code at all. Everything it observes is appended, untouched,
 * to files/gps_poc/<session>.jsonl in the app's private storage (pull it with `adb shell run-as`, see docs/recce-development/15-*.md).
 *
 * It exercises the experimental state machine ([MotionStateMachine]) with real location callbacks:
 *   HIGH_ACCURACY  = GPS provider, minTime = moving interval (30 s), or 1 s while a departure is being verified;
 *   LOW_POWER      = NETWORK (60 s) + PASSIVE (piggy-back on other apps' fixes), GPS off.
 * It does not hold a wake lock between callbacks (so Doze / screen-off behaviour is measured honestly), never fabricates a point, and
 * logs interruptions instead of hiding them.
 */
class GpsPocService : Service() {
    private lateinit var lm: LocationManager
    private lateinit var pm: PowerManager
    private val handler = Handler(Looper.getMainLooper())
    private var cfg = MotionConfig()
    private var machine = MotionStateMachine(cfg)
    private var writer: BufferedWriter? = null
    private var sessionId = ""
    private var applied = Monitoring.NONE
    private var appliedFast = false
    private var lastObsElapsed = 0L
    private var silentLogged = false
    private var statPrev: Long? = null
    private val statIntervals = mutableListOf<Long>()
    private val verdicts = HashMap<String, Int>()
    private val accuracyBuckets = IntArray(4) // <=10, <=20, <=50, >50
    private var transitions = 0
    private var observations = 0
    private var startedElapsed = 0L

    private val listener = object : LocationListener {
        override fun onLocationChanged(location: Location) = onLocation(location)
        override fun onProviderEnabled(provider: String) { log("provider", JSONObject().put("provider", provider).put("enabled", true)) }
        override fun onProviderDisabled(provider: String) { log("provider", JSONObject().put("provider", provider).put("enabled", false)) }
        @Deprecated("Deprecated in Java") override fun onStatusChanged(p: String?, s: Int, e: android.os.Bundle?) {}
    }

    private val health = object : Runnable {
        override fun run() {
            healthTick()
            handler.postDelayed(this, HEALTH_MS)
        }
    }

    override fun onCreate() {
        super.onCreate()
        lm = getSystemService(LOCATION_SERVICE) as LocationManager
        pm = getSystemService(POWER_SERVICE) as PowerManager
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        when (intent?.action) {
            ACTION_STOP -> { finish(); return START_NOT_STICKY }
            ACTION_MARK -> { log("mark", JSONObject().put("note", intent.getStringExtra("note") ?: "")); return START_STICKY }
            ACTION_START -> {
                if (writer != null) { log("start_ignored", JSONObject().put("reason", "ALREADY_RUNNING")); return START_STICKY }
                val resume = intent.getBooleanExtra("resume", false) && prefs.getBoolean("active", false)
                cfg = if (resume) loadConfig(prefs) else MotionConfig(
                    movingIntervalMs = intent.getLongExtra("intervalMs", 30_000L),
                    movementThresholdM = intent.getDoubleExtra("threshold", 50.0),
                    stationaryRadiusM = intent.getDoubleExtra("radius", 25.0),
                    stationaryConfirmMs = intent.getLongExtra("confirmMs", 120_000L),
                )
                begin(resume, prefs)
                return START_STICKY
            }
            else -> {
                // Sticky restart after the process was killed: continue the same experiment and record the gap honestly.
                if (writer == null && prefs.getBoolean("active", false)) { cfg = loadConfig(prefs); begin(true, prefs) }
                else if (writer == null) { stopSelf(); return START_NOT_STICKY }
                return START_STICKY
            }
        }
    }

    /* ------------------------------------------------ session ------------------------------------------------ */

    private fun begin(resume: Boolean, prefs: android.content.SharedPreferences) {
        startForegroundNow()
        sessionId = if (resume) prefs.getString("sessionId", null) ?: newSessionId() else newSessionId()
        val dir = File(filesDir, "gps_poc").apply { mkdirs() }
        writer = BufferedWriter(FileWriter(File(dir, "$sessionId.jsonl"), true))
        machine = MotionStateMachine(cfg)
        startedElapsed = SystemClock.elapsedRealtime()
        lastObsElapsed = startedElapsed
        prefs.edit().putBoolean("active", true).putString("sessionId", sessionId)
            .putString("cfg", "${cfg.movingIntervalMs}|${cfg.movementThresholdM}|${cfg.stationaryRadiusM}|${cfg.stationaryConfirmMs}").apply()
        if (resume) {
            val lastBeat = prefs.getLong("lastBeatWall", 0L)
            val boot = prefs.getInt("bootCount", -1)
            val now = System.currentTimeMillis()
            val cause = if (boot >= 0 && boot != bootCount()) "DEVICE_REBOOTED" else "PROCESS_KILLED_OR_FORCE_STOPPED_OR_UNKNOWN"
            log("interruption_detected", JSONObject().put("fromWallMs", lastBeat).put("toWallMs", now).put("gapMs", if (lastBeat > 0) now - lastBeat else JSONObject.NULL).put("cause", cause)
                .put("note", "Cause is inferred (boot count / missing heartbeat); Android does not say why the process ended."))
            logTransition(machine.interrupt(MotionState.INTERRUPTED, cause), "INTERRUPTED")
        } else {
            log("session_start", deviceInfo())
        }
        beat()
        if (resume) tryResume() else applyMonitoring(machine.monitoring, false)
        handler.removeCallbacks(health)
        handler.postDelayed(health, HEALTH_MS)
    }

    private fun finish() {
        if (writer != null) {
            val s = MotionStats.summarize(statIntervals)
            log("summary", JSONObject()
                .put("durationMs", SystemClock.elapsedRealtime() - startedElapsed)
                .put("observations", observations).put("transitions", transitions)
                .put("verdicts", JSONObject(verdicts as Map<*, *>))
                .put("highAccuracyIntervals", JSONObject().put("count", s.count).put("medianMs", s.medianMs ?: JSONObject.NULL).put("p90Ms", s.p90Ms ?: JSONObject.NULL).put("maxMs", s.maxMs ?: JSONObject.NULL))
                .put("accuracyBuckets", JSONObject().put("le10", accuracyBuckets[0]).put("le20", accuracyBuckets[1]).put("le50", accuracyBuckets[2]).put("gt50", accuracyBuckets[3])))
        }
        getSharedPreferences(PREFS, MODE_PRIVATE).edit().putBoolean("active", false).apply()
        teardown()
        stopSelf()
    }

    private fun teardown() {
        handler.removeCallbacksAndMessages(null)
        try { lm.removeUpdates(listener) } catch (_: Exception) {}
        try { writer?.close() } catch (_: Exception) {}
        writer = null
        applied = Monitoring.NONE
    }

    override fun onDestroy() {
        // Not a clean finish(): prefs stay "active" so the next start can report the interruption.
        teardown()
        super.onDestroy()
    }

    /* ------------------------------------------------ monitoring ------------------------------------------------ */

    @SuppressLint("MissingPermission")
    private fun applyMonitoring(mode: Monitoring, fast: Boolean) {
        try { lm.removeUpdates(listener) } catch (_: Exception) {}
        statPrev = null
        try {
            when (mode) {
                Monitoring.HIGH_ACCURACY -> {
                    if (!lm.allProviders.contains(LocationManager.GPS_PROVIDER)) throw IllegalStateException("NO_GPS_PROVIDER")
                    lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, if (fast) 1_000L else cfg.movingIntervalMs, 0f, listener, Looper.getMainLooper())
                }
                Monitoring.LOW_POWER -> {
                    if (lm.allProviders.contains(LocationManager.NETWORK_PROVIDER)) lm.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, cfg.lowPowerIntervalMs, 0f, listener, Looper.getMainLooper())
                    if (lm.allProviders.contains(LocationManager.PASSIVE_PROVIDER)) lm.requestLocationUpdates(LocationManager.PASSIVE_PROVIDER, 0L, 0f, listener, Looper.getMainLooper())
                }
                Monitoring.STATIONARY_SAMPLING, Monitoring.NONE -> {} // v2 profile only; the PoC always runs the v1 config
            }
            applied = mode
            appliedFast = fast
            log("monitoring_applied", JSONObject().put("mode", mode.name).put("fast", fast).put("requestedIntervalMs", requestedInterval()))
        } catch (e: SecurityException) {
            applied = Monitoring.NONE
            interruptWith(MotionState.PERMISSION_DENIED, "SECURITY_EXCEPTION")
        } catch (e: Exception) {
            applied = Monitoring.NONE
            interruptWith(MotionState.GPS_UNAVAILABLE, e.javaClass.simpleName + ":" + (e.message ?: ""))
        }
    }

    private fun requestedInterval(): Long = when (applied) {
        Monitoring.HIGH_ACCURACY -> if (appliedFast) 1_000L else cfg.movingIntervalMs
        Monitoring.LOW_POWER -> cfg.lowPowerIntervalMs
        Monitoring.STATIONARY_SAMPLING, Monitoring.NONE -> 0L
    }

    private fun interruptWith(kind: MotionState, reason: String) {
        try { lm.removeUpdates(listener) } catch (_: Exception) {}
        applied = Monitoring.NONE
        logTransition(machine.interrupt(kind, reason), kind.name)
    }

    private fun tryResume() {
        val ok = permission() == "FINE" && (gpsOn() || netOn())
        if (!ok) {
            if (machine.state == MotionState.INTERRUPTED) {
                val kind = if (permission() != "FINE") MotionState.PERMISSION_DENIED else MotionState.GPS_UNAVAILABLE
                logTransition(machine.interrupt(kind, "STILL_UNAVAILABLE_AT_RESUME"), kind.name)
            }
            return
        }
        logTransition(machine.resume(), "RESUMED")
        applyMonitoring(machine.monitoring, false)
    }

    /* ------------------------------------------------ callbacks ------------------------------------------------ */

    private fun onLocation(l: Location) {
        val arrival = SystemClock.elapsedRealtime()
        val fixElapsed = l.elapsedRealtimeNanos / 1_000_000L
        val o = Observation(
            eventId = "poc-" + UUID.randomUUID().toString().take(8), elapsedMs = fixElapsed, wallMs = l.time,
            lat = l.latitude, lng = l.longitude, accuracy = if (l.hasAccuracy()) l.accuracy.toDouble() else Double.NaN, provider = l.provider ?: "unknown",
        )
        observations++
        silentLogged = false
        val sincePrev = arrival - lastObsElapsed
        lastObsElapsed = arrival
        if (applied == Monitoring.HIGH_ACCURACY && !appliedFast) {
            statPrev?.let { statIntervals += fixElapsed - it }
            statPrev = fixElapsed
        } else statPrev = null
        val r = machine.onObservation(o)
        verdicts.merge(r.verdict.name, 1, Int::plus)
        if (o.accuracy.isFinite()) accuracyBuckets[if (o.accuracy <= 10) 0 else if (o.accuracy <= 20) 1 else if (o.accuracy <= 50) 2 else 3]++
        // The ORIGINAL observation is logged exactly as received; the verdict is a separate field.
        val j = JSONObject()
            .put("eventId", o.eventId).put("deviceTs", l.time).put("fixElapsedMs", fixElapsed)
            .put("lat", l.latitude).put("lng", l.longitude).put("accuracy", if (l.hasAccuracy()) l.accuracy.toDouble() else JSONObject.NULL).put("provider", l.provider ?: JSONObject.NULL)
            .put("isMock", if (Build.VERSION.SDK_INT >= 31) l.isMock else @Suppress("DEPRECATION") l.isFromMockProvider)
            .put("callbackDelayMs", arrival - fixElapsed).put("sincePreviousObservationMs", sincePrev)
            .put("verdict", r.verdict.name).put("reason", r.reason)
            .put("distFromAcceptedM", r.distFromAcceptedM ?: JSONObject.NULL).put("distFromAnchorM", r.distFromAnchorM ?: JSONObject.NULL)
            .put("transition", r.transition ?: JSONObject.NULL).put("suspectEventId", r.suspectEventId ?: JSONObject.NULL)
            .put("movementDetectedAtElapsedMs", machine.movementDetectedAtElapsedMs ?: JSONObject.NULL)
            .put("movementFirstEvidenceAtElapsedMs", machine.movementFirstEvidenceAtElapsedMs ?: JSONObject.NULL)
        log("obs", j)
        if (r.transition != null) { transitions++; log("transition", JSONObject().put("transition", r.transition).put("trigger", o.eventId).put("reason", r.reason)) }
        if (r.monitoring != applied || r.fastSampling != appliedFast) applyMonitoring(r.monitoring, r.fastSampling)
    }

    private fun healthTick() {
        val now = SystemClock.elapsedRealtime()
        machine.onTick(now)?.let { logTransition(it, "TIMER"); transitions++ }
        val perm = permission()
        val st = machine.state
        if (perm != "FINE" && st != MotionState.PERMISSION_DENIED) {
            interruptWith(MotionState.PERMISSION_DENIED, if (perm == "COARSE_ONLY") "APPROXIMATE_LOCATION_ONLY" else "PERMISSION_REVOKED")
        } else if (perm == "FINE") {
            when {
                st == MotionState.PERMISSION_DENIED -> tryResume()
                applied == Monitoring.HIGH_ACCURACY && !gpsOn() && st != MotionState.GPS_UNAVAILABLE -> interruptWith(MotionState.GPS_UNAVAILABLE, "GPS_PROVIDER_DISABLED")
                st == MotionState.GPS_UNAVAILABLE && gpsOn() -> tryResume()
            }
        }
        // Scheduling evidence: a callback that does not arrive is recorded, never replaced by an invented point.
        val silent = now - lastObsElapsed
        val expected = if (applied == Monitoring.LOW_POWER) cfg.lowPowerIntervalMs else cfg.movingIntervalMs
        if (applied != Monitoring.NONE && silent > expected * 3 && !silentLogged) {
            silentLogged = true
            log("no_callback", JSONObject().put("silentMs", silent).put("expectedIntervalMs", expected).put("note", "No location callback; nothing was fabricated."))
        }
        if (now - lastBeatAt >= BEAT_MS) beat()
    }

    private var lastBeatAt = 0L
    private fun beat() {
        lastBeatAt = SystemClock.elapsedRealtime()
        getSharedPreferences(PREFS, MODE_PRIVATE).edit().putLong("lastBeatWall", System.currentTimeMillis()).putInt("bootCount", bootCount()).apply()
        log("heartbeat", JSONObject())
    }

    /* ------------------------------------------------ logging ------------------------------------------------ */

    private fun logTransition(text: String, to: String) {
        transitions++
        log("transition", JSONObject().put("transition", text).put("to", to))
    }

    private fun log(type: String, extra: JSONObject) {
        val w = writer ?: return
        try {
            val j = JSONObject()
                .put("type", type).put("pocSession", sessionId)
                .put("loggedWallMs", System.currentTimeMillis()).put("elapsedRealtimeMs", SystemClock.elapsedRealtime())
                .put("state", machine.state.name).put("monitoring", applied.name).put("captureIntervalMs", requestedInterval())
                .put("permission", permission()).put("gpsEnabled", gpsOn()).put("networkEnabled", netOn())
                .put("appLifecycle", importance()).put("batteryPct", battery())
                .put("powerSave", pm.isPowerSaveMode).put("deviceIdle", if (Build.VERSION.SDK_INT >= 23) pm.isDeviceIdleMode else false)
            val keys = extra.keys()
            while (keys.hasNext()) { val k = keys.next(); j.put(k, extra.get(k)) }
            w.write(j.toString()); w.newLine(); w.flush()
        } catch (_: Exception) { /* a failing log must never change tracking behaviour */ }
    }

    private fun deviceInfo() = JSONObject()
        .put("manufacturer", Build.MANUFACTURER).put("model", Build.MODEL).put("sdk", Build.VERSION.SDK_INT).put("release", Build.VERSION.RELEASE)
        .put("movingIntervalMs", cfg.movingIntervalMs).put("movementThresholdM", cfg.movementThresholdM)
        .put("stationaryRadiusM", cfg.stationaryRadiusM).put("stationaryConfirmMs", cfg.stationaryConfirmMs)
        .put("maxAccuracyM", cfg.maxAccuracyM).put("lowPowerIntervalMs", cfg.lowPowerIntervalMs)
        .put("ignoresBatteryOptimizations", pm.isIgnoringBatteryOptimizations(packageName))
        .put("note", "TEST SESSION: local log only, never uploaded, not a project session.")

    /* ------------------------------------------------ device state ------------------------------------------------ */

    private fun permission(): String = when {
        checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED -> "FINE"
        checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED -> "COARSE_ONLY"
        else -> "DENIED"
    }

    private fun gpsOn() = try { lm.isProviderEnabled(LocationManager.GPS_PROVIDER) } catch (_: Exception) { false }
    private fun netOn() = try { lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) } catch (_: Exception) { false }
    private fun battery() = try { (getSystemService(BATTERY_SERVICE) as BatteryManager).getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) } catch (_: Exception) { -1 }
    private fun bootCount() = try { Settings.Global.getInt(contentResolver, Settings.Global.BOOT_COUNT, -1) } catch (_: Exception) { -1 }

    /** What the OS says about this process (the Flutter UI state is not visible from a service): FOREGROUND means an app screen is showing. */
    private fun importance(): String = try {
        val info = ActivityManager.RunningAppProcessInfo()
        ActivityManager.getMyMemoryState(info)
        when {
            info.importance <= 100 -> "UI_FOREGROUND"
            info.importance <= 125 -> "FOREGROUND_SERVICE_ONLY"
            info.importance <= 230 -> "VISIBLE_OR_PERCEPTIBLE"
            info.importance <= 300 -> "BACKGROUND_SERVICE"
            else -> "CACHED"
        }
    } catch (_: Exception) { "UNKNOWN" }

    private fun loadConfig(p: android.content.SharedPreferences): MotionConfig {
        val parts = (p.getString("cfg", "") ?: "").split("|")
        return try { MotionConfig(parts[0].toLong(), parts[1].toDouble(), parts[2].toDouble(), parts[3].toLong()) } catch (_: Exception) { MotionConfig() }
    }

    private fun newSessionId() = "poc-" + java.text.SimpleDateFormat("yyyyMMdd-HHmmss", java.util.Locale.US).format(java.util.Date()) + "-" + Build.MODEL.replace(Regex("[^A-Za-z0-9]"), "")

    private fun startForegroundNow() {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) nm.createNotificationChannel(NotificationChannel(CH, "GPS PoC (test only)", NotificationManager.IMPORTANCE_LOW))
        val n: Notification = NotificationCompat.Builder(this, CH)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("GPS PoC TEST SESSION")
            .setContentText("Local experiment only. Not a project session; nothing is uploaded.")
            .setOngoing(true).build()
        try {
            if (Build.VERSION.SDK_INT >= 29) startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION) else startForeground(NOTIF_ID, n)
        } catch (e: Exception) {
            // Recorded honestly: Android 12+ refuses a foreground start from the background, 14+ refuses the location type without permission.
            log("foreground_start_failed", JSONObject().put("error", e.javaClass.simpleName))
        }
    }

    companion object {
        const val ACTION_START = "com.example.signage_recce.poc.START"
        const val ACTION_STOP = "com.example.signage_recce.poc.STOP"
        const val ACTION_MARK = "com.example.signage_recce.poc.MARK"
        private const val PREFS = "gps_poc"
        private const val CH = "gps_poc"
        private const val NOTIF_ID = 7301
        private const val HEALTH_MS = 5_000L
        private const val BEAT_MS = 60_000L
    }
}
