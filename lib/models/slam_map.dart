/// One sparse 3D feature point from ARCore visual SLAM (metres, app world frame:
/// +x right, +y forward, +z up).
class SlamPoint {
  const SlamPoint(this.x, this.y, this.z, this.confidence);

  final double x;
  final double y;
  final double z;
  final double confidence;
}

/// Tracking mode reported by the ARCore SLAM pipeline.
enum SlamTrackingState {
  off,
  initializing,
  tracking,
  paused,
  unavailable,
  error,
}

/// One event streamed from the native ARCore SLAM tracker.
class ArCoreUpdate {
  const ArCoreUpdate({
    required this.state,
    this.message,
    this.timeSeconds,
    this.x,
    this.y,
    this.z,
    this.newPoints = const [],
    this.totalPoints,
  });

  final SlamTrackingState state;
  final String? message;
  final double? timeSeconds;
  final double? x;
  final double? y;
  final double? z;
  final List<SlamPoint> newPoints;
  final int? totalPoints;

  bool get hasPose => x != null && y != null && z != null && timeSeconds != null;

  factory ArCoreUpdate.fromMap(Map<Object?, Object?> map) {
    final stateStr = (map['trackingState'] as String?) ?? '';
    final state = switch (stateStr) {
      'INITIALIZING' => SlamTrackingState.initializing,
      'TRACKING' => SlamTrackingState.tracking,
      'PAUSED' => SlamTrackingState.paused,
      'STOPPED' => SlamTrackingState.off,
      'ERROR' => SlamTrackingState.error,
      _ => SlamTrackingState.initializing,
    };

    final pts = <SlamPoint>[];
    final rawPts = map['points'];
    if (rawPts is List) {
      for (var i = 0; i + 3 < rawPts.length; i += 4) {
        final px = (rawPts[i] as num).toDouble();
        final py = (rawPts[i + 1] as num).toDouble();
        final pz = (rawPts[i + 2] as num).toDouble();
        final pc = (rawPts[i + 3] as num).toDouble();
        pts.add(SlamPoint(px, py, pz, pc));
      }
    }

    return ArCoreUpdate(
      state: state,
      message: map['message'] as String?,
      timeSeconds: (map['t'] as num?)?.toDouble(),
      x: (map['x'] as num?)?.toDouble(),
      y: (map['y'] as num?)?.toDouble(),
      z: (map['z'] as num?)?.toDouble(),
      newPoints: pts,
      totalPoints: (map['totalPoints'] as num?)?.toInt(),
    );
  }
}
