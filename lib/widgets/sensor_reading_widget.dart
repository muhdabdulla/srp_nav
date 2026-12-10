import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:vector_math/vector_math.dart';

import '../models/sensor_data.dart';

class _Def {
  const _Def(this.label, this.get);
  final String label;
  final Vector3 Function(SensorSnapshot) get;
}

final _defs = <_Def>[
  _Def('Gyrometer', (s) => s.gyroscope),
  _Def('Accelerometer', (s) => s.accelerometer),
  _Def('Magnetometer', (s) => s.magnetometer),
];

/// Compact live readout: bold label with blue X / Y / Z values underneath.
/// Values are raw sensor readings (rad/s, m/s², µT).
class SensorReadingWidget extends StatelessWidget {
  const SensorReadingWidget({super.key, required this.source});

  final ValueNotifier<SensorSnapshot?> source;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SensorSnapshot?>(
      valueListenable: source,
      builder: (context, s, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final d in _defs) ...[
              Text(d.label,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, height: 1.2)),
              Padding(
                padding: const EdgeInsets.only(left: 22, bottom: 2),
                child: Text(
                  s == null
                      ? '--'
                      : () {
                          final v = d.get(s);
                          String f(double x) => x.toStringAsFixed(2);
                          return 'x ${f(v.x)}   y ${f(v.y)}   z ${f(v.z)}';
                        }(),
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontFeatures: [FontFeature.tabularFigures()],
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0A3CFF),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}
