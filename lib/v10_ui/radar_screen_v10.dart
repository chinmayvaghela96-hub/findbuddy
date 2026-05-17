// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 UI — Radar Screen                                               ║
// ║  Complete screen: animations, haptics, state management, fallbacks   ║
// ║  Compiles standalone on Flutter stable. Android-first.               ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sensors_plus/sensors_plus.dart';

import 'compass_engine.dart';
import 'radar_painter.dart';
import '../v10_engine/v10_engine.dart';
import '../v10_engine/sensors/ranging_pipeline.dart';

// ══════════════════════════════════════════
// ENGINE STATE — ChangeNotifier for UI
// ══════════════════════════════════════════

/// Connects the background V10Engine to the UI via ChangeNotifier.
/// This is the state management layer (Part 5).
class V10EngineState extends ChangeNotifier {
  final V10Engine engine;
  final CompassEngine compass;
  final StreamLifecycleManager _streams = StreamLifecycleManager();

  V10EngineOutput? _output;
  V10EngineOutput? get output => _output;

  double _compassHeading = 0;
  double get compassHeading => _compassHeading;

  bool _initialized = false;
  bool get initialized => _initialized;

  V10EngineState({V10Engine? engine, CompassEngine? compass})
      : engine = engine ?? V10Engine(),
        compass = compass ?? CompassEngine();

  /// Initialize engine + wire up sensor streams.
  Future<void> initialize() async {
    if (_initialized) return;

    await engine.initialize();

    // Subscribe to engine output
    _streams.track(engine.output.listen((out) {
      _output = out;
      notifyListeners();
    }));

    // Subscribe to compass heading
    _streams.track(compass.headingStream.listen((c) {
      _compassHeading = c.headingRad;
    }));

    // Wire up accelerometer → compass + engine
    _streams.track(accelerometerEventStream().listen((e) {
      compass.onAccelerometer(e.x, e.y, e.z);
      engine.onAccelerometer(e.x, e.y, e.z);
    }));

    // Wire up gyroscope → compass + engine
    _streams.track(gyroscopeEventStream().listen((e) {
      compass.onGyroscope(e.x, e.y, e.z, 0.02); // ~50 Hz
      engine.onGyroscope(e.x, e.y, e.z, 0.02);
    }));

    // Wire up magnetometer → compass + engine
    _streams.track(magnetometerEventStream().listen((e) {
      compass.onMagnetometer(e.x, e.y, e.z);
      engine.onMagnetometer(e.x, e.y, e.z);
    }));

    _initialized = true;
    notifyListeners();
  }

  /// Feed BLE RSSI from external BLE scanner.
  void onBleRssi(double rssi) => engine.onBleRssi(rssi);

  /// Feed GPS from external location provider.
  void onGps({
    required double lat, required double lon, required double alt,
    required double accuracy, required double speed,
  }) {
    engine.onGpsPosition(
      latitude: lat, longitude: lon, altitude: alt,
      accuracy: accuracy, speed: speed,
    );
  }

  @override
  void dispose() {
    _streams.disposeAll();
    compass.dispose();
    engine.dispose();
    super.dispose();
  }
}

// ══════════════════════════════════════════
// RADAR SCREEN
// ══════════════════════════════════════════

/// The V10 Radar Screen — minimalist, dark-mode, fluid animations.
///
/// Features:
///   - Smooth directional arrow (no snapping)
///   - Distance-responsive pulse rings (faster when closer)
///   - Haptic feedback at key thresholds
///   - Graceful fallback animations ("Searching..." shimmer)
///   - Status badges (UWB/BLE/PDR, confidence, floor, peers)
class V10RadarScreen extends StatefulWidget {
  /// Optional pre-initialized engine state. If null, creates its own.
  final V10EngineState? engineState;

  const V10RadarScreen({super.key, this.engineState});

  @override
  State<V10RadarScreen> createState() => _V10RadarScreenState();
}

class _V10RadarScreenState extends State<V10RadarScreen>
    with TickerProviderStateMixin {
  late final V10EngineState _state;
  bool _ownsState = false;

  // ── Animation controllers ──
  late final AnimationController _pulseController;
  late final AnimationController _arrowController;
  late final AnimationController _shimmerController;

  // ── Animated values ──
  double _displayedArrowAngle = 0;
  double _displayedDistance = 999;
  double _displayedConfidence = 0;

  // ── Haptic state ──
  bool _wasPointingAtFriend = false;
  bool _wasWithin2m = false;

  @override
  void initState() {
    super.initState();

    // State management
    if (widget.engineState != null) {
      _state = widget.engineState!;
    } else {
      _state = V10EngineState();
      _ownsState = true;
    }
    _state.addListener(_onEngineUpdate);
    _state.initialize();

    // Pulse animation — repeats forever, speed varies with distance
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3000),
    )..repeat();

    // Arrow smoothing — drives repaints at 60fps
    _arrowController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 16), // 60fps tick
    )..repeat();
    _arrowController.addListener(_smoothArrow);

    // Shimmer for "Searching..." state
    _shimmerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _state.removeListener(_onEngineUpdate);
    if (_ownsState) _state.dispose();
    _pulseController.dispose();
    _arrowController.dispose();
    _shimmerController.dispose();
    super.dispose();
  }

  // ── Engine update callback ──
  void _onEngineUpdate() {
    final out = _state.output;
    if (out == null) return;

    // Update target values for smooth interpolation
    if (out.bearingRad != null) {
      _targetArrowAngle = out.bearingRad!;
    }
    _targetDistance = out.distanceM;
    _targetConfidence = out.confidence;

    // Adjust pulse speed: closer = faster
    final speed = _distanceToPulseSpeed(out.distanceM);
    _pulseController.duration = Duration(milliseconds: speed);

    // ── Haptic triggers ──
    _checkHaptics(out);

    setState(() {});
  }

  double _targetArrowAngle = 0;
  double _targetDistance = 999;
  double _targetConfidence = 0;

  /// Smooth the arrow angle using Slerp (shortest path on circle).
  void _smoothArrow() {
    // Smoothing factor: 0.1 = very smooth, 0.3 = responsive
    const k = 0.12;

    // Shortest angular distance
    var delta = _targetArrowAngle - _displayedArrowAngle;
    while (delta > math.pi) delta -= 2 * math.pi;
    while (delta < -math.pi) delta += 2 * math.pi;
    _displayedArrowAngle += k * delta;

    // Smooth distance and confidence
    _displayedDistance += 0.08 * (_targetDistance - _displayedDistance);
    _displayedConfidence += 0.1 * (_targetConfidence - _displayedConfidence);
  }

  /// Map distance to pulse animation speed (ms per cycle).
  int _distanceToPulseSpeed(double distM) {
    if (distM < 2) return 800;    // Very fast when close
    if (distM < 5) return 1200;
    if (distM < 10) return 1800;
    if (distM < 20) return 2500;
    return 3500;                  // Slow when far
  }

  /// Trigger haptics at key thresholds.
  void _checkHaptics(V10EngineOutput out) {
    // Haptic when pointing at friend (within 15° cone)
    if (out.bearingRad != null) {
      var bearingDelta = out.bearingRad!.abs();
      while (bearingDelta > math.pi) bearingDelta -= 2 * math.pi;
      final isPointing = bearingDelta.abs() < (15 * math.pi / 180);

      if (isPointing && !_wasPointingAtFriend) {
        HapticFeedback.lightImpact();
      }
      _wasPointingAtFriend = isPointing;
    }

    // Haptic when entering 2m range
    if (out.distanceM <= 2.0 && !_wasWithin2m) {
      HapticFeedback.heavyImpact();
    }
    _wasWithin2m = out.distanceM <= 2.0;
  }

  @override
  Widget build(BuildContext context) {
    final out = _state.output;
    final hasTarget = out != null && out.distanceM < 500;
    final screenSize = MediaQuery.of(context).size;
    final radarSize = math.min(screenSize.width, screenSize.height) * 0.75;

    return Scaffold(
      backgroundColor: RadarColors.background,
      body: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 16),
            // ── Status bar ──
            _buildStatusBar(out),
            const SizedBox(height: 8),

            // ── Radar ──
            Expanded(
              child: Center(
                child: SizedBox(
                  width: radarSize,
                  height: radarSize,
                  child: RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: Listenable.merge(
                          [_pulseController, _arrowController]),
                      builder: (context, _) {
                        return CustomPaint(
                          painter: RadarBatchPainter(
                            arrowAngle: _displayedArrowAngle,
                            pulsePhase: _pulseController.value,
                            normalizedDistance:
                                (_displayedDistance / 50).clamp(0.0, 1.0),
                            confidence: _displayedConfidence,
                            hasTarget: hasTarget,
                          ),
                          size: Size(radarSize, radarSize),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),

            // ── Distance display ──
            _buildDistanceDisplay(out),
            const SizedBox(height: 12),

            // ── Info badges ──
            _buildInfoBadges(out),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  // ── STATUS BAR ──

  Widget _buildStatusBar(V10EngineOutput? out) {
    if (out == null || !_state.initialized) {
      // Shimmer "Searching..." animation
      return AnimatedBuilder(
        animation: _shimmerController,
        builder: (context, _) {
          return Opacity(
            opacity: 0.4 + 0.6 * _shimmerController.value,
            child: const Text(
              'SEARCHING...',
              style: TextStyle(
                color: RadarColors.accent,
                fontSize: 14,
                fontWeight: FontWeight.w600,
                letterSpacing: 3,
              ),
            ),
          );
        },
      );
    }

    // Active edge case warnings
    if (out.activeEdgeCases.isNotEmpty) {
      return Text(
        out.activeEdgeCases.first.message.toUpperCase(),
        style: const TextStyle(
          color: RadarColors.warning,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 2,
        ),
      );
    }

    return Text(
      out.statusMessage.toUpperCase(),
      style: TextStyle(
        color: RadarColors.textSecondary,
        fontSize: 12,
        fontWeight: FontWeight.w500,
        letterSpacing: 2,
      ),
    );
  }

  // ── DISTANCE DISPLAY ──

  Widget _buildDistanceDisplay(V10EngineOutput? out) {
    if (out == null) {
      return const Text(
        '-- m',
        style: TextStyle(
          color: RadarColors.textPrimary,
          fontSize: 48,
          fontWeight: FontWeight.w200,
        ),
      );
    }

    final dist = _displayedDistance;
    final distText = dist < 100
        ? '${dist.toStringAsFixed(1)}m'
        : '${dist.toStringAsFixed(0)}m';

    // Floor indicator
    String? floorText;
    if (out.floorDifference != 0) {
      floorText = out.floorDifference > 0
          ? '${out.floorDifference} floor${out.floorDifference > 1 ? "s" : ""} up'
          : '${out.floorDifference.abs()} floor${out.floorDifference.abs() > 1 ? "s" : ""} down';
    }

    return Column(
      children: [
        TweenAnimationBuilder<double>(
          tween: Tween(begin: dist, end: dist),
          duration: const Duration(milliseconds: 300),
          builder: (context, value, _) {
            return Text(
              distText,
              style: const TextStyle(
                color: RadarColors.textPrimary,
                fontSize: 48,
                fontWeight: FontWeight.w200,
                letterSpacing: -1,
              ),
            );
          },
        ),
        if (floorText != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              floorText,
              style: const TextStyle(
                color: RadarColors.warning,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
      ],
    );
  }

  // ── INFO BADGES ──

  Widget _buildInfoBadges(V10EngineOutput? out) {
    if (out == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        alignment: WrapAlignment.center,
        children: [
          _badge(_layerLabel(out.rangingLayer), _layerColor(out.rangingLayer)),
          _badge(out.trackingState.name.toUpperCase(), RadarColors.textSecondary),
          _badge('${(out.confidence * 100).toInt()}%',
              _confidenceColor(out.confidence)),
          if (out.peerCount > 0)
            _badge('${out.peerCount} PEER${out.peerCount > 1 ? "S" : ""}',
                RadarColors.teal),
          if (out.isZupt)
            _badge('STILL', RadarColors.textSecondary),
        ],
      ),
    );
  }

  Widget _badge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3), width: 0.5),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 1,
        ),
      ),
    );
  }

  String _layerLabel(RangingLayer layer) => switch (layer) {
    RangingLayer.uwb => 'UWB',
    RangingLayer.advancedRf => 'BT CS',
    RangingLayer.visualFusion => 'VISUAL',
    RangingLayer.rssiFallback => 'BLE',
  };

  Color _layerColor(RangingLayer layer) => switch (layer) {
    RangingLayer.uwb => RadarColors.teal,
    RangingLayer.advancedRf => RadarColors.accent,
    RangingLayer.visualFusion => RadarColors.accentGlow,
    RangingLayer.rssiFallback => RadarColors.textSecondary,
  };

  Color _confidenceColor(double c) {
    if (c > 0.7) return RadarColors.teal;
    if (c > 0.4) return RadarColors.accent;
    return RadarColors.warning;
  }
}
