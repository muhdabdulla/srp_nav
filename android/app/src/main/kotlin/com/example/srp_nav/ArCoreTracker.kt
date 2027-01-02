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
import com.google.ar.core.Coordinates2d
import com.google.ar.core.Frame
import com.google.ar.core.Plane
import com.google.ar.core.Session
import com.google.ar.core.TrackingFailureReason
import com.google.ar.core.TrackingState
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.roundToInt

/**
 * Runs an ARCore [Session] on a dedicated background GL thread, optionally
 * rendering the live camera feed into a Flutter [Surface] texture while
 * supporting offline mapping and OpenCV ORB visual relocalization:
 *
 *  - `MODE_MAP`: streams 6-DoF pose, 8 cm voxelized 3D point cloud, detected
 *    3D environment planes, AND captures offline OpenCV ORB keyframes.
 *  - `MODE_NAVIGATE`: loads saved ORB keyframes, visually relocalizes via
 *    `solvePnPRansac` into the saved map's coordinate frame (4-DoF yaw +
 *    translation), and streams the live pose aligned inside the saved map.
 *
 * Coordinate conversion (both right-handed):
 *   ARCore world: +X right, +Y up, -Z forward
 *   App world:    +X right, +Y forward, +Z up
 *   => (x, y, z)_app = (ax, -az, ay)
 */
class ArCoreTracker(
    private val activity: Activity,
    private val relocalizer: OrbRelocalizer,
    private val onEvent: (Map<String, Any?>) -> Unit,
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var glThread: HandlerThread? = null
    private var glHandler: Handler? = null

    private var session: Session? = null
    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    private var previewWidth: Int = DEFAULT_PREVIEW_WIDTH
    private var previewHeight: Int = DEFAULT_PREVIEW_HEIGHT
    private var hasWindowSurface: Boolean = false

    private var cameraTextureId: Int = -1
    private var shaderProgram: Int = 0
    private var posAttr: Int = -1
    private var texAttr: Int = -1
    private var texUniform: Int = -1
    private var uvInitialized: Boolean = false

    private val quadCoords: FloatBuffer = allocateFloatBuffer(
        floatArrayOf(
            -1.0f, -1.0f,
            1.0f, -1.0f,
            -1.0f, 1.0f,
            1.0f, 1.0f,
        )
    )
    private val quadTexCoords: FloatBuffer = allocateFloatBuffer(
        floatArrayOf(
            0.0f, 1.0f,
            1.0f, 1.0f,
            0.0f, 0.0f,
            1.0f, 0.0f,
        )
    )

    private val running = AtomicBoolean(false)
    private val paused = AtomicBoolean(false)
    private val forceRelocalize = AtomicBoolean(false)

    private var mode: String = MODE_MAP
    private var tSavedLive: FloatArray? = null
    private var relocalizedInliers: Int = 0

    private val voxelKeys = HashSet<Long>()
    private var lastPoseMs = 0L
    private var lastPointCloudMs = 0L
    private var lastPlanesMs = 0L
    private var lastKfCheckMs = 0L
    private var lastRelocAttemptMs = 0L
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

    fun start(
        mode: String = MODE_MAP,
        outputSurface: Surface? = null,
        width: Int = DEFAULT_PREVIEW_WIDTH,
        height: Int = DEFAULT_PREVIEW_HEIGHT,
        onReady: (Result<String>) -> Unit,
    ) {
        if (running.get()) {
            onReady(Result.success("ARCore SLAM already running"))
            return
        }

        val thread = HandlerThread("srp_nav_arcore_gl").apply { start() }
        val handler = Handler(thread.looper)
        glThread = thread
        glHandler = handler
        this.mode = mode
        previewWidth = width.coerceAtLeast(1)
        previewHeight = height.coerceAtLeast(1)
        uvInitialized = false
        tSavedLive = null
        relocalizedInliers = 0
        forceRelocalize.set(false)
        voxelKeys.clear()
        lastPoseMs = 0L
        lastPointCloudMs = 0L
        lastPlanesMs = 0L
        lastKfCheckMs = 0L
        lastRelocAttemptMs = 0L
        lastState = ""
        startTimeMs = System.currentTimeMillis()
        paused.set(false)

        handler.post {
            try {
                // Initialize OpenCV on the worker thread (pure CPU, no GPU needed).
                val cvOk = relocalizer.ensureInitialized()
                if (mode == MODE_MAP) {
                    relocalizer.reset()
                }

                initEgl(outputSurface)
                cameraTextureId = createExternalTexture()
                if (hasWindowSurface) {
                    initCameraShader()
                }

                val arSession = Session(activity)
                val config = Config(arSession).apply {
                    updateMode = Config.UpdateMode.LATEST_CAMERA_IMAGE
                    planeFindingMode = if (mode == MODE_MAP) {
                        Config.PlaneFindingMode.HORIZONTAL_AND_VERTICAL
                    } else {
                        Config.PlaneFindingMode.DISABLED
                    }
                    focusMode = Config.FocusMode.AUTO
                }
                arSession.configure(config)
                arSession.setCameraTextureName(cameraTextureId)

                if (hasWindowSurface) {
                    arSession.setDisplayGeometry(Surface.ROTATION_0, previewWidth, previewHeight)
                } else {
                    val (rot, w, h) = getDisplayInfo()
                    arSession.setDisplayGeometry(rot, w, h)
                }
                arSession.resume()

                session = arSession
                running.set(true)

                val initMsg = when {
                    mode == MODE_NAVIGATE && !cvOk ->
                        "OpenCV failed to load — cannot relocalize"
                    mode == MODE_NAVIGATE ->
                        "Point camera at mapped area to locate position"
                    cvOk ->
                        "Move phone slowly to capture 3D map"
                    else ->
                        "Mapping 3D environment (relocalization unavailable)"
                }
                emit(
                    mapOf(
                        "type" to "state",
                        "trackingState" to "INITIALIZING",
                        "message" to initMsg,
                        "keyframeCount" to relocalizer.keyframeCount,
                        "localized" to false,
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

    fun triggerRelocalize() {
        tSavedLive = null
        relocalizedInliers = 0
        forceRelocalize.set(true)
        emit(
            mapOf(
                "type" to "relocalize",
                "localized" to false,
                "message" to "Re-localizing — aim camera at a mapped area",
            )
        )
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

            // Render live camera image into Flutter's SurfaceTexture.
            if (hasWindowSurface && shaderProgram != 0) {
                renderCameraFrame(frame)
            }

            val camera = frame.camera
            val state = camera.trackingState
            val stateName = state.name
            if (stateName != lastState) {
                lastState = stateName
                val msg = when (state) {
                    TrackingState.TRACKING -> if (mode == MODE_NAVIGATE) {
                        if (tSavedLive != null) "Localized — navigating"
                        else "Point camera at mapped area to locate position"
                    } else {
                        "3D environment mapping active"
                    }
                    TrackingState.PAUSED -> failureMessage(camera.trackingFailureReason)
                    TrackingState.STOPPED -> "Tracking stopped"
                }
                emit(
                    mapOf(
                        "type" to "state",
                        "trackingState" to stateName,
                        "message" to msg,
                        "localized" to (tSavedLive != null),
                        "keyframeCount" to relocalizer.keyframeCount,
                    )
                )
            }

            if (state != TrackingState.TRACKING) return

            val nowMs = System.currentTimeMillis()
            if (mode == MODE_NAVIGATE) {
                stepNavigate(frame, nowMs)
            } else {
                stepMap(arSession, frame, nowMs)
            }
        } catch (_: Exception) {
            // Transient camera/session errors can occur during lifecycle transitions.
        }
    }

    private fun renderCameraFrame(frame: Frame) {
        if (!uvInitialized || frame.hasDisplayGeometryChanged()) {
            quadCoords.position(0)
            quadTexCoords.position(0)
            frame.transformCoordinates2d(
                Coordinates2d.OPENGL_NORMALIZED_DEVICE_COORDINATES,
                quadCoords,
                Coordinates2d.TEXTURE_NORMALIZED,
                quadTexCoords,
            )
            uvInitialized = true
        }

        GLES20.glViewport(0, 0, previewWidth, previewHeight)
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)

        GLES20.glUseProgram(shaderProgram)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, cameraTextureId)
        GLES20.glUniform1i(texUniform, 0)

        quadCoords.position(0)
        GLES20.glVertexAttribPointer(posAttr, 2, GLES20.GL_FLOAT, false, 0, quadCoords)
        GLES20.glEnableVertexAttribArray(posAttr)

        quadTexCoords.position(0)
        GLES20.glVertexAttribPointer(texAttr, 2, GLES20.GL_FLOAT, false, 0, quadTexCoords)
        GLES20.glEnableVertexAttribArray(texAttr)

        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)

        GLES20.glDisableVertexAttribArray(posAttr)
        GLES20.glDisableVertexAttribArray(texAttr)

        EGL14.eglSwapBuffers(eglDisplay, eglSurface)
    }

    private fun stepMap(arSession: Session, frame: Frame, nowMs: Long) {
        if (nowMs - lastPoseMs < POSE_INTERVAL_MS) return
        lastPoseMs = nowMs

        val pose = frame.camera.pose
        val tx = pose.tx().toDouble()
        val ty = -pose.tz().toDouble()
        val tz = pose.ty().toDouble()

        val zAxis = pose.zAxis
        val fx = -zAxis[0].toDouble()
        val fy = zAxis[2].toDouble()
        val fz = -zAxis[1].toDouble()
        val elapsedSec = (nowMs - startTimeMs) / 1000.0

        val payload = HashMap<String, Any?>(14)
        payload["type"] = "update"
        payload["trackingState"] = "TRACKING"
        payload["t"] = elapsedSec
        payload["x"] = tx
        payload["y"] = ty
        payload["z"] = tz
        payload["fx"] = fx
        payload["fy"] = fy
        payload["fz"] = fz
        payload["keyframeCount"] = relocalizer.keyframeCount

        // Stream newly discovered voxelized 3D feature points AND feed raw points to ORB.
        if (nowMs - lastPointCloudMs >= POINT_CLOUD_INTERVAL_MS) {
            lastPointCloudMs = nowMs
            val added = acquireNewMapPoints(frame)
            if (added.isNotEmpty()) {
                payload["points"] = added
            }
            payload["totalPoints"] = voxelKeys.size
        }

        // Capture ORB keyframe when moving/rotating sufficiently (pure CPU).
        if (nowMs - lastKfCheckMs >= KEYFRAME_CHECK_MS) {
            lastKfCheckMs = nowMs
            if (relocalizer.shouldCaptureKeyframe(pose)) {
                if (relocalizer.captureKeyframe(frame)) {
                    payload["keyframeCount"] = relocalizer.keyframeCount
                }
            }
        }

        // Stream live optimized 3D environment planes.
        if (nowMs - lastPlanesMs >= PLANES_INTERVAL_MS) {
            lastPlanesMs = nowMs
            payload["planes"] = acquirePlanes(arSession)
        }

        emit(payload)
    }

    private fun stepNavigate(frame: Frame, nowMs: Long) {
        val needsReloc = tSavedLive == null || forceRelocalize.get()
        if (needsReloc && nowMs - lastRelocAttemptMs >= RELOC_INTERVAL_MS) {
            lastRelocAttemptMs = nowMs
            val result = relocalizer.relocalize(frame)
            if (result != null) {
                tSavedLive = result.transform
                relocalizedInliers = result.inliers
                forceRelocalize.set(false)
                emit(
                    mapOf(
                        "type" to "relocalize",
                        "localized" to true,
                        "inliers" to result.inliers,
                        "matchedKeyframe" to result.matchedKeyframe,
                        "message" to "Localized (${result.inliers} matches)",
                    )
                )
            }
        }

        val m = tSavedLive ?: return
        if (nowMs - lastPoseMs < POSE_INTERVAL_MS) return
        lastPoseMs = nowMs

        val pose = frame.camera.pose
        val lpx = pose.tx()
        val lpy = pose.ty()
        val lpz = pose.tz()

        val sax = (m[0] * lpx + m[1] * lpy + m[2] * lpz + m[3]).toDouble()
        val say = (m[4] * lpx + m[5] * lpy + m[6] * lpz + m[7]).toDouble()
        val saz = (m[8] * lpx + m[9] * lpy + m[10] * lpz + m[11]).toDouble()

        val zAxis = pose.zAxis
        val lfx = -zAxis[0]
        val lfy = -zAxis[1]
        val lfz = -zAxis[2]
        val sfx = (m[0] * lfx + m[1] * lfy + m[2] * lfz).toDouble()
        val sfy = (m[4] * lfx + m[5] * lfy + m[6] * lfz).toDouble()
        val sfz = (m[8] * lfx + m[9] * lfy + m[10] * lfz).toDouble()

        val elapsedSec = (nowMs - startTimeMs) / 1000.0
        emit(
            mapOf(
                "type" to "update",
                "trackingState" to "TRACKING",
                "localized" to true,
                "inliers" to relocalizedInliers,
                "t" to elapsedSec,
                "x" to sax,
                "y" to -saz,
                "z" to say,
                "fx" to sfx,
                "fy" to -sfz,
                "fz" to sfy,
            )
        )
    }

    private fun acquireNewMapPoints(frame: Frame): DoubleArray {
        val added = ArrayList<Double>()
        val rawForOrb = ArrayList<Float>()
        frame.acquirePointCloud().use { cloud ->
            val buf = cloud.points
            while (buf.remaining() >= 4) {
                val ax = buf.get()
                val ay = buf.get()
                val az = buf.get()
                val conf = buf.get()
                if (conf < MIN_CONFIDENCE) continue

                rawForOrb.add(ax)
                rawForOrb.add(ay)
                rawForOrb.add(az)

                if (voxelKeys.size < MAX_MAP_POINTS) {
                    val x = ax.toDouble()
                    val y = -az.toDouble()
                    val z = ay.toDouble()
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
        }
        if (rawForOrb.isNotEmpty()) {
            relocalizer.addWorldPoints(rawForOrb.toFloatArray())
        }
        return added.toDoubleArray()
    }

    private fun acquirePlanes(arSession: Session): List<Map<String, Any>> {
        val trackables = arSession.getAllTrackables(Plane::class.java)
        val candidates = ArrayList<Plane>()
        for (p in trackables) {
            if (p.trackingState == TrackingState.TRACKING && p.subsumedBy == null) {
                candidates.add(p)
            }
        }
        candidates.sortByDescending { it.extentX * it.extentZ }

        val result = ArrayList<Map<String, Any>>(minOf(candidates.size, MAX_PLANES))
        val localPt = FloatArray(3)
        val worldPt = FloatArray(3)

        for (i in 0 until minOf(candidates.size, MAX_PLANES)) {
            val plane = candidates[i]
            val poly = plane.polygon
            val totalVerts = poly.remaining() / 2
            if (totalVerts < 3) continue

            val stride = maxOf(1, (totalVerts + MAX_PLANE_VERTICES - 1) / MAX_PLANE_VERTICES)
            val verts = ArrayList<Double>()
            val pose = plane.centerPose
            var vIdx = 0
            while (vIdx < totalVerts) {
                localPt[0] = poly.get(vIdx * 2)
                localPt[1] = 0f
                localPt[2] = poly.get(vIdx * 2 + 1)
                pose.transformPoint(localPt, 0, worldPt, 0)
                verts.add(worldPt[0].toDouble())
                verts.add(-worldPt[2].toDouble())
                verts.add(worldPt[1].toDouble())
                vIdx += stride
            }
            if (verts.size < 9) continue

            val typeName = when (plane.type) {
                Plane.Type.HORIZONTAL_UPWARD_FACING -> "horizontalUp"
                Plane.Type.HORIZONTAL_DOWNWARD_FACING -> "horizontalDown"
                Plane.Type.VERTICAL -> "vertical"
            }

            result.add(
                mapOf(
                    "type" to typeName,
                    "vertices" to verts.toDoubleArray(),
                )
            )
        }
        return result
    }

    private fun packKey(x: Int, y: Int, z: Int): Long {
        val mask = 0x1FFFFFL
        return ((x.toLong() and mask) shl 42) or
            ((y.toLong() and mask) shl 21) or
            (z.toLong() and mask)
    }

    private fun failureMessage(reason: TrackingFailureReason): String = when (reason) {
        TrackingFailureReason.NONE -> "Initializing 3D SLAM…"
        TrackingFailureReason.BAD_STATE -> "ARCore session error"
        TrackingFailureReason.INSUFFICIENT_LIGHT -> "More light needed for mapping"
        TrackingFailureReason.EXCESSIVE_MOTION -> "Moving too fast — slow down"
        TrackingFailureReason.INSUFFICIENT_FEATURES -> "Sweep phone across textured surfaces"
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

    private fun initEgl(outputSurface: Surface?) {
        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (eglDisplay === EGL14.EGL_NO_DISPLAY) {
            throw RuntimeException("Unable to get EGL14 display")
        }
        val version = IntArray(2)
        if (!EGL14.eglInitialize(eglDisplay, version, 0, version, 1)) {
            throw RuntimeException("Unable to initialize EGL14")
        }

        val useWindow = outputSurface != null && outputSurface.isValid
        val surfaceType = if (useWindow) EGL14.EGL_WINDOW_BIT else EGL14.EGL_PBUFFER_BIT
        val configAttribs = intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            EGL14.EGL_SURFACE_TYPE, surfaceType,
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

        if (useWindow) {
            eglSurface = EGL14.eglCreateWindowSurface(
                eglDisplay,
                configs[0],
                outputSurface,
                intArrayOf(EGL14.EGL_NONE),
                0,
            )
            hasWindowSurface = true
        } else {
            val surfaceAttribs = intArrayOf(
                EGL14.EGL_WIDTH, 1,
                EGL14.EGL_HEIGHT, 1,
                EGL14.EGL_NONE,
            )
            eglSurface = EGL14.eglCreatePbufferSurface(eglDisplay, configs[0], surfaceAttribs, 0)
            hasWindowSurface = false
        }

        if (eglSurface === EGL14.EGL_NO_SURFACE) {
            throw RuntimeException("Unable to create EGL surface")
        }
        if (!EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)) {
            throw RuntimeException("eglMakeCurrent failed")
        }
    }

    private fun initCameraShader() {
        val vsh = compileShader(GLES20.GL_VERTEX_SHADER, VERTEX_SHADER)
        val fsh = compileShader(GLES20.GL_FRAGMENT_SHADER, FRAGMENT_SHADER)
        val program = GLES20.glCreateProgram()
        GLES20.glAttachShader(program, vsh)
        GLES20.glAttachShader(program, fsh)
        GLES20.glLinkProgram(program)

        val linked = IntArray(1)
        GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, linked, 0)
        GLES20.glDeleteShader(vsh)
        GLES20.glDeleteShader(fsh)
        if (linked[0] == 0) {
            val log = GLES20.glGetProgramInfoLog(program)
            GLES20.glDeleteProgram(program)
            throw RuntimeException("Camera shader link failed: $log")
        }

        shaderProgram = program
        posAttr = GLES20.glGetAttribLocation(program, "a_Position")
        texAttr = GLES20.glGetAttribLocation(program, "a_TexCoord")
        texUniform = GLES20.glGetUniformLocation(program, "s_Texture")
    }

    private fun compileShader(type: Int, source: String): Int {
        val shader = GLES20.glCreateShader(type)
        GLES20.glShaderSource(shader, source)
        GLES20.glCompileShader(shader)
        val compiled = IntArray(1)
        GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, compiled, 0)
        if (compiled[0] == 0) {
            val log = GLES20.glGetShaderInfoLog(shader)
            GLES20.glDeleteShader(shader)
            throw RuntimeException("Camera shader compile failed: $log")
        }
        return shader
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

        if (shaderProgram != 0) {
            try {
                GLES20.glDeleteProgram(shaderProgram)
            } catch (_: Exception) {
            }
            shaderProgram = 0
        }
        if (cameraTextureId != -1) {
            try {
                GLES20.glDeleteTextures(1, intArrayOf(cameraTextureId), 0)
            } catch (_: Exception) {
            }
            cameraTextureId = -1
        }
        hasWindowSurface = false
        uvInitialized = false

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
        const val MODE_MAP = "map"
        const val MODE_NAVIGATE = "navigate"
        const val DEFAULT_PREVIEW_WIDTH = 480
        const val DEFAULT_PREVIEW_HEIGHT = 640

        private const val FRAME_INTERVAL_MS = 33L // ~30 Hz camera preview
        private const val POSE_INTERVAL_MS = 66L // ~15 Hz pose tracking
        private const val POINT_CLOUD_INTERVAL_MS = 150L // ~6.6 Hz dense feature cloud
        private const val KEYFRAME_CHECK_MS = 400L // max ~2.5 Hz ORB keyframe extraction
        private const val RELOC_INTERVAL_MS = 500L // ~2 Hz relocalization check
        private const val PLANES_INTERVAL_MS = 500L // ~2 Hz environment planes
        private const val MIN_CONFIDENCE = 0.20f
        private const val VOXEL_INV = 12.5 // 8 cm voxel grid
        private const val MAX_MAP_POINTS = 10000
        private const val MAX_PLANES = 24
        private const val MAX_PLANE_VERTICES = 24

        private const val VERTEX_SHADER = """
            attribute vec4 a_Position;
            attribute vec2 a_TexCoord;
            varying vec2 v_TexCoord;
            void main() {
                gl_Position = a_Position;
                v_TexCoord = a_TexCoord;
            }
        """

        private const val FRAGMENT_SHADER = """
            #extension GL_OES_EGL_image_external : require
            precision mediump float;
            varying vec2 v_TexCoord;
            uniform samplerExternalOES s_Texture;
            void main() {
                gl_FragColor = texture2D(s_Texture, v_TexCoord);
            }
        """

        private fun allocateFloatBuffer(values: FloatArray): FloatBuffer =
            ByteBuffer.allocateDirect(values.size * 4)
                .order(ByteOrder.nativeOrder())
                .asFloatBuffer()
                .apply {
                    put(values)
                    position(0)
                }
    }
}
