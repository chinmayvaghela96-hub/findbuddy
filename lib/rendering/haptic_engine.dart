// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — Haptic Feedback Engine                                         ║
// ║  Tiered haptics: arrow swing, alignment lock, proximity impact        ║
// ║  Cooldown timers prevent haptic spam                                  ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'package:flutter/services.dart';

/// Drives haptic feedback based on tracking state.
///
/// Three tiers:
///   1. **Arrow swing** — selectionClick when arrow crosses quadrant boundaries
///   2. **Alignment** — mediumImpact when entering the 15° "lock" cone
///   3. **Proximity** — heavyImpact when entering ≤ 2m radius
///
/// All tiers have cooldown timers to prevent spam (devices throttle anyway,
/// but explicit cooldowns give more control over cadence).
class HapticEngine {
  // ── Cooldown durations ──
  static const Duration _clickCooldown  = Duration(milliseconds: 200);
  static const Duration _alignCooldown  = Duration(milliseconds: 800);
  static const Duration _heavyCooldown  = Duration(seconds: 2);

  // ── Cooldown state ──
  DateTime _lastClick = DateTime(2000);
  DateTime _lastAlign = DateTime(2000);
  DateTime _lastHeavy = DateTime(2000);

  // ── Previous state for edge detection ──
  int _prevQuadrant = -1;
  bool _wasAligned = false;
  bool _wasProximate = false;

  // ── Thresholds ──
  static const double _alignmentConeRad = 15.0 * math.pi / 180.0;
  static const double _proximityM = 2.0;

  /// Whether haptics are enabled.
  bool enabled = true;

  /// Call every engine tick with the current bearing delta and distance.
  ///
  /// [bearingDeltaRad] — Angle from device heading to friend.
  /// [distanceM] — Distance to friend in meters.
  void update(double bearingDeltaRad, double distanceM) {
    if (!enabled) return;

    // Normalize bearing
    var delta = bearingDeltaRad;
    while (delta > math.pi) delta -= 2 * math.pi;
    while (delta < -math.pi) delta += 2 * math.pi;

    final now = DateTime.now();

    // ── Tier 1: Arrow swing — quadrant crossing ──
    final quadrant = _toQuadrant(delta);
    if (_prevQuadrant >= 0 && quadrant != _prevQuadrant) {
      if (now.difference(_lastClick) > _clickCooldown) {
        HapticFeedback.selectionClick();
        _lastClick = now;
      }
    }
    _prevQuadrant = quadrant;

    // ── Tier 2: Alignment lock ──
    final isAligned = delta.abs() < _alignmentConeRad;
    if (isAligned && !_wasAligned) {
      if (now.difference(_lastAlign) > _alignCooldown) {
        HapticFeedback.mediumImpact();
        _lastAlign = now;
      }
    }
    _wasAligned = isAligned;

    // ── Tier 3: Proximity lock ──
    final isProximate = distanceM <= _proximityM;
    if (isProximate && !_wasProximate) {
      if (now.difference(_lastHeavy) > _heavyCooldown) {
        HapticFeedback.heavyImpact();
        _lastHeavy = now;
      }
    }
    _wasProximate = isProximate;
  }

  /// Reset internal state. Call when tracking session restarts.
  void reset() {
    _prevQuadrant = -1;
    _wasAligned = false;
    _wasProximate = false;
  }

  /// Map angle to quadrant index (0–3) for coarse crossing detection.
  static int _toQuadrant(double rad) {
    if (rad >= 0 && rad < math.pi / 2) return 0;
    if (rad >= math.pi / 2) return 1;
    if (rad < 0 && rad >= -math.pi / 2) return 3;
    return 2;
  }
}
