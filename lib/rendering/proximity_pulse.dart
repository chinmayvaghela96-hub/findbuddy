// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — Proximity Pulse Controller                                     ║
// ║  Distance-responsive ripple animation for the radar center            ║
// ║  Closer friend = faster, more intense pulses                          ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/animation.dart';
import 'package:flutter/scheduler.dart';

import '../core/theme/design_tokens.dart';

/// Controls concentric ripple rings that expand from the radar center.
///
/// The pulse speed dynamically scales based on distance:
///   ≤ 2m  → 600ms per cycle (very fast, urgent)
///   5m    → 1200ms
///   10m   → 1800ms
///   20m   → 2500ms
///   50m+  → 4000ms (calm, slow sweep)
///
/// 3 rings are staggered at 33% phase offsets for visual continuity.
/// Each ring's opacity fades as it expands outward.
///
/// Usage:
///   final pulse = ProximityPulseController();
///   pulse.start(this); // TickerProvider
///   pulse.updateDistance(engineOutput.distanceM);
///   // In CustomPainter: use pulse.phase (0..1) and pulse.ringCount
///   pulse.dispose();
class ProximityPulseController {
  /// Current phase [0.0, 1.0). Drive the painter with this.
  double get phase => _phase;
  double _phase = 0.0;

  /// Number of concurrent rings.
  final int ringCount;

  /// Current cycle duration.
  Duration get cycleDuration => _cycleDuration;
  Duration _cycleDuration = const Duration(milliseconds: 3000);

  Ticker? _ticker;
  Duration _lastTick = Duration.zero;

  ProximityPulseController({this.ringCount = 3});

  /// Start the animation ticker.
  void start(TickerProvider vsync) {
    _ticker?.dispose();
    _ticker = vsync.createTicker(_onTick);
    _ticker!.start();
    _lastTick = Duration.zero;
  }

  /// Update the distance, which adjusts pulse speed.
  void updateDistance(double distanceM) {
    final ms = _distanceToMs(distanceM);
    _cycleDuration = Duration(milliseconds: ms);
  }

  void _onTick(Duration elapsed) {
    final dt = elapsed - _lastTick;
    _lastTick = elapsed;

    // Advance phase based on current cycle duration
    final totalMs = _cycleDuration.inMilliseconds;
    if (totalMs <= 0) return;

    _phase += dt.inMicroseconds / (totalMs * 1000);
    if (_phase >= 1.0) _phase -= 1.0;
  }

  /// Get the phase for ring [i] (staggered by 1/ringCount).
  double ringPhase(int i) {
    return (_phase + i / ringCount) % 1.0;
  }

  /// Get the opacity for a ring at the given phase.
  /// Fades from 0.25 (inner) to 0.0 (outer edge).
  double ringOpacity(double phase) {
    return (1.0 - phase) * 0.25;
  }

  /// Map distance to cycle duration in milliseconds.
  int _distanceToMs(double distM) {
    if (distM <= 2) return Tok.anim.pulseMinMs;
    if (distM >= 50) return Tok.anim.pulseMaxMs;

    // Logarithmic mapping for perceptually linear speed change
    final t = (distM - 2) / (50 - 2);
    return (Tok.anim.pulseMinMs +
            t * (Tok.anim.pulseMaxMs - Tok.anim.pulseMinMs))
        .round();
  }

  /// Dispose the ticker.
  void dispose() {
    _ticker?.dispose();
    _ticker = null;
  }
}
