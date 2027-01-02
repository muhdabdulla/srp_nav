import 'dart:convert';

import 'package:vector_math/vector_math.dart';

import 'motion_point.dart';

/// One sparse 3D feature point from ARCore visual SLAM (metres, app world frame:
/// +x right, +y forward, +z up).
class SlamPoint {
  const SlamPoint(this.x, this.y, this.z, this.confidence);

  final double x;
  final double y;
  final double z;
  final double confidence;
}

/// Orientation category for a detected 3D plane surface.
enum SlamPlaneType {
  horizontalUp, // floor, table, desk
  horizontalDown, // ceiling
  vertical, // wall, door
}

/// One detected 3D surface polygon in app world coordinates (metres).
class SlamPlane {
  SlamPlane({required this.type, required List<Vector3> vertices})
      : vertices = List.unmodifiable(vertices);

  final SlamPlaneType type;
  final List<Vector3> vertices;
}

/// A named location/landmark inside a 3D map.
class MapWaypoint {
  const MapWaypoint({
    required this.id,
    required this.name,
    required this.x,
    required this.y,
    required this.z,
  });

  final String id;
  final String name;
  final double x;
  final double y;
  final double z;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'x': x,
        'y': y,
        'z': z,
      };

  factory MapWaypoint.fromJson(Map<String, dynamic> json) => MapWaypoint(
        id: (json['id'] as String?) ?? '',
        name: (json['name'] as String?) ?? 'Point',
        x: (json['x'] as num?)?.toDouble() ?? 0,
        y: (json['y'] as num?)?.toDouble() ?? 0,
        z: (json['z'] as num?)?.toDouble() ?? 0,
      );
}

/// Lightweight metadata for listing saved offline maps.
class SavedMapSummary {
  const SavedMapSummary({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.pointCount,
    required this.planeCount,
    required this.waypointCount,
    required this.keyframeCount,
  });

  final String id;
  final String name;
  final DateTime createdAt;
  final int pointCount;
  final int planeCount;
  final int waypointCount;
  final int keyframeCount;

  factory SavedMapSummary.fromMap(Map<Object?, Object?> map) => SavedMapSummary(
        id: (map['id'] as String?) ?? '',
        name: (map['name'] as String?) ?? 'Untitled Map',
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          (map['createdAt'] as num?)?.toInt() ?? 0,
        ),
        pointCount: (map['pointCount'] as num?)?.toInt() ?? 0,
        planeCount: (map['planeCount'] as num?)?.toInt() ?? 0,
        waypointCount: (map['waypointCount'] as num?)?.toInt() ?? 0,
        keyframeCount: (map['keyframeCount'] as num?)?.toInt() ?? 0,
      );
}

/// Complete offline 3D SLAM map loaded from local storage.
class SavedSlamMap {
  SavedSlamMap({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.keyframeCount,
    required List<SlamPoint> points,
    required List<SlamPlane> planes,
    required List<MotionPoint> trajectory,
    required List<MapWaypoint> waypoints,
  })  : points = List.unmodifiable(points),
        planes = List.unmodifiable(planes),
        trajectory = List.unmodifiable(trajectory),
        waypoints = List.unmodifiable(waypoints);

  final String id;
  final String name;
  final DateTime createdAt;
  final int keyframeCount;
  final List<SlamPoint> points;
  final List<SlamPlane> planes;
  final List<MotionPoint> trajectory;
  final List<MapWaypoint> waypoints;

  static String encodeGeometry({
    required List<SlamPoint> points,
    required List<SlamPlane> planes,
    required List<MotionPoint> trajectory,
    required List<MapWaypoint> waypoints,
  }) {
    final json = <String, dynamic>{
      'points': [
        for (final p in points)
          [
            _r3(p.x),
            _r3(p.y),
            _r3(p.z),
            _r2(p.confidence),
          ],
      ],
      'planes': [
        for (final pl in planes)
          {
            't': switch (pl.type) {
              SlamPlaneType.vertical => 'v',
              SlamPlaneType.horizontalDown => 'd',
              SlamPlaneType.horizontalUp => 'u',
            },
            'v': [
              for (final v in pl.vertices) [_r3(v.x), _r3(v.y), _r3(v.z)],
            ],
          },
      ],
      'trajectory': [
        for (final t in trajectory)
          [_r3(t.x), _r3(t.y), _r3(t.z), _r2(t.timeSeconds)],
      ],
      'waypoints': [for (final w in waypoints) w.toJson()],
    };
    return jsonEncode(json);
  }

  factory SavedSlamMap.fromJsonString(String raw) {
    final json = jsonDecode(raw) as Map<String, dynamic>;

    final pts = <SlamPoint>[];
    final rawPts = json['points'];
    if (rawPts is List) {
      for (final item in rawPts) {
        if (item is List && item.length >= 4) {
          pts.add(SlamPoint(
            (item[0] as num).toDouble(),
            (item[1] as num).toDouble(),
            (item[2] as num).toDouble(),
            (item[3] as num).toDouble(),
          ));
        }
      }
    }

    final planes = <SlamPlane>[];
    final rawPlanes = json['planes'];
    if (rawPlanes is List) {
      for (final item in rawPlanes) {
        if (item is! Map) continue;
        final type = switch (item['t'] as String?) {
          'v' => SlamPlaneType.vertical,
          'd' => SlamPlaneType.horizontalDown,
          _ => SlamPlaneType.horizontalUp,
        };
        final rawVerts = item['v'];
        if (rawVerts is! List) continue;
        final verts = <Vector3>[];
        for (final v in rawVerts) {
          if (v is List && v.length >= 3) {
            verts.add(Vector3(
              (v[0] as num).toDouble(),
              (v[1] as num).toDouble(),
              (v[2] as num).toDouble(),
            ));
          }
        }
        if (verts.length >= 3) {
          planes.add(SlamPlane(type: type, vertices: verts));
        }
      }
    }

    final traj = <MotionPoint>[];
    final rawTraj = json['trajectory'];
    if (rawTraj is List) {
      for (final item in rawTraj) {
        if (item is List && item.length >= 4) {
          traj.add(MotionPoint(
            (item[0] as num).toDouble(),
            (item[1] as num).toDouble(),
            (item[2] as num).toDouble(),
            (item[3] as num).toDouble(),
          ));
        }
      }
    }

    final wps = <MapWaypoint>[];
    final rawWps = json['waypoints'];
    if (rawWps is List) {
      for (final item in rawWps) {
        if (item is Map<String, dynamic>) {
          wps.add(MapWaypoint.fromJson(item));
        }
      }
    }

    return SavedSlamMap(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? 'Saved Map',
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (json['createdAt'] as num?)?.toInt() ?? 0,
      ),
      keyframeCount: (json['keyframeCount'] as num?)?.toInt() ?? 0,
      points: pts,
      planes: planes,
      trajectory: traj,
      waypoints: wps,
    );
  }

  static double _r3(double v) => (v * 1000).roundToDouble() / 1000;
  static double _r2(double v) => (v * 100).roundToDouble() / 100;
}

/// Live turn-by-turn navigation guidance toward the selected waypoint.
class NavigationGuidance {
  const NavigationGuidance({
    required this.destinationName,
    required this.distanceRemaining,
    required this.distanceToNext,
    required this.turnAngleDeg,
    required this.instruction,
    required this.arrived,
  });

  final String destinationName;
  final double distanceRemaining;
  final double distanceToNext;

  /// Positive = turn left, negative = turn right (degrees in [-180, 180]).
  final double turnAngleDeg;
  final String instruction;
  final bool arrived;
}

/// Tracking mode reported by the ARCore SLAM pipeline.
enum SlamTrackingState {
  off,
  initializing,
  tracking,
  paused,
  unavailable,
  error,
}

/// One event streamed from the native ARCore 3D environment tracker.
class ArCoreUpdate {
  const ArCoreUpdate({
    required this.type,
    required this.state,
    this.message,
    this.timeSeconds,
    this.x,
    this.y,
    this.z,
    this.fx,
    this.fy,
    this.fz,
    this.newPoints = const [],
    this.totalPoints,
    this.planes,
    this.keyframeCount,
    this.localized,
    this.inliers,
  });

  final String type;
  final SlamTrackingState state;
  final String? message;
  final double? timeSeconds;
  final double? x;
  final double? y;
  final double? z;
  final double? fx;
  final double? fy;
  final double? fz;
  final List<SlamPoint> newPoints;
  final int? totalPoints;
  final List<SlamPlane>? planes;
  final int? keyframeCount;
  final bool? localized;
  final int? inliers;

  bool get hasPose => x != null && y != null && z != null && timeSeconds != null;
  bool get hasForward => fx != null && fy != null && fz != null;

  factory ArCoreUpdate.fromMap(Map<Object?, Object?> map) {
    final type = (map['type'] as String?) ?? 'update';
    final stateStr = (map['trackingState'] as String?) ?? '';
    final state = switch (stateStr) {
      'INITIALIZING' => SlamTrackingState.initializing,
      'TRACKING' => SlamTrackingState.tracking,
      'PAUSED' => SlamTrackingState.paused,
      'STOPPED' => SlamTrackingState.off,
      'ERROR' => SlamTrackingState.error,
      _ => SlamTrackingState.tracking,
    };

    final pts = <SlamPoint>[];
    final rawPts = map['points'];
    if (rawPts is List) {
      for (var i = 0; i + 3 < rawPts.length; i += 4) {
        final px = (rawPts[i] as num).toDouble();
        final py = (rawPts[i + 1] as num).toDouble();
        final pz = (rawPts[i + 2] as num).toDouble();
        final pc = (rawPts[i + 3] as num).toDouble();
        pts.add(SlamPoint(px, py, pz, pc));
      }
    }

    List<SlamPlane>? parsedPlanes;
    final rawPlanes = map['planes'];
    if (rawPlanes is List) {
      parsedPlanes = <SlamPlane>[];
      for (final item in rawPlanes) {
        if (item is! Map) continue;
        final planeType = switch (item['type'] as String?) {
          'vertical' => SlamPlaneType.vertical,
          'horizontalDown' => SlamPlaneType.horizontalDown,
          _ => SlamPlaneType.horizontalUp,
        };
        final rawVerts = item['vertices'];
        if (rawVerts is! List) continue;
        final verts = <Vector3>[];
        for (var i = 0; i + 2 < rawVerts.length; i += 3) {
          verts.add(Vector3(
            (rawVerts[i] as num).toDouble(),
            (rawVerts[i + 1] as num).toDouble(),
            (rawVerts[i + 2] as num).toDouble(),
          ));
        }
        if (verts.length >= 3) {
          parsedPlanes.add(SlamPlane(type: planeType, vertices: verts));
        }
      }
    }

    return ArCoreUpdate(
      type: type,
      state: state,
      message: map['message'] as String?,
      timeSeconds: (map['t'] as num?)?.toDouble(),
      x: (map['x'] as num?)?.toDouble(),
      y: (map['y'] as num?)?.toDouble(),
      z: (map['z'] as num?)?.toDouble(),
      fx: (map['fx'] as num?)?.toDouble(),
      fy: (map['fy'] as num?)?.toDouble(),
      fz: (map['fz'] as num?)?.toDouble(),
      newPoints: pts,
      totalPoints: (map['totalPoints'] as num?)?.toInt(),
      planes: parsedPlanes,
      keyframeCount: (map['keyframeCount'] as num?)?.toInt(),
      localized: map['localized'] as bool?,
      inliers: (map['inliers'] as num?)?.toInt(),
    );
  }
}
