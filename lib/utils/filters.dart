import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

/// Moving average over the last [window] samples.
class MovingAverage {
  MovingAverage(this.window) : _buf = List<double>.filled(window, 0);

  final int window;
  final List<double> _buf;
  int _idx = 0;
  int _count = 0;
  double _sum = 0;

  double add(double v) {
    if (_count == window) {
      _sum -= _buf[_idx];
    } else {
      _count++;
    }
    _buf[_idx] = v;
    _sum += v;
    _idx = (_idx + 1) % window;
    return _sum / _count;
  }

  void reset() {
    _idx = 0;
    _count = 0;
    _sum = 0;
  }
}

class Vec3MovingAverage {
  Vec3MovingAverage(int window)
      : _x = MovingAverage(window),
        _y = MovingAverage(window),
        _z = MovingAverage(window);

  final MovingAverage _x, _y, _z;

  Vector3 add(Vector3 v) => Vector3(_x.add(v.x), _y.add(v.y), _z.add(v.z));

  void reset() {
    _x.reset();
    _y.reset();
    _z.reset();
  }
}

/// Rolling variance over a fixed window.
class RollingStats {
  RollingStats(this.window);
  final int window;
  final List<double> _buf = [];

  void add(double v) {
    _buf.add(v);
    if (_buf.length > window) _buf.removeAt(0);
  }

  bool get isFull => _buf.length >= window;

  double get variance {
    if (_buf.isEmpty) return 0;
    final mean = _buf.reduce((a, b) => a + b) / _buf.length;
    double s = 0;
    for (final v in _buf) {
      s += (v - mean) * (v - mean);
    }
    return s / _buf.length;
  }

  void reset() => _buf.clear();
}

/// Separates gravity (low-pass) from linear acceleration (the remainder).
class GravitySeparator {
  GravitySeparator({this.tau = 0.8});

  final double tau;
  Vector3? _gravity;

  Vector3 get gravity => _gravity ?? Vector3.zero();

  /// Returns linear acceleration (acc - gravity).
  Vector3 update(Vector3 acc, double dt) {
    final g = _gravity;
    if (g == null) {
      _gravity = acc.clone();
      return Vector3.zero();
    }
    final alpha = tau / (tau + dt);
    _gravity = Vector3(
      alpha * g.x + (1 - alpha) * acc.x,
      alpha * g.y + (1 - alpha) * acc.y,
      alpha * g.z + (1 - alpha) * acc.z,
    );
    return acc - _gravity!;
  }

  void reset() => _gravity = null;
}

double expDecay(double dt, double tau) => math.exp(-dt / tau);
