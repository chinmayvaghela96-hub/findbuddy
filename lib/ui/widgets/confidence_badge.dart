// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — Confidence Badge                                               ║
// ║  Semantic badge for mode, layer, confidence, peer count              ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/material.dart';

import '../../core/theme/design_tokens.dart';

/// A compact, pill-shaped badge for status information.
///
/// Usage:
///   ConfidenceBadge(text: 'UWB', color: Tok.color.aligned)
///   ConfidenceBadge(text: '87%', color: Tok.color.primary)
class ConfidenceBadge extends StatelessWidget {
  final String text;
  final Color color;
  final IconData? icon;

  const ConfidenceBadge({
    super.key,
    required this.text,
    required this.color,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: Tok.spacing.badgeH,
        vertical: Tok.spacing.badgeV,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: Tok.radius.badge,
        border: Border.all(
          color: color.withValues(alpha: 0.25),
          width: 0.5,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 10, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            text,
            style: TextStyle(
              fontFamily: Tok.type.bodyFamily,
              fontSize: 10,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.2,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}


