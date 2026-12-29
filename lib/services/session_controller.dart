import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/motion_point.dart';
import '../models/slam_map.dart';
import '../models/walking_session.dart';
import 'arcore_service.dart';
import 'motion_tracking_service.dart';
import 'orientation_service.dart';
import 'sensor_service.dart';
import 'step_detection_service.dart';

/// Wires sensor snapshots and ARCore SLAM updates into step detection,
/// orientation, trajectory tracking, and sparse 3D map building.
class SessionController {
  SessionController(this.sensors, {ArCoreService? arCore})
      : _arCore = arCore ?? ArCoreService();

  static const int _maxSlamTrajectoryPoints = 20000;
  static const int _maxSlamMapPoints = 4000;

  final SensorService sensors;
  final ArCoreService _arCore;
  final StepDetectionService _steps = StepDetectionService();
  final OrientationService _orientation = OrientationService();
  final MotionTrackingService _motion = MotionTrackingService();

  final List<MotionPoint> _slamTrajectory = [];
  final List<SlamPoint> _slamPoints = [];

  final ValueNotifier<int> _mapVersion = ValueNotifier(0);
  final ValueNotifier<SlamTrackingState> slamState =
      ValueNotifier(SlamTrackingState.off);
  final ValueNotifier<String> slamStatus = ValueNotifier('IMU estimate');
  final ValueNotifier<int> slamPointCount = ValueNotifier(0);
  final ValueNotifier<bool> usingSlam = ValueNotifier(false);

  StreamSubscription? _sensorSub;
  StreamSubscription<ArCoreUpdate>? _arSub;
  DateTime? _startedAt;
  final List<double> _gyroHist = [];
  final List<double> _accHist = [];
  final List<double> _magHist = [];
  double _lastHistT = -1;
  bool _hasReceivedSlamPose = false;
  int _sessionGen = 0;

  ValueListenable<int> get stepCount => _steps.stepCount;
  ValueListenable<int> get trajectoryVersion => _mapVersion;
  List<MotionPoint> get liveTrajectory =>
      _hasReceivedSlamPose ? _slamTrajectory : _motion.trajectory;
  List<SlamPoint> get liveSlamPoints => _slamPoints;
  bool get isActive => _sensorSub != null;

  void startSession() {
    // Synchronously clear all state so listeners and timers cannot race with
    // a delayed async cancellation.
    final oldSensorSub = _sensorSub;
    final oldArSub = _arSub;
    _sensorSub = null;
    _arSub = null;
    oldSensorSub?.cancel();
    oldArSub?.cancel();
    final gen = ++_sessionGen;

    _clearState();
    _startedAt = DateTime.now();

    sensors.start();
    _sensorSub = sensors.snapshots.listen((s) {
      _orientation.update(s);
      final step = _steps.process(s);
      _motion.process(s, _orientation, step);
      if (!_hasReceivedSlamPose) {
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

    _startSlam(gen);
  }

  Future<void> _startSlam(int gen) async {
    slamState.value = SlamTrackingState.initializing;
    slamStatus.value = 'Starting ARCore SLAM…';

    _arSub = _arCore.updates.listen(
      (u) {
        if (gen != _sessionGen) return;
        _handleArUpdate(u);
      },
      onError: (Object _) {
        if (gen != _sessionGen) return;
        slamState.value = SlamTrackingState.error;
        slamStatus.value = 'ARCore stream error — using IMU';
      },
    );

    var res = await _arCore.startAR();
    // ARCore's first checkAvailability() call can briefly return UNKNOWN_CHECKING.
    if (!res.ok && res.code == 'AR_CHECKING' && gen == _sessionGen) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (gen != _sessionGen) return;
      res = await _arCore.startAR();
    }
    if (gen != _sessionGen) {
      await _arCore.stopAR();
      return;
    }
    if (!res.ok) {
      await _arSub?.cancel();
      _arSub = null;
      slamState.value = SlamTrackingState.unavailable;
      slamStatus.value = '${res.message} — using IMU';
    }
  }

  void _handleArUpdate(ArCoreUpdate u) {
    slamState.value = u.state;
    if (u.message != null && u.message!.isNotEmpty) {
      slamStatus.value = u.message!;
    }

    if (u.newPoints.isNotEmpty && _slamPoints.length < _maxSlamMapPoints) {
      final remaining = _maxSlamMapPoints - _slamPoints.length;
      if (u.newPoints.length <= remaining) {
        _slamPoints.addAll(u.newPoints);
      } else {
        _slamPoints.addAll(u.newPoints.take(remaining));
      }
      slamPointCount.value = _slamPoints.length;
    }

    if (u.state == SlamTrackingState.tracking && u.hasPose) {
      if (!_hasReceivedSlamPose) {
        _hasReceivedSlamPose = true;
        usingSlam.value = true;
      }
      if (_slamTrajectory.length < _maxSlamTrajectoryPoints) {
        final t = u.timeSeconds!;
        final x = u.x!;
        final y = u.y!;
        final z = u.z!;
        if (_slamTrajectory.isEmpty ||
            _distSq(_slamTrajectory.last, x, y, z) > 0.0004) {
          _slamTrajectory.add(MotionPoint(x, y, z, t));
        }
      }
      _mapVersion.value++;
    } else if (u.newPoints.isNotEmpty) {
      _mapVersion.value++;
    }
  }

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
    await sensors.stop();

    final usedSlamNow = _hasReceivedSlamPose;
    final traj = usedSlamNow ? _slamTrajectory : _motion.trajectory;
    return WalkingSession(
      stepCount: _steps.stepCount.value,
      trajectory: List<MotionPoint>.of(traj),
      slamPoints: List<SlamPoint>.of(_slamPoints),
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
    _hasReceivedSlamPose = false;
    usingSlam.value = false;
    slamPointCount.value = 0;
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
