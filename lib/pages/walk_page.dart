import 'dart:async';

import 'package:flutter/material.dart';

import '../models/slam_map.dart';
import '../services/session_controller.dart';
import '../utils/format.dart';
import '../widgets/camera_preview_widget.dart';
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
  bool _cameraExpanded = false;

  bool get _isNavigating => widget.session.mode == SessionMode.navigation;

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

  Future<void> _markWaypoint() async {
    final controller = TextEditingController(
      text: 'Point ${widget.session.waypointCount.value + 1}',
    );
    final label = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Mark Waypoint'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'e.g. Entrance, Lab 204, Stairs',
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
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
    if (label == null || !mounted) return;
    final wp = widget.session.addWaypoint(label);
    if (wp != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 1),
          content: Text('Marked "${wp.name}"'),
        ),
      );
    }
  }

  Future<void> _stop() async {
    if (_ending) return;
    _ending = true;
    _timer?.cancel();
    _watch.stop();
    final isNav = _isNavigating;
    final result = await widget.session.endSession();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ResultPage(
        session: widget.session,
        result: result,
        allowSaveMap: !isNav,
      ),
    ));
  }

  IconData _turnIcon(NavigationGuidance g) {
    if (g.arrived) return Icons.flag_circle;
    final a = g.turnAngleDeg;
    if (a.abs() < 22) return Icons.arrow_upward;
    if (a >= 130 || a <= -130) return Icons.u_turn_left;
    if (a > 0) return a < 55 ? Icons.turn_slight_left : Icons.turn_left;
    return a > -55 ? Icons.turn_slight_right : Icons.turn_right;
  }

  @override
  Widget build(BuildContext context) {
    final sensors = widget.session.sensors;
    final session = widget.session;

    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 10),
                if (!_isNavigating) ...[
                  SensorReadingWidget(source: sensors.display),
                  ValueListenableBuilder<String?>(
                    valueListenable: sensors.error,
                    builder: (_, e, _) => e == null
                        ? const SizedBox.shrink()
                        : Text(
                            e,
                            style: const TextStyle(color: Color(0xFFB42318), fontSize: 12),
                          ),
                  ),
                ] else ...[
                  // Turn-by-turn navigation guidance card.
                  ValueListenableBuilder<NavigationGuidance?>(
                    valueListenable: session.guidance,
                    builder: (_, g, _) => ValueListenableBuilder<bool>(
                      valueListenable: session.isLocalized,
                      builder: (_, loc, _) => Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: loc
                              ? (g?.arrived == true
                                  ? const Color(0xFF15803D)
                                  : const Color(0xFF0F172A))
                              : const Color(0xFF92400E),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              loc
                                  ? (g != null ? _turnIcon(g) : Icons.explore)
                                  : Icons.radar,
                              color: Colors.white,
                              size: 30,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    loc
                                        ? (g?.instruction ?? 'Select a destination below')
                                        : 'Scanning for saved ORB landmarks…',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  if (loc && g != null)
                                    Text(
                                      '${g.distanceRemaining.toStringAsFixed(1)} m to ${g.destinationName}',
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            if (loc)
                              IconButton(
                                tooltip: 'Re-locate',
                                onPressed: session.triggerRelocalize,
                                icon: const Icon(Icons.my_location, color: Colors.white),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                // Live SLAM status + counters bar.
                ValueListenableBuilder<SlamTrackingState>(
                  valueListenable: session.slamState,
                  builder: (_, state, _) => ValueListenableBuilder<String>(
                    valueListenable: session.slamStatus,
                    builder: (_, status, _) => ValueListenableBuilder<int>(
                      valueListenable: session.keyframeCount,
                      builder: (_, kf, _) => ValueListenableBuilder<int>(
                        valueListenable: session.slamPointCount,
                        builder: (_, pts, _) => Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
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
                              Text(
                                _isNavigating ? '$kf kf' : '$pts pts • $kf kf',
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
                ),
                // Destination selector chips in Navigate mode.
                if (_isNavigating && session.liveWaypoints.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 36,
                    child: ValueListenableBuilder<String?>(
                      valueListenable: session.selectedDestinationId,
                      builder: (_, selectedId, _) => ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: session.liveWaypoints.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (_, i) {
                          final wp = session.liveWaypoints[i];
                          final selected = wp.id == selectedId;
                          return ChoiceChip(
                            label: Text(wp.name, style: const TextStyle(fontSize: 12)),
                            selected: selected,
                            onSelected: (_) => session.selectDestination(wp),
                          );
                        },
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                // Full interactive 3D environment map + live camera preview
                // (tap the camera thumbnail to toggle compact PiP / split view).
                Expanded(
                  child: _cameraExpanded
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              flex: 4,
                              child: _buildCameraPreview(session, compact: false),
                            ),
                            const SizedBox(height: 8),
                            Expanded(
                              flex: 6,
                              child: _buildSlamMap(session),
                            ),
                          ],
                        )
                      : Stack(
                          children: [
                            Positioned.fill(child: _buildSlamMap(session)),
                            Positioned(
                              right: 10,
                              bottom: 26,
                              width: 96,
                              height: 128,
                              child: _buildCameraPreview(session, compact: true),
                            ),
                          ],
                        ),
                ),
                const SizedBox(height: 10),
                ValueListenableBuilder<int>(
                  valueListenable: session.stepCount,
                  builder: (_, n, _) => StepCounterWidget(steps: n),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    ValueListenableBuilder<int>(
                      valueListenable: _seconds,
                      builder: (_, s, _) => Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'time',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF3A4152),
                              height: 1.1,
                            ),
                          ),
                          Text(
                            formatElapsed(s),
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF3A4152),
                              height: 1.1,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!_isNavigating)
                      FilledButton.tonalIcon(
                        onPressed: _markWaypoint,
                        icon: const Icon(Icons.add_location_alt_outlined),
                        label: ValueListenableBuilder<int>(
                          valueListenable: session.waypointCount,
                          builder: (_, n, _) => Text('Mark ($n)'),
                        ),
                      ),
                    PillButton(
                      label: 'Stop',
                      onPressed: _stop,
                      background: const Color(0xFF6EA8F5),
                      foreground: const Color(0xFF1F3F8F),
                      fontSize: 26,
                      padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 12),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCameraPreview(SessionController session, {required bool compact}) {
    return ValueListenableBuilder<int?>(
      valueListenable: session.cameraTextureId,
      builder: (_, texId, _) => ValueListenableBuilder<SlamTrackingState>(
        valueListenable: session.slamState,
        builder: (_, state, _) => ValueListenableBuilder<String>(
          valueListenable: session.slamStatus,
          builder: (_, status, _) => CameraPreviewWidget(
            textureId: texId,
            previewWidth: session.cameraAspectWidth.value,
            previewHeight: session.cameraAspectHeight.value,
            isTracking: state == SlamTrackingState.tracking,
            compact: compact,
            statusMessage: status,
            onTap: () => setState(() => _cameraExpanded = !_cameraExpanded),
          ),
        ),
      ),
    );
  }

  Widget _buildSlamMap(SessionController session) {
    return ValueListenableBuilder<bool>(
      valueListenable: session.usingSlam,
      builder: (_, isSlam, _) => ValueListenableBuilder<String?>(
        valueListenable: session.selectedDestinationId,
        builder: (_, destId, _) => ValueListenableBuilder<int>(
          valueListenable: session.slamPointCount,
          builder: (_, pts, _) => ValueListenableBuilder<int>(
            valueListenable: session.slamPlaneCount,
            builder: (_, planes, _) => Motion3DCanvas(
              points: session.liveTrajectory,
              slamPoints: session.liveSlamPoints,
              selectedDestinationId: destId,
              planesProvider: () => session.liveSlamPlanes,
              waypointsProvider: () => session.liveWaypoints,
              navRouteProvider: () => session.liveNavRoute,
              livePoseProvider: () => session.liveNavPose,
              cameraForwardProvider: () => session.cameraForward,
              repaint: session.trajectoryVersion,
              isSlam: isSlam,
              statusLabel: _isNavigating
                  ? 'Nav • ${session.loadedMap?.name ?? "Map"}'
                  : (isSlam
                      ? '3D Map • $pts pts • $planes planes'
                      : 'IMU estimate'),
            ),
          ),
        ),
      ),
    );
  }
}
