package com.example.srp_nav

import android.Manifest
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.view.Surface
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.google.ar.core.ArCoreApk
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val relocalizer = OrbRelocalizer()
    private lateinit var mapStore: SlamMapStore

    private var tracker: ArCoreTracker? = null
    private var eventSink: EventChannel.EventSink? = null
    private var pendingStartResult: MethodChannel.Result? = null
    private var pendingStartMode: String = ArCoreTracker.MODE_MAP
    private var pendingMapId: String? = null
    private var userRequestedInstall = true
    private var textureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var previewSurface: Surface? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        mapStore = SlamMapStore(applicationContext)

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
                "startAR" -> {
                    val mode = call.argument<String>("mode") ?: ArCoreTracker.MODE_MAP
                    val mapId = call.argument<String>("mapId")
                    startARCore(flutterEngine, mode, mapId, result)
                }
                "stopAR" -> stopARCore(result)
                "relocalize" -> {
                    tracker?.triggerRelocalize()
                    result.success(true)
                }
                "isSupported" -> {
                    val availability = ArCoreApk.getInstance().checkAvailability(this)
                    result.success(availability.isSupported)
                }
                "saveMap" -> {
                    val name = call.argument<String>("name") ?: "Walk Map"
                    val mapJson = call.argument<String>("mapJson") ?: "{}"
                    ioExecutor.execute {
                        try {
                            val orbBytes = if (relocalizer.keyframeCount > 0) {
                                relocalizer.serialize()
                            } else {
                                null
                            }
                            val saved = mapStore.saveMap(
                                name = name,
                                mapJson = mapJson,
                                orbBytes = orbBytes,
                                keyframeCount = relocalizer.keyframeCount,
                            )
                            mainHandler.post { result.success(saved) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("SAVE_ERROR", e.message ?: "Failed to save map", null)
                            }
                        }
                    }
                }
                "listMaps" -> {
                    ioExecutor.execute {
                        val maps = mapStore.listMaps()
                        mainHandler.post { result.success(maps) }
                    }
                }
                "loadMap" -> {
                    val mapId = call.argument<String>("mapId")
                    if (mapId.isNullOrBlank()) {
                        result.error("INVALID_MAP", "Missing mapId", null)
                        return@setMethodCallHandler
                    }
                    ioExecutor.execute {
                        val json = mapStore.loadMapJson(mapId)
                        mainHandler.post {
                            if (json == null) {
                                result.error("NOT_FOUND", "Map not found", null)
                            } else {
                                result.success(json)
                            }
                        }
                    }
                }
                "deleteMap" -> {
                    val mapId = call.argument<String>("mapId")
                    if (mapId.isNullOrBlank()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    ioExecutor.execute {
                        val deleted = mapStore.deleteMap(mapId)
                        mainHandler.post { result.success(deleted) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun startARCore(
        flutterEngine: FlutterEngine,
        mode: String,
        mapId: String?,
        result: MethodChannel.Result,
    ) {
        if (ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.CAMERA
            ) != PackageManager.PERMISSION_GRANTED
        ) {
            pendingStartResult = result
            pendingStartMode = mode
            pendingMapId = mapId
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.CAMERA),
                CAMERA_PERMISSION_CODE
            )
            return
        }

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
                    // Proceed.
                }
            }
        } catch (e: Exception) {
            result.error("AR_ERROR", e.message ?: "ARCore check failed", null)
            return
        }

        if (mode == ArCoreTracker.MODE_NAVIGATE && !mapId.isNullOrBlank()) {
            ioExecutor.execute {
                val bytes = mapStore.loadOrbBytes(mapId)
                val loaded = if (bytes != null) relocalizer.deserialize(bytes) else 0
                mainHandler.post {
                    if (loaded == 0) {
                        result.error(
                            "NO_KEYFRAMES",
                            "Saved map has no visual keyframes for relocalization",
                            null
                        )
                    } else {
                        launchTracker(flutterEngine, mode, result)
                    }
                }
            }
            return
        }

        launchTracker(flutterEngine, mode, result)
    }

    private fun launchTracker(
        flutterEngine: FlutterEngine,
        mode: String,
        result: MethodChannel.Result,
    ) {
        val existingTracker = tracker
        val existingEntry = textureEntry
        if (existingTracker != null && existingEntry != null) {
            result.success(
                mapOf(
                    "message" to "ARCore SLAM already running",
                    "textureId" to existingEntry.id(),
                    "width" to ArCoreTracker.DEFAULT_PREVIEW_WIDTH,
                    "height" to ArCoreTracker.DEFAULT_PREVIEW_HEIGHT,
                )
            )
            return
        }

        releasePreviewTexture()
        val entry = flutterEngine.renderer.createSurfaceTexture()
        entry.surfaceTexture().setDefaultBufferSize(
            ArCoreTracker.DEFAULT_PREVIEW_WIDTH,
            ArCoreTracker.DEFAULT_PREVIEW_HEIGHT,
        )
        val surface = Surface(entry.surfaceTexture())
        textureEntry = entry
        previewSurface = surface

        val activeTracker = ArCoreTracker(this, relocalizer) { event ->
            eventSink?.success(event)
        }.also { tracker = it }

        activeTracker.start(
            mode = mode,
            outputSurface = surface,
            width = ArCoreTracker.DEFAULT_PREVIEW_WIDTH,
            height = ArCoreTracker.DEFAULT_PREVIEW_HEIGHT,
        ) { outcome ->
            outcome
                .onSuccess { msg ->
                    result.success(
                        mapOf(
                            "message" to msg,
                            "textureId" to entry.id(),
                            "width" to ArCoreTracker.DEFAULT_PREVIEW_WIDTH,
                            "height" to ArCoreTracker.DEFAULT_PREVIEW_HEIGHT,
                        )
                    )
                }
                .onFailure { err ->
                    tracker = null
                    releasePreviewTexture()
                    result.error("AR_ERROR", err.message, null)
                }
        }
    }

    private fun stopARCore(result: MethodChannel.Result) {
        pendingStartResult = null
        val activeTracker = tracker
        tracker = null
        if (activeTracker == null) {
            releasePreviewTexture()
            result.success("ARCore stopped")
            return
        }
        activeTracker.stop {
            releasePreviewTexture()
            result.success("ARCore stopped")
        }
    }

    private fun releasePreviewTexture() {
        previewSurface?.release()
        previewSurface = null
        textureEntry?.release()
        textureEntry = null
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
            val engine = flutterEngine
            if (engine != null &&
                grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            ) {
                startARCore(engine, pendingStartMode, pendingMapId, pending)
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
        pendingStartResult = null
        val activeTracker = tracker
        tracker = null
        eventSink = null
        if (activeTracker != null) {
            activeTracker.stop { releasePreviewTexture() }
        } else {
            releasePreviewTexture()
        }
        ioExecutor.shutdownNow()
        super.onDestroy()
    }

    companion object {
        private const val METHOD_CHANNEL = "srp_nav/arcore"
        private const val EVENT_CHANNEL = "srp_nav/arcore_events"
        private const val CAMERA_PERMISSION_CODE = 1001
    }
}
