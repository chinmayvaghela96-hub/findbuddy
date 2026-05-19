// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — Liquid Glass Container                                         ║
// ║  Translucent layered container with backdrop blur                     ║
// ║  Conveys depth hierarchy: background → workspace → floating actions  ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:ui';
import 'package:flutter/material.dart';

import '../../core/theme/design_tokens.dart';

/// A container with frosted-glass effect for premium depth layering.
///
/// Uses [BackdropFilter] with [ImageFilter.blur] and a tinted overlay
/// to create a translucent "liquid glass" appearance.
///
/// Three depth levels:
///   - [LiquidGlassDepth.background] — subtle blur, minimal tint
///   - [LiquidGlassDepth.workspace]  — moderate blur, visible tint
///   - [LiquidGlassDepth.floating]   — heavy blur, strong tint + shadow
class LiquidGlassContainer extends StatelessWidget {
  final Widget child;
  final LiquidGlassDepth depth;
  final EdgeInsetsGeometry? padding;
  final BorderRadius? borderRadius;
  final Color? tintOverride;

  const LiquidGlassContainer({
    super.key,
    required this.child,
    this.depth = LiquidGlassDepth.workspace,
    this.padding,
    this.borderRadius,
    this.tintOverride,
  });

  @override
  Widget build(BuildContext context) {
    final config = _configFor(depth);
    final radius = borderRadius ?? Tok.radius.card;

    return Container(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: config.shadow,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(
            sigmaX: config.blur,
            sigmaY: config.blur,
          ),
          child: Container(
            padding: padding ?? EdgeInsets.all(Tok.spacing.card),
            decoration: BoxDecoration(
              color: tintOverride ?? config.tint,
              borderRadius: radius,
              border: Border.all(
                color: config.borderColor,
                width: 0.5,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }

  static _GlassConfig _configFor(LiquidGlassDepth depth) {
    switch (depth) {
      case LiquidGlassDepth.background:
        return _GlassConfig(
          blur: 8.0,
          tint: Tok.color.raised.withValues(alpha: 0.6),
          borderColor: Tok.color.border.withValues(alpha: 0.2),
          shadow: null,
        );
      case LiquidGlassDepth.workspace:
        return _GlassConfig(
          blur: Tok.elevation.glassBlur,
          tint: Tok.color.overlay,
          borderColor: Tok.color.border.withValues(alpha: 0.3),
          shadow: Tok.elevation.cardShadow,
        );
      case LiquidGlassDepth.floating:
        return _GlassConfig(
          blur: Tok.elevation.glassBlurHigh,
          tint: Tok.color.raised.withValues(alpha: 0.9),
          borderColor: Tok.color.primary.withValues(alpha: 0.12),
          shadow: Tok.elevation.glowShadow,
        );
    }
  }
}

enum LiquidGlassDepth { background, workspace, floating }

class _GlassConfig {
  final double blur;
  final Color tint;
  final Color borderColor;
  final List<BoxShadow>? shadow;

  const _GlassConfig({
    required this.blur,
    required this.tint,
    required this.borderColor,
    this.shadow,
  });
}


