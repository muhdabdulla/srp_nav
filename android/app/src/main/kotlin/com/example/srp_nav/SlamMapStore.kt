package com.example.srp_nav

import android.content.Context
import org.json.JSONObject
import java.io.File
import java.util.UUID

/**
 * Persists offline 3D SLAM maps (geometry JSON + binary ORB descriptors)
 * under app-private internal storage: `filesDir/slam_maps/<mapId>/`.
 */
class SlamMapStore(context: Context) {
    private val rootDir = File(context.filesDir, "slam_maps").apply { mkdirs() }

    fun saveMap(
        name: String,
        mapJson: String,
        orbBytes: ByteArray?,
        keyframeCount: Int,
    ): Map<String, Any> {
        val id = UUID.randomUUID().toString()
        val dir = File(rootDir, id).apply { mkdirs() }

        val jsonObj = JSONObject(mapJson)
        val createdAt = System.currentTimeMillis()
        jsonObj.put("id", id)
        jsonObj.put("name", name)
        jsonObj.put("createdAt", createdAt)
        jsonObj.put("keyframeCount", keyframeCount)

        File(dir, "map.json").writeText(jsonObj.toString())
        if (orbBytes != null && orbBytes.isNotEmpty()) {
            File(dir, "orb_map.bin").writeBytes(orbBytes)
        }

        val pts = jsonObj.optJSONArray("points")?.length() ?: 0
        val planes = jsonObj.optJSONArray("planes")?.length() ?: 0
        val wps = jsonObj.optJSONArray("waypoints")?.length() ?: 0
        return mapOf(
            "id" to id,
            "name" to name,
            "createdAt" to createdAt,
            "pointCount" to pts,
            "planeCount" to planes,
            "waypointCount" to wps,
            "keyframeCount" to keyframeCount,
        )
    }

    fun listMaps(): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        val dirs = rootDir.listFiles { f -> f.isDirectory } ?: return out
        for (dir in dirs) {
            val metaFile = File(dir, "map.json")
            if (!metaFile.exists()) continue
            try {
                val obj = JSONObject(metaFile.readText())
                out.add(
                    mapOf(
                        "id" to obj.optString("id", dir.name),
                        "name" to obj.optString("name", "Untitled Map"),
                        "createdAt" to obj.optLong("createdAt", metaFile.lastModified()),
                        "pointCount" to (obj.optJSONArray("points")?.length() ?: 0),
                        "planeCount" to (obj.optJSONArray("planes")?.length() ?: 0),
                        "waypointCount" to (obj.optJSONArray("waypoints")?.length() ?: 0),
                        "keyframeCount" to obj.optInt("keyframeCount", 0),
                    )
                )
            } catch (_: Exception) {
                // Skip corrupted entries.
            }
        }
        out.sortByDescending { it["createdAt"] as Long }
        return out
    }

    fun loadMapJson(mapId: String): String? {
        val file = File(File(rootDir, sanitize(mapId)), "map.json")
        return if (file.exists()) file.readText() else null
    }

    fun loadOrbBytes(mapId: String): ByteArray? {
        val file = File(File(rootDir, sanitize(mapId)), "orb_map.bin")
        return if (file.exists()) file.readBytes() else null
    }

    fun deleteMap(mapId: String): Boolean {
        val dir = File(rootDir, sanitize(mapId))
        return if (dir.exists()) dir.deleteRecursively() else false
    }

    private fun sanitize(id: String): String =
        id.replace(Regex("[^a-zA-Z0-9_-]"), "")
}
