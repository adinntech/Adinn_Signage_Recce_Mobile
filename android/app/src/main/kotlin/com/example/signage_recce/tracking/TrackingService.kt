package com.example.signage_recce.tracking

import com.example.signage_recce.tracking.motion.EvaluationWindow
import com.example.signage_recce.tracking.motion.StationarySummaryBuilder

import android.Manifest
import android.annotation.SuppressLint
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.example.signage_recce.MainActivity
import com.example.signage_recce.R
import com.example.signage_recce.tracking.motion.CaptureMode
import com.example.signage_recce.tracking.motion.CheckpointScheduler
import com.example.signage_recce.tracking.motion.CaptureTiming
import com.example.signage_recce.tracking.motion.Decision
import com.example.signage_recce.tracking.motion.MotionCapture
import com.example.signage_recce.tracking.motion.MotionConfig
import com.example.signage_recce.tracking.motion.MotionState
import com.example.signage_recce.tracking.motion.Monitoring
import com.example.signage_recce.tracking.motion.MotionStopStore
import com.example.signage_recce.tracking.motion.StopSaver
import com.example.signage_recce.tracking.motion.Observation
import com.example.signage_recce.tracking.motion.ReadingFilter
import com.example.signage_recce.tracking.motion.Verdict
import com.example.signage_recce.tracking.motion.StateNotes
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.roundToInt
import java.util.UUID

/**
 * ONE foreground location service per device. It serves every active project session of the signed-in person at once, shows one
 * persistent notification, and keeps running when the app is minimised, the screen locks or the app is swiped from recents (Android
 * and phone makers may still stop it: Force Stop, battery savers). It only runs while at least one session is active: Flutter starts
 * it with the session ids and stops it when none is left. It never asks for "Allow all the time" and never starts a session.
 *
 * Capture: every [intervalMs] (10 min) ONE acquisition window (max [ACQ_MS]) asks GPS + network for fresh readings and keeps the most
 * accurate one; it ends early at [GOOD_M] metres. Readings older than [MAX_AGE_MS] (cached) are refused. The ticks come from a Handler
 * with an inexact AlarmManager backstop (no exact-alarm permission), so Doze cannot hold the schedule for long.
 *
 * Every point is stamped with the session ids active WHEN it was taken and persisted in [TrackingInbox] before any upload. With a
 * tracking permission ("grant") from the app, [TrackingUploader] sends the queue from here, so the web sees new points without the
 * app screen. Without one, Flutter takes the queue over when the app opens (hand-over drain), never both.
 *
 * Capture mode ([CaptureMode]): INTERVAL (default) is the window capture above, unchanged. MOTION keeps location updates running (30 s
 * GPS + network while moving, 60 s network-only low power while stationary) and passes every reading through [MotionCapture]; only a
 * recording outcome (first reading, or >= 50 m from the last recorded point) is stored and uploaded. While stationary a status-only
 * heartbeat is noted every 5 minutes in a separate file ([TrackingHeartbeats]); it is never a point and never uploaded as one.
 */
class TrackingService : Service(), TrackingUploader.Listener {
    private lateinit var lm: LocationManager
    private lateinit var uploader: TrackingUploader
    private val handler = Handler(Looper.getMainLooper())
    private var user = ""
    private var deviceId = ""
    private var baseUrl = ""
    private var grant = ""
    private var intervalMs = 10 * 60_000L
    private var sessions = JSONArray()
    private var lastAcqAt = 0L
    private var lastFixAt = 0L
    private var startedAt = 0L
    private var captureAlerted = false
    private var syncAlerted = false
    private var faultReason: String? = null
    private var acquiring = false
    private var best: Location? = null
    private var wake: PowerManager.WakeLock? = null
    private var failures = 0
    private var netCb: ConnectivityManager.NetworkCallback? = null
    private var mode = CaptureMode.INTERVAL
    /** The mode whose capture loop is running now (null = none); a START with another mode switches the loop. */
    private var appliedMode: CaptureMode? = null
    private var motion: MotionCapture? = null
    private var motionApplied = Monitoring.NONE
    private var lastObservedAt = 0L
    /** Last usable MOTION reading as Android gave it (with its event id): stored when the engine names it as the stay point of a departure. */
    private var lastValid: Pair<String, Location>? = null
    private var lastHeartbeatAt = 0L
    /** Phase 3e diagnostics of the current MOTION run (status only; reset when a capture loop starts). */
    private var acceptedCount = 0
    private var rejectedCount = 0
    private var skippedCount = 0
    /** Last confirmed motion state reported in a status note (Period View); reset when a capture loop starts. */
    private var lastNoteState: String? = null
    /** Server-issued tracking config version (1 = original rules, 2 = 25 m / 20 s stationary sampling). Unknown = 1. */
    private var configVersion = 1
    private var appliedVersion = 1
    /** v2: newest stationary sample (event id + reading) not yet sent as a STAY_UPDATE point. */
    private var lastStay: Pair<String, Location>? = null
    /** Phase 3 heartbeat fields (time + accuracy only): newest reading of any quality, and the accuracy of the last usable one. */
    private var lastReadingAt = 0L
    private var lastReadingAcc: Double? = null
    private var lastValidAcc: Double? = null
    /** Phase 4: the confirmed stop being summarised (null = not stationary). */
    private var summary: StationarySummaryBuilder? = null
    /** Phase 6 (config v3): best reading of the current 30 s movement window while GPS runs at 10 s. */
    private var evalWindow: EvaluationWindow<Pair<Observation, Location>>? = null
    /** Config v4: one reading per 10 s out of GPS + network; null for older versions. */
    private var readingFilter: ReadingFilter? = null
    /** Config v4: the stop the raw readings are numbered in, and the number of the newest one. */
    private var rawEpisode: String? = null
    private var rawSeq = 0
    /** v2: elapsed time the stay-update clock runs from (stop confirmation or last stay update); 0 = not stationary. */
    private var stayUpdateBase = 0L
    /** Wall time of the last 10-minute safety reconciliation. */
    private var lastReconcileAt = 0L
    /**
     * All tracking file writes run here, in submission order, off the main thread (location callbacks run on the main looper). A
     * record that cannot be written stays in memory (bounded) and is written first next time; the trouble is shown in the status.
     */
    private val disk = TrackingDiskWriter(onHealth = { h -> noteStorage(h) })

    private val motionListener = object : LocationListener {
        override fun onLocationChanged(l: Location) = onMotionLocation(l)
        override fun onProviderEnabled(provider: String) {}
        override fun onProviderDisabled(provider: String) {}
        @Deprecated("Deprecated in Java") override fun onStatusChanged(p: String?, s: Int, e: android.os.Bundle?) {}
    }

    /** MOTION health tick: stop confirmation by timer, heartbeat, loop alive mark, GPS / permission state. Never reads a location. */
    private val motionTick = object : Runnable {
        override fun run() {
            motionHealth()
            handler.postDelayed(this, MOTION_TICK_MS)
        }
    }

    private val acqListener = object : LocationListener {
        override fun onLocationChanged(l: Location) = consider(l)
        override fun onProviderEnabled(provider: String) {}
        override fun onProviderDisabled(provider: String) {}
        @Deprecated("Deprecated in Java") override fun onStatusChanged(p: String?, s: Int, e: android.os.Bundle?) {}
    }

    private val tick = object : Runnable {
        override fun run() {
            acquire()
            handler.postDelayed(this, intervalMs)
        }
    }

    private val finishAcq = Runnable { finishAcquisition() }

    private val watchdog = object : Runnable {
        override fun run() {
            check()
            handler.postDelayed(this, 60_000L)
        }
    }

    /** True while a failed upload waits for its backoff retry (heartbeat uploads then wait for that retry too). */
    private var retryScheduled = false
    private val retry = Runnable { retryScheduled = false; upload() }

    /** Operations "Current Location": polls for a manual request and answers it through the same queue. Independent of the periodic tick. */
    private lateinit var onDemand: OnDemandCapture
    private val capturePoll = object : Runnable {
        override fun run() {
            onDemand.poll()
            handler.postDelayed(this, OnDemandCapture.POLL_MS)
        }
    }

    override fun onCreate() {
        super.onCreate()
        running = true
        TrackingCrypto.ensure() // Phase 4: queue lines are encrypted at rest (plain JSON when the Keystore is not usable)
        lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        uploader = TrackingUploader(applicationContext, this)
        onDemand = OnDemandCapture(applicationContext, object : OnDemandCapture.Host {
            override fun user() = user
            override fun baseUrl() = baseUrl
            override fun grant() = grant
            override fun deviceId() = deviceId
            override fun sessions() = sessions
            override fun enqueue(line: String) { handler.post { appendQueued(line) } }
        })
        channels()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        // State of the previous run, read BEFORE a Start command overwrites it: used to report an interruption honestly.
        val wasActive = prefs.getBoolean("active", false)
        val prevUser = prefs.getString("user", "") ?: ""
        val prevTick = prefs.getLong("tickAt", 0L)
        val prevMode = CaptureMode.parse(prefs.getString("captureMode", null))
        val prevInterval = prefs.getLong("intervalMs", intervalMs)
        when (intent?.action) {
            ACTION_STOP -> { stopTracking(); return START_NOT_STICKY }
            ACTION_TICK -> if (user.isNotEmpty()) {
                // Alarm backstop: only acts when the Handler tick was held back (Doze). After a process restart (user empty) it
                // falls through and the saved configuration starts the service again.
                if (mode == CaptureMode.MOTION) motionBackstop()
                else if (SystemClock.elapsedRealtime() - lastAcqAt > intervalMs * 8 / 10) acquire()
                scheduleAlarm()
                reconcile()
                // Phase 3e: heartbeats still waiting on the phone (e.g. written while the Handler was held back) leave now.
                uploadPendingHeartbeats()
                return START_STICKY
            }
            ACTION_START -> {
                // Config is persisted so a system restart (intent == null) continues with the same sessions. The grant is a scoped,
                // revocable upload permission (not a login token), kept in this app's private preferences only while tracking runs.
                prefs.edit()
                    .putBoolean("active", true)
                    .putString("user", intent.getStringExtra("user") ?: "")
                    .putString("deviceId", intent.getStringExtra("deviceId") ?: "")
                    .putString("baseUrl", intent.getStringExtra("baseUrl") ?: "")
                    .putString("grant", intent.getStringExtra("grant") ?: "")
                    .putBoolean("needsGrant", false)
                    .putLong("intervalMs", intent.getLongExtra("intervalMs", intervalMs))
                    .putString("captureMode", CaptureMode.parse(intent.getStringExtra("captureMode")).name)
                    .putInt("configVersion", intent.getIntExtra("configVersion", 1))
                    .putString("sessions", intent.getStringExtra("sessions") ?: "[]")
                    .apply()
            }
        }
        if (!prefs.getBoolean("active", false)) {
            stopSelf()
            return START_NOT_STICKY
        }
        val firstRun = user.isEmpty()
        user = prefs.getString("user", "") ?: ""
        deviceId = prefs.getString("deviceId", "") ?: ""
        baseUrl = prefs.getString("baseUrl", "") ?: ""
        grant = prefs.getString("grant", "") ?: ""
        mode = CaptureMode.parse(prefs.getString("captureMode", null))
        configVersion = prefs.getInt("configVersion", 1)
        intervalMs = CaptureTiming.intervalMs(mode, prefs.getLong("intervalMs", intervalMs))
        sessions = try { JSONArray(prefs.getString("sessions", "[]")) } catch (_: Exception) { JSONArray() }
        if (sessions.length() == 0 || user.isEmpty()) {
            stopTracking()
            return START_NOT_STICKY
        }
        startForegroundNow()
        if (startedAt == 0L) {
            startedAt = System.currentTimeMillis(); lastFixAt = prefs.getLong("lastFixAt", 0L)
            prefs.edit().putLong("serviceStartedAt", startedAt).apply() // diagnostics: when this service run began
        }
        if (firstRun) {
            reportInterruption(wasActive && prevUser == user, prevTick, prevMode, CaptureTiming.intervalMs(prevMode, prevInterval))
            startCapture()
            handler.removeCallbacks(watchdog)
            handler.postDelayed(watchdog, 60_000L)
            scheduleAlarm()
            listenNetwork()
            handler.removeCallbacks(capturePoll)
            handler.postDelayed(capturePoll, OnDemandCapture.POLL_MS)
            TrackingWatchdogJob.schedule(this) // brings the service back if Android ends the process while sessions are active
        } else if (appliedMode != mode || (mode == CaptureMode.MOTION && appliedVersion != configVersion)) {
            // The app asked for the other mode while tracking runs: only the capture loop changes (sessions, queue, upload stay).
            stopCapture()
            startCapture()
            scheduleAlarm()
        }
        upload()
        return START_STICKY
    }

    /* ------------------------------------------------ capture ------------------------------------------------ */

    private fun gpsOn() = try { lm.isProviderEnabled(LocationManager.GPS_PROVIDER) } catch (_: Exception) { false }
    private fun netOn() = try { lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) } catch (_: Exception) { false }

    private fun hasPermission() =
        ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
            ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    private fun ageMs(l: Location) = (SystemClock.elapsedRealtimeNanos() - l.elapsedRealtimeNanos) / 1_000_000L

    @SuppressLint("MissingPermission", "WakelockTimeout")
    private fun acquire() {
        if (acquiring) return
        lastAcqAt = SystemClock.elapsedRealtime()
        // Wall-clock heartbeat of the capture loop (survives process death): a long silence is reported when the service runs again.
        // lastMonitorAt (diagnostics): an acquisition window really starts now (same write as the loop mark, no extra disk write).
        val tickNow = System.currentTimeMillis()
        getSharedPreferences(PREFS, MODE_PRIVATE).edit().putLong("tickAt", tickNow).putLong("lastMonitorAt", tickNow).apply()
        if (!hasPermission()) { fault("PERMISSION_DENIED"); return }
        if (!gpsOn() && !netOn()) { fault("GPS_DISABLED"); return }
        acquiring = true
        best = null
        try {
            wake = (getSystemService(POWER_SERVICE) as PowerManager).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "adinn:gps-acquire").apply { acquire(ACQ_MS + 15_000L) }
        } catch (_: Exception) {}
        try {
            for (p in listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)) {
                if (lm.allProviders.contains(p) && lm.isProviderEnabled(p)) lm.requestLocationUpdates(p, 1000L, 0f, acqListener, Looper.getMainLooper())
            }
        } catch (_: SecurityException) {
            acquiring = false; release(); fault("PERMISSION_DENIED"); return
        } catch (_: Exception) {
            acquiring = false; release(); fault("SERVICE_INTERRUPTED"); return
        }
        handler.postDelayed(finishAcq, ACQ_MS)
    }

    /** Keeps the most accurate FRESH reading; a good GPS reading ends the window early. */
    private fun consider(l: Location) {
        if (!acquiring) return
        if (!l.latitude.isFinite() || !l.longitude.isFinite() || (l.latitude == 0.0 && l.longitude == 0.0)) return
        if (!l.hasAccuracy() || ageMs(l) > MAX_AGE_MS) return
        val b = best
        if (b == null || l.accuracy < b.accuracy) best = l
        if (l.provider == LocationManager.GPS_PROVIDER && l.accuracy <= GOOD_M) {
            handler.removeCallbacks(finishAcq)
            handler.post(finishAcq)
        }
    }

    @SuppressLint("MissingPermission")
    private fun finishAcquisition() {
        if (!acquiring) return
        acquiring = false
        try { lm.removeUpdates(acqListener) } catch (_: Exception) {}
        var l = best
        if (l == null) {
            // A cached reading is used only when it is itself fresh (never an old position presented as current).
            l = try {
                listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER).mapNotNull { if (lm.allProviders.contains(it)) lm.getLastKnownLocation(it) else null }
                    .filter { it.hasAccuracy() && ageMs(it) <= MAX_AGE_MS }.minByOrNull { it.accuracy }
            } catch (_: Exception) { null }
        }
        release()
        if (l == null) {
            fault(if (!gpsOn() && !netOn()) "GPS_DISABLED" else "TIMEOUT") // GPS on but no fix in the window: a capture failure
            return
        }
        record(l, if (best == null) "SCHEDULED" else if (l.provider == LocationManager.GPS_PROVIDER && l.accuracy <= GOOD_M) "SCHEDULED" else "REFINED")
    }

    private fun release() {
        try { wake?.let { if (it.isHeld) it.release() } } catch (_: Exception) {}
        wake = null
    }

    private fun record(l: Location, reason: String, eventId: String = "$deviceId-n-${UUID.randomUUID()}", motionState: String? = null) {
        val now = System.currentTimeMillis()
        lastFixAt = now
        captureAlerted = false
        faultReason = null
        getSharedPreferences(PREFS, MODE_PRIVATE).edit().putLong("lastFixAt", now).remove("fault").apply()
        val o = JSONObject()
            .put("eventId", eventId)
            .put("capturedAt", java.time.Instant.ofEpochMilli(if (l.time > 0) l.time else now).toString())
            .put("lat", l.latitude)
            .put("lng", l.longitude)
            .put("accuracy", l.accuracy.toDouble())
            .put("source", "PERIODIC")
            .put("sessionIds", sessions)
            .put("fixAgeMs", ageMs(l).coerceIn(0, MAX_FIX_AGE_MS))
            .put("captureReason", reason)
        l.provider?.let { o.put("provider", it.take(30)) }
        if (l.hasSpeed()) o.put("speed", l.speed.toDouble().coerceIn(0.0, 300.0))
        if (l.hasBearing()) o.put("bearing", l.bearing.toDouble().coerceIn(0.0, 360.0))
        val mock = if (Build.VERSION.SDK_INT >= 31) l.isMock else @Suppress("DEPRECATION") l.isFromMockProvider
        o.put("mock", mock)
        // Local diagnostics (never uploaded): when the point entered the queue on this phone.
        o.put("queuedAt", now)
        if (mode == CaptureMode.MOTION) {
            o.put("captureMode", CaptureMode.MOTION.name)
            motion?.let { o.put("motionState", motionState ?: it.backendState()) }
            o.put("configVersion", configVersion) // sent only to a server that announced it (Phase 4+ capabilities)
        }
        appendQueued(o.toString())
    }

    /** Queue write on the disk thread (order kept), then the upload starts on the main thread as before. */
    private fun appendQueued(line: String) {
        disk.appendRecord(user, line, { u, l -> TrackingInbox.append(this, u, l) }) { handler.post { upload() } }
    }

    /**
     * Status only (called on the disk thread; SharedPreferences is thread-safe): the queue file cannot be written now (records wait in
     * memory) / works again; records given up after a long storage failure are counted with their first and last event id (evidence,
     * kept as diagnostics; never cleared automatically). Never shown as a GPS problem.
     */
    private fun noteStorage(h: TrackingDiskWriter.Health) {
        val e = getSharedPreferences(PREFS, MODE_PRIVATE).edit()
        if (h.ok) e.remove("storageError").remove("storageWaiting") else e.putString("storageError", "STORAGE_WRITE_FAILED").putInt("storageWaiting", h.waiting)
        if (h.lostCount > 0) e.putInt("storageLost", h.lostCount).putString("storageFirstLostId", h.firstLostId).putString("storageLastLostId", h.lastLostId)
        if (h.skippedJobs > 0) e.putInt("storageSkippedLocal", h.skippedJobs)
        e.apply()
    }

    private fun fault(reason: String, atMs: Long = System.currentTimeMillis()) {
        getSharedPreferences(PREFS, MODE_PRIVATE).edit().putString("fault", reason).apply()
        if (faultReason == reason) return
        faultReason = reason
        val o = JSONObject()
            .put("kind", "fault")
            .put("eventId", "$deviceId-nf-${UUID.randomUUID()}")
            .put("at", java.time.Instant.ofEpochMilli(atMs).toString())
            .put("reason", reason)
            .put("sessionIds", sessions)
        appendQueued(o.toString())
    }

    /**
     * The capture loop of the SAME person was silent for much longer than its interval (the process or the service was stopped by
     * Android / the phone maker, and nothing ran): one SERVICE_INTERRUPTED fault is stored, dated when the first capture was missed.
     * No location is made up for the silent period. The interruption is remembered for the status screen until a new point arrives.
     */
    private fun reportInterruption(sameRun: Boolean, prevTick: Long, prevMode: CaptureMode, prevIntervalMs: Long) {
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        if (!sameRun || prevTick <= 0L) { prefs.edit().putLong("tickAt", System.currentTimeMillis()).apply(); return }
        val now = System.currentTimeMillis()
        // Judged with the rules of the loop that was silent (the previous run's mode), not the newly requested one.
        if (!CaptureTiming.interrupted(prevMode, prevTick, now, prevIntervalMs)) return
        val from = CaptureTiming.missedFromMs(prevMode, prevTick, prevIntervalMs)
        prefs.edit().putLong("interruptedFrom", from).putLong("interruptedTo", now).apply()
        fault("SERVICE_INTERRUPTED", from)
        faultReason = null // the capture restarts now; a later real fault must still be reported
    }

    /* ------------------------------------------------ capture loop per mode ------------------------------------------------ */

    private fun startCapture() {
        appliedMode = mode
        if (mode == CaptureMode.MOTION) {
            appliedVersion = configVersion
            val m = MotionCapture(MotionConfig.forVersion(configVersion))
            motion = m
            lastStay = null; stayUpdateBase = 0L
            loadCheckpoints(); if (checkpoints.active && appliedVersion < CheckpointScheduler.MIN_CONFIG_VERSION) { checkpoints.end(); saveCheckpoints() }
            summary = null; lastReadingAt = 0L; lastReadingAcc = null; lastValidAcc = null
            evalWindow = m.cfg.evaluationIntervalMs?.let { w -> EvaluationWindow(w, { it.first.accuracy }, { it.first.elapsedMs }) }
            readingFilter = if (m.cfg.rawEvidence) ReadingFilter(m.cfg.movingIntervalMs, m.cfg.maxAccuracyM) else null
            rawEpisode = null; rawSeq = 0
            restoreStop(m)
            motionApplied = Monitoring.NONE
            lastObservedAt = 0L; lastHeartbeatAt = 0L; lastNoteState = null; lastValid = null
            acceptedCount = 0; rejectedCount = 0; skippedCount = 0
            getSharedPreferences(PREFS, MODE_PRIVATE).edit().remove("lastMonitorAt").remove("lastDecision").remove("lastDistanceM").remove("lastAccuracyM")
                .remove("lastRecoveryAt").remove("monitoringDegraded").putBoolean("gpsRecovering", false).putInt("recoveryCount", 0)
                .putInt("acceptedCount", 0).putInt("rejectedCount", 0).putInt("skippedCount", 0).apply()
            markLoopAlive()
            if (!hasPermission()) { m.interrupt(MotionState.PERMISSION_DENIED, "PERMISSION_DENIED"); fault("PERMISSION_DENIED") }
            else if (!gpsOn() && !netOn()) { m.interrupt(MotionState.GPS_UNAVAILABLE, "GPS_DISABLED"); fault("GPS_DISABLED") }
            else applyMonitoring(m.monitoring)
            handler.removeCallbacks(motionTick)
            handler.postDelayed(motionTick, MOTION_TICK_MS)
        } else {
            handler.removeCallbacks(tick)
            handler.post(tick) // first reading at once, then every interval
        }
    }

    private fun stopCapture(summaryEnd: String = "SERVICE_STOPPED") {
        finishSummary(summaryEnd)
        evalWindow = null
        handler.removeCallbacks(tick)
        handler.removeCallbacks(finishAcq)
        handler.removeCallbacks(motionTick)
        if (acquiring) { try { lm.removeUpdates(acqListener) } catch (_: Exception) {} ; acquiring = false }
        release()
        if (motionApplied != Monitoring.NONE) { try { lm.removeUpdates(motionListener) } catch (_: Exception) {} }
        motionApplied = Monitoring.NONE
        motion = null
        appliedMode = null
    }

    /** Wall-clock mark of the capture loop (same key as INTERVAL): a long silence is reported when the service runs again. */
    private fun markLoopAlive() {
        getSharedPreferences(PREFS, MODE_PRIVATE).edit().putLong("tickAt", System.currentTimeMillis()).apply()
    }

    /**
     * HIGH_ACCURACY: GPS + network every 30 s. LOW_POWER: network only every 60 s (GPS radio off; passive provider when the phone has
     * no network provider, which never switches GPS on). NONE: no request. Never the PoC 1 s rate.
     */
    @SuppressLint("MissingPermission")
    private fun applyMonitoring(target: Monitoring) {
        if (target == motionApplied) return
        try { lm.removeUpdates(motionListener) } catch (_: Exception) {}
        motionApplied = Monitoring.NONE
        if (target == Monitoring.NONE) return
        val every = CaptureTiming.monitoringIntervalMs(target, motion?.cfg ?: MotionConfig())
        val providers = when (target) {
            // v2 stationary sampling asks GPS + network too (approved 2026-12-24), only at the 20 s stationary rate.
            Monitoring.HIGH_ACCURACY, Monitoring.STATIONARY_SAMPLING -> listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)
            else -> if (lm.allProviders.contains(LocationManager.NETWORK_PROVIDER) && netOn()) listOf(LocationManager.NETWORK_PROVIDER) else listOf(LocationManager.PASSIVE_PROVIDER)
        }
        try {
            var any = false
            for (p in providers) if (lm.allProviders.contains(p) && (p == LocationManager.PASSIVE_PROVIDER || lm.isProviderEnabled(p))) {
                lm.requestLocationUpdates(p, every, 0f, motionListener, Looper.getMainLooper()); any = true
            }
            if (any) motionApplied = target
            // Status only: which weaker source the phone really has. PASSIVE never switches any radio on (it only hears other apps'
            // fixes); HIGH_ACCURACY without the GPS provider is network-only. The recovery burst still runs on its timer either way.
            val degraded = when {
                target == Monitoring.LOW_POWER && providers == listOf(LocationManager.PASSIVE_PROVIDER) -> "PASSIVE_ONLY"
                target == Monitoring.HIGH_ACCURACY && !gpsOn() -> "NETWORK_ONLY"
                else -> null
            }
            getSharedPreferences(PREFS, MODE_PRIVATE).edit().apply { if (degraded == null) remove("monitoringDegraded") else putString("monitoringDegraded", degraded) }.apply()
        } catch (_: SecurityException) {
            motion?.interrupt(MotionState.PERMISSION_DENIED, "PERMISSION_DENIED"); fault("PERMISSION_DENIED")
        } catch (_: Exception) {
            fault("SERVICE_INTERRUPTED")
        }
    }

    private fun onMotionLocation(l: Location) {
        val m = motion ?: return
        if (!l.latitude.isFinite() || !l.longitude.isFinite() || (l.latitude == 0.0 && l.longitude == 0.0)) return
        if (!l.hasAccuracy() || ageMs(l) > MAX_AGE_MS) return // cached positions are never treated as a current reading
        val now = System.currentTimeMillis()
        val o = Observation(
            eventId = "$deviceId-n-${UUID.randomUUID()}",
            elapsedMs = l.elapsedRealtimeNanos / 1_000_000L,
            wallMs = if (l.time > 0) l.time else now,
            lat = l.latitude, lng = l.longitude, accuracy = l.accuracy.toDouble(), provider = l.provider ?: "unknown",
        )
        lastReadingAt = now; lastReadingAcc = o.accuracy
        if (readingFilter?.pass(o.elapsedMs, o.accuracy, l.provider == LocationManager.GPS_PROVIDER) == false) return
        // Config v3: while GPS runs at 10 s (HIGH_ACCURACY), movement is judged once per 30 s window on its most accurate reading.
        val w = evalWindow
        val (oj, lj) = if (w != null && motionApplied == Monitoring.HIGH_ACCURACY) (w.offer(o to l) ?: return) else { w?.reset(); o to l }
        judge(m, oj, lj, now)
    }

    private fun judge(m: MotionCapture, o: Observation, l: Location, now: Long) {
        val step = m.onReading(o)
        markLoopAlive()
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE).edit().putString("motionState", m.backendState())
        // Diagnostics of the reading that was really judged (same edit as the state: no extra disk write; no coordinate stored).
        prefs.putLong("lastMonitorAt", now).putBoolean("gpsRecovering", m.machine.recovering)
        Decision.of(step)?.let { d ->
            when { d == Decision.ACCEPTED -> acceptedCount++; d.rejected -> rejectedCount++; else -> skippedCount++ }
            prefs.putString("lastDecision", d.name).putInt("acceptedCount", acceptedCount).putInt("rejectedCount", rejectedCount).putInt("skippedCount", skippedCount)
                .putInt("lastAccuracyM", o.accuracy.roundToInt())
            val dist = step.outcome.distFromRecordedM
            if (dist != null) prefs.putInt("lastDistanceM", dist.roundToInt()) else prefs.remove("lastDistanceM")
        }
        if (step.valid) {
            lastObservedAt = now
            lastValidAcc = o.accuracy
            captureAlerted = false
            faultReason = null // a usable reading proves capture works again (INTERVAL clears it on its stored point)
            prefs.putLong("lastObservedAt", now).remove("fault")
        }
        prefs.apply()
        // Only a recording outcome becomes a point: same record() path as INTERVAL (inbox first, then upload; eventId kept).
        // Departure after a long stay: the last real reading at the stop goes first (its own time and coordinate, nothing invented).
        step.outcome.stayPoint?.let { stay -> lastValid?.takeIf { it.first == stay.eventId }?.let { record(it.second, "SCHEDULED", it.first, "STATIONARY") } }
        if (step.record) record(l, step.captureReason ?: "SCHEDULED", o.eventId)
        if (step.valid) lastValid = o.eventId to l
        if (step.outcome.stationarySample) {
            // v2: kept on the phone; only the newest one leaves as a STAY_UPDATE point (see stayUpdate()).
            val u = user; val ids = sessions
            // Config v4 keeps it as raw evidence instead (rawReading below), which is uploaded after the stop.
            val queued = m.cfg.rawEvidence || disk.submit {
                val r = TrackingStationarySamples.append(this, u, o.eventId, o.wallMs, o.lat, o.lng, o.accuracy, o.provider, ids)
                if (r != TrackingStationarySamples.Append.SAVED) noteSampleProblem(r)
            }
            if (!queued) noteSampleProblem(TrackingStationarySamples.Append.QUEUE_FULL)
            lastStay = o.eventId to l
        }
        if (m.machine.state != MotionState.STATIONARY_CONFIRMED) { lastStay = null; stayUpdateBase = 0L }
        checkpoint(m, o)
        rawReading(m, o, l, step)
        trackSummary(m, o, step.valid)
        persistStop(m, o)
        noteState(o.wallMs, StateNotes.movementValidated(step.record, step.outcome.reason))
        applyMonitoring(step.monitoring)
    }

    /**
     * Config v4: a usable reading that did not become a point is kept (encrypted) with its own time, coordinate and accuracy. At a confirmed
     * stop it carries the stop's id and a rising number, so the server can tell when one is missing. Uploaded after the stop.
     */
    private fun rawReading(m: MotionCapture, o: Observation, l: Location, step: MotionCapture.Step) {
        if (!m.cfg.rawEvidence || step.record) return
        if (!step.valid && step.outcome.verdict != Verdict.SUSPECT_PENDING) return
        val still = m.machine.state == MotionState.STATIONARY_CONFIRMED
        val line = JSONObject()
            .put("eventId", o.eventId)
            .put("state", if (still) "STATIONARY" else "MOVING")
            .put("capturedAt", java.time.Instant.ofEpochMilli(o.wallMs).toString())
            .put("lat", o.lat).put("lng", o.lng).put("accuracy", o.accuracy).put("provider", o.provider.take(30))
            .put("configVersion", configVersion)
            .put("sessionIds", JSONArray(sessions.toString()))
        if (l.hasSpeed()) line.put("speed", l.speed.toDouble().coerceIn(0.0, 300.0))
        if (l.hasBearing()) line.put("bearing", l.bearing.toDouble().coerceIn(0.0, 360.0))
        val episode = if (still) checkpoints.state?.episodeId else null
        if (episode != null) {
            val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
            if (episode != rawEpisode) {
                // Same stop after a process death: the numbering goes on where it was (saved number or newest stored reading).
                val saved = prefs.getString(RAW_KEY, null)?.split('|')
                rawSeq = maxOf(if (saved?.size == 2 && saved[0] == episode) saved[1].toIntOrNull() ?: 0 else 0, TrackingRawReadings.lastSeq(this, user, episode))
                rawEpisode = episode
            }
            rawSeq++
            prefs.edit().putString(RAW_KEY, "$episode|$rawSeq").apply()
            line.put("episodeId", episode).put("episodeSeq", rawSeq)
        }
        val u = user; val text = line.toString()
        val queued = disk.submit {
            val r = TrackingRawReadings.append(this, u, text)
            if (r != TrackingStationarySamples.Append.SAVED) noteSampleProblem(r)
        }
        if (!queued) noteSampleProblem(TrackingStationarySamples.Append.QUEUE_FULL)
    }

    /** The stop that is still running (its raw readings stay on the phone), read from the saved schedule so any thread may ask. */
    private fun openEpisode(): String? {
        val p = getSharedPreferences(PREFS, MODE_PRIVATE)
        return if (p.getString(CP_USER_KEY, null) == user) p.getString(CP_KEY, null)?.substringBefore('|') else null
    }

    private fun motionHealth() {
        val m = motion ?: return
        markLoopAlive()
        when {
            !hasPermission() -> { if (m.machine.state != MotionState.PERMISSION_DENIED) { m.interrupt(MotionState.PERMISSION_DENIED, "PERMISSION_DENIED"); applyMonitoring(Monitoring.NONE) }; fault("PERMISSION_DENIED"); finishSummary("INTERRUPTED"); noteState(System.currentTimeMillis(), false); return }
            !gpsOn() && !netOn() -> { if (m.machine.state != MotionState.GPS_UNAVAILABLE) { m.interrupt(MotionState.GPS_UNAVAILABLE, "GPS_DISABLED"); applyMonitoring(Monitoring.NONE) }; fault("GPS_DISABLED"); finishSummary("INTERRUPTED"); noteState(System.currentTimeMillis(), false); return }
            m.machine.state == MotionState.PERMISSION_DENIED || m.machine.state == MotionState.GPS_UNAVAILABLE || m.machine.state == MotionState.INTERRUPTED -> {
                m.resume(); faultReason = null
                getSharedPreferences(PREFS, MODE_PRIVATE).edit().remove("fault").apply()
                applyMonitoring(m.monitoring)
            }
        }
        val t = m.onTick(SystemClock.elapsedRealtime())
        noteRecovery(t)
        stayUpdate(m)
        checkpointTick()
        reconcile()
        if (t.heartbeat) {
            // Status only: no location is read, no coordinate is reused, nothing enters the GPS queue.
            val now = System.currentTimeMillis()
            lastHeartbeatAt = now
            getSharedPreferences(PREFS, MODE_PRIVATE).edit().putLong("lastHeartbeatAt", now).apply()
            // gpsAt = last usable reading (time only): the server judges GPS health from it, never from the heartbeat time.
            // Phase 3e: a still phone records no point, so nothing else would send this heartbeat before movement resumes.
            appendHeartbeat("$deviceId-hb-${UUID.randomUUID()}", now, m.backendState())
        }
        getSharedPreferences(PREFS, MODE_PRIVATE).edit().putString("motionState", m.backendState()).apply()
        noteState(System.currentTimeMillis(), false)
        applyMonitoring(t.monitoring)
    }

    /**
     * Period View: when the state machine has CONFIRMED a different state than last reported, a status-only note goes out with the
     * existing heartbeat upload (no coordinate, never a GPS point; older servers store it as a heartbeat). Repeats are not sent.
     */
    private fun noteState(atMs: Long, movementValidated: Boolean) {
        val m = motion ?: return
        if (StateNotes.interrupted(m.machine.state)) { lastNoteState = null; return }
        val state = StateNotes.due(lastNoteState, m.machine.state, movementValidated) ?: return
        lastNoteState = state
        appendHeartbeat("$deviceId-st-${UUID.randomUUID()}", atMs, state)
    }

    /** Heartbeat / state note written on the disk thread; its upload check runs after the write (main thread, as before). */
    private fun appendHeartbeat(eventId: String, atMs: Long, state: String) {
        val u = user; val ids = sessions; val gpsAt = lastObservedAt
        val readingAt = lastReadingAt; val readingAcc = lastReadingAcc; val gpsAcc = lastValidAcc
        disk.submit {
            TrackingHeartbeats.append(this, u, eventId, atMs, ids, state, gpsAt, readingAt, readingAcc, gpsAcc, TrackingInbox.count(this, u))
            handler.post { uploadPendingHeartbeats() }
        }
    }

    /**
     * Phase 4 stop summary: starts when a stop is confirmed, collects every reading judged while the person stays (usable or not), and
     * is written when the person leaves (DEPARTED), the monitoring breaks (INTERRUPTED) or capture stops. Built from real readings only.
     */
    private fun trackSummary(m: MotionCapture, o: Observation, usable: Boolean) {
        val st = m.machine.state
        if (st == MotionState.STATIONARY_CONFIRMED) {
            val b = summary ?: StationarySummaryBuilder(o.wallMs, JSONArray(sessions.toString())).also { summary = it }
            b.add(o, usable)
        } else if (summary != null) {
            finishSummary(if (st == MotionState.MOVING || st == MotionState.STATIONARY_CANDIDATE || st == MotionState.INITIALIZING) "DEPARTED" else "INTERRUPTED", o.wallMs)
        }
    }

    private fun finishSummary(reason: String, atMs: Long = System.currentTimeMillis()) {
        val b = summary ?: return
        summary = null
        val u = user
        val json = b.build("$deviceId-sm-${UUID.randomUUID()}", atMs, reason, configVersion, rawEpisode, rawSeq)
        rawEpisode = null // the next stop loads its own number
        if (json == null) return
        disk.submit { TrackingSummaries.append(this, u, json.toString()) }
    }

    /**
     * GPS recovery diagnostics (status only): when the engine starts a temporary HIGH_ACCURACY burst after 5 minutes without a usable
     * stationary reading, the time and count are kept for the status screen. The burst itself is the engine's monitoring level, applied
     * by [applyMonitoring] like any other level (no extra GPS request, no point is invented).
     */
    private fun noteRecovery(t: MotionCapture.Tick) {
        val p = getSharedPreferences(PREFS, MODE_PRIVATE)
        val e = p.edit()
        if (t.transition?.startsWith("LOW_POWER->RECOVERY_BURST") == true) {
            e.putLong("lastRecoveryAt", System.currentTimeMillis()).putInt("recoveryCount", p.getInt("recoveryCount", 0) + 1)
        }
        if (p.getBoolean("gpsRecovering", false) != t.recovering) e.putBoolean("gpsRecovering", t.recovering)
        e.apply()
    }

    /**
     * v2 stay update: while confirmed stationary, the newest stationary sample is stored as ONE point (captureReason STAY_UPDATE) every
     * [MotionConfig.stayUpdateMs] (10 min), so the server and web see the person is still there. It is a real reading with its own
     * time; when no usable reading arrived since the last update nothing is sent (no coordinate is reused or invented).
     */
    /* ------------------------------ Stationary checkpoints (config v3, every 10 minutes of a stop) ------------------------------ */

    private val checkpoints = CheckpointScheduler()
    private var checkpointsLoaded = false

    /** Restores the running stop's schedule after a process death (same person only); never invents a stop. */
    private fun loadCheckpoints() {
        if (checkpointsLoaded) return
        checkpointsLoaded = true
        val p = getSharedPreferences(PREFS, MODE_PRIVATE)
        if (p.getString(CP_USER_KEY, null) == user) checkpoints.decode(p.getString(CP_KEY, null))
    }

    private fun saveCheckpoints() {
        val e = getSharedPreferences(PREFS, MODE_PRIVATE).edit()
        val text = checkpoints.encode()
        if (text == null) e.remove(CP_KEY).remove(CP_USER_KEY) else e.putString(CP_KEY, text).putString(CP_USER_KEY, user)
        e.putLong("checkpointNextDueAt", checkpoints.nextDueAt() ?: 0L).apply()
    }

    private fun checkpoint(m: MotionCapture, o: Observation) {
        if (configVersion < CheckpointScheduler.MIN_CONFIG_VERSION) return // v1 / v2 sessions keep their original rules
        loadCheckpoints()
        if (m.machine.restorePending) return // after a restart: no accurate reading has decided yet whether the saved stop goes on
        if (m.machine.state != MotionState.STATIONARY_CONFIRMED) {
            if (checkpoints.active) { checkpoints.end(); saveCheckpoints() } // departure (25 m rule) or interruption: schedule closes
            return
        }
        if (!checkpoints.active) checkpoints.begin("ep-${o.wallMs}-${UUID.randomUUID().toString().take(8)}", o.wallMs)
        emitCheckpoints(checkpoints.onReading(o.wallMs, o.lat, o.lng, o.accuracy, o.provider))
        saveCheckpoints()
    }

    private fun checkpointTick() {
        if (configVersion < CheckpointScheduler.MIN_CONFIG_VERSION) return
        loadCheckpoints()
        if (!checkpoints.active || motion?.machine?.restorePending == true) return
        if (motion?.machine?.state != MotionState.STATIONARY_CONFIRMED) { checkpoints.end(); saveCheckpoints(); return }
        val due = checkpoints.onTick(System.currentTimeMillis())
        if (due.isNotEmpty()) { emitCheckpoints(due); saveCheckpoints() }
    }

    private fun endCheckpoints() {
        loadCheckpoints()
        emitCheckpoints(checkpoints.onTick(System.currentTimeMillis()))
        checkpoints.end()
        saveCheckpoints()
    }

    /** Encrypted local record per checkpoint (same queue rules as the summaries); upload starts on the main thread after the write. */
    private fun emitCheckpoints(list: List<CheckpointScheduler.Emit>) {
        if (list.isEmpty() || user.isEmpty()) return
        val u = user
        for (e in list) {
            val o = JSONObject()
                .put("eventId", "cp-${e.episodeId}-${e.seq}-${if (e is CheckpointScheduler.Emit.Captured) "c" else "p"}")
                .put("episodeId", e.episodeId)
                .put("checkpointSeq", e.seq)
                .put("scheduledAt", java.time.Instant.ofEpochMilli(e.scheduledAt).toString())
                .put("configVersion", configVersion)
                .put("sessionIds", JSONArray(sessions.toString()))
            if (motion?.cfg?.rawEvidence == true) o.put("rawCount", if (rawEpisode == e.episodeId) rawSeq else 0)
            when (e) {
                is CheckpointScheduler.Emit.Captured -> o.put("status", "CAPTURED")
                    .put("capturedAt", java.time.Instant.ofEpochMilli(e.capturedAt).toString())
                    .put("lat", e.lat).put("lng", e.lng).put("accuracy", e.accuracy).put("provider", e.provider.take(30))
                is CheckpointScheduler.Emit.Pending -> o.put("status", "PENDING").put("reason", e.reason)
            }
            val line = o.toString()
            disk.submit { if (TrackingCheckpoints.append(this, u, line)) handler.post { upload() } }
            getSharedPreferences(PREFS, MODE_PRIVATE).edit().putLong("lastCheckpointAt", System.currentTimeMillis()).putString("lastCheckpointStatus", if (e is CheckpointScheduler.Emit.Captured) "CAPTURED" else "PENDING").apply()
        }
    }

    /* --------------------------------------- F1: confirmed stop across a restart --------------------------------------- */

    private val stopSaver = StopSaver(
        submit = { job -> disk.submit(job) },
        store = { raw ->
            val e = getSharedPreferences(PREFS, MODE_PRIVATE).edit()
            (if (raw == null) e.remove(STOP_KEY) else e.putString(STOP_KEY, raw)).commit()
        },
        refreshMs = STOP_REFRESH_MS,
    )

    private fun stopIdentity() = MotionStopStore.Identity(user, deviceId, MotionStopStore.sessionsOf(sessions), configVersion)

    /** Offers a saved confirmed stop to the new engine; the first fresh accurate reading decides (see MotionStateMachine.restoreStop). */
    private fun restoreStop(m: MotionCapture) {
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        val r = MotionStopStore.decode(prefs.getString(STOP_KEY, null), stopIdentity(), System.currentTimeMillis(), SystemClock.elapsedRealtime())
        stopSaver.stop()
        val e = prefs.edit()
        when (r) {
            is MotionStopStore.Result.Restored -> { m.machine.restoreStop(r.snapshot); stopSaver.adoptStored(); e.putString("stopRestore", "OFFERED") }
            is MotionStopStore.Result.Refused -> e.remove(STOP_KEY).putString("stopRestore", r.reason)
        }
        e.apply()
    }

    /** Saves the confirmed stop on change (and every 5 min while it lasts); clears it when the person is no longer at a stop. */
    private fun persistStop(m: MotionCapture, o: Observation) {
        if (m.machine.restorePending) return // a poor reading decided nothing yet: keep the stored stop as it is
        stopSaver.onReading(m.machine.stopSnapshot(), o.elapsedMs) { snap ->
            MotionStopStore.encode(snap, stopIdentity(), o.elapsedMs, System.currentTimeMillis(), SystemClock.elapsedRealtime())
        }
    }

    /**
     * F2: a stationary sample that could not be kept is never hidden. Counted per reason in prefs (no coordinate); the samples
     * already stored are never deleted to make room.
     */
    private fun noteSampleProblem(r: TrackingStationarySamples.Append) {
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        val k = "samplesNotKept_${r.name}"
        prefs.edit().putInt(k, prefs.getInt(k, 0) + 1).putLong("samplesNotKeptAt", System.currentTimeMillis()).apply()
    }

    private fun stayUpdate(m: MotionCapture) {
        if (!m.cfg.sampling || m.machine.state != MotionState.STATIONARY_CONFIRMED) { stayUpdateBase = 0L; return }
        val now = SystemClock.elapsedRealtime()
        if (stayUpdateBase == 0L) { stayUpdateBase = now; return }
        if (now - stayUpdateBase < m.cfg.stayUpdateMs) return
        stayUpdateBase = now
        val stay = lastStay ?: return
        lastStay = null
        record(stay.second, "STAY_UPDATE", stay.first, "STATIONARY")
    }

    /**
     * 10-minute safety reconciliation: when points or heartbeats still wait on the phone (an upload that never ran, a network callback
     * that never came), one upload is started. Immediate upload stays the normal path; this never runs during a retry backoff, and the
     * server's eventId rule keeps a repeated point from being stored twice.
     */
    private fun reconcile() {
        if (user.isEmpty()) return
        val now = System.currentTimeMillis()
        if (now - lastReconcileAt < RECONCILE_MS) return
        lastReconcileAt = now
        if (!retryScheduled && (TrackingInbox.count(this, user) > 0 || TrackingHeartbeats.count(this, user) > 0 || TrackingCheckpoints.count(this, user) > 0 || TrackingSummaries.count(this, user) > 0)) upload()
    }

    /** Alarm backstop in MOTION: re-applies the location request when the loop was held back (Doze); never reads a location itself. */
    private fun motionBackstop() {
        if (motion == null) { startCapture(); return }
        val target = motion?.monitoring ?: Monitoring.NONE
        motionApplied = Monitoring.NONE // force a fresh request
        applyMonitoring(target)
        motionHealth()
    }

    /* ------------------------------------------------ upload ------------------------------------------------ */

    /** Uploads waiting stationary heartbeats on their own (MOTION only, only when some are pending, never during a retry backoff). */
    private fun uploadPendingHeartbeats() {
        if (user.isEmpty()) return
        if (CaptureTiming.heartbeatUploadDue(mode, TrackingHeartbeats.count(this, user), retryScheduled)) upload()
    }

    private fun upload() {
        if (grant.isEmpty() || baseUrl.isEmpty() || user.isEmpty()) return
        handler.removeCallbacks(retry)
        retryScheduled = false
        uploader.flush(user, baseUrl, grant, deviceId, openEpisode = ::openEpisode)
    }

    override fun onUploaded(ended: Set<String>) {
        handler.post {
            failures = 0
            syncAlerted = false
            val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
            prefs.edit().putLong("lastSyncAt", System.currentTimeMillis()).remove("uploadError").apply()
            if (ended.isNotEmpty()) {
                // The server ended these sessions (Operations, another phone): no more points for them; none left = stop.
                val keep = JSONArray()
                for (i in 0 until sessions.length()) if (sessions.getString(i) !in ended) keep.put(sessions.getString(i))
                sessions = keep
                prefs.edit().putString("sessions", keep.toString()).apply()
                if (keep.length() == 0) stopTracking()
            }
        }
    }

    override fun onFailed(kind: String) {
        handler.post {
            val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
            prefs.edit().putString("uploadError", kind).apply()
            when (kind) {
                "AUTH_EXPIRED", "AUTH_REVOKED" -> {
                    // Kept on the phone; the app asks for a new permission when it opens (no login token is ever used here).
                    grant = ""
                    prefs.edit().putString("grant", "").putBoolean("needsGrant", true).apply()
                }
                "ACCOUNT_INACTIVE" -> {
                    // The account may no longer track: stop collecting; the saved points stay on the phone for that person.
                    grant = ""
                    prefs.edit().putString("grant", "").putBoolean("needsGrant", true).apply()
                    stopTracking()
                }
                "REFUSED" -> upload() // the refused batch was set aside; continue with the rest
                else -> {
                    failures++
                    val delay = minOf(30_000L shl minOf(failures - 1, 5), 600_000L) // 30 s ... 10 min
                    handler.removeCallbacks(retry)
                    handler.postDelayed(retry, delay)
                    retryScheduled = true
                }
            }
        }
    }

    private fun listenNetwork() {
        if (netCb != null) return
        try {
            val cm = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) { handler.post { failures = 0; upload() } } // internet back: send at once
            }
            cm.registerDefaultNetworkCallback(cb)
            netCb = cb
        } catch (_: Exception) {}
    }

    /* ------------------------------------------------ alerts ------------------------------------------------ */

    private fun check() {
        if (!hasPermission()) fault("PERMISSION_DENIED") else if (!gpsOn() && !netOn()) fault("GPS_DISABLED")
        val now = System.currentTimeMillis()
        // A heartbeat is not GPS evidence: the alert follows the last stored point / last usable reading only.
        if (!captureAlerted && CaptureTiming.captureAlertDue(mode, now, startedAt, lastFixAt, lastObservedAt)) {
            captureAlerted = true // once per episode; a fresh point resets it
            showAlert(capture = true)
        }
        // Points are being taken but cannot reach the server: a different message (never "GPS off" when GPS works).
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        val lastSync = prefs.getLong("lastSyncAt", startedAt)
        if (!syncAlerted && !captureAlerted && TrackingInbox.count(this, user) > 0 && now - maxOf(lastSync, startedAt) > ALERT_AFTER_MS) {
            syncAlerted = true
            showAlert(capture = false)
        }
    }

    private fun openApp(route: String?): PendingIntent {
        val i = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            if (route != null) putExtra(EXTRA_ROUTE, route)
        }
        return PendingIntent.getActivity(this, if (route == null) 1 else 2, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun showAlert(capture: Boolean) {
        val gpsCause = capture && (faultReason == "GPS_DISABLED" || !gpsOn())
        val title = if (capture) "Location Not Updated" else "Location Not Sent"
        val text = if (capture) "Your project location has not been updated for more than 15 minutes. Please check your GPS, internet connection and app permissions."
            else "Your location is being saved on the phone but could not be sent for more than 15 minutes. Please check your internet connection."
        val b = NotificationCompat.Builder(this, CH_ALERT)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setAutoCancel(true)
            .setContentIntent(openApp(ROUTE_STATUS))
            .addAction(0, "Open App", openApp(ROUTE_STATUS))
        if (gpsCause) {
            val settings = PendingIntent.getActivity(this, 3, Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            b.addAction(0, "Enable Location", settings) // opens the settings page; the app never switches GPS on itself
        }
        try { (getSystemService(NOTIFICATION_SERVICE) as NotificationManager).notify(if (capture) ALERT_ID else SYNC_ALERT_ID, b.build()) } catch (_: Exception) {}
    }

    private fun channels() {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        nm.createNotificationChannel(NotificationChannel(CH_SERVICE, "Recce live tracking", NotificationManager.IMPORTANCE_LOW))
        nm.createNotificationChannel(NotificationChannel(CH_ALERT, "Tracking alerts", NotificationManager.IMPORTANCE_HIGH))
    }

    private fun startForegroundNow() {
        val n: Notification = NotificationCompat.Builder(this, CH_SERVICE)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Adinn Recce: project in progress")
            .setContentText("Live tracking is ON while your project is started. End the project to stop.")
            .setOngoing(true)
            .setContentIntent(openApp(null))
            .build()
        // Android 12+ refuses a foreground start from the background (e.g. an alarm after the process was killed) and Android 14+ refuses
        // the location type without location permission: that must never crash the service (it would stay dead until the app is opened).
        // The failure is stored so the app can tell the person why capture stopped; the next tick / app open starts it again.
        try {
            if (Build.VERSION.SDK_INT >= 29) startForeground(SERVICE_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            else startForeground(SERVICE_ID, n)
            getSharedPreferences(PREFS, MODE_PRIVATE).edit().remove("fgError").apply()
        } catch (e: Exception) {
            getSharedPreferences(PREFS, MODE_PRIVATE).edit().putString("fgError", e.javaClass.simpleName).apply()
        }
    }

    private fun alarmIntent() = PendingIntent.getService(this, 9, Intent(this, TrackingService::class.java).setAction(ACTION_TICK), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    private fun scheduleAlarm() {
        try {
            val am = getSystemService(ALARM_SERVICE) as AlarmManager
            am.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + CaptureTiming.alarmDelayMs(mode, intervalMs), alarmIntent())
        } catch (_: Exception) {}
    }

    private fun teardown() {
        stopCapture()
        handler.removeCallbacks(watchdog)
        handler.removeCallbacks(retry)
        retryScheduled = false
        handler.removeCallbacks(capturePoll)
        try { (getSystemService(ALARM_SERVICE) as AlarmManager).cancel(alarmIntent()) } catch (_: Exception) {}
        netCb?.let { try { (getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager).unregisterNetworkCallback(it) } catch (_: Exception) {} }
        netCb = null
    }

    private fun stopTracking() {
        endCheckpoints() // no boundary after End; records already made stay queued for upload
        finishSummary("SESSION_ENDED") // the stop the person was at when the session ended is summarised before capture stops
        stopSaver.stop()
        // Last stop's checkpoints, summary and raw readings leave once more while the permission is still in memory (after the writes above).
        // Offline: they wait, encrypted, and the app sends them later (flushEvidence). Points keep their existing hand-over to the app.
        val u = user; val g = grant; val b = baseUrl; val d = deviceId
        if (g.isNotEmpty() && u.isNotEmpty()) disk.submit { uploader.flush(u, b, g, d, evidenceOnly = true) }
        grant = ""
        // The upload permission ends with tracking; points still waiting stay in the queue for the app to take over.
        getSharedPreferences(PREFS, MODE_PRIVATE).edit().putBoolean("active", false).putString("grant", "").remove("tickAt").remove("interruptedFrom").remove("interruptedTo").remove("motionState").remove(STOP_KEY).apply()
        TrackingWatchdogJob.cancel(this)
        teardown()
        try {
            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(ALERT_ID); nm.cancel(SYNC_ALERT_ID)
        } catch (_: Exception) {}
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        running = false
        teardown()
        // Waiting writes finish first (bounded). Records still unwritten (disk failing) are reported, never hidden.
        val left = disk.shutdown()
        if (left > 0) getSharedPreferences(PREFS, MODE_PRIVATE).edit().putInt("storageUnwrittenAtStop", left).apply()
        uploader.shutdown()
        onDemand.stop()
        super.onDestroy()
    }

    companion object {
        const val STOP_KEY = "motionStop"
        const val CP_KEY = "checkpointState"
        const val CP_USER_KEY = "checkpointUser"
        const val RAW_KEY = "rawReadingNumber"
        const val STOP_REFRESH_MS = 5L * 60_000L
        /** True while this service object exists in this process (false after process death: a fresh process starts with false). */
        @Volatile @JvmStatic var running = false
        const val PREFS = "tracking_native"
        const val ACTION_START = "com.example.signage_recce.TRACK_START"
        const val ACTION_STOP = "com.example.signage_recce.TRACK_STOP"
        const val ACTION_TICK = "com.example.signage_recce.TRACK_TICK"
        const val EXTRA_ROUTE = "route"
        const val ROUTE_STATUS = "tracking_status"
        const val CH_SERVICE = "tracking_service"
        const val CH_ALERT = "tracking_alerts"
        const val SERVICE_ID = 7101
        const val ALERT_ID = 7102
        const val SYNC_ALERT_ID = 7103
        const val ALERT_AFTER_MS = 15 * 60_000L
        /** One acquisition window per scheduled capture. */
        const val ACQ_MS = 60_000L
        /** A GPS reading this accurate (Preferred) ends the window early. */
        const val GOOD_M = 20f
        /** Older readings are cached positions, not a fresh capture. */
        const val MAX_AGE_MS = 120_000L
        /** The server refuses a larger `fixAgeMs` (and with it the whole batch): only a stay point can be this old. */
        const val MAX_FIX_AGE_MS = 24 * 3600_000L
        /** MOTION health tick (timer confirmation, heartbeat check, loop-alive mark). Never requests a location by itself. */
        const val MOTION_TICK_MS = 30_000L
        /** Safety reconciliation of waiting points / heartbeats (approved 10 min; immediate upload stays the main path). */
        const val RECONCILE_MS = 10 * 60_000L

        fun start(ctx: Context, user: String, deviceId: String, intervalMs: Long, sessionIds: List<String>, baseUrl: String, grant: String, captureMode: CaptureMode = CaptureMode.INTERVAL, configVersion: Int = 1) {
            val i = Intent(ctx, TrackingService::class.java).setAction(ACTION_START).putExtra("configVersion", configVersion)
                .putExtra("user", user).putExtra("deviceId", deviceId).putExtra("intervalMs", intervalMs).putExtra("captureMode", captureMode.name)
                .putExtra("sessions", JSONArray(sessionIds).toString()).putExtra("baseUrl", baseUrl).putExtra("grant", grant)
            ContextCompat.startForegroundService(ctx, i)
        }

        fun stop(ctx: Context) {
            ctx.getSharedPreferences(PREFS, MODE_PRIVATE).edit().putBoolean("active", false).putString("grant", "").apply()
            ctx.startService(Intent(ctx, TrackingService::class.java).setAction(ACTION_STOP))
        }

        /** Reason Android gave for the last end of this app's process (API 30+): e.g. USER_REQUESTED = swiped / force stopped, LOW_MEMORY, OTHER = vendor cleaner. */
        private fun lastExit(ctx: Context): Map<String, Any>? {
            if (Build.VERSION.SDK_INT < 30) return null
            return try {
                val am = ctx.getSystemService(ACTIVITY_SERVICE) as android.app.ActivityManager
                val e = am.getHistoricalProcessExitReasons(ctx.packageName, 0, 1).firstOrNull() ?: return null
                mapOf("reason" to e.reason, "at" to e.timestamp, "description" to (e.description ?: ""))
            } catch (_: Exception) { null }
        }

        fun status(ctx: Context, user: String): Map<String, Any?> {
            val p = ctx.getSharedPreferences(PREFS, MODE_PRIVATE)
            val lm = ctx.getSystemService(LOCATION_SERVICE) as LocationManager
            val perm = ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
                ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
            val mine = p.getString("user", "") == user
            return mapOf(
                "active" to (p.getBoolean("active", false) && mine),
                "uploading" to (mine && !p.getString("grant", "").isNullOrEmpty()),
                "needsGrant" to (mine && p.getBoolean("needsGrant", false)),
                "lastFixAt" to (if (mine) p.getLong("lastFixAt", 0L) else 0L),
                // MOTION evidence (status only): last usable reading and last stationary heartbeat; 0 = none / INTERVAL mode.
                "captureMode" to (if (mine) CaptureMode.parse(p.getString("captureMode", null)).name else CaptureMode.INTERVAL.name),
                "motionState" to (if (mine) p.getString("motionState", null) else null),
                "lastObservedAt" to (if (mine) p.getLong("lastObservedAt", 0L) else 0L),
                "lastHeartbeatAt" to (if (mine) p.getLong("lastHeartbeatAt", 0L) else 0L),
                // Phase 3e diagnostics (status only: timestamps, counts, rounded metres; never coordinates or tokens).
                "serviceStartedAt" to (if (mine) p.getLong("serviceStartedAt", 0L) else 0L),
                "lastMonitorAt" to (if (mine) p.getLong("lastMonitorAt", 0L) else 0L),
                "lastDecision" to (if (mine) p.getString("lastDecision", null) else null),
                "acceptedCount" to (if (mine) p.getInt("acceptedCount", 0) else 0),
                "rejectedCount" to (if (mine) p.getInt("rejectedCount", 0) else 0),
                "skippedCount" to (if (mine) p.getInt("skippedCount", 0) else 0),
                "lastDistanceM" to (if (mine && p.contains("lastDistanceM")) p.getInt("lastDistanceM", 0) else null),
                "lastAccuracyM" to (if (mine && p.contains("lastAccuracyM")) p.getInt("lastAccuracyM", 0) else null),
                "pendingHeartbeats" to TrackingHeartbeats.count(ctx, user),
                "configVersion" to (if (mine) p.getInt("configVersion", 1) else 1),
                // Config v4 (counts only): raw readings on the phone, and all stop evidence that still has to reach the server.
                "rawReadings" to TrackingRawReadings.count(ctx, user),
                "evidencePending" to TrackingSummaries.count(ctx, user) + TrackingCheckpoints.count(ctx, user) + TrackingRawReadings.count(ctx, user),
                "stationarySamples" to TrackingStationarySamples.count(ctx, user),
                // F1 / F2 diagnostics (counts only, no coordinates): why a stationary sample was not kept, and the last stop restore result.
                "samplesNotKeptFull" to (if (mine) p.getInt("samplesNotKept_FULL", 0) else 0),
                "samplesNotKeptStorage" to (if (mine) p.getInt("samplesNotKept_STORAGE_ERROR", 0) else 0),
                "samplesNotKeptQueue" to (if (mine) p.getInt("samplesNotKept_QUEUE_FULL", 0) else 0),
                "samplesNotKeptAt" to (if (mine) p.getLong("samplesNotKeptAt", 0L) else 0L),
                "stopRestore" to (if (mine) p.getString("stopRestore", null) else null),
                // GPS recovery (status only): a temporary high-accuracy burst runs / last one started / how many in this run, and a
                // weaker location source (PASSIVE_ONLY | NETWORK_ONLY) when the phone has no better one.
                "gpsRecovering" to (mine && p.getBoolean("gpsRecovering", false)),
                "lastRecoveryAt" to (if (mine) p.getLong("lastRecoveryAt", 0L) else 0L),
                "recoveryCount" to (if (mine) p.getInt("recoveryCount", 0) else 0),
                "monitoringDegraded" to (if (mine) p.getString("monitoringDegraded", null) else null),
                "lastSyncAt" to (if (mine) p.getLong("lastSyncAt", 0L) else 0L),
                "uploadError" to (if (mine) p.getString("uploadError", null) else null),
                "fault" to (if (mine) p.getString("fault", null) else null),
                "pending" to TrackingInbox.count(ctx, user),
                // Storage (status only): the queue file could not be written; records wait in memory and are written first next time.
                "storageError" to (if (mine) p.getString("storageError", null) else null),
                "storageWaiting" to (if (mine) p.getInt("storageWaiting", 0) else 0),
                "storageLost" to (if (mine) p.getInt("storageLost", 0) else 0),
                "storageFirstLostId" to (if (mine) p.getString("storageFirstLostId", null) else null),
                "storageLastLostId" to (if (mine) p.getString("storageLastLostId", null) else null),
                "storageSkippedLocal" to (if (mine) p.getInt("storageSkippedLocal", 0) else 0),
                "storageUnwrittenAtStop" to (if (mine) p.getInt("storageUnwrittenAtStop", 0) else 0),
                "gpsOn" to try { lm.isProviderEnabled(LocationManager.GPS_PROVIDER) } catch (_: Exception) { false },
                "permission" to perm,
                // Diagnostics only (never coordinates / tokens): why Android may have stopped the service.
                "fgError" to (if (mine) p.getString("fgError", null) else null),
                "interruptedFrom" to (if (mine) p.getLong("interruptedFrom", 0L) else 0L),
                "interruptedTo" to (if (mine) p.getLong("interruptedTo", 0L) else 0L),
                "running" to running,
                "batteryRestricted" to try { !(ctx.getSystemService(POWER_SERVICE) as PowerManager).isIgnoringBatteryOptimizations(ctx.packageName) } catch (_: Exception) { null },
                "lastExit" to lastExit(ctx),
                "sdk" to Build.VERSION.SDK_INT,
                "maker" to Build.MANUFACTURER,
            )
        }
    }
}
