// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V14 — Breathing Glow Animation                                       ║
// ║  Sine-wave opacity modulation for active status indicators            ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../../v13_ui/theme/design_tokens.dart';

/// A widget that smoothly pulses its child's opacity using a sine wave.
///
/// Used for:
///   - Online status dot
///   - Broadcasting indicator
///   - Any "alive" state indicator
///
/// The opacity oscillates between [minOpacity] and 1.0 at the rate
/// defined by `Tok.motion.breathingMs`.
class BreathingGlow extends StatefulWidget {
  final Widget child;
  final double minOpacity;
  final int? periodMs;

  const BreathingGlow({
    super.key,
    required this.child,
    this.minOpacity = 0.4,
    this.periodMs,
  });

  @override
  State<BreathingGlow> createState() => _BreathingGlowState();
}

class _BreathingGlowState extends State<BreathingGlow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: Duration(
        milliseconds: widget.periodMs ?? Tok.motion.breathingMs,
      ),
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
      builder: (context, child) {
        // Sine wave: 0→1→0 mapped to minOpacity→1.0→minOpacity
        final t = (math.sin(_ctrl.value * 2 * math.pi - math.pi / 2) + 1) / 2;
        final opacity = widget.minOpacity + (1.0 - widget.minOpacity) * t;

        return Opacity(
          opacity: opacity,
          child: child,
        );
      },
      child: widget.child,
    );
  }
}
