// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — Slerp Arrow Controller                                        ║
// ║  60fps spherical linear interpolation for directional arrow           ║
// ║  Handles [-π, π] wrap-around correctly                               ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Smoothly interpolates the directional arrow rotation at 60fps.
///
/// Uses exponential decay on the shortest angular path (Slerp-like):
///   displayedAngle += k × shortestDelta(target, displayed)
///
/// The [angle] ValueNotifier drives targeted repaints — only the
/// radar CustomPaint listens to it, not the entire widget tree.
class SlerpArrowController {
  /// Current displayed angle (radians). Listen to this from CustomPainter.
  final ValueNotifier<double> angle = ValueNotifier<double>(0.0);

  /// Smoothing factor. 0.05 = very smooth/laggy, 0.25 = snappy.
  final double k;

  double _targetAngle = 0.0;
  Ticker? _ticker;

  SlerpArrowController({this.k = 0.12});

  /// Start the 60fps interpolation ticker.
  /// [vsync] — typically the State's TickerProvider.
  void start(TickerProvider vsync) {
    _ticker?.dispose();
    _ticker = vsync.createTicker(_onTick);
    _ticker!.start();
  }

  /// Set the target angle from the engine output.
  void setTarget(double targetRad) {
    _targetAngle = targetRad;
  }

  /// Per-frame interpolation.
  void _onTick(Duration elapsed) {
    var delta = _targetAngle - angle.value;

    // Shortest angular path (wrap around ±π)
    while (delta > math.pi) delta -= 2 * math.pi;
    while (delta < -math.pi) delta += 2 * math.pi;

    // Dead zone — don't jitter on sub-pixel angles
    if (delta.abs() < 0.001) return;

    angle.value = angle.value + k * delta;
  }

  /// Dispose the ticker. Call in widget dispose().
  void dispose() {
    _ticker?.dispose();
    _ticker = null;
    angle.dispose();
  }
}
