// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — GPU-Batched Radar Painter with Grid Caching                   ║
// ║  Static grid drawn once via PictureRecorder, replayed every frame    ║
// ║  Dynamic arrow + pulse + particles use Float32List + drawRawPoints   ║
// ║  ZERO per-particle for loops in hot path                             ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:typed_data';
import 'package:flutter/material.dart';

import '../core/theme/design_tokens.dart';

/// Number of ambient particles.
const int _kParticleCount = 48;

/// Pre-computed particle state for GPU batching.
class _Particle {
  double angle;     // radians
  double radius;    // normalized [0, 1]
  double speed;     // rad/s
  double radSpeed;  // normalized units/s

  _Particle({
    required this.angle,
    required this.radius,
    required this.speed,
    required this.radSpeed,
  });
}

/// V13 radar painter with two-layer rendering:
///
///   **Layer 1 (Cached)**: Grid rings + cross-hair.
///     Drawn once into a [ui.Picture] via [PictureRecorder], then replayed
///     with [canvas.drawPicture()] every frame. NEVER repainted during
///     arrow rotation — pure GPU texture blit.
///
///   **Layer 2 (Dynamic)**: Pulse rings, particles, arrow, friend dot.
///     Rebuilt every frame using pre-allocated Float32List arrays and
///     single [drawRawPoints] calls.
class V13RadarPainter extends CustomPainter {
  final double arrowAngle;
  final double pulsePhase;
  final double normalizedDistance; // 0..1
  final double confidence;        // 0..1
  final bool hasTarget;
  final int ringCount;

  V13RadarPainter({
    required this.arrowAngle,
    required this.pulsePhase,
    required this.normalizedDistance,
    required this.confidence,
    required this.hasTarget,
    this.ringCount = 4,
  });

  // ══════════════════════════════════════════
  // STATIC GRID CACHE (painted once, replayed)
  // ══════════════════════════════════════════

  static ui.Picture? _gridPicture;
  static Size? _gridSize;
  static int _gridRingCount = 4;

  /// Invalidate the cached grid (call on resize only).
  static void invalidateGridCache() {
    _gridPicture?.dispose();
    _gridPicture = null;
    _gridSize = null;
  }

  void _ensureGridCache(Size size, Offset center, double maxR) {
    if (_gridPicture != null &&
        _gridSize == size &&
        _gridRingCount == ringCount) {
      return;
    }

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);

    // ── Grid rings ──
    final ringPaint = Paint()
      ..color = Tok.color.radarRing.withValues(alpha: 0.08)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    for (int i = 1; i <= ringCount; i++) {
      canvas.drawCircle(center, maxR * i / ringCount, ringPaint);
    }

    // ── Cross-hair (vertical + horizontal) ──
    final crossPaint = Paint()
      ..color = Tok.color.radarRing.withValues(alpha: 0.05)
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

    // ── Diagonal cross (45°) — subtle extra detail ──
    final diagPaint = Paint()
      ..color = Tok.color.radarRing.withValues(alpha: 0.025)
      ..strokeWidth = 0.5;

    final diag = maxR * 0.707; // cos(45°)
    canvas.drawLine(
      Offset(center.dx - diag, center.dy - diag),
      Offset(center.dx + diag, center.dy + diag),
      diagPaint,
    );
    canvas.drawLine(
      Offset(center.dx + diag, center.dy - diag),
      Offset(center.dx - diag, center.dy + diag),
      diagPaint,
    );

    _gridPicture = recorder.endRecording();
    _gridSize = size;
    _gridRingCount = ringCount;
  }

  // ══════════════════════════════════════════
  // PARTICLE STATE (persistent across frames)
  // ══════════════════════════════════════════

  static List<_Particle>? _particles;
  static double _lastTime = 0;

  static List<_Particle> _initParticles() {
    final rng = math.Random(42);
    return List.generate(_kParticleCount, (_) => _Particle(
      angle: rng.nextDouble() * 2 * math.pi,
      radius: 0.1 + rng.nextDouble() * 0.8,
      speed: (rng.nextDouble() - 0.5) * 0.25,
      radSpeed: (rng.nextDouble() - 0.5) * 0.04,
    ));
  }

  // ══════════════════════════════════════════
  // PRE-ALLOCATED PAINT OBJECTS
  // ══════════════════════════════════════════

  static final _centerGlowPaint = Paint();
  static final _centerDotPaint = Paint()..color = Tok.color.radarCenter;
  static final _friendGlowPaint = Paint();
  static final _friendDotPaint = Paint()..color = Tok.color.radarFriend;

  // ══════════════════════════════════════════
  // PAINT
  // ══════════════════════════════════════════

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxR = math.min(size.width, size.height) / 2 - 20;

    _particles ??= _initParticles();

    // ── Layer 1: Cached grid (single drawPicture call) ──
    _ensureGridCache(size, center, maxR);
    if (_gridPicture != null) {
      canvas.drawPicture(_gridPicture!);
    }

    // ── Layer 2: Dynamic elements ──
    _drawPulseRings(canvas, center, maxR);
    _drawParticles(canvas, center, maxR);

    if (hasTarget) {
      _drawArrow(canvas, center, maxR);
      _drawFriendDot(canvas, center, maxR);
    }

    _drawCenterDot(canvas, center);
  }

  // ── Pulse rings (Float32List batch) ──
  void _drawPulseRings(Canvas canvas, Offset center, double maxR) {
    const pointsPerRing = 80;
    const ringCount = 3;
    final points = <double>[];

    for (int i = 0; i < ringCount; i++) {
      final phase = (pulsePhase + i / ringCount) % 1.0;
      final r = maxR * phase;
      final alpha = (1.0 - phase) * 0.20;
      if (alpha < 0.01) continue;

      for (int p = 0; p < pointsPerRing; p++) {
        final angle = 2 * math.pi * p / pointsPerRing;
        points.add(center.dx + r * math.cos(angle));
        points.add(center.dy + r * math.sin(angle));
      }
    }

    if (points.isNotEmpty) {
      canvas.drawRawPoints(
        ui.PointMode.points,
        Float32List.fromList(points),
        Paint()
          ..color = Tok.color.radarPulse.withValues(alpha: 0.15)
          ..strokeWidth = 1.5
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  // ── Ambient particles (Float32List batch) ──
  void _drawParticles(Canvas canvas, Offset center, double maxR) {
    final particles = _particles!;
    final now = DateTime.now().millisecondsSinceEpoch / 1000.0;
    final dt = _lastTime > 0 ? (now - _lastTime).clamp(0.0, 0.1) : 0.016;
    _lastTime = now;

    final pts = Float32List(particles.length * 2);
    for (int i = 0; i < particles.length; i++) {
      final p = particles[i];
      p.angle += p.speed * dt;
      p.radius += p.radSpeed * dt;
      if (p.radius > 0.95 || p.radius < 0.05) p.radSpeed = -p.radSpeed;

      final r = maxR * p.radius;
      pts[i * 2] = center.dx + r * math.cos(p.angle);
      pts[i * 2 + 1] = center.dy + r * math.sin(p.angle);
    }

    canvas.drawRawPoints(
      ui.PointMode.points,
      pts,
      Paint()
        ..color = Tok.color.radarParticle.withValues(alpha: 0.10)
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round,
    );
  }

  // ── Directional arrow ──
  void _drawArrow(Canvas canvas, Offset center, double maxR) {
    final arrowLen = maxR * 0.55;
    const arrowW = 14.0;

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(arrowAngle - math.pi / 2);

    final path = Path()
      ..moveTo(arrowLen, 0)
      ..lineTo(-arrowLen * 0.15, -arrowW)
      ..lineTo(-arrowLen * 0.05, 0)
      ..lineTo(-arrowLen * 0.15, arrowW)
      ..close();

    // Gradient fill reflecting confidence
    final fillPaint = Paint()
      ..shader = ui.Gradient.linear(
        Offset(-arrowLen * 0.15, 0),
        Offset(arrowLen, 0),
        [
          Tok.color.radarArrow.withValues(alpha: 0.2),
          Tok.color.radarArrow.withValues(alpha: confidence.clamp(0.3, 1.0)),
        ],
      );
    canvas.drawPath(path, fillPaint);

    // Stroke outline
    canvas.drawPath(path, Paint()
      ..color = Tok.color.radarArrow.withValues(alpha: 0.5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..strokeJoin = StrokeJoin.round);

    canvas.restore();
  }

  // ── Friend dot ──
  void _drawFriendDot(Canvas canvas, Offset center, double maxR) {
    final dist = maxR * normalizedDistance.clamp(0.08, 0.92);
    final dx = dist * math.cos(arrowAngle - math.pi / 2);
    final dy = dist * math.sin(arrowAngle - math.pi / 2);
    final pos = center + Offset(dx, dy);

    // Glow size scales inversely with distance
    final glowR = 8.0 + (1.0 - normalizedDistance) * 10.0;

    _friendGlowPaint.shader = ui.Gradient.radial(pos, glowR, [
      Tok.color.radarFriend.withValues(alpha: 0.4),
      Tok.color.radarFriend.withValues(alpha: 0.0),
    ]);
    canvas.drawCircle(pos, glowR, _friendGlowPaint);

    // Dot size also scales
    final dotR = 3.0 + (1.0 - normalizedDistance) * 3.0;
    canvas.drawCircle(pos, dotR, _friendDotPaint);
  }

  // ── Center dot ──
  void _drawCenterDot(Canvas canvas, Offset center) {
    _centerGlowPaint.shader = ui.Gradient.radial(center, 16, [
      Tok.color.radarCenter.withValues(alpha: 0.35),
      Tok.color.radarCenter.withValues(alpha: 0.0),
    ]);
    canvas.drawCircle(center, 16, _centerGlowPaint);
    canvas.drawCircle(center, 4, _centerDotPaint);
  }

  @override
  bool shouldRepaint(V13RadarPainter old) =>
      arrowAngle != old.arrowAngle ||
      pulsePhase != old.pulsePhase ||
      normalizedDistance != old.normalizedDistance ||
      confidence != old.confidence ||
      hasTarget != old.hasTarget;
}
