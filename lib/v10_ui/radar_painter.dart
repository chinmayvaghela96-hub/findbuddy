// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 UI — Radar CustomPainter                                        ║
// ║  Apple Find My inspired dark-mode radar with pulsing rings           ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

/// Color palette — deep navy dark mode with cyan accents.
class RadarColors {
  static const background = Color(0xFF0A0E21);
  static const ringBase = Color(0xFF1A237E);
  static const accent = Color(0xFF00E5FF);
  static const accentGlow = Color(0xFF00B8D4);
  static const teal = Color(0xFF1DE9B6);
  static const warning = Color(0xFFFFAB40);
  static const textPrimary = Color(0xFFE0E0E0);
  static const textSecondary = Color(0xFF9E9E9E);
  static const centerDot = Color(0xFF00E5FF);
  static const arrowFill = Color(0xFF00E5FF);
  static const pulse = Color(0xFF00E5FF);
}

/// The radar visualization painter.
///
/// Draws:
///   1. Concentric distance rings (subtle, evenly spaced)
///   2. Cross-hair lines (very subtle)
///   3. Center glow dot (you)
///   4. Pulsing rings emanating from center (speed up with proximity)
///   5. Directional arrow pointing to friend
///   6. Friend dot on the radar edge
class RadarPainter extends CustomPainter {
  /// Arrow direction in radians (0 = up/north, clockwise).
  final double arrowAngle;

  /// Pulse animation progress [0, 1) — repeating.
  final double pulsePhase;

  /// Normalized distance [0, 1] where 0 = right on top, 1 = max range.
  final double normalizedDistance;

  /// Confidence [0, 1].
  final double confidence;

  /// Whether a valid target exists.
  final bool hasTarget;

  /// Number of concentric rings.
  final int ringCount;

  RadarPainter({
    required this.arrowAngle,
    required this.pulsePhase,
    required this.normalizedDistance,
    required this.confidence,
    required this.hasTarget,
    this.ringCount = 4,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxRadius = math.min(size.width, size.height) / 2 - 20;

    _drawGrid(canvas, center, maxRadius);
    _drawPulse(canvas, center, maxRadius);
    if (hasTarget) {
      _drawArrow(canvas, center, maxRadius);
      _drawFriendDot(canvas, center, maxRadius);
    }
    _drawCenterDot(canvas, center);
  }

  void _drawGrid(Canvas canvas, Offset center, double maxRadius) {
    // Concentric rings
    for (int i = 1; i <= ringCount; i++) {
      final r = maxRadius * i / ringCount;
      final opacity = 0.08 + 0.04 * (ringCount - i) / ringCount;
      canvas.drawCircle(
        center, r,
        Paint()
          ..color = RadarColors.ringBase.withValues(alpha: opacity)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
    }

    // Cross-hair lines (very subtle)
    final crossPaint = Paint()
      ..color = RadarColors.ringBase.withValues(alpha: 0.06)
      ..strokeWidth = 0.5;
    canvas.drawLine(
      Offset(center.dx, center.dy - maxRadius),
      Offset(center.dx, center.dy + maxRadius),
      crossPaint,
    );
    canvas.drawLine(
      Offset(center.dx - maxRadius, center.dy),
      Offset(center.dx + maxRadius, center.dy),
      crossPaint,
    );
  }

  void _drawPulse(Canvas canvas, Offset center, double maxRadius) {
    // Draw 2 staggered pulse rings
    for (int i = 0; i < 2; i++) {
      final phase = (pulsePhase + i * 0.5) % 1.0;
      final r = maxRadius * phase;
      final opacity = (1.0 - phase) * 0.25;
      if (opacity > 0.01) {
        canvas.drawCircle(
          center, r,
          Paint()
            ..color = RadarColors.pulse.withValues(alpha: opacity)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0 * (1.0 - phase),
        );
      }
    }
  }

  void _drawCenterDot(Canvas canvas, Offset center) {
    // Outer glow
    final glowPaint = Paint()
      ..shader = ui.Gradient.radial(
        center, 18,
        [
          RadarColors.centerDot.withValues(alpha: 0.4),
          RadarColors.centerDot.withValues(alpha: 0.0),
        ],
      );
    canvas.drawCircle(center, 18, glowPaint);

    // Inner dot
    canvas.drawCircle(
      center, 5,
      Paint()..color = RadarColors.centerDot,
    );
  }

  void _drawArrow(Canvas canvas, Offset center, double maxRadius) {
    final arrowLength = maxRadius * 0.55;
    final arrowWidth = 14.0;

    canvas.save();
    canvas.translate(center.dx, center.dy);
    // arrowAngle: 0 = up, clockwise. Canvas: 0 = right.
    // Rotate so 0 points up: subtract π/2
    canvas.rotate(arrowAngle - math.pi / 2);

    // Arrow shape (elongated triangle pointing right in canvas coords)
    final path = Path()
      ..moveTo(arrowLength, 0)
      ..lineTo(-arrowLength * 0.15, -arrowWidth)
      ..lineTo(-arrowLength * 0.05, 0)
      ..lineTo(-arrowLength * 0.15, arrowWidth)
      ..close();

    // Gradient fill
    final paint = Paint()
      ..shader = ui.Gradient.linear(
        Offset(-arrowLength * 0.15, 0),
        Offset(arrowLength, 0),
        [
          RadarColors.arrowFill.withValues(alpha: 0.3),
          RadarColors.arrowFill.withValues(alpha: confidence.clamp(0.3, 1.0)),
        ],
      );
    canvas.drawPath(path, paint);

    // Arrow outline
    canvas.drawPath(
      path,
      Paint()
        ..color = RadarColors.arrowFill.withValues(alpha: 0.6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    canvas.restore();
  }

  void _drawFriendDot(Canvas canvas, Offset center, double maxRadius) {
    // Place friend dot on radar at distance
    final dist = maxRadius * normalizedDistance.clamp(0.1, 0.95);
    final dx = dist * math.cos(arrowAngle - math.pi / 2);
    final dy = dist * math.sin(arrowAngle - math.pi / 2);
    final pos = center + Offset(dx, dy);

    // Glow
    canvas.drawCircle(
      pos, 12,
      Paint()
        ..shader = ui.Gradient.radial(pos, 12, [
          RadarColors.teal.withValues(alpha: 0.5),
          RadarColors.teal.withValues(alpha: 0.0),
        ]),
    );
    // Dot
    canvas.drawCircle(pos, 4, Paint()..color = RadarColors.teal);
  }

  @override
  bool shouldRepaint(RadarPainter oldDelegate) =>
      arrowAngle != oldDelegate.arrowAngle ||
      pulsePhase != oldDelegate.pulsePhase ||
      normalizedDistance != oldDelegate.normalizedDistance ||
      confidence != oldDelegate.confidence ||
      hasTarget != oldDelegate.hasTarget;
}
