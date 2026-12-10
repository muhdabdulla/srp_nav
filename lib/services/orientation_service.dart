import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

import '../models/sensor_data.dart';

/// Madgwick MARG/IMU orientation filter (quaternion based).
///
/// Quaternion convention: (q0,q1,q2,q3) = (w,x,y,z) describes the earth frame
/// relative to the sensor frame. Earth frame: x ~ magnetic north/east axis
/// (arbitrary horizontal if the magnetometer is unreliable), z up.
/// Android device frame: x right, y up (screen), z out of the screen, so a
/// phone lying face-up reads +g on z, matching the filter's expectation.
class OrientationService {
  OrientationService({this.betaSteady = 0.1, this.betaStartup = 1.0});

  final double betaSteady;
  final double betaStartup; // fast convergence during the first second(s)

  double _q0 = 1, _q1 = 0, _q2 = 0, _q3 = 0;
  double _elapsed = 0;

  Quaternion get quaternion => Quaternion(_q1, _q2, _q3, _q0);

  /// Rotate a vector from device frame into the world (earth) frame.
  Vector3 deviceToWorld(Vector3 v) => Quaternion(-_q1, -_q2, -_q3, _q0).rotated(v);

  void reset() {
    _q0 = 1;
    _q1 = _q2 = _q3 = 0;
    _elapsed = 0;
  }

  void update(SensorSnapshot s) {
    final dt = s.dt;
    if (dt <= 0) return;
    _elapsed += dt;
    final beta = _elapsed < 1.5 ? betaStartup : betaSteady;
    final useMag = s.hasMagnetometer && s.magnetometer.length > 1e-3;
    _step(s.gyroscope.x, s.gyroscope.y, s.gyroscope.z, s.accelerometer.x, s.accelerometer.y,
        s.accelerometer.z, s.magnetometer.x, s.magnetometer.y, s.magnetometer.z, dt, beta, useMag);
  }

  void _step(double gx, double gy, double gz, double ax, double ay, double az, double mx,
      double my, double mz, double dt, double beta, bool useMag) {
    final q0 = _q0, q1 = _q1, q2 = _q2, q3 = _q3;

    // Rate of change from gyroscope integration.
    double d0 = 0.5 * (-q1 * gx - q2 * gy - q3 * gz);
    double d1 = 0.5 * (q0 * gx + q2 * gz - q3 * gy);
    double d2 = 0.5 * (q0 * gy - q1 * gz + q3 * gx);
    double d3 = 0.5 * (q0 * gz + q1 * gy - q2 * gx);

    final an = math.sqrt(ax * ax + ay * ay + az * az);
    if (an > 0) {
      ax /= an;
      ay /= an;
      az /= an;
      double s0, s1, s2, s3;

      if (useMag) {
        final mn = math.sqrt(mx * mx + my * my + mz * mz);
        mx /= mn;
        my /= mn;
        mz /= mn;

        final twoQ0mx = 2 * q0 * mx, twoQ0my = 2 * q0 * my, twoQ0mz = 2 * q0 * mz;
        final twoQ1mx = 2 * q1 * mx;
        final twoQ0 = 2 * q0, twoQ1 = 2 * q1, twoQ2 = 2 * q2, twoQ3 = 2 * q3;
        final twoQ0q2 = 2 * q0 * q2, twoQ2q3 = 2 * q2 * q3;
        final q0q0 = q0 * q0, q0q1 = q0 * q1, q0q2 = q0 * q2, q0q3 = q0 * q3;
        final q1q1 = q1 * q1, q1q2 = q1 * q2, q1q3 = q1 * q3;
        final q2q2 = q2 * q2, q2q3 = q2 * q3, q3q3 = q3 * q3;

        // Reference direction of earth's magnetic field.
        final hx = mx * q0q0 - twoQ0my * q3 + twoQ0mz * q2 + mx * q1q1 + twoQ1 * my * q2 +
            twoQ1 * mz * q3 - mx * q2q2 - mx * q3q3;
        final hy = twoQ0mx * q3 + my * q0q0 - twoQ0mz * q1 + twoQ1mx * q2 - my * q1q1 +
            my * q2q2 + twoQ2 * mz * q3 - my * q3q3;
        final twoBx = math.sqrt(hx * hx + hy * hy);
        final twoBz = -twoQ0mx * q2 + twoQ0my * q1 + mz * q0q0 + twoQ1mx * q3 - mz * q1q1 +
            twoQ2 * my * q3 - mz * q2q2 + mz * q3q3;
        final fourBx = 2 * twoBx, fourBz = 2 * twoBz;

        final fax = 2 * q1q3 - twoQ0q2 - ax;
        final fay = 2 * q0q1 + twoQ2q3 - ay;
        final faz = 1 - 2 * q1q1 - 2 * q2q2 - az;
        final fmx = twoBx * (0.5 - q2q2 - q3q3) + twoBz * (q1q3 - q0q2) - mx;
        final fmy = twoBx * (q1q2 - q0q3) + twoBz * (q0q1 + q2q3) - my;
        final fmz = twoBx * (q0q2 + q1q3) + twoBz * (0.5 - q1q1 - q2q2) - mz;

        s0 = -twoQ2 * fax + twoQ1 * fay - twoBz * q2 * fmx + (-twoBx * q3 + twoBz * q1) * fmy +
            twoBx * q2 * fmz;
        s1 = twoQ3 * fax + twoQ0 * fay - 4 * q1 * faz + twoBz * q3 * fmx +
            (twoBx * q2 + twoBz * q0) * fmy + (twoBx * q3 - fourBz * q1) * fmz;
        s2 = -twoQ0 * fax + twoQ3 * fay - 4 * q2 * faz + (-fourBx * q2 - twoBz * q0) * fmx +
            (twoBx * q1 + twoBz * q3) * fmy + (twoBx * q0 - fourBz * q2) * fmz;
        s3 = twoQ1 * fax + twoQ2 * fay + (-fourBx * q3 + twoBz * q1) * fmx +
            (-twoBx * q0 + twoBz * q2) * fmy + twoBx * q1 * fmz;
      } else {
        // IMU-only fallback (no magnetometer): gravity correction only.
        final twoQ0 = 2 * q0, twoQ1 = 2 * q1, twoQ2 = 2 * q2, twoQ3 = 2 * q3;
        final fourQ0 = 4 * q0, fourQ1 = 4 * q1, fourQ2 = 4 * q2;
        final eightQ1 = 8 * q1, eightQ2 = 8 * q2;
        final q0q0 = q0 * q0, q1q1 = q1 * q1, q2q2 = q2 * q2, q3q3 = q3 * q3;
        s0 = fourQ0 * q2q2 + twoQ2 * ax + fourQ0 * q1q1 - twoQ1 * ay;
        s1 = fourQ1 * q3q3 - twoQ3 * ax + 4 * q0q0 * q1 - twoQ0 * ay - fourQ1 +
            eightQ1 * q1q1 + eightQ1 * q2q2 + fourQ1 * az;
        s2 = 4 * q0q0 * q2 + twoQ0 * ax + fourQ2 * q3q3 - twoQ3 * ay - fourQ2 +
            eightQ2 * q1q1 + eightQ2 * q2q2 + fourQ2 * az;
        s3 = 4 * q1q1 * q3 - twoQ1 * ax + 4 * q2q2 * q3 - twoQ2 * ay;
      }

      final sn = math.sqrt(s0 * s0 + s1 * s1 + s2 * s2 + s3 * s3);
      if (sn > 0) {
        d0 -= beta * s0 / sn;
        d1 -= beta * s1 / sn;
        d2 -= beta * s2 / sn;
        d3 -= beta * s3 / sn;
      }
    }

    double n0 = q0 + d0 * dt, n1 = q1 + d1 * dt, n2 = q2 + d2 * dt, n3 = q3 + d3 * dt;
    final qn = math.sqrt(n0 * n0 + n1 * n1 + n2 * n2 + n3 * n3);
    if (qn == 0) return;
    _q0 = n0 / qn;
    _q1 = n1 / qn;
    _q2 = n2 / qn;
    _q3 = n3 / qn;
  }
}
