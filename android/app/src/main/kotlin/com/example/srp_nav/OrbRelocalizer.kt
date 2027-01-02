package com.example.srp_nav

import android.media.Image
import android.util.Log
import com.google.ar.core.Frame
import com.google.ar.core.Pose
import org.opencv.android.OpenCVLoader
import org.opencv.calib3d.Calib3d
import org.opencv.core.CvType
import org.opencv.core.Mat
import org.opencv.core.MatOfDMatch
import org.opencv.core.MatOfDouble
import org.opencv.core.MatOfInt
import org.opencv.core.MatOfKeyPoint
import org.opencv.core.MatOfPoint2f
import org.opencv.core.MatOfPoint3f
import org.opencv.core.Point
import org.opencv.core.Point3
import org.opencv.features2d.BFMatcher
import org.opencv.features2d.ORB
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Pure-CPU offline visual relocalization engine built on OpenCV ORB features.
 *
 * Mapping:
 *  - Extracts ORB descriptors from ARCore's grayscale Y-plane camera image.
 *  - Projects recent ARCore 3D world points into the frame to tag each ORB
 *    keypoint with its 3D coordinate in the saved ARCore world frame.
 *  - Serializes all keyframes to a compact binary buffer (~10 KB/keyframe).
 *
 * Navigation (Relocalization):
 *  - Matches a live camera frame's ORB descriptors against the saved keyframes
 *    using Hamming BFMatcher + Lowe's ratio test.
 *  - Solves the 6-DoF live-to-saved transform via `solvePnPRansac`, validates
 *    gravity alignment (ARCore +Y is up), and projects to a clean 4-DoF
 *    (yaw + translation) transform so floors stay level and walls stay vertical.
 */
class OrbRelocalizer {

    data class Keyframe(
        val tx: Float,
        val ty: Float,
        val tz: Float,
        val descriptors: Mat, // CV_8UC1, shape (N, 32)
        val points3d: FloatArray, // length N * 3, ARCore world coords (ax, ay, az)
    )

    data class RelocResult(
        val transform: FloatArray, // 16-element row-major 4x4: T_saved_live
        val inliers: Int,
        val matchedKeyframe: Int,
    )

    private var ready = false
    private var orbMap: ORB? = null
    private var orbQuery: ORB? = null
    private var matcher: BFMatcher? = null

    private val keyframes = ArrayList<Keyframe>()
    private val recentWorldPts = ArrayList<Float>() // flattened (ax, ay, az)
    private var lastKfTx = 0f
    private var lastKfTy = 0f
    private var lastKfTz = 0f
    private var lastKfFwdX = 0f
    private var lastKfFwdZ = 1f
    private var hasLastKf = false

    val keyframeCount: Int get() = keyframes.size

    fun ensureInitialized(): Boolean {
        if (ready) return true
        return try {
            val ok = OpenCVLoader.initLocal()
            if (ok) {
                orbMap = ORB.create(650)
                orbQuery = ORB.create(850)
                matcher = BFMatcher.create(BFMatcher.BRUTEFORCE_HAMMING, false)
                ready = true
            }
            ok
        } catch (e: Throwable) {
            Log.e(TAG, "OpenCV init failed: ${e.message}")
            false
        }
    }

    fun reset() {
        for (kf in keyframes) {
            kf.descriptors.release()
        }
        keyframes.clear()
        recentWorldPts.clear()
        hasLastKf = false
    }

    fun addWorldPoints(pts: FloatArray) {
        // Keep a rolling cache of recent world-frame ARCore points for projection.
        var i = 0
        while (i + 2 < pts.size) {
            recentWorldPts.add(pts[i])
            recentWorldPts.add(pts[i + 1])
            recentWorldPts.add(pts[i + 2])
            i += 3
        }
        val excess = recentWorldPts.size - MAX_RECENT_WORLD_FLOATS
        if (excess > 0) {
            recentWorldPts.subList(0, excess).clear()
        }
    }

    fun shouldCaptureKeyframe(pose: Pose): Boolean {
        if (keyframes.size >= MAX_KEYFRAMES) return false
        if (!hasLastKf) return true
        val dx = pose.tx() - lastKfTx
        val dy = pose.ty() - lastKfTy
        val dz = pose.tz() - lastKfTz
        val dist = sqrt(dx * dx + dy * dy + dz * dz)
        if (dist >= MIN_KF_DISTANCE_M) return true

        val zAxis = pose.zAxis
        val fx = -zAxis[0]
        val fz = -zAxis[2]
        val fn = hypot(fx.toDouble(), fz.toDouble()).toFloat()
        if (fn > 0.2f) {
            val nx = fx / fn
            val nz = fz / fn
            val dot = (nx * lastKfFwdX + nz * lastKfFwdZ).coerceIn(-1f, 1f)
            if (dot < COS_MIN_KF_ANGLE) return true
        }
        return false
    }

    /**
     * Captures a keyframe from the current ARCore frame if enough 3D-2D
     * correspondences exist. Returns true if a keyframe was added.
     */
    fun captureKeyframe(frame: Frame): Boolean {
        if (!ensureInitialized()) return false
        if (recentWorldPts.size < 3 * MIN_KF_FEATURES) return false

        val pose = frame.camera.pose
        val intrinsics = frame.camera.imageIntrinsics
        val imgDims = intrinsics.imageDimensions
        val focal = intrinsics.focalLength
        val principal = intrinsics.principalPoint

        val gray = acquireGrayscaleMat(frame) ?: return false
        val kps = MatOfKeyPoint()
        val descs = Mat()
        try {
            orbMap?.detectAndCompute(gray, Mat(), kps, descs)
            if (descs.empty() || descs.rows() < MIN_KF_FEATURES) return false

            val kpArray = kps.toArray()
            val scaleX = gray.cols().toFloat() / imgDims[0].coerceAtLeast(1)
            val scaleY = gray.rows().toFloat() / imgDims[1].coerceAtLeast(1)
            val fx = focal[0] * scaleX
            val fy = focal[1] * scaleY
            val cx = principal[0] * scaleX
            val cy = principal[1] * scaleY

            // Project cached ARCore 3D world points into the OpenCV camera image.
            val invPose = pose.inverse()
            val worldPt = FloatArray(3)
            val camPt = FloatArray(3)
            val projCount = recentWorldPts.size / 3
            val projU = FloatArray(projCount)
            val projV = FloatArray(projCount)
            val projWorldIdx = IntArray(projCount)
            var validProj = 0
            val w = gray.cols().toFloat()
            val h = gray.rows().toFloat()

            var pi = 0
            while (pi < projCount) {
                worldPt[0] = recentWorldPts[pi * 3]
                worldPt[1] = recentWorldPts[pi * 3 + 1]
                worldPt[2] = recentWorldPts[pi * 3 + 2]
                invPose.transformPoint(worldPt, 0, camPt, 0)
                // ARCore camera (+X right, +Y up, -Z forward) -> OpenCV (+X right, +Y down, +Z forward).
                val cvX = camPt[0]
                val cvY = -camPt[1]
                val cvZ = -camPt[2]
                if (cvZ > 0.25f && cvZ < 14.0f) {
                    val u = fx * (cvX / cvZ) + cx
                    val v = fy * (cvY / cvZ) + cy
                    if (u >= 0f && u < w && v >= 0f && v < h) {
                        projU[validProj] = u
                        projV[validProj] = v
                        projWorldIdx[validProj] = pi
                        validProj++
                    }
                }
                pi++
            }
            if (validProj < MIN_KF_FEATURES) return false

            // Match each ORB keypoint to the nearest projected 3D point.
            val matchedIndices = ArrayList<Int>(MAX_KF_FEATURES)
            val matchedPts3d = ArrayList<Float>(MAX_KF_FEATURES * 3)
            val rowBytes = ByteArray(32)
            val maxDistSq = MATCH_PIXEL_RADIUS * MATCH_PIXEL_RADIUS

            for (kIdx in kpArray.indices) {
                if (matchedIndices.size >= MAX_KF_FEATURES) break
                val ku = kpArray[kIdx].pt.x.toFloat()
                val kv = kpArray[kIdx].pt.y.toFloat()
                var bestDistSq = maxDistSq
                var bestWorldIdx = -1
                for (j in 0 until validProj) {
                    val du = projU[j] - ku
                    val dv = projV[j] - kv
                    val d2 = du * du + dv * dv
                    if (d2 < bestDistSq) {
                        bestDistSq = d2
                        bestWorldIdx = projWorldIdx[j]
                    }
                }
                if (bestWorldIdx >= 0) {
                    matchedIndices.add(kIdx)
                    matchedPts3d.add(recentWorldPts[bestWorldIdx * 3])
                    matchedPts3d.add(recentWorldPts[bestWorldIdx * 3 + 1])
                    matchedPts3d.add(recentWorldPts[bestWorldIdx * 3 + 2])
                }
            }

            if (matchedIndices.size < MIN_KF_FEATURES) return false

            val filteredDesc = Mat(matchedIndices.size, 32, CvType.CV_8UC1)
            for (row in matchedIndices.indices) {
                descs.get(matchedIndices[row], 0, rowBytes)
                filteredDesc.put(row, 0, rowBytes)
            }

            keyframes.add(
                Keyframe(
                    tx = pose.tx(),
                    ty = pose.ty(),
                    tz = pose.tz(),
                    descriptors = filteredDesc,
                    points3d = matchedPts3d.toFloatArray(),
                )
            )
            lastKfTx = pose.tx()
            lastKfTy = pose.ty()
            lastKfTz = pose.tz()
            val zAxis = pose.zAxis
            val fxw = -zAxis[0]
            val fzw = -zAxis[2]
            val fn = hypot(fxw.toDouble(), fzw.toDouble()).toFloat()
            if (fn > 0.2f) {
                lastKfFwdX = fxw / fn
                lastKfFwdZ = fzw / fn
            }
            hasLastKf = true
            return true
        } finally {
            gray.release()
            kps.release()
            descs.release()
        }
    }

    /**
     * Attempts to visually localize the live ARCore frame inside the loaded
     * saved map. Returns the 4x4 row-major transform `T_saved_live` on success.
     */
    fun relocalize(frame: Frame): RelocResult? {
        if (!ensureInitialized() || keyframes.isEmpty()) return null
        val bf = matcher ?: return null

        val livePose = frame.camera.pose
        val intrinsics = frame.camera.imageIntrinsics
        val imgDims = intrinsics.imageDimensions
        val focal = intrinsics.focalLength
        val principal = intrinsics.principalPoint

        val gray = acquireGrayscaleMat(frame) ?: return null
        val liveKps = MatOfKeyPoint()
        val liveDesc = Mat()
        try {
            orbQuery?.detectAndCompute(gray, Mat(), liveKps, liveDesc)
            if (liveDesc.empty() || liveDesc.rows() < MIN_PNP_INLIERS) return null

            val kpArray = liveKps.toArray()
            val scaleX = gray.cols().toFloat() / imgDims[0].coerceAtLeast(1)
            val scaleY = gray.rows().toFloat() / imgDims[1].coerceAtLeast(1)
            val fx = focal[0] * scaleX
            val fy = focal[1] * scaleY
            val cx = principal[0] * scaleX
            val cy = principal[1] * scaleY

            // Find the top matching saved keyframes by ratio-tested Hamming matches.
            data class Candidate(val kfIndex: Int, val objPts: List<Point3>, val imgPts: List<Point>)
            val candidates = ArrayList<Candidate>()

            for (kfIdx in keyframes.indices) {
                val kf = keyframes[kfIdx]
                if (kf.descriptors.rows() < 2) continue
                val knn = ArrayList<MatOfDMatch>()
                bf.knnMatch(liveDesc, kf.descriptors, knn, 2)

                val objPts = ArrayList<Point3>()
                val imgPts = ArrayList<Point>()
                for (mList in knn) {
                    val arr = mList.toArray()
                    mList.release()
                    if (arr.size < 2) continue
                    val m0 = arr[0]
                    val m1 = arr[1]
                    if (m0.distance < RATIO_THRESHOLD * m1.distance) {
                        val tIdx = m0.trainIdx
                        val qIdx = m0.queryIdx
                        objPts.add(
                            Point3(
                                kf.points3d[tIdx * 3].toDouble(),
                                kf.points3d[tIdx * 3 + 1].toDouble(),
                                kf.points3d[tIdx * 3 + 2].toDouble(),
                            )
                        )
                        imgPts.add(kpArray[qIdx].pt)
                    }
                }
                if (objPts.size >= MIN_GOOD_MATCHES) {
                    candidates.add(Candidate(kfIdx, objPts, imgPts))
                }
            }

            if (candidates.isEmpty()) return null
            candidates.sortByDescending { it.objPts.size }

            val cameraMatrix = Mat(3, 3, CvType.CV_64FC1).apply {
                put(0, 0, fx.toDouble(), 0.0, cx.toDouble())
                put(1, 0, 0.0, fy.toDouble(), cy.toDouble())
                put(2, 0, 0.0, 0.0, 1.0)
            }
            val distCoeffs = MatOfDouble()

            try {
                // Evaluate top 3 candidates with solvePnPRansac.
                val limit = minOf(3, candidates.size)
                var bestResult: RelocResult? = null

                for (i in 0 until limit) {
                    val cand = candidates[i]
                    val objMat = MatOfPoint3f().apply { fromList(cand.objPts) }
                    val imgMat = MatOfPoint2f().apply { fromList(cand.imgPts) }
                    val rvec = Mat()
                    val tvec = Mat()
                    val inliers = MatOfInt()
                    val rMat = Mat()

                    try {
                        val ok = Calib3d.solvePnPRansac(
                            objMat,
                            imgMat,
                            cameraMatrix,
                            distCoeffs,
                            rvec,
                            tvec,
                            false,
                            120,
                            6.0f,
                            0.99,
                            inliers,
                            Calib3d.SOLVEPNP_EPNP,
                        )
                        val inlierCount = inliers.rows()
                        if (!ok || inlierCount < MIN_PNP_INLIERS) continue

                        val tx = tvec.get(0, 0)[0]
                        val ty = tvec.get(1, 0)[0]
                        val tz = tvec.get(2, 0)[0]
                        val dist = sqrt(tx * tx + ty * ty + tz * tz)
                        if (!dist.isFinite() || dist > 60.0) continue

                        Calib3d.Rodrigues(rvec, rMat)
                        val tSavedLive = computeGravityAlignedTransform(rMat, tx, ty, tz, livePose)
                            ?: continue

                        if (bestResult == null || inlierCount > bestResult.inliers) {
                            bestResult = RelocResult(
                                transform = tSavedLive,
                                inliers = inlierCount,
                                matchedKeyframe = cand.kfIndex,
                            )
                        }
                    } finally {
                        objMat.release()
                        imgMat.release()
                        rvec.release()
                        tvec.release()
                        inliers.release()
                        rMat.release()
                    }
                }
                return bestResult
            } finally {
                cameraMatrix.release()
                distCoeffs.release()
            }
        } finally {
            gray.release()
            liveKps.release()
            liveDesc.release()
        }
    }

    /**
     * Converts OpenCV's `T_liveCv_saved` into a clean 4-DoF gravity-aligned
     * transform `T_saved_live` (ARCore live world -> ARCore saved world).
     */
    private fun computeGravityAlignedTransform(
        rLiveCvSaved: Mat,
        txLiveCv: Double,
        tyLiveCv: Double,
        tzLiveCv: Double,
        livePose: Pose,
    ): FloatArray? {
        // C = diag(1, -1, -1) converts OpenCV camera frame -> ARCore camera frame.
        // T_liveArCam_saved = C * T_liveCv_saved
        val tLiveArCamSaved = DoubleArray(16)
        val cSign = doubleArrayOf(1.0, -1.0, -1.0)
        for (r in 0..2) {
            for (c in 0..2) {
                tLiveArCamSaved[r * 4 + c] = cSign[r] * rLiveCvSaved.get(r, c)[0]
            }
        }
        tLiveArCamSaved[3] = cSign[0] * txLiveCv
        tLiveArCamSaved[7] = cSign[1] * tyLiveCv
        tLiveArCamSaved[11] = cSign[2] * tzLiveCv
        tLiveArCamSaved[15] = 1.0

        // T_live_liveArCam from live ARCore Pose.
        val tLiveCam = DoubleArray(16)
        val poseBuf = FloatArray(16)
        livePose.toMatrix(poseBuf, 0) // column-major
        for (r in 0..3) {
            for (c in 0..3) {
                tLiveCam[r * 4 + c] = poseBuf[c * 4 + r].toDouble() // transpose to row-major
            }
        }

        // T_live_saved = T_live_liveArCam * T_liveArCam_saved
        val tLiveSaved = mul4x4(tLiveCam, tLiveArCamSaved)
        // T_saved_live = inverse(T_live_saved) (rigid transform inverse).
        val tSavedLive = invertRigid4x4(tLiveSaved)

        // Gravity check: ARCore +Y is up in both worlds.
        val upDot = tSavedLive[5] // R[1,1]
        if (!upDot.isFinite() || upDot < MIN_UP_ALIGNMENT) return null

        // Project to pure yaw (around ARCore +Y) + translation so floors stay flat.
        val fwdX = tSavedLive[2] // R * (0,0,1) x
        val fwdZ = tSavedLive[10] // R * (0,0,1) z
        val yaw = atan2(fwdX, fwdZ)
        val cy = cos(yaw)
        val sy = sin(yaw)

        val lpx = livePose.tx().toDouble()
        val lpy = livePose.ty().toDouble()
        val lpz = livePose.tz().toDouble()

        // Exact camera position in saved world under the full transform:
        val spx = tSavedLive[0] * lpx + tSavedLive[1] * lpy + tSavedLive[2] * lpz + tSavedLive[3]
        val spy = tSavedLive[4] * lpx + tSavedLive[5] * lpy + tSavedLive[6] * lpz + tSavedLive[7]
        val spz = tSavedLive[8] * lpx + tSavedLive[9] * lpy + tSavedLive[10] * lpz + tSavedLive[11]

        // Translation so that R_y(yaw) * p_live + t = p_saved:
        val tx = spx - (cy * lpx + sy * lpz)
        val ty = spy - lpy
        val tz = spz - (-sy * lpx + cy * lpz)

        return floatArrayOf(
            cy.toFloat(), 0f, sy.toFloat(), tx.toFloat(),
            0f, 1f, 0f, ty.toFloat(),
            (-sy).toFloat(), 0f, cy.toFloat(), tz.toFloat(),
            0f, 0f, 0f, 1f,
        )
    }

    private fun mul4x4(a: DoubleArray, b: DoubleArray): DoubleArray {
        val out = DoubleArray(16)
        for (r in 0..3) {
            for (c in 0..3) {
                var s = 0.0
                for (k in 0..3) s += a[r * 4 + k] * b[k * 4 + c]
                out[r * 4 + c] = s
            }
        }
        return out
    }

    private fun invertRigid4x4(m: DoubleArray): DoubleArray {
        val out = DoubleArray(16)
        for (r in 0..2) {
            for (c in 0..2) {
                out[r * 4 + c] = m[c * 4 + r]
            }
        }
        val tx = m[3]
        val ty = m[7]
        val tz = m[11]
        out[3] = -(out[0] * tx + out[1] * ty + out[2] * tz)
        out[7] = -(out[4] * tx + out[5] * ty + out[6] * tz)
        out[11] = -(out[8] * tx + out[9] * ty + out[10] * tz)
        out[15] = 1.0
        return out
    }

    private fun acquireGrayscaleMat(frame: Frame): Mat? {
        var image: Image? = null
        return try {
            image = frame.acquireCameraImage()
            val yPlane = image.planes[0]
            val w = image.width
            val h = image.height
            val rowStride = yPlane.rowStride
            val pixelStride = yPlane.pixelStride
            val buf = yPlane.buffer
            val data = ByteArray(w * h)

            if (pixelStride == 1 && rowStride == w) {
                buf.position(0)
                buf.get(data, 0, w * h)
            } else {
                val rowBuf = ByteArray(rowStride)
                for (row in 0 until h) {
                    buf.position(row * rowStride)
                    val toRead = minOf(rowStride, buf.remaining())
                    buf.get(rowBuf, 0, toRead)
                    if (pixelStride == 1) {
                        System.arraycopy(rowBuf, 0, data, row * w, w)
                    } else {
                        for (col in 0 until w) {
                            data[row * w + col] = rowBuf[col * pixelStride]
                        }
                    }
                }
            }

            Mat(h, w, CvType.CV_8UC1).apply { put(0, 0, data) }
        } catch (_: Exception) {
            null
        } finally {
            try {
                image?.close()
            } catch (_: Exception) {
            }
        }
    }

    /** Serializes all captured keyframes into a compact binary buffer. */
    fun serialize(): ByteArray {
        val out = ByteArrayOutputStream()
        val header = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
        header.putInt(MAGIC)
        header.putInt(keyframes.size)
        out.write(header.array())

        val descBytes = ByteArray(32)
        for (kf in keyframes) {
            val n = kf.descriptors.rows()
            val kfHead = ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN)
            kfHead.putFloat(kf.tx)
            kfHead.putFloat(kf.ty)
            kfHead.putFloat(kf.tz)
            kfHead.putInt(n)
            out.write(kfHead.array())

            val ptBuf = ByteBuffer.allocate(n * 12).order(ByteOrder.LITTLE_ENDIAN)
            for (i in 0 until n * 3) ptBuf.putFloat(kf.points3d[i])
            out.write(ptBuf.array())

            for (r in 0 until n) {
                kf.descriptors.get(r, 0, descBytes)
                out.write(descBytes)
            }
        }
        return out.toByteArray()
    }

    /** Loads keyframes from a previously serialized `orb_map.bin` buffer. */
    fun deserialize(bytes: ByteArray): Int {
        reset()
        if (!ensureInitialized()) return 0
        if (bytes.size < 8) return 0

        val buf = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        val magic = buf.int
        if (magic != MAGIC) return 0
        val count = buf.int
        if (count <= 0 || count > 500) return 0

        val descBytes = ByteArray(32)
        for (i in 0 until count) {
            if (buf.remaining() < 16) break
            val tx = buf.float
            val ty = buf.float
            val tz = buf.float
            val n = buf.int
            if (n <= 0 || n > MAX_KF_FEATURES) break
            if (buf.remaining() < n * 44) break

            val pts = FloatArray(n * 3)
            for (j in 0 until n * 3) pts[j] = buf.float

            val desc = Mat(n, 32, CvType.CV_8UC1)
            for (r in 0 until n) {
                buf.get(descBytes)
                desc.put(r, 0, descBytes)
            }
            keyframes.add(Keyframe(tx, ty, tz, desc, pts))
        }
        return keyframes.size
    }

    companion object {
        private const val TAG = "OrbRelocalizer"
        private const val MAGIC = 0x4F52424D // "ORBM"
        private const val MAX_KEYFRAMES = 120
        private const val MAX_KF_FEATURES = 350
        private const val MIN_KF_FEATURES = 20
        private const val MAX_RECENT_WORLD_FLOATS = 600 * 3
        private const val MATCH_PIXEL_RADIUS = 10.0f
        private const val MIN_KF_DISTANCE_M = 0.55f
        private const val COS_MIN_KF_ANGLE = 0.94f // ~20 deg
        private const val RATIO_THRESHOLD = 0.75f
        private const val MIN_GOOD_MATCHES = 15
        private const val MIN_PNP_INLIERS = 12
        private const val MIN_UP_ALIGNMENT = 0.85
    }
}
