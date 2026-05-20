// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — Engine State Notifier                                          ║
// ║  ChangeNotifier bridging V10Engine → V13 UI                          ║
// ║  Selective notification to prevent full-widget rebuilds              ║
// ║  Drives audio + haptics from stream callback (no UI involvement)    ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../../engine/engine.dart';
import '../../engine/core/tracking_source.dart';
import '../../engine/sensors/compass_engine.dart';
import '../../rendering/spatial_audio_engine.dart';
import '../../rendering/haptic_engine.dart';

/// Connects the V10 engine to the V13 UI and sensory systems.
///
/// Responsibilities:
///   1. Subscribe to [V10Engine.output] stream
///   2. Cache latest output for synchronous access
///   3. Drive [SpatialAudioEngine] and [HapticEngine] from stream callback
///   4. Only [notifyListeners] when values actually change beyond thresholds
///   5. Expose derived properties for targeted widget rebuilds
class EngineNotifier extends ChangeNotifier {
  TrackingSource source;
  final CompassEngine compass;
  final SpatialAudioEngine audio;
  final HapticEngine haptics;

  // ── Subscriptions ──
  final List<StreamSubscription> _subs = [];

  // ── Cached state ──
  V10EngineOutput? _output;
  double _compassHeading = 0;
  bool _initialized = false;
  bool _preloaded = false;

  // ── Thresholds for selective notification ──
  double _lastNotifiedDistance = 999;
  double _lastNotifiedAngle = 0;
  double _lastNotifiedConfidence = 0;
  static const double _distThreshold  = 0.1;  // 10cm
  static const double _angleThreshold = 0.01; // ~0.6°
  static const double _confThreshold  = 0.02; // 2%

  // ── Public accessors ──
  V10EngineOutput? get output => _output;
  double get compassHeading => _compassHeading;
  bool get initialized => _initialized;
  bool get preloaded => _preloaded;

  double get distance    => _output?.distanceM ?? 999;
  double? get bearingRad => _output?.bearingRad;
  double get confidence  => _output?.confidence ?? 0;
  bool get hasTarget     => _output != null && _output!.distanceM < 500;
  bool get isConnected   => _output != null;

  EngineNotifier({
    TrackingSource? source,
    CompassEngine? compass,
    SpatialAudioEngine? audio,
    HapticEngine? haptics,
  })  : source = source ?? RealTrackingSource(V10Engine()),
        compass = compass ?? CompassEngine(),
        audio = audio ?? SpatialAudioEngine(),
        haptics = haptics ?? HapticEngine();

  /// Change the tracking source at runtime (e.g., to inject mock mode)
  void setSource(TrackingSource newSource) {
    if (_initialized) {
      _subs.firstWhere((s) => true).cancel(); // The engine stream is the first one
      _subs[0] = newSource.output.listen(_onEngineOutput);
    }
    source = newSource;
  }

  /// Full initialization: engine + sensors + audio.
  /// Call during splash screen for deterministic startup.
  Future<void> initialize() async {
    if (_initialized) return;

    // Initialize engine (starts FGO isolate, platform channels)
    await source.initialize();

    // Preload audio (SoLoud init + waveform generation)
    await audio.init();

    // Wire up sensor streams
    _subs.add(source.output.listen(_onEngineOutput));

    _subs.add(compass.headingStream.listen((c) {
      _compassHeading = c.headingRad;
    }));

    _subs.add(accelerometerEventStream().listen((e) {
      compass.onAccelerometer(e.x, e.y, e.z);
      source.onAccelerometer(e.x, e.y, e.z);
    }));

    _subs.add(gyroscopeEventStream().listen((e) {
      compass.onGyroscope(e.x, e.y, e.z, 0.02);
      source.onGyroscope(e.x, e.y, e.z, 0.02);
    }));

    _subs.add(magnetometerEventStream().listen((e) {
      compass.onMagnetometer(e.x, e.y, e.z);
      source.onMagnetometer(e.x, e.y, e.z);
    }));

    _initialized = true;
    _preloaded = true;
    notifyListeners();
  }

  /// Feed BLE RSSI from external scanner.
  void onBleRssi(double rssi) => source.onBleRssi(rssi);

  /// Feed GPS from external location provider.
  void onGps({
    required double lat, required double lon, required double alt,
    required double accuracy, required double speed,
  }) {
    source.onGpsPosition(
      latitude: lat, longitude: lon, altitude: alt,
      accuracy: accuracy, speed: speed,
    );
  }

  /// Start spatial audio beacon.
  void startAudio() => audio.startBeacon();

  /// Stop spatial audio beacon.
  void stopAudio() => audio.stopBeacon();

  // ── Engine output callback ──
  void _onEngineOutput(V10EngineOutput out) {
    _output = out;

    // ── Drive audio + haptics from stream (no UI overhead) ──
    if (out.bearingRad != null) {
      audio.updateFromBearing(out.bearingRad!, out.distanceM);
      haptics.update(out.bearingRad!, out.distanceM);
    }

    // ── Selective notification ──
    final distDelta = (out.distanceM - _lastNotifiedDistance).abs();
    final angleDelta = out.bearingRad != null
        ? _shortAngleDist(out.bearingRad!, _lastNotifiedAngle)
        : 0.0;
    final confDelta = (out.confidence - _lastNotifiedConfidence).abs();

    if (distDelta > _distThreshold ||
        angleDelta > _angleThreshold ||
        confDelta > _confThreshold) {
      _lastNotifiedDistance = out.distanceM;
      if (out.bearingRad != null) _lastNotifiedAngle = out.bearingRad!;
      _lastNotifiedConfidence = out.confidence;
      notifyListeners();
    }
  }

  static double _shortAngleDist(double a, double b) {
    var d = a - b;
    while (d > math.pi) d -= 2 * math.pi;
    while (d < -math.pi) d += 2 * math.pi;
    return d.abs();
  }

  @override
  void dispose() {
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();
    audio.dispose();
    compass.dispose();
    source.dispose();
    super.dispose();
  }
}



