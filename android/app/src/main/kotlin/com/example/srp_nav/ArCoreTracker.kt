package com.example.srp_nav

import android.app.Activity
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.DisplayMetrics
import android.view.Surface
import com.google.ar.core.Config
import com.google.ar.core.Frame
import com.google.ar.core.Session
import com.google.ar.core.TrackingFailureReason
import com.google.ar.core.TrackingState
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.roundToInt

/**
 * Runs an ARCore [Session] on a dedicated background GL thread using an
 * offscreen EGL14 pbuffer context so it can perform 6-DoF SLAM tracking and
 * extract sparse 3D feature-cloud map points without interfering with
 * Flutter's rendering surface.
 *
 * Coordinate conversion (both right-handed):
 *   ARCore world: +X right, +Y up, -Z forward
 *   App world:    +X right, +Y forward, +Z up
 *   => (x, y, z)_app = (ax, -az, ay)
 */
class ArCoreTracker(
    private val activity: Activity,
    private val onEvent: (Map<String, Any?>) -> Unit,
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var glThread: HandlerThread? = null
    private var glHandler: Handler? = null

    private var session: Session? = null
    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    private var cameraTextureId: Int = -1

    private val running = AtomicBoolean(false)
    private val paused = AtomicBoolean(false)
    private val voxelKeys = HashSet<Long>()
    private var lastPointCloudMs = 0L
    private var lastState: String = ""
    private var startTimeMs = 0L

    private val updateRunnable = object : Runnable {
        override fun run() {
            if (!running.get() || paused.get()) return
            stepFrame()
            if (running.get() && !paused.get()) {
                glHandler?.postDelayed(this, FRAME_INTERVAL_MS)
            }
        }
    }

    fun start(onReady: (Result<String>) -> Unit) {
        if (running.get()) {
            onReady(Result.success("ARCore SLAM already running"))
            return
        }

        val thread = HandlerThread("srp_nav_arcore_gl").apply { start() }
        val handler = Handler(thread.looper)
        glThread = thread
        glHandler = handler
        voxelKeys.clear()
        lastPointCloudMs = 0L
        lastState = ""
        startTimeMs = System.currentTimeMillis()
        paused.set(false)

        handler.post {
            try {
                initEgl()
                cameraTextureId = createExternalTexture()

                val arSession = Session(activity)
                val config = Config(arSession).apply {
                    updateMode = Config.UpdateMode.LATEST_CAMERA_IMAGE
                    planeFindingMode = Config.PlaneFindingMode.HORIZONTAL_AND_VERTICAL
                    focusMode = Config.FocusMode.AUTO
                }
                arSession.configure(config)
                arSession.setCameraTextureName(cameraTextureId)

                val (rot, w, h) = getDisplayInfo()
                arSession.setDisplayGeometry(rot, w, h)
                arSession.resume()

                session = arSession
                running.set(true)

                emit(
                    mapOf(
                        "type" to "state",
                        "trackingState" to "INITIALIZING",
                        "message" to "Move phone slowly to map surroundings",
                    )
                )
                handler.post(updateRunnable)
                mainHandler.post { onReady(Result.success("ARCore SLAM started")) }
            } catch (e: Exception) {
                releaseInternal()
                running.set(false)
                mainHandler.post {
                    onReady(Result.failure(e))
                    thread.quitSafely()
                }
                glThread = null
                glHandler = null
            }
        }
    }

    fun pause() {
        if (!running.get()) return
        paused.set(true)
        glHandler?.let { h ->
            h.removeCallbacks(updateRunnable)
            h.post {
                try {
                    session?.pause()
                } catch (_: Exception) {
                }
            }
        }
    }

    fun resume() {
        if (!running.get() || !paused.get()) return
        paused.set(false)
        glHandler?.post {
            try {
                session?.resume()
                glHandler?.post(updateRunnable)
            } catch (e: Exception) {
                emit(
                    mapOf(
                        "type" to "state",
                        "trackingState" to "ERROR",
                        "message" to (e.message ?: "Failed to resume ARCore"),
                    )
                )
            }
        }
    }

    fun stop(onDone: (() -> Unit)? = null) {
        val handler = glHandler
        val thread = glThread
        running.set(false)
        paused.set(false)

        if (handler == null || thread == null) {
            onDone?.let { mainHandler.post(it) }
            return
        }

        handler.removeCallbacks(updateRunnable)
        glHandler = null
        glThread = null

        handler.post {
            releaseInternal()
            thread.quitSafely()
            onDone?.let { mainHandler.post(it) }
        }
    }

    private fun stepFrame() {
        val arSession = session ?: return
        try {
            val frame: Frame = arSession.update()
            val camera = frame.camera
            val state = camera.trackingState

            val stateName = state.name
            if (stateName != lastState) {
                lastState = stateName
                val msg = when (state) {
                    TrackingState.TRACKING -> "SLAM tracking active"
                    TrackingState.PAUSED -> failureMessage(camera.trackingFailureReason)
                    TrackingState.STOPPED -> "Tracking stopped"
                }
                emit(
                    mapOf(
                        "type" to "state",
                        "trackingState" to stateName,
                        "message" to msg,
                    )
                )
            }

            if (state != TrackingState.TRACKING) return

            val pose = camera.pose
            // Convert ARCore (x right, y up, -z forward) -> App (x right, y forward, z up).
            val tx = pose.tx().toDouble()
            val ty = -pose.tz().toDouble()
            val tz = pose.ty().toDouble()
            val nowMs = System.currentTimeMillis()
            val elapsedSec = (nowMs - startTimeMs) / 1000.0

            val payload = HashMap<String, Any?>(8)
            payload["type"] = "update"
            payload["trackingState"] = "TRACKING"
            payload["t"] = elapsedSec
            payload["x"] = tx
            payload["y"] = ty
            payload["z"] = tz

            // Throttle point-cloud reads and send only newly discovered voxel cells.
            if (nowMs - lastPointCloudMs >= POINT_CLOUD_INTERVAL_MS &&
                voxelKeys.size < MAX_MAP_POINTS
            ) {
                lastPointCloudMs = nowMs
                val added = acquireNewMapPoints(frame)
                if (added.isNotEmpty()) {
                    payload["points"] = added
                }
                payload["totalPoints"] = voxelKeys.size
            }

            emit(payload)
        } catch (_: Exception) {
            // Transient camera/session errors can occur during lifecycle transitions.
        }
    }

    private fun acquireNewMapPoints(frame: Frame): DoubleArray {
        val added = ArrayList<Double>()
        frame.acquirePointCloud().use { cloud ->
            val buf = cloud.points
            while (buf.remaining() >= 4 && voxelKeys.size < MAX_MAP_POINTS) {
                val ax = buf.get()
                val ay = buf.get()
                val az = buf.get()
                val conf = buf.get()
                if (conf < MIN_CONFIDENCE) continue

                val x = ax.toDouble()
                val y = -az.toDouble()
                val z = ay.toDouble()

                // Quantize into 10 cm voxels to deduplicate and bound map size.
                val gx = (x * VOXEL_INV).roundToInt()
                val gy = (y * VOXEL_INV).roundToInt()
                val gz = (z * VOXEL_INV).roundToInt()
                val key = packKey(gx, gy, gz)
                if (voxelKeys.add(key)) {
                    added.add(x)
                    added.add(y)
                    added.add(z)
                    added.add(conf.toDouble())
                }
            }
        }
        return added.toDoubleArray()
    }

    private fun packKey(x: Int, y: Int, z: Int): Long {
        // 21 bits per signed axis (~±100m at 10 cm resolution).
        val mask = 0x1FFFFFL
        return ((x.toLong() and mask) shl 42) or
            ((y.toLong() and mask) shl 21) or
            (z.toLong() and mask)
    }

    private fun failureMessage(reason: TrackingFailureReason): String = when (reason) {
        TrackingFailureReason.NONE -> "Initializing SLAM…"
        TrackingFailureReason.BAD_STATE -> "ARCore session error"
        TrackingFailureReason.INSUFFICIENT_LIGHT -> "More light needed for tracking"
        TrackingFailureReason.EXCESSIVE_MOTION -> "Moving too fast — slow down"
        TrackingFailureReason.INSUFFICIENT_FEATURES -> "Point camera at textured surfaces"
        TrackingFailureReason.CAMERA_UNAVAILABLE -> "Camera is in use by another app"
    }

    private fun getDisplayInfo(): Triple<Int, Int, Int> {
        val metrics: DisplayMetrics = activity.resources.displayMetrics
        val width = metrics.widthPixels.coerceAtLeast(1)
        val height = metrics.heightPixels.coerceAtLeast(1)
        @Suppress("DEPRECATION")
        val rotation = activity.windowManager.defaultDisplay?.rotation ?: Surface.ROTATION_0
        return Triple(rotation, width, height)
    }

    private fun initEgl() {
        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (eglDisplay === EGL14.EGL_NO_DISPLAY) {
            throw RuntimeException("Unable to get EGL14 display")
        }
        val version = IntArray(2)
        if (!EGL14.eglInitialize(eglDisplay, version, 0, version, 1)) {
            throw RuntimeException("Unable to initialize EGL14")
        }
        val configAttribs = intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT,
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val numConfigs = IntArray(1)
        if (!EGL14.eglChooseConfig(
                eglDisplay, configAttribs, 0, configs, 0, 1, numConfigs, 0
            ) || numConfigs[0] == 0
        ) {
            throw RuntimeException("Unable to choose EGL config")
        }
        val contextAttribs = intArrayOf(
            EGL14.EGL_CONTEXT_CLIENT_VERSION, 2,
            EGL14.EGL_NONE,
        )
        eglContext = EGL14.eglCreateContext(
            eglDisplay, configs[0], EGL14.EGL_NO_CONTEXT, contextAttribs, 0
        )
        if (eglContext === EGL14.EGL_NO_CONTEXT) {
            throw RuntimeException("Unable to create EGL context")
        }
        val surfaceAttribs = intArrayOf(
            EGL14.EGL_WIDTH, 1,
            EGL14.EGL_HEIGHT, 1,
            EGL14.EGL_NONE,
        )
        eglSurface = EGL14.eglCreatePbufferSurface(eglDisplay, configs[0], surfaceAttribs, 0)
        if (eglSurface === EGL14.EGL_NO_SURFACE) {
            throw RuntimeException("Unable to create EGL pbuffer surface")
        }
        if (!EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)) {
            throw RuntimeException("eglMakeCurrent failed")
        }
    }

    private fun createExternalTexture(): Int {
        val textures = IntArray(1)
        GLES20.glGenTextures(1, textures, 0)
        val texId = textures[0]
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texId)
        GLES20.glTexParameteri(
            GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR
        )
        GLES20.glTexParameteri(
            GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR
        )
        GLES20.glTexParameteri(
            GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE
        )
        GLES20.glTexParameteri(
            GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE
        )
        return texId
    }

    private fun releaseInternal() {
        try {
            session?.pause()
        } catch (_: Exception) {
        }
        try {
            session?.close()
        } catch (_: Exception) {
        }
        session = null

        if (cameraTextureId != -1) {
            try {
                GLES20.glDeleteTextures(1, intArrayOf(cameraTextureId), 0)
            } catch (_: Exception) {
            }
            cameraTextureId = -1
        }

        if (eglDisplay !== EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(
                eglDisplay,
                EGL14.EGL_NO_SURFACE,
                EGL14.EGL_NO_SURFACE,
                EGL14.EGL_NO_CONTEXT,
            )
            if (eglSurface !== EGL14.EGL_NO_SURFACE) {
                EGL14.eglDestroySurface(eglDisplay, eglSurface)
                eglSurface = EGL14.EGL_NO_SURFACE
            }
            if (eglContext !== EGL14.EGL_NO_CONTEXT) {
                EGL14.eglDestroyContext(eglDisplay, eglContext)
                eglContext = EGL14.EGL_NO_CONTEXT
            }
            EGL14.eglTerminate(eglDisplay)
            eglDisplay = EGL14.EGL_NO_DISPLAY
        }
    }

    private fun emit(event: Map<String, Any?>) {
        mainHandler.post { onEvent(event) }
    }

    companion object {
        private const val FRAME_INTERVAL_MS = 66L // ~15 Hz pose tracking
        private const val POINT_CLOUD_INTERVAL_MS = 200L // ~5 Hz SLAM map updates
        private const val MIN_CONFIDENCE = 0.30f
        private const val VOXEL_INV = 10.0 // 10 cm voxel grid
        private const val MAX_MAP_POINTS = 4000
    }
}
