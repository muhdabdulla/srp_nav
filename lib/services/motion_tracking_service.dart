import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:vector_math/vector_math.dart';

import '../models/motion_point.dart';
import '../models/sensor_data.dart';
import '../utils/filters.dart';
import 'orientation_service.dart';
import 'step_detection_service.dart';

/// Estimates a relative trajectory. IMPORTANT: this is an estimate, not a
/// measured position. Smartphone inertial positioning drifts heavily.
///
/// Hybrid approach:
///  * Horizontal: Pedestrian Dead Reckoning (PDR). Each detected step advances
///    the position by a Weinberg step length along the heading from the
///    Madgwick orientation.
///  * Inertial residual: world-frame linear acceleration (gravity removed) is
///    integrated to velocity and position, with ZUPT (velocity reset and bias
///    re-estimation when the phone is still), velocity leakage and position
///    decay to bound drift. It supplies the vertical channel and small
///    gestures; its horizontal part is pulled back at every step.
class MotionTrackingService {
  static const double _g = 9.80665;
  static const double _sampleInterval = 0.1; // trajectory point every 100 ms
  static const int _smoothWindow = 5;
  static const int _maxPoints = 20000;

  final List<MotionPoint> trajectory = [];

  /// Bumps whenever a point is added (drives canvas repaint).
  final ValueNotifier<int> version = ValueNotifier(0);

  final Vector3 _gravityVec = Vector3(0, 0, _g);
  final Vector3 _v = Vector3.zero(); // inertial velocity
  final Vector3 _pIn = Vector3.zero(); // inertial position residual
  final Vector3 _bias = Vector3.zero(); // world-frame accel bias
  double _pdrTx = 0, _pdrTy = 0; // PDR target
  double _pdrX = 0, _pdrY = 0; // smoothed PDR position
  double _hx = 0, _hy = 1; // heading (unit, horizontal)
  final RollingStats _accVar = RollingStats(25);
  double _lastSampleT = -1;
  final List<Vector3> _recent = [];

  void process(SensorSnapshot s, OrientationService orientation, StepEvent? step) {
    final dt = s.dt.clamp(0.0, 0.1).toDouble();
    if (dt <= 0) return;

    // 1. Linear acceleration in world frame.
    final aWorld = orientation.deviceToWorld(s.accelerometer);
    final linear = aWorld - _gravityVec - _bias;

    // 2. Zero-velocity detection (still phone).
    _accVar.add(s.accelerometer.length);
    final stationary =
        _accVar.isFull && _accVar.variance < 0.05 && s.gyroscope.length < 0.2;

    if (stationary) {
      _v.setZero(); // ZUPT
      final err = aWorld - _gravityVec;
      _bias.add((err - _bias) * math.min(1.0, dt / 0.5)); // re-estimate bias
    } else {
      _v.add(linear * dt); // velocity integration
    }
    _v.scale(expDecay(dt, 1.5)); // leakage against drift
    _pIn.add(_v * dt); // position integration
    _pIn.scale(expDecay(dt, 4.0));
    _pIn.x = _pIn.x.clamp(-3.0, 3.0).toDouble();
    _pIn.y = _pIn.y.clamp(-3.0, 3.0).toDouble();
    _pIn.z = _pIn.z.clamp(-3.0, 3.0).toDouble();

    // 3. Heading from orientation.
    _updateHeading(orientation);

    // 4. PDR step update + drift correction of inertial horizontal part.
    if (step != null) {
      final len = (0.45 * math.pow(math.max(step.peakToPeak, 0.01), 0.25)).clamp(0.4, 1.0);
      _pdrTx += _hx * len * step.steps;
      _pdrTy += _hy * len * step.steps;
      _pIn.x *= 0.4;
      _pIn.y *= 0.4;
    }
    final k = 1 - expDecay(dt, 0.3);
    _pdrX += (_pdrTx - _pdrX) * k;
    _pdrY += (_pdrTy - _pdrY) * k;

    // 5. Trajectory sampling + smoothing.
    final t = s.timeSeconds;
    if (_lastSampleT < 0 || t - _lastSampleT >= _sampleInterval) {
      _lastSampleT = t;
      _recent.add(Vector3(_pdrX + _pIn.x, _pdrY + _pIn.y, _pIn.z));
      if (_recent.length > _smoothWindow) _recent.removeAt(0);
      double sx = 0, sy = 0, sz = 0;
      for (final p in _recent) {
        sx += p.x;
        sy += p.y;
        sz += p.z;
      }
      final n = _recent.length;
      if (trajectory.length < _maxPoints) {
        trajectory.add(MotionPoint(sx / n, sy / n, sz / n, t));
        version.value++;
      }
    }
  }

  void _updateHeading(OrientationService o) {
    // Forward is the phone's top edge (+y) when held flat, or the back of the
    // phone (-z) when held upright. Pick the one that is more horizontal.
    final f1 = o.deviceToWorld(Vector3(0, 1, 0));
    final f2 = o.deviceToWorld(Vector3(0, 0, -1));
    final h1 = math.sqrt(f1.x * f1.x + f1.y * f1.y);
    final h2 = math.sqrt(f2.x * f2.x + f2.y * f2.y);
    final f = h1 >= h2 ? f1 : f2;
    final h = math.max(h1, h2);
    if (h < 0.3) return; // ambiguous, keep last heading
    final nx = f.x / h, ny = f.y / h;
    final mx = 0.8 * _hx + 0.2 * nx, my = 0.8 * _hy + 0.2 * ny;
    final mn = math.sqrt(mx * mx + my * my);
    if (mn > 1e-6) {
      _hx = mx / mn;
      _hy = my / mn;
    }
  }

  void reset() {
    trajectory.clear();
    _v.setZero();
    _pIn.setZero();
    _bias.setZero();
    _pdrTx = _pdrTy = _pdrX = _pdrY = 0;
    _hx = 0;
    _hy = 1;
    _accVar.reset();
    _lastSampleT = -1;
    _recent.clear();
    version.value++;
  }
}
