package com.example.signage_recce

import com.example.signage_recce.ar.ArBridge
import io.flutter.embedding.android.FlutterActivity
import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var callRecording: CallRecordingBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Camera AR (ARCore) bridge + native view. Isolated: devices without
        // ARCore never create a session and the rest of the app is unaffected.
        val ar = ArBridge(this, flutterEngine.dartExecutor.binaryMessenger)
        flutterEngine.platformViewsController.registry.registerViewFactory("adinn/ar_view", ar.viewFactory)
        // Saves generated PDFs to the public Downloads folder (MediaStore).
        FileSaverBridge(this, flutterEngine.dartExecutor.binaryMessenger)
        // Folder-based detection of the phone's own call recordings (off by default; no extra permission).
        callRecording = CallRecordingBridge(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (callRecording?.onActivityResult(requestCode, resultCode, data) == true) return
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }
}
