// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V14 — Staggered Entrance Animation                                   ║
// ║  Spring-physics staggered reveals for page content                    ║
// ║  Each child slides + fades in with index-based delay                  ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../v13_ui/theme/design_tokens.dart';

/// Wraps a single child with a spring-physics entrance animation.
///
/// Usage:
/// ```dart
/// StaggeredEntrance(
///   index: 0,
///   child: Text('First element'),
/// )
/// ```
///
/// The entrance delay is `index * Tok.motion.staggerMs` milliseconds.
/// The child slides up from `Tok.motion.entranceSlide` pixels and fades in.
class StaggeredEntrance extends StatefulWidget {
  final int index;
  final Widget child;
  final int? staggerMs;
  final double? slideDistance;

  const StaggeredEntrance({
    super.key,
    required this.index,
    required this.child,
    this.staggerMs,
    this.slideDistance,
  });

  @override
  State<StaggeredEntrance> createState() => _StaggeredEntranceState();
}

class _StaggeredEntranceState extends State<StaggeredEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<Offset> _offset;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(vsync: this);

    final slide = widget.slideDistance ?? Tok.motion.entranceSlide;

    _opacity = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.6, curve: Curves.easeOut),
      ),
    );

    _offset = Tween<Offset>(
      begin: Offset(0, slide),
      end: Offset.zero,
    ).animate(_controller);

    // Delay based on index, then animate with spring
    final delayMs = widget.index * (widget.staggerMs ?? Tok.motion.staggerMs);
    Future.delayed(Duration(milliseconds: delayMs), () {
      if (!mounted) return;

      final spring = SpringDescription(
        mass: Tok.motion.entranceMass,
        stiffness: Tok.motion.entranceStiffness,
        damping: Tok.motion.entranceDamping,
      );

      _controller.animateWith(SpringSimulation(spring, 0, 1, 0));
    });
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
      builder: (context, child) {
        return Transform.translate(
          offset: _offset.value,
          child: Opacity(
            opacity: _opacity.value.clamp(0.0, 1.0),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// Convenience column that staggers all its children automatically.
class StaggeredColumn extends StatelessWidget {
  final List<Widget> children;
  final CrossAxisAlignment crossAxisAlignment;
  final MainAxisAlignment mainAxisAlignment;
  final MainAxisSize mainAxisSize;
  final int? staggerMs;
  final int startIndex;

  const StaggeredColumn({
    super.key,
    required this.children,
    this.crossAxisAlignment = CrossAxisAlignment.start,
    this.mainAxisAlignment = MainAxisAlignment.start,
    this.mainAxisSize = MainAxisSize.max,
    this.staggerMs,
    this.startIndex = 0,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: crossAxisAlignment,
      mainAxisAlignment: mainAxisAlignment,
      mainAxisSize: mainAxisSize,
      children: [
        for (int i = 0; i < children.length; i++)
          StaggeredEntrance(
            index: startIndex + i,
            staggerMs: staggerMs,
            child: children[i],
          ),
      ],
    );
  }
}
