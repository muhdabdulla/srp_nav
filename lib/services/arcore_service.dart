import 'dart:async';

import 'package:flutter/services.dart';

import '../models/slam_map.dart';

class ArCoreStartResult {
  const ArCoreStartResult({required this.ok, required this.message, this.code});

  final bool ok;
  final String message;
  final String? code;
}

class ArCoreService {
  static const MethodChannel _methodChannel = MethodChannel('srp_nav/arcore');
  static const EventChannel _eventChannel = EventChannel('srp_nav/arcore_events');

  Stream<ArCoreUpdate>? _updates;

  /// Stream of pose, tracking-state, and sparse SLAM map updates from ARCore.
  Stream<ArCoreUpdate> get updates => _updates ??= _eventChannel
      .receiveBroadcastStream()
      .where((event) => event is Map)
      .map((event) => ArCoreUpdate.fromMap(event as Map<Object?, Object?>));

  Future<bool> isSupported() async {
    try {
      return await _methodChannel.invokeMethod<bool>('isSupported') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<ArCoreStartResult> startAR() async {
    try {
      final result = await _methodChannel.invokeMethod<String>('startAR');
      return ArCoreStartResult(ok: true, message: result ?? 'ARCore SLAM started');
    } on PlatformException catch (e) {
      return ArCoreStartResult(
        ok: false,
        code: e.code,
        message: e.message ?? 'ARCore unavailable',
      );
    } on MissingPluginException {
      return const ArCoreStartResult(
        ok: false,
        code: 'UNSUPPORTED_PLATFORM',
        message: 'ARCore is only available on Android',
      );
    }
  }

  Future<void> stopAR() async {
    try {
      await _methodChannel.invokeMethod<String>('stopAR');
    } on PlatformException {
      // Ignore stop errors during teardown.
    } on MissingPluginException {
      // Ignore on non-Android platforms.
    }
  }
}
