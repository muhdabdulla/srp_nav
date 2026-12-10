import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:vector_math/vector_math.dart';

import '../models/sensor_data.dart';

/// Owns the raw sensor subscriptions.
///
/// Each sensor stream writes into a "latest value" slot. A fixed-rate timer
/// then emits time-aligned [SensorSnapshot]s (timestamp-based sampling +
/// synchronisation), so downstream algorithms get one consistent sample stream.
class SensorService {
  SensorService({this.sampleRateHz = 50});

  final int sampleRateHz;

  final StreamController<SensorSnapshot> _controller = StreamController.broadcast();

  /// Full-rate synchronised snapshots for algorithms.
  Stream<SensorSnapshot> get snapshots => _controller.stream;

  /// Throttled (~10 Hz) snapshot for the UI, so widgets do not rebuild at 50 Hz.
  final ValueNotifier<SensorSnapshot?> display = ValueNotifier(null);

  /// Non-null when a sensor failed or is unavailable.
  final ValueNotifier<String?> error = ValueNotifier(null);

  StreamSubscription<AccelerometerEvent>? _accSub;
  StreamSubscription<GyroscopeEvent>? _gyroSub;
  StreamSubscription<MagnetometerEvent>? _magSub;
  Timer? _timer;
  final Stopwatch _clock = Stopwatch();

  final Vector3 _acc = Vector3.zero();
  final Vector3 _gyro = Vector3.zero();
  final Vector3 _mag = Vector3.zero();
  bool _hasAcc = false;
  bool _hasGyro = false;
  bool _hasMag = false;
  int _lastMicros = 0;
  int _tick = 0;

  bool get isRunning => _timer != null;

  void start() {
    if (isRunning) return;
    error.value = null;
    _hasAcc = _hasGyro = _hasMag = false;
    _clock
      ..reset()
      ..start();
    _lastMicros = 0;
    _tick = 0;
    final period = Duration(microseconds: 1000000 ~/ sampleRateHz);

    _accSub = accelerometerEventStream(samplingPeriod: period).listen((e) {
      _acc.setValues(e.x, e.y, e.z);
      _hasAcc = true;
    }, onError: (Object e) => error.value = 'Accelerometer unavailable: $e');

    _gyroSub = gyroscopeEventStream(samplingPeriod: period).listen((e) {
      _gyro.setValues(e.x, e.y, e.z);
      _hasGyro = true;
    }, onError: (Object e) => error.value = 'Gyroscope unavailable: $e');

    _magSub = magnetometerEventStream(samplingPeriod: period).listen((e) {
      _mag.setValues(e.x, e.y, e.z);
      _hasMag = true;
    }, onError: (Object e) => error.value = 'Magnetometer unavailable: $e');

    _timer = Timer.periodic(period, _onTick);
  }

  void _onTick(Timer _) {
    if (!_hasAcc) return; // wait for the first accelerometer sample
    final now = _clock.elapsedMicroseconds;
    final dt = (_lastMicros == 0 ? 1.0 / sampleRateHz : (now - _lastMicros) / 1e6);
    _lastMicros = now;
    final snap = SensorSnapshot(
      timestampMicros: now,
      dt: dt,
      accelerometer: _acc.clone(),
      gyroscope: _hasGyro ? _gyro.clone() : Vector3.zero(),
      magnetometer: _hasMag ? _mag.clone() : Vector3.zero(),
      hasMagnetometer: _hasMag,
    );
    if (_controller.hasListener) _controller.add(snap);
    if (_tick++ % (sampleRateHz ~/ 10) == 0) display.value = snap;
  }

  /// Cancels every subscription. Safe to call repeatedly.
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    _clock.stop();
    final subs = [_accSub, _gyroSub, _magSub];
    _accSub = _gyroSub = _magSub = null;
    for (final s in subs) {
      await s?.cancel();
    }
  }

  Future<void> dispose() async {
    await stop();
    await _controller.close();
    display.dispose();
    error.dispose();
  }
}
