import 'package:flutter/material.dart';

import '../models/walking_session.dart';
import '../services/session_controller.dart';
import '../utils/format.dart';
import '../widgets/motion_3d_canvas.dart';
import '../widgets/sensor_chart.dart';
import '../widgets/step_counter_widget.dart';

class ResultPage extends StatelessWidget {
  const ResultPage({super.key, required this.session, required this.result});

  final SessionController session;
  final WalkingSession result;

  Future<void> _home(BuildContext context) async {
    await session.reset(); // clears session data and subscriptions
    if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  Widget _chartRow(String label, List<double> values) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: SizedBox(
        height: 64,
        child: Row(
          children: [
            Expanded(
              child: Text(label,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
            ),
            Expanded(child: SensorChart(values: values)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _home(context);
      },
      child: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 20),
                Text(formatElapsed(result.duration.inSeconds),
                    style: const TextStyle(
                        fontSize: 28, fontWeight: FontWeight.w900, color: Color(0xFF3A4152))),
                const SizedBox(height: 6),
                _chartRow('Gyrometer', result.gyroHistory),
                _chartRow('Accelerometer', result.accHistory),
                _chartRow('Magnetometer', result.magHistory),
                const SizedBox(height: 10),
                Expanded(
                  child: Motion3DCanvas(
                    points: result.trajectory,
                    slamPoints: result.slamPoints,
                    isSlam: result.usedSlam,
                    statusLabel: result.usedSlam
                        ? 'ARCore SLAM • ${result.slamPoints.length} pts'
                        : 'IMU estimate',
                  ),
                ),
                const SizedBox(height: 14),
                StepCounterWidget(steps: result.stepCount),
                TextButton(
                  onPressed: () => _home(context),
                  child: const Text('Home',
                      style: TextStyle(
                          fontSize: 38, fontWeight: FontWeight.w900, color: Color(0xFF1A7A7A))),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
