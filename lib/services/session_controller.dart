import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/motion_point.dart';
import '../models/walking_session.dart';
import 'motion_tracking_service.dart';
import 'orientation_service.dart';
import 'sensor_service.dart';
import 'step_detection_service.dart';

/// Wires sensor snapshots into step detection, orientation and motion tracking.
class SessionController {
  SessionController(this.sensors);

  final SensorService sensors;
  final StepDetectionService _steps = StepDetectionService();
  final OrientationService _orientation = OrientationService();
  final MotionTrackingService _motion = MotionTrackingService();

  StreamSubscription? _sub;
  DateTime? _startedAt;
  final List<double> _gyroHist = [];
  final List<double> _accHist = [];
  final List<double> _magHist = [];
  double _lastHistT = -1;

  ValueListenable<int> get stepCount => _steps.stepCount;
  ValueListenable<int> get trajectoryVersion => _motion.version;
  List<MotionPoint> get liveTrajectory => _motion.trajectory;
  bool get isActive => _sub != null;

  void startSession() {
    reset();
    sensors.start();
    _startedAt = DateTime.now();
    _sub = sensors.snapshots.listen((s) {
      _orientation.update(s);
      final step = _steps.process(s);
      _motion.process(s, _orientation, step);
      if (_lastHistT < 0 || s.timeSeconds - _lastHistT >= 0.2) {
        _lastHistT = s.timeSeconds;
        if (_accHist.length < 6000) {
          _gyroHist.add(s.gyroscope.length);
          _accHist.add(s.accelerometer.length);
          _magHist.add(s.magnetometer.length);
        }
      }
    });
  }

  /// Stops recording and returns an immutable copy of the session data.
  Future<WalkingSession> endSession() async {
    await _sub?.cancel();
    _sub = null;
    await sensors.stop();
    return WalkingSession(
      stepCount: _steps.stepCount.value,
      trajectory: List<MotionPoint>.of(_motion.trajectory),
      startedAt: _startedAt ?? DateTime.now(),
      endedAt: DateTime.now(),
      gyroHistory: _gyroHist,
      accHistory: _accHist,
      magHistory: _magHist,
    );
  }

  /// Clears all session state and stops every subscription.
  Future<void> reset() async {
    await _sub?.cancel();
    _sub = null;
    _steps.reset();
    _orientation.reset();
    _motion.reset();
    _startedAt = null;
    _gyroHist.clear();
    _accHist.clear();
    _magHist.clear();
    _lastHistT = -1;
  }
}
