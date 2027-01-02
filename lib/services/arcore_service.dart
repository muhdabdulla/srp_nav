import 'dart:async';

import 'package:flutter/services.dart';

import '../models/slam_map.dart';

class ArCoreStartResult {
  const ArCoreStartResult({
    required this.ok,
    required this.message,
    this.code,
    this.textureId,
    this.previewWidth = 480,
    this.previewHeight = 640,
  });

  final bool ok;
  final String message;
  final String? code;
  final int? textureId;
  final double previewWidth;
  final double previewHeight;
}

class ArCoreService {
  static const MethodChannel _methodChannel = MethodChannel('srp_nav/arcore');
  static const EventChannel _eventChannel = EventChannel('srp_nav/arcore_events');

  Stream<ArCoreUpdate>? _updates;

  /// Stream of pose, tracking-state, 3D plane, relocalization, and point-cloud updates.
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

  Future<ArCoreStartResult> startAR({String mode = 'map', String? mapId}) async {
    try {
      final result = await _methodChannel.invokeMethod<Object?>('startAR', {
        'mode': mode,
        'mapId': ?mapId,
      });
      if (result is Map) {
        return ArCoreStartResult(
          ok: true,
          message: (result['message'] as String?) ?? 'ARCore SLAM started',
          textureId: (result['textureId'] as num?)?.toInt(),
          previewWidth: (result['width'] as num?)?.toDouble() ?? 480,
          previewHeight: (result['height'] as num?)?.toDouble() ?? 640,
        );
      }
      return ArCoreStartResult(
        ok: true,
        message: result is String ? result : 'ARCore SLAM started',
      );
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

  Future<void> triggerRelocalize() async {
    try {
      await _methodChannel.invokeMethod<bool>('relocalize');
    } on PlatformException {
      // Ignore if not running.
    } on MissingPluginException {
      // Ignore on non-Android platforms.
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

  Future<SavedMapSummary?> saveMap({
    required String name,
    required String mapJson,
  }) async {
    try {
      final res = await _methodChannel.invokeMethod<Object?>('saveMap', {
        'name': name,
        'mapJson': mapJson,
      });
      if (res is Map) return SavedMapSummary.fromMap(res);
      return null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<List<SavedMapSummary>> listMaps() async {
    try {
      final res = await _methodChannel.invokeMethod<List<Object?>>('listMaps');
      if (res == null) return const [];
      return res
          .whereType<Map<Object?, Object?>>()
          .map(SavedMapSummary.fromMap)
          .toList();
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  Future<SavedSlamMap?> loadMap(String mapId) async {
    try {
      final raw = await _methodChannel.invokeMethod<String>('loadMap', {
        'mapId': mapId,
      });
      if (raw == null || raw.isEmpty) return null;
      return SavedSlamMap.fromJsonString(raw);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<bool> deleteMap(String mapId) async {
    try {
      return await _methodChannel.invokeMethod<bool>('deleteMap', {
            'mapId': mapId,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
