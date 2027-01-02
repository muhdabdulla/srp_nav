import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:vector_math/vector_math.dart';

import '../models/motion_point.dart';
import '../models/slam_map.dart';
import '../models/walking_session.dart';
import 'arcore_service.dart';
import 'motion_tracking_service.dart';
import 'navigation_service.dart';
import 'orientation_service.dart';
import 'sensor_service.dart';
import 'step_detection_service.dart';

enum SessionMode { mapping, navigation }

/// Wires sensor snapshots, ARCore 3D SLAM, OpenCV ORB relocalization, and
/// A* waypoint navigation into one session controller.
class SessionController {
  SessionController(this.sensors, {ArCoreService? arCore})
      : _arCore = arCore ?? ArCoreService();

  static const int _maxSlamTrajectoryPoints = 20000;
  static const int _maxSlamMapPoints = 10000;

  final SensorService sensors;
  final ArCoreService _arCore;
  final StepDetectionService _steps = StepDetectionService();
  final OrientationService _orientation = OrientationService();
  final MotionTrackingService _motion = MotionTrackingService();
  final NavigationService _nav = NavigationService();

  final List<MotionPoint> _slamTrajectory = [];
  final List<SlamPoint> _slamPoints = [];
  List<SlamPlane> _slamPlanes = [];
  final List<MapWaypoint> _waypoints = [];
  List<Vector3> _navRoute = const [];
  Vector3? _cameraForward;
  MotionPoint? _liveNavPose;

  SessionMode _mode = SessionMode.mapping;
  SavedSlamMap? _loadedMap;
  MapWaypoint? _selectedDestination;

  final ValueNotifier<int> _mapVersion = ValueNotifier(0);
  final ValueNotifier<SlamTrackingState> slamState =
      ValueNotifier(SlamTrackingState.off);
  final ValueNotifier<String> slamStatus = ValueNotifier('IMU estimate');
  final ValueNotifier<int> slamPointCount = ValueNotifier(0);
  final ValueNotifier<int> slamPlaneCount = ValueNotifier(0);
  final ValueNotifier<int> keyframeCount = ValueNotifier(0);
  final ValueNotifier<int> waypointCount = ValueNotifier(0);
  final ValueNotifier<bool> usingSlam = ValueNotifier(false);
  final ValueNotifier<bool> isLocalized = ValueNotifier(false);
  final ValueNotifier<int> relocInliers = ValueNotifier(0);
  final ValueNotifier<String?> selectedDestinationId = ValueNotifier(null);
  final ValueNotifier<NavigationGuidance?> guidance = ValueNotifier(null);
  final ValueNotifier<int?> cameraTextureId = ValueNotifier(null);
  final ValueNotifier<double> cameraAspectWidth = ValueNotifier(480);
  final ValueNotifier<double> cameraAspectHeight = ValueNotifier(640);

  StreamSubscription? _sensorSub;
  StreamSubscription<ArCoreUpdate>? _arSub;
  DateTime? _startedAt;
  final List<double> _gyroHist = [];
  final List<double> _accHist = [];
  final List<double> _magHist = [];
  double _lastHistT = -1;
  bool _hasReceivedSlamPose = false;
  int _sessionGen = 0;

  SessionMode get mode => _mode;
  SavedSlamMap? get loadedMap => _loadedMap;
  ValueListenable<int> get stepCount => _steps.stepCount;
  ValueListenable<int> get trajectoryVersion => _mapVersion;

  List<MotionPoint> get liveTrajectory {
    if (_mode == SessionMode.navigation && _loadedMap != null) {
      return _loadedMap!.trajectory;
    }
    return _hasReceivedSlamPose ? _slamTrajectory : _motion.trajectory;
  }

  List<SlamPoint> get liveSlamPoints =>
      _mode == SessionMode.navigation && _loadedMap != null
          ? _loadedMap!.points
          : _slamPoints;

  List<SlamPlane> get liveSlamPlanes =>
      _mode == SessionMode.navigation && _loadedMap != null
          ? _loadedMap!.planes
          : _slamPlanes;

  List<MapWaypoint> get liveWaypoints =>
      _mode == SessionMode.navigation && _loadedMap != null
          ? _loadedMap!.waypoints
          : _waypoints;

  List<Vector3> get liveNavRoute => _navRoute;
  MotionPoint? get liveNavPose => _liveNavPose;
  Vector3? get cameraForward => _cameraForward;
  bool get isActive => _sensorSub != null;

  void startSession() => startMappingSession();

  void startMappingSession() {
    final gen = _beginSession(SessionMode.mapping, map: null);
    _startSlam(gen, mode: 'map');
  }

  void startNavigationSession(SavedSlamMap map) {
    final gen = _beginSession(SessionMode.navigation, map: map);
    _nav.loadGraph(map.trajectory, map.waypoints);
    slamPointCount.value = map.points.length;
    slamPlaneCount.value = map.planes.length;
    waypointCount.value = map.waypoints.length;
    keyframeCount.value = map.keyframeCount;
    usingSlam.value = true;
    _hasReceivedSlamPose = true;
    if (map.waypoints.isNotEmpty) {
      _selectedDestination = map.waypoints.last;
      selectedDestinationId.value = _selectedDestination!.id;
    }
    _mapVersion.value++;
    _startSlam(gen, mode: 'navigate', mapId: map.id);
  }

  int _beginSession(SessionMode newMode, {SavedSlamMap? map}) {
    final oldSensorSub = _sensorSub;
    final oldArSub = _arSub;
    _sensorSub = null;
    _arSub = null;
    oldSensorSub?.cancel();
    oldArSub?.cancel();
    final gen = ++_sessionGen;

    _clearState();
    _mode = newMode;
    _loadedMap = map;
    _startedAt = DateTime.now();

    sensors.start();
    _sensorSub = sensors.snapshots.listen((s) {
      _orientation.update(s);
      final step = _steps.process(s);
      _motion.process(s, _orientation, step);
      if (_mode == SessionMode.mapping && !_hasReceivedSlamPose) {
        _mapVersion.value++;
      }
      if (_lastHistT < 0 || s.timeSeconds - _lastHistT >= 0.2) {
        _lastHistT = s.timeSeconds;
        if (_accHist.length < 6000) {
          _gyroHist.add(s.gyroscope.length);
          _accHist.add(s.accelerometer.length);
          _magHist.add(s.magnetometer.length);
        }
      }
    });

    return gen;
  }

  Future<void> _startSlam(int gen, {required String mode, String? mapId}) async {
    slamState.value = SlamTrackingState.initializing;
    slamStatus.value = mode == 'navigate'
        ? 'Loading visual keyframes…'
        : 'Starting offline 3D mapping…';

    _arSub = _arCore.updates.listen(
      (u) {
        if (gen != _sessionGen) return;
        _handleArUpdate(u);
      },
      onError: (Object _) {
        if (gen != _sessionGen) return;
        slamState.value = SlamTrackingState.error;
        slamStatus.value = 'ARCore stream error';
      },
    );

    var res = await _arCore.startAR(mode: mode, mapId: mapId);
    if (!res.ok && res.code == 'AR_CHECKING' && gen == _sessionGen) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (gen != _sessionGen) return;
      res = await _arCore.startAR(mode: mode, mapId: mapId);
    }
    if (gen != _sessionGen) {
      await _arCore.stopAR();
      return;
    }
    if (!res.ok) {
      await _arSub?.cancel();
      _arSub = null;
      cameraTextureId.value = null;
      slamState.value = SlamTrackingState.unavailable;
      slamStatus.value = mode == 'navigate'
          ? res.message
          : '${res.message} — using IMU';
      return;
    }
    cameraAspectWidth.value = res.previewWidth;
    cameraAspectHeight.value = res.previewHeight;
    cameraTextureId.value = res.textureId;
  }

  void _handleArUpdate(ArCoreUpdate u) {
    if (u.type == 'relocalize') {
      final loc = u.localized ?? false;
      isLocalized.value = loc;
      if (u.inliers != null) relocInliers.value = u.inliers!;
      if (u.message != null && u.message!.isNotEmpty) {
        slamStatus.value = u.message!;
      }
      if (!loc) {
        _liveNavPose = null;
        _navRoute = const [];
        guidance.value = null;
      }
      _mapVersion.value++;
      return;
    }

    slamState.value = u.state;
    if (u.message != null && u.message!.isNotEmpty) {
      slamStatus.value = u.message!;
    }
    if (u.keyframeCount != null) {
      keyframeCount.value = u.keyframeCount!;
    }
    if (u.localized != null) {
      isLocalized.value = u.localized!;
    }
    if (u.inliers != null) {
      relocInliers.value = u.inliers!;
    }

    var dirty = false;

    if (_mode == SessionMode.mapping) {
      if (u.newPoints.isNotEmpty && _slamPoints.length < _maxSlamMapPoints) {
        final remaining = _maxSlamMapPoints - _slamPoints.length;
        if (u.newPoints.length <= remaining) {
          _slamPoints.addAll(u.newPoints);
        } else {
          _slamPoints.addAll(u.newPoints.take(remaining));
        }
        slamPointCount.value = _slamPoints.length;
        dirty = true;
      }

      if (u.planes != null) {
        _slamPlanes = u.planes!;
        slamPlaneCount.value = _slamPlanes.length;
        dirty = true;
      }
    }

    if (u.hasForward) {
      _cameraForward = Vector3(u.fx!, u.fy!, u.fz!);
      dirty = true;
    }

    if (u.state == SlamTrackingState.tracking && u.hasPose) {
      final t = u.timeSeconds!;
      final x = u.x!;
      final y = u.y!;
      final z = u.z!;

      if (_mode == SessionMode.navigation) {
        _liveNavPose = MotionPoint(x, y, z, t);
        _updateNavigation(Vector3(x, y, z));
        dirty = true;
      } else {
        if (!_hasReceivedSlamPose) {
          _hasReceivedSlamPose = true;
          usingSlam.value = true;
        }
        if (_slamTrajectory.length < _maxSlamTrajectoryPoints) {
          if (_slamTrajectory.isEmpty ||
              _distSq(_slamTrajectory.last, x, y, z) > 0.0004) {
            _slamTrajectory.add(MotionPoint(x, y, z, t));
          }
        }
        dirty = true;
      }
    }

    if (dirty) _mapVersion.value++;
  }

  /// Drops a named waypoint at the current estimated/SLAM position.
  MapWaypoint? addWaypoint(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return null;
    final traj = _hasReceivedSlamPose ? _slamTrajectory : _motion.trajectory;
    final p = traj.isNotEmpty ? traj.last : const MotionPoint(0, 0, 0, 0);
    final wp = MapWaypoint(
      id: 'wp_${DateTime.now().microsecondsSinceEpoch}',
      name: trimmed,
      x: p.x,
      y: p.y,
      z: p.z,
    );
    _waypoints.add(wp);
    waypointCount.value = _waypoints.length;
    _mapVersion.value++;
    return wp;
  }

  void selectDestination(MapWaypoint waypoint) {
    _selectedDestination = waypoint;
    selectedDestinationId.value = waypoint.id;
    final pose = _liveNavPose;
    if (pose != null) {
      _updateNavigation(Vector3(pose.x, pose.y, pose.z));
    }
    _mapVersion.value++;
  }

  void _updateNavigation(Vector3 pos) {
    final dest = _selectedDestination;
    if (dest == null) {
      _navRoute = const [];
      guidance.value = null;
      return;
    }
    _navRoute = _nav.findPath(pos, dest);
    guidance.value = _nav.computeGuidance(
      position: pos,
      forward: _cameraForward,
      route: _navRoute,
      destination: dest,
    );
  }

  Future<void> triggerRelocalize() => _arCore.triggerRelocalize();

  Future<SavedMapSummary?> saveSessionMap({
    required String name,
    required WalkingSession session,
  }) async {
    final json = SavedSlamMap.encodeGeometry(
      points: session.slamPoints,
      planes: session.slamPlanes,
      trajectory: session.trajectory,
      waypoints: session.waypoints,
    );
    return _arCore.saveMap(name: name.trim(), mapJson: json);
  }

  Future<List<SavedMapSummary>> listSavedMaps() => _arCore.listMaps();

  Future<SavedSlamMap?> loadSavedMap(String mapId) => _arCore.loadMap(mapId);

  Future<bool> deleteSavedMap(String mapId) => _arCore.deleteMap(mapId);

  double _distSq(MotionPoint p, double x, double y, double z) {
    final dx = p.x - x;
    final dy = p.y - y;
    final dz = p.z - z;
    return dx * dx + dy * dy + dz * dz;
  }

  /// Stops recording and returns an immutable copy of the session data.
  Future<WalkingSession> endSession() async {
    _sessionGen++;
    final sSub = _sensorSub;
    final aSub = _arSub;
    _sensorSub = null;
    _arSub = null;
    await sSub?.cancel();
    await aSub?.cancel();
    await _arCore.stopAR();
    cameraTextureId.value = null;
    await sensors.stop();

    final usedSlamNow = _hasReceivedSlamPose;
    final traj = _mode == SessionMode.navigation && _loadedMap != null
        ? _loadedMap!.trajectory
        : (usedSlamNow ? _slamTrajectory : _motion.trajectory);
    return WalkingSession(
      stepCount: _steps.stepCount.value,
      trajectory: List<MotionPoint>.of(traj),
      slamPoints: List<SlamPoint>.of(liveSlamPoints),
      slamPlanes: List<SlamPlane>.of(liveSlamPlanes),
      waypoints: List<MapWaypoint>.of(liveWaypoints),
      keyframeCount: keyframeCount.value,
      usedSlam: usedSlamNow,
      startedAt: _startedAt ?? DateTime.now(),
      endedAt: DateTime.now(),
      gyroHistory: _gyroHist,
      accHistory: _accHist,
      magHistory: _magHist,
    );
  }

  /// Clears all session state and stops every subscription.
  Future<void> reset() async {
    _sessionGen++;
    final sSub = _sensorSub;
    final aSub = _arSub;
    _sensorSub = null;
    _arSub = null;
    await sSub?.cancel();
    await aSub?.cancel();
    await _arCore.stopAR();
    _clearState();
  }

  void _clearState() {
    _steps.reset();
    _orientation.reset();
    _motion.reset();
    _slamTrajectory.clear();
    _slamPoints.clear();
    _slamPlanes = [];
    _waypoints.clear();
    _navRoute = const [];
    _cameraForward = null;
    _liveNavPose = null;
    _loadedMap = null;
    _selectedDestination = null;
    _hasReceivedSlamPose = false;
    usingSlam.value = false;
    cameraTextureId.value = null;
    isLocalized.value = false;
    relocInliers.value = 0;
    selectedDestinationId.value = null;
    guidance.value = null;
    slamPointCount.value = 0;
    slamPlaneCount.value = 0;
    keyframeCount.value = 0;
    waypointCount.value = 0;
    slamState.value = SlamTrackingState.off;
    slamStatus.value = 'IMU estimate';
    _startedAt = null;
    _gyroHist.clear();
    _accHist.clear();
    _magHist.clear();
    _lastHistT = -1;
    _mapVersion.value++;
  }
}
