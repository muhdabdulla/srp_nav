import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import '../models/motion_point.dart';
import '../models/slam_map.dart';
import '../utils/coordinate_transform.dart';

/// Interactive 3D environment map displaying ARCore detected planes, sparse 3D
/// feature cloud, labeled waypoints, A* navigation route, live pose, and path.
/// Drag to orbit, pinch to zoom, double-tap to reset, or toggle top-down view.
class Motion3DCanvas extends StatefulWidget {
  const Motion3DCanvas({
    super.key,
    required this.points,
    this.slamPoints = const [],
    this.slamPlanes = const [],
    this.waypoints = const [],
    this.selectedDestinationId,
    this.planesProvider,
    this.waypointsProvider,
    this.navRouteProvider,
    this.livePoseProvider,
    this.cameraForwardProvider,
    this.repaint,
    this.isSlam = false,
    this.statusLabel,
  });

  final List<MotionPoint> points;
  final List<SlamPoint> slamPoints;
  final List<SlamPlane> slamPlanes;
  final List<MapWaypoint> waypoints;
  final String? selectedDestinationId;

  /// Optional live getters so frequent ARCore updates avoid widget rebuilds.
  final List<SlamPlane> Function()? planesProvider;
  final List<MapWaypoint> Function()? waypointsProvider;
  final List<Vector3> Function()? navRouteProvider;
  final MotionPoint? Function()? livePoseProvider;
  final Vector3? Function()? cameraForwardProvider;

  final Listenable? repaint;
  final bool isSlam;
  final String? statusLabel;

  @override
  State<Motion3DCanvas> createState() => _Motion3DCanvasState();
}

class _Motion3DCanvasState extends State<Motion3DCanvas> {
  static const double _defaultYaw = -35;
  static const double _defaultElevation = 30;

  double _yaw = _defaultYaw;
  double _elevation = _defaultElevation;
  double _zoom = 1.0;
  double _baseZoom = 1.0;
  bool _topDown = false;

  void _onScaleStart(ScaleStartDetails details) {
    _baseZoom = _zoom;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    setState(() {
      if (details.pointerCount >= 2) {
        _zoom = (_baseZoom * details.scale).clamp(0.4, 5.0);
      }
      _yaw += details.focalPointDelta.dx * 0.45;
      if (!_topDown) {
        _elevation = (_elevation + details.focalPointDelta.dy * 0.35).clamp(5.0, 88.0);
      }
    });
  }

  void _toggleTopDown() {
    setState(() {
      _topDown = !_topDown;
      _elevation = _topDown ? 89.0 : _defaultElevation;
    });
  }

  void _resetView() {
    setState(() {
      _topDown = false;
      _yaw = _defaultYaw;
      _elevation = _defaultElevation;
      _zoom = 1.0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final badgeText = widget.statusLabel ??
        (widget.isSlam ? '3D Environment Map' : 'estimated path (IMU)');

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Container(
        color: const Color(0xFF0F172A),
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onScaleStart: _onScaleStart,
                onScaleUpdate: _onScaleUpdate,
                onDoubleTap: _resetView,
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _EnvironmentMapPainter(
                      points: widget.points,
                      slamPoints: widget.slamPoints,
                      slamPlanes: widget.slamPlanes,
                      waypoints: widget.waypoints,
                      selectedDestinationId: widget.selectedDestinationId,
                      planesProvider: widget.planesProvider,
                      waypointsProvider: widget.waypointsProvider,
                      navRouteProvider: widget.navRouteProvider,
                      livePoseProvider: widget.livePoseProvider,
                      cameraForwardProvider: widget.cameraForwardProvider,
                      repaint: widget.repaint,
                      yawDeg: _yaw,
                      elevationDeg: _elevation,
                      zoom: _zoom,
                      isSlam: widget.isSlam,
                    ),
                  ),
                ),
              ),
            ),
            // Top-left live status pill.
            Positioned(
              left: 10,
              top: 10,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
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
            // Top-right 3D / Floor-plan toggle.
            Positioned(
              right: 10,
              top: 10,
              child: Material(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(18),
                child: InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTap: _toggleTopDown,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _topDown ? Icons.view_in_ar : Icons.map_outlined,
                          size: 13,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _topDown ? '3D' : 'Top',
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // Bottom-left compact legend.
            if (widget.isSlam)
              const Positioned(
                left: 10,
                bottom: 8,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _LegendDot(color: Color(0xFF10B981), label: 'Floor'),
                    SizedBox(width: 8),
                    _LegendDot(color: Color(0xFF38BDF8), label: 'Wall'),
                    SizedBox(width: 8),
                    _LegendDot(color: Color(0xFFC084FC), label: 'Pin'),
                    SizedBox(width: 8),
                    _LegendDot(color: Color(0xFF4ADE80), label: 'Route'),
                  ],
                ),
              ),
            const Positioned(
              right: 10,
              bottom: 8,
              child: Text(
                'drag • pinch • double-tap',
                style: TextStyle(fontSize: 9, color: Color(0xFF94A3B8)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 3),
        Text(
          label,
          style: const TextStyle(fontSize: 9, color: Color(0xFFCBD5E1)),
        ),
      ],
    );
  }
}

class _EnvironmentMapPainter extends CustomPainter {
  _EnvironmentMapPainter({
    required this.points,
    required this.slamPoints,
    required this.slamPlanes,
    required this.waypoints,
    required this.selectedDestinationId,
    required this.planesProvider,
    required this.waypointsProvider,
    required this.navRouteProvider,
    required this.livePoseProvider,
    required this.cameraForwardProvider,
    super.repaint,
    required this.yawDeg,
    required this.elevationDeg,
    required this.zoom,
    required this.isSlam,
  });

  final List<MotionPoint> points;
  final List<SlamPoint> slamPoints;
  final List<SlamPlane> slamPlanes;
  final List<MapWaypoint> waypoints;
  final String? selectedDestinationId;
  final List<SlamPlane> Function()? planesProvider;
  final List<MapWaypoint> Function()? waypointsProvider;
  final List<Vector3> Function()? navRouteProvider;
  final MotionPoint? Function()? livePoseProvider;
  final Vector3? Function()? cameraForwardProvider;
  final double yawDeg;
  final double elevationDeg;
  final double zoom;
  final bool isSlam;

  static const _imuPathColor = Color(0xFFF5B800);
  static const _slamPathColor = Color(0xFF38BDF8);
  static const _routeColor = Color(0xFF4ADE80);
  static const _startColor = Color(0xFF22C55E);
  static const _endColor = Color(0xFFF97316);
  static const _waypointColor = Color(0xFFC084FC);
  static const _floorColor = Color(0xFF10B981);
  static const _ceilingColor = Color(0xFFA78BFA);
  static const _wallColor = Color(0xFF38BDF8);

  @override
  void paint(Canvas canvas, Size size) {
    final view = ViewTransform(yawDeg: yawDeg, elevationDeg: elevationDeg);
    final activePlanes = planesProvider?.call() ?? slamPlanes;
    final activeWaypoints = waypointsProvider?.call() ?? waypoints;
    final activeRoute = navRouteProvider?.call() ?? const <Vector3>[];
    final livePose = livePoseProvider?.call();
    final forward = cameraForwardProvider?.call();

    double minX = 0, maxX = 0, minY = 0, maxY = 0, minZ = 0, maxZ = 0;

    void expand(double x, double y, double z) {
      if (x.abs() > 30 || y.abs() > 30 || z.abs() > 15) return;
      minX = math.min(minX, x);
      maxX = math.max(maxX, x);
      minY = math.min(minY, y);
      maxY = math.max(maxY, y);
      minZ = math.min(minZ, z);
      maxZ = math.max(maxZ, z);
    }

    for (final p in points) {
      expand(p.x, p.y, p.z);
    }
    for (final s in slamPoints) {
      expand(s.x, s.y, s.z);
    }
    for (final plane in activePlanes) {
      for (final v in plane.vertices) {
        expand(v.x, v.y, v.z);
      }
    }
    for (final wp in activeWaypoints) {
      expand(wp.x, wp.y, wp.z);
    }
    if (livePose != null) {
      expand(livePose.x, livePose.y, livePose.z);
    }

    final cx = (minX + maxX) / 2;
    final cy = (minY + maxY) / 2;
    final cz = (minZ + maxZ) / 2;
    final baseRxy = math.max(math.max(maxX - minX, maxY - minY) / 2 * 1.12, 2.2);
    final baseRz = math.max((maxZ - minZ) / 2 * 1.12, 0.8);
    final rxy = baseRxy / zoom;
    final rz = baseRz / zoom;
    final zf = cz - baseRz;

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

    // Subtle reference floor grid.
    final gridPaint = Paint()
      ..color = const Color(0xFF1E293B)
      ..strokeWidth = 0.8;
    const gridSteps = 8;
    for (var i = 0; i <= gridSteps; i++) {
      final f = -baseRxy + 2 * baseRxy * i / gridSteps;
      canvas.drawLine(
        proj.project(cx - baseRxy, cy + f, zf),
        proj.project(cx + baseRxy, cy + f, zf),
        gridPaint,
      );
      canvas.drawLine(
        proj.project(cx + f, cy - baseRxy, zf),
        proj.project(cx + f, cy + baseRxy, zf),
        gridPaint,
      );
    }

    // World axes through origin.
    _axis(canvas, proj.project(0, 0, 0), proj.project(1.0, 0, 0),
        const Color(0xFFEF4444));
    _axis(canvas, proj.project(0, 0, 0), proj.project(0, 1.0, 0),
        const Color(0xFF22C55E));
    _axis(canvas, proj.project(0, 0, 0), proj.project(0, 0, 1.0),
        const Color(0xFF3B82F6));

    // 1. Detected 3D environment planes (back-to-front painter's order).
    if (activePlanes.isNotEmpty) {
      final sorted = activePlanes.map((plane) {
        double depthSum = 0;
        for (final v in plane.vertices) {
          depthSum += view.toView(v.x, v.y, v.z).y;
        }
        return (plane: plane, depth: depthSum / plane.vertices.length);
      }).toList()
        ..sort((a, b) => b.depth.compareTo(a.depth));

      final fillPaint = Paint()..style = PaintingStyle.fill;
      final edgePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0;

      for (final entry in sorted) {
        final plane = entry.plane;
        if (plane.vertices.length < 3) continue;
        final path = Path();
        final first = proj.project(
          plane.vertices[0].x,
          plane.vertices[0].y,
          plane.vertices[0].z,
        );
        path.moveTo(first.dx, first.dy);
        for (var i = 1; i < plane.vertices.length; i++) {
          final v = plane.vertices[i];
          final o = proj.project(v.x, v.y, v.z);
          path.lineTo(o.dx, o.dy);
        }
        path.close();

        final baseColor = switch (plane.type) {
          SlamPlaneType.horizontalUp => _floorColor,
          SlamPlaneType.horizontalDown => _ceilingColor,
          SlamPlaneType.vertical => _wallColor,
        };
        final fillAlpha = plane.type == SlamPlaneType.vertical ? 0.16 : 0.22;
        fillPaint.color = baseColor.withValues(alpha: fillAlpha);
        edgePaint.color = baseColor.withValues(alpha: 0.65);

        canvas.drawPath(path, fillPaint);
        canvas.drawPath(path, edgePaint);
      }
    }

    // 2. Dense 3D SLAM feature point cloud (colored by height).
    if (slamPoints.isNotEmpty) {
      final zSpan = math.max(0.5, maxZ - minZ);
      final stride = math.max(1, (slamPoints.length / 3500).ceil());
      final ptPaint = Paint()..style = PaintingStyle.fill;
      for (var i = 0; i < slamPoints.length; i += stride) {
        final s = slamPoints[i];
        final o = proj.project(s.x, s.y, s.z);
        final hNorm = ((s.z - minZ) / zSpan).clamp(0.0, 1.0);
        final alpha = (0.35 + 0.6 * s.confidence).clamp(0.25, 0.95);
        ptPaint.color = _heightColor(hNorm).withValues(alpha: alpha);
        canvas.drawCircle(o, 1.8, ptPaint);
      }
    }

    // 3. Recorded walking trajectory path.
    if (points.isNotEmpty) {
      final stride = math.max(1, (points.length / 700).ceil());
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
        ..color = isSlam ? _slamPathColor : _imuPathColor
        ..strokeWidth = isSlam ? 2.2 : 2.0
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      canvas.drawPath(isSlam ? line : _dashed(line, 6, 4), pathPaint);

      final start = points.first;
      final startO = proj.project(start.x, start.y, start.z);
      canvas.drawCircle(startO, 4.5, Paint()..color = _startColor);
      _text(canvas, 'S', startO + const Offset(6, -14), Colors.white, 10);
    }

    // 4. Active A* navigation route.
    if (activeRoute.length >= 2) {
      final rPath = Path();
      final r0 = proj.project(
        activeRoute[0].x,
        activeRoute[0].y,
        activeRoute[0].z,
      );
      rPath.moveTo(r0.dx, r0.dy);
      for (var i = 1; i < activeRoute.length; i++) {
        final o = proj.project(
          activeRoute[i].x,
          activeRoute[i].y,
          activeRoute[i].z,
        );
        rPath.lineTo(o.dx, o.dy);
      }
      canvas.drawPath(
        rPath,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = _routeColor.withValues(alpha: 0.35)
          ..strokeWidth = 7.5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.drawPath(
        rPath,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = _routeColor
          ..strokeWidth = 3.2
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    // 5. Labeled waypoints.
    for (final wp in activeWaypoints) {
      final o = proj.project(wp.x, wp.y, wp.z);
      final isGoal = wp.id == selectedDestinationId;
      final color = isGoal ? _routeColor : _waypointColor;
      canvas.drawCircle(
        o,
        isGoal ? 8.5 : 5.5,
        Paint()..color = color.withValues(alpha: 0.28),
      );
      canvas.drawCircle(o, isGoal ? 5.5 : 4.2, Paint()..color = color);
      _text(canvas, wp.name, o + const Offset(7, -14), Colors.white, isGoal ? 11 : 10);
    }

    // 6. Current pose marker + heading arrow.
    final current = livePose ?? (points.isNotEmpty ? points.last : null);
    if (current != null) {
      final curO = proj.project(current.x, current.y, current.z);
      if (forward != null && forward.length2 > 1e-4) {
        final tip = Vector3(
          current.x + forward.x * 0.5,
          current.y + forward.y * 0.5,
          current.z + forward.z * 0.5,
        );
        final tipO = proj.project(tip.x, tip.y, tip.z);
        canvas.drawLine(
          curO,
          tipO,
          Paint()
            ..color = _endColor
            ..strokeWidth = 2.6
            ..strokeCap = StrokeCap.round,
        );
        canvas.drawCircle(tipO, 3.0, Paint()..color = _endColor);
      }
      canvas.drawCircle(curO, 5.5, Paint()..color = _endColor);
      canvas.drawCircle(
        curO,
        9.0,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = _endColor.withValues(alpha: 0.5)
          ..strokeWidth = 1.8,
      );
    } else {
      canvas.drawCircle(proj.project(0, 0, 0), 5, Paint()..color = _startColor);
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
        ..color = color.withValues(alpha: 0.85)
        ..strokeWidth = 1.6,
    );
  }

  void _text(Canvas c, String s, Offset o, Color color, double size) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          color: color,
          fontSize: size,
          fontWeight: FontWeight.w700,
          shadows: const [Shadow(color: Colors.black, blurRadius: 3)],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, o);
  }

  @override
  bool shouldRepaint(covariant _EnvironmentMapPainter old) =>
      old.points != points ||
      old.slamPoints != slamPoints ||
      old.slamPlanes != slamPlanes ||
      old.waypoints != waypoints ||
      old.selectedDestinationId != selectedDestinationId ||
      old.yawDeg != yawDeg ||
      old.elevationDeg != elevationDeg ||
      old.zoom != zoom ||
      old.isSlam != isSlam;
}
