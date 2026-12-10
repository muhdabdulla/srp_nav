import 'package:flutter/foundation.dart';

import '../models/sensor_data.dart';
import '../utils/filters.dart';

class StepEvent {
  const StepEvent({required this.timeSeconds, required this.steps, required this.peakToPeak});
  final double timeSeconds;

  /// Steps credited by this event (2 when walking is first confirmed).
  final int steps;

  /// Peak-to-peak amplitude of the dynamic signal over the step (m/s²).
  final double peakToPeak;
}

/// Pedometer: smoothed acceleration magnitude -> gravity removal -> peak
/// detection with adaptive threshold, minimum step interval and a short
/// "walking confirmation" so isolated bumps are not counted.
class StepDetectionService {
  static const double _minThreshold = 0.7; // m/s² absolute floor
  static const double _thresholdRatio = 0.5; // fraction of recent mean peak
  static const double _minInterval = 0.30; // s
  static const double _confirmWindow = 1.5; // s between candidates
  static const double _walkTimeout = 2.0; // s without steps -> not walking

  final ValueNotifier<int> stepCount = ValueNotifier(0);

  final Vec3MovingAverage _accAvg = Vec3MovingAverage(5);
  final MovingAverage _signalAvg = MovingAverage(5);
  final GravitySeparator _gravity = GravitySeparator(tau: 1.0);

  double _s2 = 0, _s1 = 0; // previous two smoothed samples
  double _t1 = 0; // time of _s1
  int _samples = 0;

  double _peakAvg = 2.0;
  double _lastAcceptedT = -10;
  double _lastCandidateT = -10;
  int _candidates = 0;
  bool _walking = false;
  double _sigMin = 0, _sigMax = 0;

  StepEvent? process(SensorSnapshot s) {
    final t = s.timeSeconds;
    final smooth = _accAvg.add(s.accelerometer);
    _gravity.update(smooth, s.dt);
    // Acceleration magnitude minus gravity magnitude = dynamic component.
    final dyn = smooth.length - _gravity.gravity.length;
    final sig = _signalAvg.add(dyn);

    if (_samples < 3) {
      _s2 = _s1;
      _s1 = sig;
      _t1 = t;
      _samples++;
      return null;
    }

    _sigMin = sig < _sigMin ? sig : _sigMin;
    _sigMax = sig > _sigMax ? sig : _sigMax;

    StepEvent? event;
    final threshold = _max(_minThreshold, _thresholdRatio * _peakAvg);
    final isPeak = _s1 > _s2 && _s1 >= sig && _s1 > threshold;

    if (isPeak && (_t1 - _lastAcceptedT) >= _minInterval) {
      _lastAcceptedT = _t1;
      _peakAvg = 0.8 * _peakAvg + 0.2 * _s1;
      event = _accept(_t1, _sigMax - _sigMin);
      _sigMin = sig;
      _sigMax = sig;
    }

    if (_walking && (t - _lastCandidateT) > _walkTimeout) {
      _walking = false;
      _candidates = 0;
      _peakAvg = 2.0;
    }
    if (!_walking && _candidates > 0 && (t - _lastCandidateT) > _confirmWindow) {
      _candidates = 0;
    }

    _s2 = _s1;
    _s1 = sig;
    _t1 = t;
    return event;
  }

  StepEvent? _accept(double t, double p2p) {
    final gap = t - _lastCandidateT;
    _lastCandidateT = t;
    if (_walking) {
      stepCount.value += 1;
      return StepEvent(timeSeconds: t, steps: 1, peakToPeak: p2p);
    }
    if (_candidates >= 1 && gap < _confirmWindow) {
      _walking = true;
      stepCount.value += 2;
      return StepEvent(timeSeconds: t, steps: 2, peakToPeak: p2p);
    }
    _candidates = 1;
    return null;
  }

  double _max(double a, double b) => a > b ? a : b;

  void reset() {
    stepCount.value = 0;
    _accAvg.reset();
    _signalAvg.reset();
    _gravity.reset();
    _s2 = _s1 = _t1 = 0;
    _samples = 0;
    _peakAvg = 2.0;
    _lastAcceptedT = -10;
    _lastCandidateT = -10;
    _candidates = 0;
    _walking = false;
    _sigMin = _sigMax = 0;
  }
}
