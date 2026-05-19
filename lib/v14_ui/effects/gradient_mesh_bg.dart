// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V14 — Gradient Mesh Background                                       ║
// ║  Two overlapping radial gradients with slow drift animation           ║
// ║  Creates an alive, breathing background that's never static           ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

import '../../v13_ui/theme/design_tokens.dart';

/// Animated gradient mesh background.
///
/// Renders two radial gradients that slowly orbit around the screen center,
/// creating a subtle environmental depth without being distracting.
///
/// Place behind all content in a Stack.
class GradientMeshBg extends StatefulWidget {
  const GradientMeshBg({super.key});

  @override
  State<GradientMeshBg> createState() => _GradientMeshBgState();
}

class _GradientMeshBgState extends State<GradientMeshBg>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: Tok.gradient.driftCycleMs),
    )..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        return CustomPaint(
          painter: _MeshPainter(phase: _ctrl.value),
          size: Size.infinite,
        );
      },
    );
  }
}

class _MeshPainter extends CustomPainter {
  final double phase;

  _MeshPainter({required this.phase});

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final diag = math.sqrt(cx * cx + cy * cy);
    final r = diag * Tok.gradient.radiusFraction;

    // ── Gradient 1: Primary accent (top-right drift) ──
    final angle1 = phase * 2 * math.pi;
    final dx1 = cx + cx * 0.35 * math.cos(angle1);
    final dy1 = cy * 0.3 + cy * 0.25 * math.sin(angle1);

    final paint1 = Paint()
      ..shader = ui.Gradient.radial(
        Offset(dx1, dy1),
        r,
        [
          Tok.color.primary.withValues(alpha: Tok.gradient.primaryOpacity),
          Tok.color.primary.withValues(alpha: 0),
        ],
      );
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), paint1);

    // ── Gradient 2: Aligned accent (bottom-left drift, slower) ──
    final angle2 = phase * 2 * math.pi * 0.7 + math.pi; // offset + slower
    final dx2 = cx + cx * 0.3 * math.cos(angle2);
    final dy2 = cy + cy * 0.4 * math.sin(angle2);

    final paint2 = Paint()
      ..shader = ui.Gradient.radial(
        Offset(dx2, dy2),
        r * 0.85,
        [
          Tok.color.aligned.withValues(alpha: Tok.gradient.secondaryOpacity),
          Tok.color.aligned.withValues(alpha: 0),
        ],
      );
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), paint2);
  }

  @override
  bool shouldRepaint(_MeshPainter old) => phase != old.phase;
}
