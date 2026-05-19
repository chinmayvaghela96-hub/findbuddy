// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — Status Card                                                    ║
// ║  Connection status in a liquid glass card with spring animation      ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/material.dart';

import '../../core/theme/design_tokens.dart';
import '../../rendering/spring_card.dart';
import 'liquid_glass_container.dart';

/// A spring-animated status card that slides in when a friend connects.
///
/// Wraps [SpringCard] with [LiquidGlassContainer] for depth.
class StatusCard extends StatelessWidget {
  final bool visible;
  final String title;
  final String subtitle;
  final Color accentColor;
  final IconData icon;
  final VoidCallback? onTap;

  const StatusCard({
    super.key,
    required this.visible,
    required this.title,
    required this.subtitle,
    required this.accentColor,
    required this.icon,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SpringCard(
      visible: visible,
      child: GestureDetector(
        onTap: onTap,
        child: LiquidGlassContainer(
          depth: LiquidGlassDepth.floating,
          padding: EdgeInsets.all(Tok.spacing.card),
          child: Row(
            children: [
              // ── Icon circle ──
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: accentColor.withValues(alpha: 0.3),
                    width: 0.5,
                  ),
                ),
                child: Icon(icon, size: 16, color: accentColor),
              ),
              const SizedBox(width: 12),

              // ── Text ──
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: Tok.type.heading.copyWith(fontSize: 14),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: Tok.type.bodyMedium.copyWith(fontSize: 12),
                    ),
                  ],
                ),
              ),

              // ── Chevron ──
              if (onTap != null)
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: Tok.color.textMuted,
                ),
            ],
          ),
        ),
      ),
    );
  }
}


