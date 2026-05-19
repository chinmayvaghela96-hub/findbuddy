// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V14 — Bento Box Status Dashboard                                     ║
// ║  Modular grid of engine metrics: distance, confidence, FGO, mesh     ║
// ║  Staggered entrance, liquid glass cells, spring-expand on tap        ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/material.dart';

import '../../v13_ui/theme/design_tokens.dart';
import '../../v13_ui/widgets/liquid_glass_container.dart';
import '../../v10_engine/v10_engine.dart';
import '../../v10_engine/sensors/ranging_pipeline.dart';
import '../animations/staggered_entrance.dart';
import '../effects/grain_overlay.dart';

class V14BentoDashboard extends StatelessWidget {
  final V10EngineOutput? output;

  const V14BentoDashboard({super.key, this.output});

  @override
  Widget build(BuildContext context) {
    final out = output;

    return Scaffold(
      backgroundColor: Tok.color.base,
      body: GrainOverlay(
        child: SafeArea(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: Tok.spacing.screenH),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 16),

                // ── Top bar ──
                Row(
                  children: [
                    GestureDetector(
                      onTap: () => Navigator.pop(context),
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: Tok.color.raised,
                          borderRadius: Tok.radius.button,
                          border: Border.all(
                            color: Tok.color.border,
                            width: 0.5,
                          ),
                        ),
                        child: Icon(
                          Icons.arrow_back_ios_new_rounded,
                          color: Tok.color.textSecondary,
                          size: 14,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text('System Status', style: Tok.type.heading),
                  ],
                ),

                const SizedBox(height: 20),

                // ── Bento Grid ──
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        // Row 1: Distance (wide) + Confidence
                        Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: StaggeredEntrance(
                                index: 0,
                                child: _BentoCell(
                                  title: 'DISTANCE',
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.baseline,
                                    textBaseline: TextBaseline.alphabetic,
                                    children: [
                                      Text(
                                        out != null
                                            ? out.distanceM.toStringAsFixed(1)
                                            : '—',
                                        style: Tok.type.monoLarge.copyWith(
                                          fontSize: 36,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        'm',
                                        style: Tok.type.label.copyWith(
                                          fontSize: 14,
                                          color: Tok.color.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: StaggeredEntrance(
                                index: 1,
                                child: _BentoCell(
                                  title: 'CONFIDENCE',
                                  child: Text(
                                    out != null
                                        ? '${(out.confidence * 100).toInt()}%'
                                        : '—',
                                    style: Tok.type.monoLarge.copyWith(
                                      fontSize: 28,
                                      color: out != null
                                          ? _confColor(out.confidence)
                                          : Tok.color.textMuted,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),

                        // Row 2: Ranging Layer + FGO Status
                        Row(
                          children: [
                            Expanded(
                              child: StaggeredEntrance(
                                index: 2,
                                child: _BentoCell(
                                  title: 'RANGING',
                                  child: _RangingIndicator(
                                    layer: out?.rangingLayer,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: StaggeredEntrance(
                                index: 3,
                                child: _BentoCell(
                                  title: 'FGO SOLVER',
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Container(
                                            width: 6,
                                            height: 6,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color:
                                                  out?.fgoConverged == true
                                                      ? Tok.color.aligned
                                                      : Tok.color.warning,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            out?.fgoConverged == true
                                                ? 'Converged'
                                                : 'Solving',
                                            style: Tok.type.mono.copyWith(
                                              fontSize: 12,
                                              color: Tok.color.textPrimary,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        out != null
                                            ? '${out.fgoIterations} iter · ${out.fgoComputeTime.inMilliseconds}ms'
                                            : '—',
                                        style: Tok.type.mono.copyWith(
                                          fontSize: 10,
                                          color: Tok.color.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),

                        // Row 3: Steps + ZUPT + Peers
                        Row(
                          children: [
                            Expanded(
                              child: StaggeredEntrance(
                                index: 4,
                                child: _BentoCell(
                                  title: 'STEPS',
                                  compact: true,
                                  child: Text(
                                    out != null ? '${out.stepCount}' : '—',
                                    style: Tok.type.mono.copyWith(
                                      fontSize: 20,
                                      color: Tok.color.textPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: StaggeredEntrance(
                                index: 5,
                                child: _BentoCell(
                                  title: 'ZUPT',
                                  compact: true,
                                  child: Icon(
                                    out?.isZupt == true
                                        ? Icons.pause_circle_rounded
                                        : Icons.directions_walk_rounded,
                                    color: out?.isZupt == true
                                        ? Tok.color.warning
                                        : Tok.color.aligned,
                                    size: 22,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: StaggeredEntrance(
                                index: 6,
                                child: _BentoCell(
                                  title: 'PEERS',
                                  compact: true,
                                  child: Text(
                                    out != null ? '${out.peerCount}' : '—',
                                    style: Tok.type.mono.copyWith(
                                      fontSize: 20,
                                      color: Tok.color.textPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),

                        // Row 4: Edge Cases (full width)
                        if (out != null && out.activeEdgeCases.isNotEmpty)
                          StaggeredEntrance(
                            index: 7,
                            child: _BentoCell(
                              title: 'EDGE CASES',
                              accentColor: Tok.color.warning,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: out.activeEdgeCases
                                    .map(
                                      (e) => Padding(
                                        padding:
                                            const EdgeInsets.only(bottom: 4),
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.warning_amber_rounded,
                                              color: Tok.color.warning,
                                              size: 14,
                                            ),
                                            const SizedBox(width: 6),
                                            Expanded(
                                              child: Text(
                                                e.message,
                                                style: Tok.type.bodyMedium
                                                    .copyWith(
                                                      fontSize: 12,
                                                      color: Tok
                                                          .color.textSecondary,
                                                    ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    )
                                    .toList(),
                              ),
                            ),
                          ),

                        // Row 5: Status message
                        if (out != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: StaggeredEntrance(
                              index: 8,
                              child: _BentoCell(
                                title: 'STATUS',
                                child: Text(
                                  out.statusMessage,
                                  style: Tok.type.bodyMedium.copyWith(
                                    fontSize: 13,
                                    color: Tok.color.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          ),

                        const SizedBox(height: 24),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Color _confColor(double c) {
    if (c > 0.7) return Tok.color.aligned;
    if (c > 0.4) return Tok.color.warning;
    return Tok.color.danger;
  }
}

// ══════════════════════════════════════════
// BENTO CELL
// ══════════════════════════════════════════

class _BentoCell extends StatelessWidget {
  final String title;
  final Widget child;
  final bool compact;
  final Color? accentColor;

  const _BentoCell({
    required this.title,
    required this.child,
    this.compact = false,
    this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    return LiquidGlassContainer(
      depth: LiquidGlassDepth.background,
      padding: EdgeInsets.all(compact ? 12 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: Tok.type.label.copyWith(
              fontSize: 9,
              letterSpacing: 1.5,
              color: accentColor ?? Tok.color.textMuted,
            ),
          ),
          SizedBox(height: compact ? 8 : 12),
          child,
        ],
      ),
    );
  }
}

class _RangingIndicator extends StatelessWidget {
  final RangingLayer? layer;
  const _RangingIndicator({this.layer});

  @override
  Widget build(BuildContext context) {
    final label = switch (layer) {
      RangingLayer.uwb => 'UWB',
      RangingLayer.advancedRf => 'RF',
      RangingLayer.visualFusion => 'Visual',
      RangingLayer.rssiFallback => 'RSSI',
      null => '—',
    };

    final color = switch (layer) {
      RangingLayer.uwb => Tok.color.aligned,
      RangingLayer.advancedRf => Tok.color.primary,
      RangingLayer.visualFusion => Tok.color.info,
      RangingLayer.rssiFallback => Tok.color.warning,
      null => Tok.color.textMuted,
    };

    return Row(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: Tok.radius.badge,
            border: Border.all(color: color.withValues(alpha: 0.25), width: 0.5),
          ),
          child: Text(
            label,
            style: Tok.type.label.copyWith(
              fontSize: 11,
              color: color,
              letterSpacing: 1,
            ),
          ),
        ),
      ],
    );
  }
}
