import 'motion_point.dart';

/// Immutable result of a finished walking session.
class WalkingSession {
  WalkingSession({
    required this.stepCount,
    required List<MotionPoint> trajectory,
    required this.startedAt,
    required this.endedAt,
    List<double> gyroHistory = const [],
    List<double> accHistory = const [],
    List<double> magHistory = const [],
  })  : trajectory = List.unmodifiable(trajectory),
        gyroHistory = List.unmodifiable(gyroHistory),
        accHistory = List.unmodifiable(accHistory),
        magHistory = List.unmodifiable(magHistory);

  final int stepCount;
  final List<MotionPoint> trajectory;
  final DateTime startedAt;
  final DateTime endedAt;

  /// Sensor magnitude over time, sampled at 5 Hz.
  final List<double> gyroHistory;
  final List<double> accHistory;
  final List<double> magHistory;

  Duration get duration => endedAt.difference(startedAt);
}
