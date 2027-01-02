import 'package:flutter/material.dart';

import '../models/walking_session.dart';
import '../services/session_controller.dart';
import '../utils/format.dart';
import '../widgets/motion_3d_canvas.dart';
import '../widgets/sensor_chart.dart';
import '../widgets/step_counter_widget.dart';

class ResultPage extends StatefulWidget {
  const ResultPage({
    super.key,
    required this.session,
    required this.result,
    this.allowSaveMap = true,
  });

  final SessionController session;
  final WalkingSession result;
  final bool allowSaveMap;

  @override
  State<ResultPage> createState() => _ResultPageState();
}

class _ResultPageState extends State<ResultPage> {
  bool _saving = false;
  bool _saved = false;

  Future<void> _home() async {
    await widget.session.reset();
    if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  Future<void> _saveMap() async {
    if (_saving || _saved) return;
    final now = DateTime.now();
    final defaultName =
        'Map ${now.month}/${now.day} ${now.hour}:${now.minute.toString().padLeft(2, '0')}';
    final controller = TextEditingController(text: defaultName);

    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save Offline SLAM Map'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${widget.result.slamPoints.length} pts • '
              '${widget.result.slamPlanes.length} planes • '
              '${widget.result.waypoints.length} waypoints • '
              '${widget.result.keyframeCount} ORB keyframes',
              style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Map name',
                hintText: 'e.g. Lab 2nd Floor',
              ),
              onSubmitted: (v) => Navigator.of(ctx).pop(v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;

    setState(() => _saving = true);
    final summary = await widget.session.saveSessionMap(
      name: name,
      session: widget.result,
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      _saved = summary != null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          summary != null
              ? 'Saved "${summary.name}" (${summary.keyframeCount} keyframes) offline'
              : 'Failed to save map',
        ),
      ),
    );
  }

  Widget _chartRow(String label, List<double> values) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: SizedBox(
        height: 56,
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
              ),
            ),
            Expanded(child: SensorChart(values: values)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final result = widget.result;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _home();
      },
      child: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 14),
                Row(
                  children: [
                    Text(
                      formatElapsed(result.duration.inSeconds),
                      style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFF3A4152),
                      ),
                    ),
                    const Spacer(),
                    if (widget.allowSaveMap && result.usedSlam)
                      FilledButton.icon(
                        onPressed: (_saving || _saved) ? null : _saveMap,
                        icon: Icon(
                          _saved ? Icons.check : Icons.save_outlined,
                          size: 18,
                        ),
                        label: Text(
                          _saved ? 'Saved' : (_saving ? 'Saving…' : 'Save Map'),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                _chartRow('Gyrometer', result.gyroHistory),
                _chartRow('Accelerometer', result.accHistory),
                _chartRow('Magnetometer', result.magHistory),
                const SizedBox(height: 8),
                Expanded(
                  child: Motion3DCanvas(
                    points: result.trajectory,
                    slamPoints: result.slamPoints,
                    slamPlanes: result.slamPlanes,
                    waypoints: result.waypoints,
                    isSlam: result.usedSlam,
                    statusLabel: result.usedSlam
                        ? '3D Map • ${result.slamPoints.length} pts • ${result.keyframeCount} kf'
                        : 'IMU estimate',
                  ),
                ),
                const SizedBox(height: 10),
                StepCounterWidget(steps: result.stepCount),
                TextButton(
                  onPressed: _home,
                  child: const Text(
                    'Home',
                    style: TextStyle(
                      fontSize: 34,
                      fontWeight: FontWeight.w900,
                      color: Color(0xFF1A7A7A),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
