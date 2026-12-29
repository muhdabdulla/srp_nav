import 'dart:async';

import 'package:flutter/material.dart';

import '../models/slam_map.dart';
import '../services/session_controller.dart';
import '../utils/format.dart';
import '../widgets/motion_3d_canvas.dart';
import '../widgets/pill_button.dart';
import '../widgets/sensor_reading_widget.dart';
import '../widgets/step_counter_widget.dart';
import 'result_page.dart';

class WalkPage extends StatefulWidget {
  const WalkPage({super.key, required this.session});

  final SessionController session;

  @override
  State<WalkPage> createState() => _WalkPageState();
}

class _WalkPageState extends State<WalkPage> {
  final Stopwatch _watch = Stopwatch()..start();
  final ValueNotifier<int> _seconds = ValueNotifier(0);
  Timer? _timer;
  bool _ending = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      _seconds.value = _watch.elapsed.inSeconds;
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _seconds.dispose();
    super.dispose();
  }

  Future<void> _stop() async {
    if (_ending) return;
    _ending = true;
    _timer?.cancel();
    _watch.stop();
    final result = await widget.session.endSession();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ResultPage(session: widget.session, result: result),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final sensors = widget.session.sensors;
    return PopScope(
      canPop: false, // leave only through Stop
      child: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 28),
                SensorReadingWidget(source: sensors.display),
                ValueListenableBuilder<String?>(
                  valueListenable: sensors.error,
                  builder: (_, e, _) => e == null
                      ? const SizedBox.shrink()
                      : Text(e, style: const TextStyle(color: Color(0xFFB42318), fontSize: 12)),
                ),
                const SizedBox(height: 12),
                ValueListenableBuilder<SlamTrackingState>(
                  valueListenable: widget.session.slamState,
                  builder: (_, state, _) => ValueListenableBuilder<String>(
                    valueListenable: widget.session.slamStatus,
                    builder: (_, status, _) => ValueListenableBuilder<int>(
                      valueListenable: widget.session.slamPointCount,
                      builder: (_, count, _) => Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: switch (state) {
                                  SlamTrackingState.tracking => const Color(0xFF16A34A),
                                  SlamTrackingState.initializing ||
                                  SlamTrackingState.paused =>
                                    const Color(0xFFD97706),
                                  _ => const Color(0xFFDC2626),
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                status,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF334155),
                                ),
                              ),
                            ),
                            if (count > 0)
                              Text(
                                '$count pts',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF0284C7),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ValueListenableBuilder<bool>(
                    valueListenable: widget.session.usingSlam,
                    builder: (_, isSlam, _) => ValueListenableBuilder<int>(
                      valueListenable: widget.session.slamPointCount,
                      builder: (_, count, _) => Motion3DCanvas(
                        points: widget.session.liveTrajectory,
                        slamPoints: widget.session.liveSlamPoints,
                        repaint: widget.session.trajectoryVersion,
                        isSlam: isSlam,
                        statusLabel: isSlam
                            ? 'ARCore SLAM • $count pts'
                            : 'IMU estimate',
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                ValueListenableBuilder<int>(
                  valueListenable: widget.session.stepCount,
                  builder: (_, n, _) => StepCounterWidget(steps: n),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    ValueListenableBuilder<int>(
                      valueListenable: _seconds,
                      builder: (_, s, _) => Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('time',
                              style: TextStyle(
                                  fontSize: 22, fontWeight: FontWeight.w900, color: Color(0xFF3A4152), height: 1.1)),
                          Text(formatElapsed(s),
                              style: const TextStyle(
                                  fontSize: 22, fontWeight: FontWeight.w900, color: Color(0xFF3A4152), height: 1.1)),
                        ],
                      ),
                    ),
                    PillButton(
                      label: 'Stop',
                      onPressed: _stop,
                      background: const Color(0xFF6EA8F5),
                      foreground: const Color(0xFF1F3F8F),
                      fontSize: 34,
                      padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 18),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
