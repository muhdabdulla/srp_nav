import 'dart:math' as math;
import 'dart:ui';

import 'package:vector_math/vector_math.dart';

/// Fixed view transform for the 3D canvas.
///
/// World frame: x right-ish, y forward-ish, z up. After the view transform the
/// vector holds (screenX, depth, screenUp). Projection is orthographic.
class ViewTransform {
  ViewTransform({double yawDeg = -35, double elevationDeg = 28})
      : _m = Matrix4.rotationX(elevationDeg * math.pi / 180) *
            Matrix4.rotationZ(yawDeg * math.pi / 180);

  final Matrix4 _m;

  Vector3 toView(double x, double y, double z) {
    final v = Vector3(x, y, z);
    _m.transform3(v);
    return v;
  }
}

/// Maps world points to canvas pixels so that an axis-aligned box fits.
class FittedProjection {
  FittedProjection._(this._view, this._scale, this._midX, this._midUp, this._size);

  final ViewTransform _view;
  final double _scale;
  final double _midX;
  final double _midUp;
  final Size _size;

  factory FittedProjection.fitBox(
    ViewTransform view,
    Size size, {
    required double cx,
    required double cy,
    required double cz,
    required double rxy,
    required double rz,
    double padding = 28,
  }) {
    double minX = double.infinity, maxX = -double.infinity;
    double minU = double.infinity, maxU = -double.infinity;
    for (final sx in [-1, 1]) {
      for (final sy in [-1, 1]) {
        for (final sz in [-1, 1]) {
          final v = view.toView(cx + sx * rxy, cy + sy * rxy, cz + sz * rz);
          minX = math.min(minX, v.x);
          maxX = math.max(maxX, v.x);
          minU = math.min(minU, v.z);
          maxU = math.max(maxU, v.z);
        }
      }
    }
    final w = math.max(1.0, size.width - 2 * padding);
    final h = math.max(1.0, size.height - 2 * padding);
    final scale = math.min(w / (maxX - minX), h / (maxU - minU));
    return FittedProjection._(view, scale, (minX + maxX) / 2, (minU + maxU) / 2, size);
  }

  Offset project(double x, double y, double z) {
    final v = _view.toView(x, y, z);
    return Offset(
      _size.width / 2 + (v.x - _midX) * _scale,
      _size.height / 2 - (v.z - _midUp) * _scale,
    );
  }
}
