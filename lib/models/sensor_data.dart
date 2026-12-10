import 'package:vector_math/vector_math.dart';

/// One time-aligned sample of all three sensors.
class SensorSnapshot {
  SensorSnapshot({
    required this.timestampMicros,
    required this.dt,
    required this.accelerometer,
    required this.gyroscope,
    required this.magnetometer,
    required this.hasMagnetometer,
  });

  /// Microseconds since the sensor service started (monotonic clock).
  final int timestampMicros;

  /// Seconds since the previous snapshot.
  final double dt;

  /// m/s², includes gravity.
  final Vector3 accelerometer;

  /// rad/s.
  final Vector3 gyroscope;

  /// µT.
  final Vector3 magnetometer;

  final bool hasMagnetometer;

  double get timeSeconds => timestampMicros / 1e6;
}
