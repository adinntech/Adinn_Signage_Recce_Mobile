package com.example.signage_recce

import android.content.Intent
import com.example.signage_recce.ar.ArBridge
import com.example.signage_recce.tracking.TrackingBridge
import com.example.signage_recce.tracking.TrackingService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var tracking: TrackingBridge? = null
    private var launchRoute: String? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        launchRoute = intent?.getStringExtra(TrackingService.EXTRA_ROUTE)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        intent.getStringExtra(TrackingService.EXTRA_ROUTE)?.let { tracking?.routeArrived(it) }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Camera AR (ARCore) bridge + native view. Isolated: devices without
        // ARCore never create a session and the rest of the app is unaffected.
        val ar = ArBridge(this, flutterEngine.dartExecutor.binaryMessenger)
        flutterEngine.platformViewsController.registry.registerViewFactory("adinn/ar_view", ar.viewFactory)
        // Saves generated PDFs to the public Downloads folder (MediaStore).
        FileSaverBridge(this, flutterEngine.dartExecutor.binaryMessenger)
        // One device-level foreground location service shared by all active project sessions.
        tracking = TrackingBridge(this, flutterEngine.dartExecutor.binaryMessenger).also { it.pendingRoute = launchRoute }
    }
}
