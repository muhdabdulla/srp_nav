import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/motion_point.dart';
import '../utils/coordinate_transform.dart';

/// Non-interactive 3D trajectory view (fixed camera, no gestures).
/// Walk passes the live list plus [repaint]; Result passes the recorded copy.
class Motion3DCanvas extends StatelessWidget {
  const Motion3DCanvas({super.key, required this.points, this.repaint});

  final List<MotionPoint> points;
  final Listenable? repaint;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFBDBDBD),
      child: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(painter: _TrajectoryPainter(points, repaint)),
              ),
            ),
          ),
          const Positioned(
            right: 6,
            bottom: 4,
            child: Text('estimated path',
                style: TextStyle(fontSize: 9, color: Color(0xFF6B6B6B))),
          ),
        ],
      ),
    );
  }
}

class _TrajectoryPainter extends CustomPainter {
  _TrajectoryPainter(this.points, Listenable? repaint) : super(repaint: repaint);

  final List<MotionPoint> points;

  static final _view = ViewTransform(yawDeg: -35, elevationDeg: 28);
  static const _path = Color(0xFFF5B800);
  static const _dot = Color(0xFF1F5FA8);
  static const _label = Color(0xFF4A90E2);

  @override
  void paint(Canvas canvas, Size size) {
    double minX = 0, maxX = 0, minY = 0, maxY = 0, minZ = 0, maxZ = 0;
    for (final p in points) {
      minX = math.min(minX, p.x);
      maxX = math.max(maxX, p.x);
      minY = math.min(minY, p.y);
      maxY = math.max(maxY, p.y);
      minZ = math.min(minZ, p.z);
      maxZ = math.max(maxZ, p.z);
    }
    final cx = (minX + maxX) / 2, cy = (minY + maxY) / 2, cz = (minZ + maxZ) / 2;
    final rxy = math.max(math.max(maxX - minX, maxY - minY) / 2 * 1.15, 2.0);
    final rz = math.max((maxZ - minZ) / 2 * 1.15, 0.5);
    final zf = cz - rz;

    final proj = FittedProjection.fitBox(_view, size,
        cx: cx, cy: cy, cz: cz, rxy: rxy, rz: rz, padding: 14);

    // Floor grid.
    final grid = Paint()
      ..color = const Color(0xFF9C9C9C)
      ..strokeWidth = 0.8;
    const n = 6;
    for (var i = 0; i <= n; i++) {
      final f = -rxy + 2 * rxy * i / n;
      canvas.drawLine(proj.project(cx - rxy, cy + f, zf), proj.project(cx + rxy, cy + f, zf), grid);
      canvas.drawLine(proj.project(cx + f, cy - rxy, zf), proj.project(cx + f, cy + rxy, zf), grid);
    }

    // Axes through the origin.
    _axis(canvas, proj.project(cx - rxy, 0, 0), proj.project(cx + rxy, 0, 0), const Color(0xFFD32F2F));
    _axis(canvas, proj.project(0, cy - rxy, 0), proj.project(0, cy + rxy, 0), const Color(0xFF2E9E3E));
    _axis(canvas, proj.project(0, 0, zf), proj.project(0, 0, cz + rz), const Color(0xFF2A4FD0));

    if (points.isEmpty) return;

    // Decimate, then draw as a dashed polyline.
    final stride = math.max(1, (points.length / 600).ceil());
    final line = Path();
    var first = true;
    for (var i = 0; i < points.length; i += stride) {
      final a = proj.project(points[i].x, points[i].y, points[i].z);
      first ? line.moveTo(a.dx, a.dy) : line.lineTo(a.dx, a.dy);
      first = false;
    }
    final last = points.last;
    final lastO = proj.project(last.x, last.y, last.z);
    line.lineTo(lastO.dx, lastO.dy);

    canvas.drawPath(
        _dashed(line, 6, 4),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = _path
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round);

    // Labelled waypoints A, B, C ... evenly spaced along the path.
    final count = math.min(points.length, 6);
    for (var i = 0; i < count; i++) {
      final idx = count == 1 ? 0 : (i * (points.length - 1) / (count - 1)).round();
      final p = points[idx];
      final o = proj.project(p.x, p.y, p.z);
      canvas.drawCircle(o, 5, Paint()..color = _dot);
      _text(canvas, String.fromCharCode(65 + i), o + const Offset(6, -15), _label, 11);
    }
  }

  Path _dashed(Path src, double dash, double gap) {
    final out = Path();
    for (final m in src.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        out.addPath(m.extractPath(d, math.min(d + dash, m.length)), Offset.zero);
        d += dash + gap;
      }
    }
    return out;
  }

  void _axis(Canvas c, Offset a, Offset b, Color color) {
    c.drawLine(
        a,
        b,
        Paint()
          ..color = color
          ..strokeWidth = 1.6);
  }

  void _text(Canvas c, String s, Offset o, Color color, double size) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: TextStyle(color: color, fontSize: size)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, o);
  }

  @override
  bool shouldRepaint(covariant _TrajectoryPainter old) => old.points != points;
}
