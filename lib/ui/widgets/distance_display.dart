// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — Distance Display                                               ║
// ║  Typographic distance readout with floor indicator                    ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/material.dart';

import '../../core/theme/design_tokens.dart';

/// Large distance readout using JetBrains Mono for a technical, data-driven feel.
///
/// Displays:
///   - Distance in meters (large, monospace)
///   - Optional floor difference indicator
///   - Uncertainty indicator (± sigma)
class DistanceDisplay extends StatelessWidget {
  final double distanceM;
  final double? sigmaM;
  final int floorDifference;
  final bool hasTarget;

  const DistanceDisplay({
    super.key,
    required this.distanceM,
    this.sigmaM,
    this.floorDifference = 0,
    this.hasTarget = true,
  });

  @override
  Widget build(BuildContext context) {
    if (!hasTarget) {
      return Text(
        '—',
        style: Tok.type.monoLarge.copyWith(
          color: Tok.color.textMuted,
        ),
      );
    }

    final distText = distanceM < 100
        ? distanceM.toStringAsFixed(1)
        : distanceM.toStringAsFixed(0);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start, // Asymmetric — pinned left
      children: [
        // ── Main distance readout ──
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              distText,
              style: Tok.type.monoLarge,
            ),
            const SizedBox(width: 4),
            Text(
              'm',
              style: Tok.type.label.copyWith(
                color: Tok.color.textSecondary,
                fontSize: 16,
              ),
            ),
          ],
        ),

        // ── Uncertainty ──
        if (sigmaM != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '±${sigmaM!.toStringAsFixed(1)}m',
              style: Tok.type.mono.copyWith(
                color: Tok.color.textMuted,
                fontSize: 11,
              ),
            ),
          ),

        // ── Floor indicator ──
        if (floorDifference != 0)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: Tok.color.warning.withValues(alpha: 0.12),
                borderRadius: Tok.radius.badge,
                border: Border.all(
                  color: Tok.color.warning.withValues(alpha: 0.25),
                  width: 0.5,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    floorDifference > 0
                        ? Icons.arrow_upward_rounded
                        : Icons.arrow_downward_rounded,
                    size: 12,
                    color: Tok.color.warning,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '${floorDifference.abs()} floor${floorDifference.abs() > 1 ? "s" : ""} '
                    '${floorDifference > 0 ? "up" : "down"}',
                    style: TextStyle(
                      fontFamily: Tok.type.bodyFamily,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: Tok.color.warning,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}


