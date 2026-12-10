/// One estimated position (metres, world frame: x east-ish, y north-ish, z up).
/// This is an ESTIMATE from inertial sensors, not a measured position.
class MotionPoint {
  const MotionPoint(this.x, this.y, this.z, this.timeSeconds);
  final double x;
  final double y;
  final double z;
  final double timeSeconds;
}
