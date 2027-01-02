import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

import '../models/motion_point.dart';
import '../models/slam_map.dart';

/// Builds a walkable graph from a recorded SLAM trajectory + waypoints, runs A*
/// shortest-path routing, and generates turn-by-turn navigation guidance.
class NavigationService {
  static const double _sampleSpacing = 0.5; // m between graph nodes
  static const double _loopLinkRadius = 1.15; // m to link nearby paths/loops
  static const double arrivalRadius = 0.65; // m

  final List<Vector3> _nodes = [];
  final List<List<int>> _adj = [];

  void loadGraph(List<MotionPoint> trajectory, List<MapWaypoint> waypoints) {
    _nodes.clear();
    _adj.clear();

    int addNode(Vector3 p) {
      _nodes.add(p);
      _adj.add([]);
      return _nodes.length - 1;
    }

    void link(int a, int b) {
      if (a == b) return;
      if (!_adj[a].contains(b)) _adj[a].add(b);
      if (!_adj[b].contains(a)) _adj[b].add(a);
    }

    // 1. Downsample recorded walkable trajectory into connected nodes.
    int? prevIdx;
    for (final pt in trajectory) {
      final v = Vector3(pt.x, pt.y, pt.z);
      if (prevIdx == null || _dist2D(_nodes[prevIdx], v) >= _sampleSpacing) {
        final idx = addNode(v);
        if (prevIdx != null) link(prevIdx, idx);
        prevIdx = idx;
      }
    }

    // 2. Link loop intersections / revisited corridors as shortcuts.
    for (var i = 0; i < _nodes.length; i++) {
      for (var j = i + 3; j < _nodes.length; j++) {
        if (_dist2D(_nodes[i], _nodes[j]) <= _loopLinkRadius &&
            (_nodes[i].z - _nodes[j].z).abs() <= 0.8) {
          link(i, j);
        }
      }
    }

    // 3. Connect labeled waypoints to the nearest walkable graph node.
    for (final wp in waypoints) {
      final wpPos = Vector3(wp.x, wp.y, wp.z);
      final nearest = _nearestNode(wpPos);
      final wpIdx = addNode(wpPos);
      if (nearest != null) link(wpIdx, nearest);
    }
  }

  /// Computes the shortest walkable path from [start] to [goal].
  List<Vector3> findPath(Vector3 start, MapWaypoint goal) {
    final goalPos = Vector3(goal.x, goal.y, goal.z);
    if (_nodes.isEmpty) return [start, goalPos];

    final startIdx = _nearestNode(start);
    final goalIdx = _nearestNode(goalPos);
    if (startIdx == null || goalIdx == null) return [start, goalPos];
    if (startIdx == goalIdx) return [start, goalPos];

    final n = _nodes.length;
    final gScore = List<double>.filled(n, double.infinity);
    final fScore = List<double>.filled(n, double.infinity);
    final cameFrom = List<int>.filled(n, -1);
    final open = <int>{startIdx};
    final closed = <int>{};

    gScore[startIdx] = 0;
    fScore[startIdx] = _dist2D(_nodes[startIdx], _nodes[goalIdx]);

    while (open.isNotEmpty) {
      var current = -1;
      var bestF = double.infinity;
      for (final idx in open) {
        if (fScore[idx] < bestF) {
          bestF = fScore[idx];
          current = idx;
        }
      }
      if (current == goalIdx) {
        final route = <Vector3>[];
        var cur = current;
        while (cur != -1) {
          route.add(_nodes[cur]);
          cur = cameFrom[cur];
        }
        final ordered = route.reversed.toList();
        if (_dist2D(ordered.last, goalPos) > 0.1) ordered.add(goalPos);
        return [start, ...ordered];
      }

      open.remove(current);
      closed.add(current);

      for (final nb in _adj[current]) {
        if (closed.contains(nb)) continue;
        final tentative = gScore[current] + _dist2D(_nodes[current], _nodes[nb]);
        if (tentative < gScore[nb]) {
          cameFrom[nb] = current;
          gScore[nb] = tentative;
          fScore[nb] = tentative + _dist2D(_nodes[nb], _nodes[goalIdx]);
          open.add(nb);
        }
      }
    }

    // Fallback straight line if graph is disconnected.
    return [start, goalPos];
  }

  /// Computes live turn-by-turn guidance given current [position], [forward],
  /// active [route], and [destination].
  NavigationGuidance computeGuidance({
    required Vector3 position,
    required Vector3? forward,
    required List<Vector3> route,
    required MapWaypoint destination,
  }) {
    final destPos = Vector3(destination.x, destination.y, destination.z);
    final directDist = _dist2D(position, destPos);
    if (directDist <= arrivalRadius) {
      return NavigationGuidance(
        destinationName: destination.name,
        distanceRemaining: directDist,
        distanceToNext: directDist,
        turnAngleDeg: 0,
        instruction: 'Arrived at ${destination.name}',
        arrived: true,
      );
    }

    // Choose lookahead target ~0.8m+ along the route so guidance stays steady.
    var target = destPos;
    var nextIdx = route.length - 1;
    for (var i = 1; i < route.length; i++) {
      if (_dist2D(position, route[i]) >= 0.75) {
        target = route[i];
        nextIdx = i;
        break;
      }
    }

    final distToNext = _dist2D(position, target);
    var totalDist = distToNext;
    for (var i = nextIdx; i + 1 < route.length; i++) {
      totalDist += _dist2D(route[i], route[i + 1]);
    }

    final dx = target.x - position.x;
    final dy = target.y - position.y;
    final targetYaw = math.atan2(dy, dx);

    double turnDeg = 0;
    if (forward != null && (forward.x * forward.x + forward.y * forward.y) > 0.04) {
      final curYaw = math.atan2(forward.y, forward.x);
      var diff = targetYaw - curYaw;
      while (diff > math.pi) {
        diff -= 2 * math.pi;
      }
      while (diff < -math.pi) {
        diff += 2 * math.pi;
      }
      turnDeg = diff * 180 / math.pi;
    }

    final absDeg = turnDeg.abs();
    final String instruction;
    if (absDeg < 22) {
      instruction = 'Go straight';
    } else if (absDeg < 55) {
      instruction = turnDeg > 0 ? 'Bear left' : 'Bear right';
    } else if (absDeg < 130) {
      instruction = turnDeg > 0 ? 'Turn left' : 'Turn right';
    } else {
      instruction = 'Turn around';
    }

    return NavigationGuidance(
      destinationName: destination.name,
      distanceRemaining: totalDist,
      distanceToNext: distToNext,
      turnAngleDeg: turnDeg,
      instruction: instruction,
      arrived: false,
    );
  }

  int? _nearestNode(Vector3 p) {
    if (_nodes.isEmpty) return null;
    var bestIdx = 0;
    var bestD = double.infinity;
    for (var i = 0; i < _nodes.length; i++) {
      final d = _dist2D(_nodes[i], p);
      if (d < bestD) {
        bestD = d;
        bestIdx = i;
      }
    }
    return bestIdx;
  }

  double _dist2D(Vector3 a, Vector3 b) {
    final dx = a.x - b.x;
    final dy = a.y - b.y;
    return math.sqrt(dx * dx + dy * dy);
  }
}
