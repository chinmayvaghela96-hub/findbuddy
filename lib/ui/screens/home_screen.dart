// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V14 — Home Screen                                                    ║
// ║  Staggered spring entrance, asymmetric layout, liquid glass actions   ║
// ║  Grain overlay + gradient mesh background                             ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/theme/design_tokens.dart';
import '../../ui/widgets/liquid_glass_container.dart';
import '../../rendering/staggered_entrance.dart';
import '../../rendering/breathing_glow.dart';
import '../../rendering/gradient_mesh_bg.dart';
import '../../rendering/grain_overlay.dart';

class V14HomeScreen extends StatefulWidget {
  const V14HomeScreen({super.key});

  @override
  State<V14HomeScreen> createState() => _V14HomeScreenState();
}

class _V14HomeScreenState extends State<V14HomeScreen> {

  Future<void> _openFeedback() async {
    final uri = Uri(
      scheme: 'mailto',
      path: 'chinmayvaghela99@gmail.com',
      queryParameters: {
        'subject': 'Find My Friend — Feedback',
        'body': 'Device:\nIssue:\nSteps:\n',
      },
    );
    try {
      await launchUrl(uri);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Couldn\'t open email app.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Tok.color.base,
      body: GrainOverlay(
        child: Stack(
          children: [
            const Positioned.fill(child: GradientMeshBg()),
            SafeArea(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: Tok.spacing.screenH + 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 44),

                    // ── 0: Top bar (logo + offline badge) ──
                    StaggeredEntrance(
                      index: 0,
                      child: Row(
                        children: [
                          Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: Tok.color.raised,
                              borderRadius: Tok.radius.card,
                              border: Border.all(
                                color: Tok.color.border,
                                width: 0.5,
                              ),
                            ),
                            child: Icon(
                              Icons.radar_rounded,
                              color: Tok.color.primary,
                              size: 18,
                            ),
                          ),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: Tok.color.raised,
                              borderRadius: Tok.radius.badge,
                              border: Border.all(
                                color: Tok.color.border,
                                width: 0.5,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                BreathingGlow(
                                  child: Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: Tok.color.aligned,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'Offline-ready',
                                  style: Tok.type.label.copyWith(
                                    fontSize: 10,
                                    letterSpacing: 0.5,
                                    color: Tok.color.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 48),

                    // ── 1: Title ──
                    StaggeredEntrance(
                      index: 1,
                      child: Text(
                        'Find\nYour Friend',
                        style: Tok.type.displayLarge,
                      ),
                    ),

                    const SizedBox(height: 12),

                    // ── 2: Subtitle ──
                    StaggeredEntrance(
                      index: 2,
                      child: Text(
                        'Locate friends nearby without internet.\nBluetooth, WiFi Direct, and GPS — all offline.',
                        style: Tok.type.bodyMedium.copyWith(
                          color: Tok.color.textSecondary,
                          height: 1.6,
                        ),
                      ),
                    ),

                    const SizedBox(height: 24),

                    // ── 3: Privacy banner ──
                    StaggeredEntrance(
                      index: 3,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 11,
                        ),
                        decoration: BoxDecoration(
                          color: Tok.color.primary.withValues(alpha: 0.04),
                          borderRadius: Tok.radius.button,
                          border: Border.all(
                            color: Tok.color.primary.withValues(alpha: 0.10),
                            width: 0.5,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.shield_outlined,
                              color: Tok.color.primary.withValues(alpha: 0.5),
                              size: 14,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Your location never leaves this device. Zero servers. Zero tracking.',
                                style: Tok.type.bodyMedium.copyWith(
                                  fontSize: 11,
                                  color: Tok.color.textMuted,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    const Spacer(),

                    // ── 4: Feature badges ──
                    StaggeredEntrance(
                      index: 4,
                      child: Row(
                        children: [
                          _FeatureChip(
                            icon: Icons.bluetooth_rounded,
                            label: 'BLE',
                            color: Tok.color.aligned,
                          ),
                          const SizedBox(width: 8),
                          _FeatureChip(
                            icon: Icons.wifi_rounded,
                            label: 'WiFi Direct',
                            color: Tok.color.primary,
                          ),
                          const SizedBox(width: 8),
                          _FeatureChip(
                            icon: Icons.gps_fixed_rounded,
                            label: 'GPS',
                            color: Tok.color.warning,
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 20),

                    // ── 5: Create Room button ──
                    StaggeredEntrance(
                      index: 5,
                      child: _ActionCard(
                        label: 'Create Room',
                        sublabel: 'Generate a code for your friend',
                        icon: Icons.add_circle_outline_rounded,
                        isPrimary: true,
                        onTap: () => Navigator.pushNamed(context, '/host'),
                      ),
                    ),

                    const SizedBox(height: 10),

                    // ── 6: Join Room button ──
                    StaggeredEntrance(
                      index: 6,
                      child: _ActionCard(
                        label: 'Join Room',
                        sublabel: 'Enter a code or scan QR',
                        icon: Icons.qr_code_scanner_rounded,
                        isPrimary: false,
                        onTap: () => Navigator.pushNamed(context, '/join'),
                      ),
                    ),

                    const SizedBox(height: 20),

                    // ── 7: Footer ──
                    StaggeredEntrance(
                      index: 7,
                      child: Center(
                        child: TextButton.icon(
                          onPressed: _openFeedback,
                          icon: Icon(
                            Icons.feedback_outlined,
                            size: 13,
                            color: Tok.color.textMuted,
                          ),
                          label: Text(
                            'Report Issue',
                            style: Tok.type.label.copyWith(
                              fontSize: 11,
                              color: Tok.color.textMuted,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ),
                    ),

                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════
// INTERNAL WIDGETS
// ══════════════════════════════════════════

class _FeatureChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const _FeatureChip({
    required this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: Tok.radius.badge,
        border: Border.all(color: color.withValues(alpha: 0.2), width: 0.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 12),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontFamily: Tok.type.bodyFamily,
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  final String label;
  final String sublabel;
  final IconData icon;
  final bool isPrimary;
  final VoidCallback onTap;

  const _ActionCard({
    required this.label,
    required this.sublabel,
    required this.icon,
    required this.isPrimary,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: LiquidGlassContainer(
        depth: isPrimary ? LiquidGlassDepth.floating : LiquidGlassDepth.workspace,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: isPrimary
                    ? Tok.color.primary.withValues(alpha: 0.12)
                    : Tok.color.raised,
                borderRadius: Tok.radius.button,
                border: Border.all(
                  color: isPrimary
                      ? Tok.color.primary.withValues(alpha: 0.25)
                      : Tok.color.border,
                  width: 0.5,
                ),
              ),
              child: Icon(
                icon,
                color: isPrimary ? Tok.color.primary : Tok.color.textSecondary,
                size: 18,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: Tok.type.heading.copyWith(fontSize: 15),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    sublabel,
                    style: Tok.type.bodyMedium.copyWith(
                      fontSize: 12,
                      color: Tok.color.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.arrow_forward_ios_rounded,
              size: 14,
              color: Tok.color.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}


