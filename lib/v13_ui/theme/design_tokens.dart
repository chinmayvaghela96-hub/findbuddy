// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V14 — Design Tokens                                                  ║
// ║  OKLCH-inspired semantic palette, spacing, radius, elevation          ║
// ║  Zero hardcoded primitives in widget code                             ║
// ║  + Grain, gradient mesh, motion, feedback tokens                      ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/material.dart';

// ══════════════════════════════════════════
// COLOR TOKENS — Tinted neutrals + sharp accents
// ══════════════════════════════════════════

/// Semantic color system. Every color used in V14 flows through here.
/// Named by _role_, not by hue. Widgets reference `Tok.color.base`,
/// never `Color(0xFF0A0D14)`.
class TokColor {
  // ── Surfaces (tinted blue-black) ──
  final Color base       = const Color(0xFF0A0D14);
  final Color raised     = const Color(0xFF12151E);
  final Color overlay    = const Color(0xD91A1E2A); // 85% opacity
  final Color depressed  = const Color(0xFF070910);

  // ── Borders ──
  final Color border       = const Color(0xFF1E2233);
  final Color borderSubtle = const Color(0x40151822); // 25% opacity

  // ── Accent ──
  final Color primary  = const Color(0xFF00E5FF); // electric cyan
  final Color aligned  = const Color(0xFF00FFB2); // mint — "you are on target"
  final Color warning  = const Color(0xFFFFB020); // amber
  final Color danger   = const Color(0xFFFF6B6B); // coral
  final Color info     = const Color(0xFF7B93DB); // muted periwinkle

  // ── Semantic feedback aliases ──
  Color get feedbackSuccess => aligned;
  Color get feedbackError   => danger;
  Color get feedbackWarning => warning;
  Color get feedbackInfo    => info;

  // ── Text ──
  final Color textPrimary   = const Color(0xFFF0F0F5);
  final Color textSecondary = const Color(0xFF8B90A0);
  final Color textMuted     = const Color(0xFF525568);

  // ── Radar-specific ──
  final Color radarRing     = const Color(0xFF1A237E);
  final Color radarPulse    = const Color(0xFF00E5FF);
  final Color radarArrow    = const Color(0xFF00E5FF);
  final Color radarFriend   = const Color(0xFF00FFB2);
  final Color radarCenter   = const Color(0xFF00E5FF);
  final Color radarParticle = const Color(0xFF00E5FF);

  const TokColor();
}

// ══════════════════════════════════════════
// SPACING TOKENS
// ══════════════════════════════════════════

class TokSpacing {
  // ── Component-level ──
  final double radar   = 20.0;  // padding around radar canvas
  final double badge   = 8.0;   // gap between badges
  final double badgeH  = 10.0;  // horizontal padding inside badge
  final double badgeV  = 5.0;   // vertical padding inside badge
  final double card    = 16.0;  // internal card padding
  final double cardGap = 12.0;  // gap between stacked cards

  // ── Section-level ──
  final double section    = 24.0;
  final double sectionSm  = 16.0;
  final double sectionLg  = 40.0;

  // ── Screen-level ──
  final double screenH = 20.0;  // horizontal screen margin
  final double screenV = 16.0;  // vertical screen margin

  const TokSpacing();
}

// ══════════════════════════════════════════
// RADIUS TOKENS — Intentionally asymmetric
// ══════════════════════════════════════════

class TokRadius {
  /// Asymmetric card radius — sharp bottom-left, rounded elsewhere.
  /// Creates a subtle "cut" that feels intentional, not generated.
  final BorderRadius card = const BorderRadius.only(
    topLeft: Radius.circular(16),
    topRight: Radius.circular(16),
    bottomLeft: Radius.circular(4),
    bottomRight: Radius.circular(16),
  );

  /// Full pill for badges
  final BorderRadius badge = const BorderRadius.all(Radius.circular(100));

  /// Overlay / glass panels
  final BorderRadius overlay = const BorderRadius.all(Radius.circular(20));

  /// Button
  final BorderRadius button = const BorderRadius.all(Radius.circular(12));

  /// Input field
  final BorderRadius input = const BorderRadius.all(Radius.circular(14));

  const TokRadius();
}

// ══════════════════════════════════════════
// ELEVATION / GLASS TOKENS
// ══════════════════════════════════════════

class TokElevation {
  /// Backdrop blur sigma for glass containers
  final double glassBlur     = 16.0;
  final double glassBlurHigh = 24.0;

  /// Shadow configs
  final List<BoxShadow> cardShadow = const [
    BoxShadow(
      color: Color(0x40000000),
      blurRadius: 24,
      offset: Offset(0, 8),
      spreadRadius: -4,
    ),
  ];

  final List<BoxShadow> glowShadow = const [
    BoxShadow(
      color: Color(0x3000E5FF),
      blurRadius: 32,
      spreadRadius: -8,
    ),
  ];

  const TokElevation();
}

// ══════════════════════════════════════════
// ANIMATION / MOTION TOKENS
// ══════════════════════════════════════════

class TokAnim {
  /// Arrow slerp smoothing factor (0.0–1.0, lower = smoother)
  final double arrowK       = 0.12;

  /// Distance smoothing factor
  final double distanceK    = 0.08;

  /// Confidence smoothing factor
  final double confidenceK  = 0.10;

  /// Pulse duration range (ms)
  final int pulseMinMs = 600;
  final int pulseMaxMs = 4000;

  /// Spring card parameters
  final double springStiffness = 300.0;
  final double springDamping   = 22.0;
  final double springMass      = 1.0;

  /// Shimmer sweep duration (ms)
  final int shimmerMs = 1800;

  const TokAnim();
}

/// Motion tokens for staggered entrances, page transitions, reveals.
class TokMotion {
  /// Stagger delay between sequential elements (ms)
  final int staggerMs = 80;

  /// Badge stagger (faster, lighter elements)
  final int badgeStaggerMs = 40;

  /// Entrance spring parameters (slightly underdamped)
  final double entranceStiffness = 280.0;
  final double entranceDamping   = 20.0;
  final double entranceMass      = 1.0;

  /// Entrance slide offset (logical pixels)
  final double entranceSlide = 24.0;

  /// Page transition duration (ms)
  final int pageTransitionMs = 340;

  /// Splash minimum display time (ms) — perception of quality
  final int splashMinMs = 1800;

  /// Breathing glow period (ms)
  final int breathingMs = 2000;

  /// Expand/collapse duration (ms)
  final int expandMs = 300;

  const TokMotion();
}

// ══════════════════════════════════════════
// GRAIN TOKENS — Subtle film grain overlay
// ══════════════════════════════════════════

class TokGrain {
  /// Grain opacity (0.015–0.03 = barely perceptible, adds depth)
  final double opacity = 0.02;

  /// Grain density scale (lower = finer grain)
  final double scale = 1.5;

  /// Whether grain is enabled (disable on low-end devices)
  final bool enabled = true;

  const TokGrain();
}

// ══════════════════════════════════════════
// GRADIENT MESH TOKENS — Background depth
// ══════════════════════════════════════════

class TokGradientMesh {
  /// Primary accent gradient opacity (ultra-subtle)
  final double primaryOpacity = 0.025;

  /// Secondary accent gradient opacity
  final double secondaryOpacity = 0.018;

  /// Drift animation cycle duration (ms)
  final int driftCycleMs = 30000;

  /// Gradient radius as fraction of screen diagonal
  final double radiusFraction = 0.6;

  const TokGradientMesh();
}

// ══════════════════════════════════════════
// TYPOGRAPHY TOKENS
// ══════════════════════════════════════════

class TokType {
  /// Display: Sora — geometric, characterful
  final String displayFamily = 'Sora';

  /// Body: DM Sans — refined, readable
  final String bodyFamily = 'DMSans';

  /// Data/mono: JetBrains Mono — technical readout
  final String monoFamily = 'JetBrainsMono';

  // ── Pre-built styles ──

  TextStyle get displayLarge => TextStyle(
    fontFamily: displayFamily,
    fontSize: 48,
    fontWeight: FontWeight.w300,
    letterSpacing: -1.5,
    height: 1.1,
    color: const Color(0xFFF0F0F5),
  );

  TextStyle get displayMedium => TextStyle(
    fontFamily: displayFamily,
    fontSize: 28,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.5,
    height: 1.2,
    color: const Color(0xFFF0F0F5),
  );

  TextStyle get heading => TextStyle(
    fontFamily: displayFamily,
    fontSize: 18,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.3,
    color: const Color(0xFFF0F0F5),
  );

  TextStyle get bodyLarge => TextStyle(
    fontFamily: bodyFamily,
    fontSize: 16,
    fontWeight: FontWeight.w400,
    height: 1.5,
    color: const Color(0xFFF0F0F5),
  );

  TextStyle get bodyMedium => TextStyle(
    fontFamily: bodyFamily,
    fontSize: 14,
    fontWeight: FontWeight.w400,
    height: 1.5,
    color: const Color(0xFF8B90A0),
  );

  TextStyle get label => TextStyle(
    fontFamily: bodyFamily,
    fontSize: 11,
    fontWeight: FontWeight.w600,
    letterSpacing: 1.5,
    color: const Color(0xFF8B90A0),
  );

  TextStyle get mono => TextStyle(
    fontFamily: monoFamily,
    fontSize: 13,
    fontWeight: FontWeight.w500,
    letterSpacing: 0.5,
    color: const Color(0xFF8B90A0),
  );

  TextStyle get monoLarge => TextStyle(
    fontFamily: monoFamily,
    fontSize: 44,
    fontWeight: FontWeight.w400,
    letterSpacing: -1.0,
    height: 1.0,
    color: const Color(0xFFF0F0F5),
  );

  /// Chat message style
  TextStyle get chatBody => TextStyle(
    fontFamily: bodyFamily,
    fontSize: 15,
    fontWeight: FontWeight.w400,
    height: 1.45,
    color: const Color(0xFFF0F0F5),
  );

  /// Chat timestamp style
  TextStyle get chatMeta => TextStyle(
    fontFamily: bodyFamily,
    fontSize: 10,
    fontWeight: FontWeight.w400,
    color: const Color(0xFF525568),
  );

  const TokType();
}

// ══════════════════════════════════════════
// MASTER ACCESS — Single import point
// ══════════════════════════════════════════

/// Usage: `Tok.color.primary`, `Tok.spacing.radar`, `Tok.type.displayLarge`
class Tok {
  static const color     = TokColor();
  static const spacing   = TokSpacing();
  static const radius    = TokRadius();
  static const elevation = TokElevation();
  static const anim      = TokAnim();
  static const motion    = TokMotion();
  static const grain     = TokGrain();
  static const gradient  = TokGradientMesh();
  static const type      = TokType();

  Tok._();
}
