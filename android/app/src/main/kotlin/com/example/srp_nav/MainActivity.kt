package com.example.srp_nav

import android.Manifest
import android.content.pm.PackageManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.google.ar.core.ArCoreApk
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    private var tracker: ArCoreTracker? = null
    private var eventSink: EventChannel.EventSink? = null
    private var pendingStartResult: MethodChannel.Result? = null
    private var userRequestedInstall = true

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            EVENT_CHANNEL
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                eventSink = events
            }

            override fun onCancel(arguments: Any?) {
                eventSink = null
            }
        })

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            METHOD_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startAR" -> startARCore(result)
                "stopAR" -> stopARCore(result)
                "isSupported" -> {
                    val availability = ArCoreApk.getInstance().checkAvailability(this)
                    result.success(availability.isSupported)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun startARCore(result: MethodChannel.Result) {
        // 1. Camera permission check.
        if (ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.CAMERA
            ) != PackageManager.PERMISSION_GRANTED
        ) {
            pendingStartResult = result
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.CAMERA),
                CAMERA_PERMISSION_CODE
            )
            return
        }

        // 2. ARCore availability & Google Play Services for AR install check.
        try {
            val availability = ArCoreApk.getInstance().checkAvailability(this)
            if (availability.isTransient) {
                result.error("AR_CHECKING", "Checking ARCore availability, try again", null)
                return
            }
            if (!availability.isSupported) {
                result.error("AR_UNSUPPORTED", "ARCore is not supported on this device", null)
                return
            }

            when (ArCoreApk.getInstance().requestInstall(this, userRequestedInstall)) {
                ArCoreApk.InstallStatus.INSTALL_REQUESTED -> {
                    userRequestedInstall = false
                    result.error(
                        "AR_INSTALL_REQUESTED",
                        "Installing Google Play Services for AR",
                        null
                    )
                    return
                }
                ArCoreApk.InstallStatus.INSTALLED -> {
                    // Proceed to launch tracker.
                }
            }
        } catch (e: Exception) {
            result.error("AR_ERROR", e.message ?: "ARCore check failed", null)
            return
        }

        // 3. Start background GL ARCore tracker.
        val activeTracker = tracker ?: ArCoreTracker(this) { event ->
            eventSink?.success(event)
        }.also { tracker = it }

        activeTracker.start { outcome ->
            outcome
                .onSuccess { msg -> result.success(msg) }
                .onFailure { err -> result.error("AR_ERROR", err.message, null) }
        }
    }

    private fun stopARCore(result: MethodChannel.Result) {
        pendingStartResult = null
        val activeTracker = tracker
        if (activeTracker == null) {
            result.success("ARCore stopped")
            return
        }
        tracker = null
        activeTracker.stop {
            result.success("ARCore stopped")
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == CAMERA_PERMISSION_CODE) {
            val pending = pendingStartResult ?: return
            pendingStartResult = null
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                startARCore(pending)
            } else {
                pending.error("CAMERA_PERMISSION", "Camera permission denied", null)
            }
        }
    }

    override fun onResume() {
        super.onResume()
        tracker?.resume()
    }

    override fun onPause() {
        super.onPause()
        tracker?.pause()
    }

    override fun onDestroy() {
        tracker?.stop()
        tracker = null
        eventSink = null
        super.onDestroy()
    }

    companion object {
        private const val METHOD_CHANNEL = "srp_nav/arcore"
        private const val EVENT_CHANNEL = "srp_nav/arcore_events"
        private const val CAMERA_PERMISSION_CODE = 1001
    }
}
