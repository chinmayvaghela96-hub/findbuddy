// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V14 — Grain Overlay                                                  ║
// ║  Ultra-subtle film grain texture for tactile depth                    ║
// ║  Painted once per frame using seeded pseudo-random noise              ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

import '../../v13_ui/theme/design_tokens.dart';

/// Applies a film-grain noise texture over its child.
///
/// The grain is nearly invisible (opacity ~0.02) but adds a subtle
/// organic feel that separates the UI from the flatness of pure
/// CSS-like solid fills.
///
/// Wrap the entire screen body or individual panels with this.
class GrainOverlay extends StatelessWidget {
  final Widget child;

  const GrainOverlay({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    if (!Tok.grain.enabled) return child;

    return Stack(
      children: [
        child,
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _GrainPainter(
                opacity: Tok.grain.opacity,
                scale: Tok.grain.scale,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _GrainPainter extends CustomPainter {
  final double opacity;
  final double scale;

  _GrainPainter({required this.opacity, required this.scale});

  @override
  void paint(Canvas canvas, Size size) {
    final rng = math.Random(42); // deterministic for cache-friendliness
    final step = (3.0 * scale).ceil();
    final paint = Paint()..strokeWidth = 1.0;

    // Draw sparse noise dots
    final points = <double>[];
    for (double y = 0; y < size.height; y += step) {
      for (double x = 0; x < size.width; x += step) {
        if (rng.nextDouble() > 0.5) continue; // 50% coverage
        final alpha = rng.nextDouble() * opacity;
        if (alpha < 0.005) continue;
        points.add(x + rng.nextDouble() * step);
        points.add(y + rng.nextDouble() * step);
      }
    }

    if (points.isNotEmpty) {
      paint.color = Color.fromRGBO(255, 255, 255, opacity);
      canvas.drawRawPoints(
        ui.PointMode.points,
        Float32List.fromList(points),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_GrainPainter old) =>
      opacity != old.opacity || scale != old.scale;
}
