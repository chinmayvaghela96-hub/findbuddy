// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — Spring Card Widget                                             ║
// ║  Physical spring animation for status cards (connect/disconnect)      ║
// ║  Slightly underdamped for mechanical, tactile bounce                  ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../core/theme/design_tokens.dart';

/// A container that slides in/out using a physical spring simulation.
///
/// When [visible] transitions from false → true, the card springs up from below.
/// When true → false, it springs back down.
///
/// The spring is slightly underdamped (damping = 22, stiffness = 300)
/// to create a tactile mechanical bounce rather than a generic ease-in.
class SpringCard extends StatefulWidget {
  /// Whether the card is currently visible.
  final bool visible;

  /// Card content.
  final Widget child;

  /// Slide distance (logical pixels from rest position).
  final double slideDistance;

  const SpringCard({
    super.key,
    required this.visible,
    required this.child,
    this.slideDistance = 120.0,
  });

  @override
  State<SpringCard> createState() => _SpringCardState();
}

class _SpringCardState extends State<SpringCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late Animation<double> _offsetAnimation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this);

    // Start at the correct position
    _controller.value = widget.visible ? 1.0 : 0.0;
    _offsetAnimation = _controller.drive(
      Tween<double>(begin: 1.0, end: 0.0),
    );
  }

  @override
  void didUpdateWidget(SpringCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible) {
      _animateToTarget(widget.visible ? 1.0 : 0.0);
    }
  }

  void _animateToTarget(double target) {
    final spring = SpringDescription(
      mass: Tok.anim.springMass,
      stiffness: Tok.anim.springStiffness,
      damping: Tok.anim.springDamping,
    );

    final simulation = SpringSimulation(
      spring,
      _controller.value,
      target,
      0.0, // initial velocity
    );

    _controller.animateWith(simulation);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _offsetAnimation,
      builder: (context, child) {
        // Map 0..1 → slideDistance..0
        final offset = _offsetAnimation.value * widget.slideDistance;
        final opacity = (1.0 - _offsetAnimation.value).clamp(0.0, 1.0);

        return Transform.translate(
          offset: Offset(0, offset),
          child: Opacity(
            opacity: opacity,
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}
