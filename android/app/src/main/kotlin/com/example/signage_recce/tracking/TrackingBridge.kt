package com.example.signage_recce.tracking

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.example.signage_recce.tracking.motion.CaptureMode
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/** Flutter <-> native: start/update/stop the one device service, drain the hand-over file, read the launch route of a tapped notification. */
class TrackingBridge(private val ctx: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "adinn/tracking")

    /** Set by MainActivity when a notification brought the app forward; read once by Flutter. */
    var pendingRoute: String? = null

    /** File reads (status counts, hand-over drain) run here, never on the UI thread; one thread keeps drain -> ack in order. */
    private val io = Executors.newSingleThreadExecutor { r -> Thread(r, "tracking-bridge").apply { isDaemon = true } }
    private val main = Handler(Looper.getMainLooper())

    /** Runs [work] on [io] and answers Flutter on the main thread (the MethodChannel result must be used there, exactly once). */
    private fun offMain(result: MethodChannel.Result, work: () -> Any?) {
        io.execute {
            val out = try { Result.success(work()) } catch (e: Exception) { Result.failure(e) }
            main.post { out.fold({ result.success(it) }, { result.error("TRACKING", it.javaClass.simpleName, null) }) }
        }
    }

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "start" -> {
                        val user = call.argument<String>("userId") ?: ""
                        val ids = call.argument<List<String>>("sessionIds") ?: emptyList()
                        if (user.isEmpty() || ids.isEmpty()) { result.success(false); return@setMethodCallHandler }
                        TrackingService.start(ctx, user, call.argument<String>("deviceId") ?: "", (call.argument<Number>("intervalMs") ?: 600000).toLong(), ids, call.argument<String>("baseUrl") ?: "", call.argument<String>("grant") ?: "",
                            // Additive: older app builds send no captureMode -> INTERVAL (the 10-minute capture, unchanged).
                            CaptureMode.parse(call.argument<String>("captureMode")),
                            // Additive: no configVersion (older app build / older server) -> 1 (original motion rules).
                            (call.argument<Number>("configVersion") ?: 1).toInt())
                        result.success(true)
                    }
                    "stop" -> { TrackingService.stop(ctx); result.success(true) }
                    "drain" -> { val u = call.argument<String>("userId") ?: ""; offMain(result) { TrackingInbox.drain(ctx, u) } }
                    "ack" -> { val u = call.argument<String>("userId") ?: ""; offMain(result) { TrackingInbox.ack(ctx, u); true } }
                    "status" -> { val u = call.argument<String>("userId") ?: ""; offMain(result) { TrackingService.status(ctx, u) } }
                    // Phase 4: the Flutter hand-over queue is sealed with the same Keystore key as the native queue (plain lines stay readable).
                    "sealLines" -> { val l = call.argument<List<String>>("lines") ?: emptyList(); offMain(result) { TrackingCrypto.ensure(); l.map { TrackingCrypto.seal(it) } } }
                    "openLines" -> { val l = call.argument<List<String>>("lines") ?: emptyList(); offMain(result) { TrackingCrypto.ensure(); l.map { TrackingCrypto.open(it) } } }
                    // Config v4: evidence still waiting after End (offline) leaves with a fresh permission. Never while the service runs (it sends itself).
                    "flushEvidence" -> {
                        val u = call.argument<String>("userId") ?: ""
                        val base = call.argument<String>("baseUrl") ?: ""
                        val g = call.argument<String>("grant") ?: ""
                        val dev = call.argument<String>("deviceId") ?: ""
                        if (TrackingService.running || u.isEmpty() || g.isEmpty()) { result.success(false); return@setMethodCallHandler }
                        val up = TrackingUploader(ctx, object : TrackingUploader.Listener {
                            override fun onUploaded(ended: Set<String>) {}
                            override fun onFailed(kind: String) {}
                        })
                        up.flush(u, base, g, dev, evidenceOnly = true)
                        up.shutdown() // the queued upload still finishes
                        result.success(true)
                    }
                    "takeLaunchRoute" -> { val r = pendingRoute; pendingRoute = null; result.success(r) }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("TRACKING", e.javaClass.simpleName, null)
            }
        }
    }

    /** The app is already running and a notification was tapped. */
    fun routeArrived(route: String) {
        pendingRoute = route
        channel.invokeMethod("route", route)
    }
}
