package com.example.signage_recce.tracking

import android.content.Context
import com.example.signage_recce.tracking.motion.CaptureMode
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Flutter <-> native: start/update/stop the one device service, drain the hand-over file, read the launch route of a tapped notification. */
class TrackingBridge(private val ctx: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "adinn/tracking")

    /** Set by MainActivity when a notification brought the app forward; read once by Flutter. */
    var pendingRoute: String? = null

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
                    "drain" -> result.success(TrackingInbox.drain(ctx, call.argument<String>("userId") ?: ""))
                    "ack" -> { TrackingInbox.ack(ctx, call.argument<String>("userId") ?: ""); result.success(true) }
                    "status" -> result.success(TrackingService.status(ctx, call.argument<String>("userId") ?: ""))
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
