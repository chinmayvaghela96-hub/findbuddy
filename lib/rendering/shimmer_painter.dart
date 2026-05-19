// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — Shimmer Painter                                                ║
// ║  Premium skeleton loader — never show a blank screen                  ║
// ║  Animated gradient sweep over radar-shaped skeleton                   ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

import '../core/theme/design_tokens.dart';

/// CustomPainter for the shimmer/skeleton effect during engine initialization.
///
/// Draws concentric ring outlines and a cross-hair in muted colors,
/// overlaid with a sweeping linear gradient that creates a premium shimmer.
///
/// Driven by a single AnimationController (0..1, repeating).
class ShimmerPainter extends CustomPainter {
  final double phase; // 0..1, drives the gradient sweep

  ShimmerPainter({required this.phase});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxR = math.min(size.width, size.height) / 2 - 16;

    // ── Base: ghosted ring outlines ──
    final ringPaint = Paint()
      ..color = Tok.color.radarRing.withValues(alpha: 0.06)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    for (int i = 1; i <= 4; i++) {
      canvas.drawCircle(center, maxR * i / 4, ringPaint);
    }

    // ── Cross-hair ──
    final crossPaint = Paint()
      ..color = Tok.color.radarRing.withValues(alpha: 0.04)
      ..strokeWidth = 0.5;

    canvas.drawLine(
      Offset(center.dx, center.dy - maxR),
      Offset(center.dx, center.dy + maxR),
      crossPaint,
    );
    canvas.drawLine(
      Offset(center.dx - maxR, center.dy),
      Offset(center.dx + maxR, center.dy),
      crossPaint,
    );

    // ── Shimmer sweep gradient ──
    // The gradient moves diagonally across the canvas
    final sweepOffset = (phase * 2.0 - 0.5); // -0.5 to 1.5
    final startX = size.width * (sweepOffset - 0.3);
    final endX = size.width * (sweepOffset + 0.3);

    final shimmerPaint = Paint()
      ..shader = ui.Gradient.linear(
        Offset(startX, 0),
        Offset(endX, size.height),
        [
          Tok.color.primary.withValues(alpha: 0.0),
          Tok.color.primary.withValues(alpha: 0.06),
          Tok.color.primary.withValues(alpha: 0.12),
          Tok.color.primary.withValues(alpha: 0.06),
          Tok.color.primary.withValues(alpha: 0.0),
        ],
        [0.0, 0.3, 0.5, 0.7, 1.0],
      );

    // Clip to circle and draw shimmer
    canvas.save();
    canvas.clipPath(Path()..addOval(Rect.fromCircle(center: center, radius: maxR)));
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, size.height),
      shimmerPaint,
    );
    canvas.restore();

    // ── Center dot (ghosted) ──
    canvas.drawCircle(
      center,
      4,
      Paint()..color = Tok.color.primary.withValues(alpha: 0.15),
    );
  }

  @override
  bool shouldRepaint(ShimmerPainter oldDelegate) => phase != oldDelegate.phase;
}

/// Convenience widget wrapping ShimmerPainter with its own AnimationController.
class ShimmerOverlay extends StatefulWidget {
  final double size;

  const ShimmerOverlay({super.key, required this.size});

  @override
  State<ShimmerOverlay> createState() => _ShimmerOverlayState();
}

class _ShimmerOverlayState extends State<ShimmerOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: Tok.anim.shimmerMs),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return CustomPaint(
          painter: ShimmerPainter(phase: _controller.value),
          size: Size(widget.size, widget.size),
        );
      },
    );
  }
}
