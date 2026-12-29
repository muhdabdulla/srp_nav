import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/motion_point.dart';
import '../models/slam_map.dart';
import '../utils/coordinate_transform.dart';

/// Interactive 3D trajectory and ARCore SLAM point-cloud view.
/// Drag to orbit around the map; double-tap to reset the camera angle.
class Motion3DCanvas extends StatefulWidget {
  const Motion3DCanvas({
    super.key,
    required this.points,
    this.slamPoints = const [],
    this.repaint,
    this.isSlam = false,
    this.statusLabel,
  });

  final List<MotionPoint> points;
  final List<SlamPoint> slamPoints;
  final Listenable? repaint;
  final bool isSlam;
  final String? statusLabel;

  @override
  State<Motion3DCanvas> createState() => _Motion3DCanvasState();
}

class _Motion3DCanvasState extends State<Motion3DCanvas> {
  static const double _defaultYaw = -35;
  static const double _defaultElevation = 28;

  double _yaw = _defaultYaw;
  double _elevation = _defaultElevation;

  void _onPanUpdate(DragUpdateDetails details) {
    setState(() {
      _yaw += details.delta.dx * 0.45;
      _elevation = (_elevation + details.delta.dy * 0.35).clamp(5.0, 88.0);
    });
  }

  void _resetView() {
    setState(() {
      _yaw = _defaultYaw;
      _elevation = _defaultElevation;
    });
  }

  @override
  Widget build(BuildContext context) {
    final badgeText = widget.statusLabel ??
        (widget.isSlam ? 'ARCore SLAM map' : 'estimated path (IMU)');

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Container(
        color: const Color(0xFF1E242E),
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanUpdate: _onPanUpdate,
                onDoubleTap: _resetView,
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _SlamMapPainter(
                      points: widget.points,
                      slamPoints: widget.slamPoints,
                      repaint: widget.repaint,
                      yawDeg: _yaw,
                      elevationDeg: _elevation,
                      isSlam: widget.isSlam,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 8,
              top: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: widget.isSlam
                            ? const Color(0xFF2CE5A0)
                            : const Color(0xFFF5B800),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      badgeText,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const Positioned(
              right: 8,
              bottom: 6,
              child: Text(
                'drag to orbit • double-tap to reset',
                style: TextStyle(fontSize: 9, color: Color(0xFF9AA5B4)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SlamMapPainter extends CustomPainter {
  _SlamMapPainter({
    required this.points,
    required this.slamPoints,
    super.repaint,
    required this.yawDeg,
    required this.elevationDeg,
    required this.isSlam,
  });

  final List<MotionPoint> points;
  final List<SlamPoint> slamPoints;
  final double yawDeg;
  final double elevationDeg;
  final bool isSlam;

  static const _pathColor = Color(0xFFF5B800);
  static const _slamPathColor = Color(0xFF38BDF8);
  static const _startColor = Color(0xFF22C55E);
  static const _endColor = Color(0xFFF97316);
  static const _labelColor = Color(0xFFE2E8F0);

  @override
  void paint(Canvas canvas, Size size) {
    final view = ViewTransform(yawDeg: yawDeg, elevationDeg: elevationDeg);

    double minX = 0, maxX = 0, minY = 0, maxY = 0, minZ = 0, maxZ = 0;
    for (final p in points) {
      minX = math.min(minX, p.x);
      maxX = math.max(maxX, p.x);
      minY = math.min(minY, p.y);
      maxY = math.max(maxY, p.y);
      minZ = math.min(minZ, p.z);
      maxZ = math.max(maxZ, p.z);
    }

    // Track cloud bounds separately so outlier feature points don't shrink the
    // entire room view unnecessarily, while still framing nearby SLAM structure.
    double cloudMinZ = minZ, cloudMaxZ = maxZ;
    for (final s in slamPoints) {
      if (s.x.abs() < 25 && s.y.abs() < 25 && s.z.abs() < 15) {
        minX = math.min(minX, s.x);
        maxX = math.max(maxX, s.x);
        minY = math.min(minY, s.y);
        maxY = math.max(maxY, s.y);
        cloudMinZ = math.min(cloudMinZ, s.z);
        cloudMaxZ = math.max(cloudMaxZ, s.z);
      }
    }
    minZ = math.min(minZ, cloudMinZ);
    maxZ = math.max(maxZ, cloudMaxZ);

    final cx = (minX + maxX) / 2, cy = (minY + maxY) / 2, cz = (minZ + maxZ) / 2;
    final rxy = math.max(math.max(maxX - minX, maxY - minY) / 2 * 1.12, 2.0);
    final rz = math.max((maxZ - minZ) / 2 * 1.12, 0.5);
    final zf = cz - rz;

    final proj = FittedProjection.fitBox(
      view,
      size,
      cx: cx,
      cy: cy,
      cz: cz,
      rxy: rxy,
      rz: rz,
      padding: 16,
    );

    // Floor grid.
    final grid = Paint()
      ..color = const Color(0xFF334155)
      ..strokeWidth = 0.8;
    const n = 6;
    for (var i = 0; i <= n; i++) {
      final f = -rxy + 2 * rxy * i / n;
      canvas.drawLine(
        proj.project(cx - rxy, cy + f, zf),
        proj.project(cx + rxy, cy + f, zf),
        grid,
      );
      canvas.drawLine(
        proj.project(cx + f, cy - rxy, zf),
        proj.project(cx + f, cy + rxy, zf),
        grid,
      );
    }

    // World axes through origin.
    _axis(canvas, proj.project(cx - rxy, 0, 0), proj.project(cx + rxy, 0, 0),
        const Color(0xFFEF4444));
    _axis(canvas, proj.project(0, cy - rxy, 0), proj.project(0, cy + rxy, 0),
        const Color(0xFF22C55E));
    _axis(canvas, proj.project(0, 0, zf), proj.project(0, 0, cz + rz),
        const Color(0xFF3B82F6));

    // Sparse ARCore SLAM 3D feature point cloud (colored by elevation).
    if (slamPoints.isNotEmpty) {
      final zSpan = math.max(0.5, maxZ - minZ);
      final stride = math.max(1, (slamPoints.length / 1800).ceil());
      final ptPaint = Paint()..style = PaintingStyle.fill;
      for (var i = 0; i < slamPoints.length; i += stride) {
        final s = slamPoints[i];
        final o = proj.project(s.x, s.y, s.z);
        final hNorm = ((s.z - minZ) / zSpan).clamp(0.0, 1.0);
        final alpha = (0.35 + 0.55 * s.confidence).clamp(0.25, 0.9);
        ptPaint.color = _heightColor(hNorm).withValues(alpha: alpha);
        canvas.drawCircle(o, 1.7, ptPaint);
      }
    }

    if (points.isEmpty) {
      // Draw origin marker while waiting for tracking.
      canvas.drawCircle(proj.project(0, 0, 0), 4.5, Paint()..color = _startColor);
      return;
    }

    // Trajectory path.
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

    final pathPaint = Paint()
      ..style = PaintingStyle.stroke
      ..color = isSlam ? _slamPathColor : _pathColor
      ..strokeWidth = isSlam ? 2.6 : 2.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    canvas.drawPath(isSlam ? line : _dashed(line, 6, 4), pathPaint);

    // Waypoint markers (A, B, C...).
    final count = math.min(points.length, 6);
    for (var i = 0; i < count; i++) {
      final idx = count == 1 ? 0 : (i * (points.length - 1) / (count - 1)).round();
      final p = points[idx];
      final o = proj.project(p.x, p.y, p.z);
      final isFirst = i == 0;
      final isLast = i == count - 1;
      final color = isFirst
          ? _startColor
          : (isLast ? _endColor : const Color(0xFF60A5FA));
      canvas.drawCircle(o, isFirst || isLast ? 5.2 : 3.8, Paint()..color = color);
      _text(
        canvas,
        String.fromCharCode(65 + i),
        o + const Offset(6, -15),
        _labelColor,
        11,
      );
    }
  }

  Color _heightColor(double t) {
    if (t < 0.5) {
      return Color.lerp(
        const Color(0xFF14B8A6),
        const Color(0xFF38BDF8),
        t * 2,
      )!;
    }
    return Color.lerp(
      const Color(0xFF38BDF8),
      const Color(0xFFFDE047),
      (t - 0.5) * 2,
    )!;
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
        ..color = color.withValues(alpha: 0.8)
        ..strokeWidth = 1.4,
    );
  }

  void _text(Canvas c, String s, Offset o, Color color, double size) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(color: color, fontSize: size, fontWeight: FontWeight.w700),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, o);
  }

  @override
  bool shouldRepaint(covariant _SlamMapPainter old) =>
      old.points != points ||
      old.slamPoints != slamPoints ||
      old.yawDeg != yawDeg ||
      old.elevationDeg != elevationDeg ||
      old.isSlam != isSlam;
}
