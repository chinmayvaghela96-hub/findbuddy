// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V14 — Host Screen                                                    ║
// ║  Progressive disclosure: room code hero, QR behind tap-to-reveal     ║
// ║  Broadcasting pulse, liquid glass code display                        ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../main.dart';
import '../../core/theme/design_tokens.dart';
import '../../ui/widgets/liquid_glass_container.dart';
import '../../rendering/staggered_entrance.dart';
import '../../rendering/breathing_glow.dart';
import '../../rendering/grain_overlay.dart';

class V14HostScreen extends StatefulWidget {
  const V14HostScreen({super.key});

  @override
  State<V14HostScreen> createState() => _V14HostScreenState();
}

class _V14HostScreenState extends State<V14HostScreen>
    with TickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  late String _roomCode;
  final _nameCtrl = TextEditingController(text: 'Host');
  bool _nearbyActive = false;
  bool _qrExpanded = false;

  @override
  void initState() {
    super.initState();
    _roomCode = RoomSession.generate();
    SharedBleState.setRoom(_roomCode, 'Host');

    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2500),
    )..repeat();

    _initNearby();
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _initNearby() async {
    final ok = await PermHelper.nearby(context);
    if (!ok || !mounted) return;
    final name = _nameCtrl.text.trim().isEmpty ? 'Host' : _nameCtrl.text.trim();
    await NearbyManager.startAdvertising(
      name, _roomCode, SharedBleState.pairedDeviceId ?? '',
    );
    if (mounted) setState(() => _nearbyActive = true);
  }

  void _goToChat() {
    final name = _nameCtrl.text.trim().isEmpty ? 'Host' : _nameCtrl.text.trim();
    SharedBleState.setRoom(_roomCode, name);
    Navigator.pushReplacementNamed(context, '/chat', arguments: {
      'roomCode': _roomCode,
      'role': 'host',
      'displayName': name,
    });
  }

  void _copyCode() {
    Clipboard.setData(ClipboardData(text: _roomCode));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Copied — share this with your friend',
          style: Tok.type.bodyMedium.copyWith(color: Tok.color.textPrimary),
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Tok.color.base,
      body: GrainOverlay(
        child: SafeArea(
          child: Column(
            children: [
              // ── Top bar ──
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: Tok.spacing.screenH,
                  vertical: 14,
                ),
                child: Row(
                  children: [
                    _BackButton(onTap: () {
                      NearbyManager.stopAll();
                      Navigator.pop(context);
                    }),
                    const Spacer(),
                    _StatusPill(
                      label: _nearbyActive ? 'Broadcasting' : 'Ready',
                      active: _nearbyActive,
                    ),
                  ],
                ),
              ),

              Expanded(
                child: SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                    horizontal: Tok.spacing.screenH + 4,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 8),

                      // ── 0: Title ──
                      StaggeredEntrance(
                        index: 0,
                        child: Text(
                          'Your Room',
                          style: Tok.type.displayMedium,
                        ),
                      ),
                      const SizedBox(height: 4),
                      StaggeredEntrance(
                        index: 1,
                        child: Text(
                          _nearbyActive
                              ? 'Waiting for your friend to enter the code'
                              : 'Share this code with your friend',
                          style: Tok.type.bodyMedium.copyWith(
                            color: Tok.color.textMuted,
                          ),
                        ),
                      ),

                      const SizedBox(height: 32),

                      // ── 2: Pulse indicator ──
                      StaggeredEntrance(
                        index: 2,
                        child: Center(
                          child: AnimatedBuilder(
                            animation: _pulseCtrl,
                            builder: (_, __) {
                              return Stack(
                                alignment: Alignment.center,
                                children: [
                                  // Outer pulse ring
                                  Container(
                                    width: 90 + 20 * _pulseCtrl.value,
                                    height: 90 + 20 * _pulseCtrl.value,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Tok.color.primary.withValues(
                                          alpha: 0.15 * (1 - _pulseCtrl.value),
                                        ),
                                        width: 1,
                                      ),
                                    ),
                                  ),
                                  // Inner icon
                                  Container(
                                    width: 72,
                                    height: 72,
                                    decoration: BoxDecoration(
                                      color: Tok.color.primary.withValues(alpha: 0.08),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Tok.color.primary.withValues(alpha: 0.25),
                                        width: 1,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: Tok.color.primary.withValues(alpha: 0.15),
                                          blurRadius: 24,
                                          spreadRadius: 4,
                                        ),
                                      ],
                                    ),
                                    child: Icon(
                                      Icons.wifi_tethering_rounded,
                                      color: Tok.color.primary,
                                      size: 30,
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),

                      const SizedBox(height: 32),

                      // ── 3: Name field ──
                      StaggeredEntrance(
                        index: 3,
                        child: TextField(
                          controller: _nameCtrl,
                          style: Tok.type.bodyLarge.copyWith(
                            color: Tok.color.textPrimary,
                          ),
                          decoration: InputDecoration(
                            hintText: 'Your display name',
                            prefixIcon: Icon(
                              Icons.person_outline_rounded,
                              color: Tok.color.textMuted,
                              size: 18,
                            ),
                          ),
                        ),
                      ),

                      const SizedBox(height: 16),

                      // ── 4: Room code card ──
                      StaggeredEntrance(
                        index: 4,
                        child: GestureDetector(
                          onTap: _copyCode,
                          child: LiquidGlassContainer(
                            depth: LiquidGlassDepth.floating,
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'ROOM CODE',
                                  style: Tok.type.label.copyWith(
                                    color: Tok.color.textMuted,
                                    letterSpacing: 1.5,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    Text(
                                      _roomCode,
                                      style: Tok.type.monoLarge.copyWith(
                                        fontSize: 36,
                                        letterSpacing: 4,
                                      ),
                                    ),
                                    const Spacer(),
                                    Icon(
                                      Icons.copy_rounded,
                                      color: Tok.color.textMuted.withValues(alpha: 0.5),
                                      size: 16,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),

                      const SizedBox(height: 16),

                      // ── 5: QR reveal (progressive disclosure) ──
                      StaggeredEntrance(
                        index: 5,
                        child: GestureDetector(
                          onTap: () => setState(() => _qrExpanded = !_qrExpanded),
                          child: AnimatedContainer(
                            duration: Duration(milliseconds: Tok.motion.expandMs),
                            curve: Curves.easeOutCubic,
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: Tok.color.raised,
                              borderRadius: Tok.radius.card,
                              border: Border.all(
                                color: Tok.color.border,
                                width: 0.5,
                              ),
                            ),
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      Icons.qr_code_rounded,
                                      color: Tok.color.textMuted,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 10),
                                    Text(
                                      _qrExpanded ? 'Hide QR' : 'Show QR code',
                                      style: Tok.type.bodyMedium.copyWith(
                                        color: Tok.color.textSecondary,
                                      ),
                                    ),
                                    const Spacer(),
                                    AnimatedRotation(
                                      turns: _qrExpanded ? 0.5 : 0,
                                      duration: Duration(
                                        milliseconds: Tok.motion.expandMs,
                                      ),
                                      child: Icon(
                                        Icons.keyboard_arrow_down_rounded,
                                        color: Tok.color.textMuted,
                                        size: 20,
                                      ),
                                    ),
                                  ],
                                ),
                                if (_qrExpanded) ...[
                                  const SizedBox(height: 16),
                                  Container(
                                    padding: const EdgeInsets.all(14),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: Tok.radius.button,
                                    ),
                                    child: QrImageView(
                                      data: _roomCode,
                                      version: QrVersions.auto,
                                      size: 160,
                                      backgroundColor: Colors.white,
                                      eyeStyle: const QrEyeStyle(
                                        eyeShape: QrEyeShape.square,
                                        color: Color(0xFF0A0D14),
                                      ),
                                      dataModuleStyle: const QrDataModuleStyle(
                                        dataModuleShape: QrDataModuleShape.square,
                                        color: Color(0xFF0A0D14),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    'Friend can scan this to join instantly',
                                    style: Tok.type.bodyMedium.copyWith(
                                      fontSize: 12,
                                      color: Tok.color.textMuted,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),

                      if (_nearbyActive) ...[
                        const SizedBox(height: 12),
                        StaggeredEntrance(
                          index: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: Tok.color.aligned.withValues(alpha: 0.06),
                              borderRadius: Tok.radius.button,
                              border: Border.all(
                                color: Tok.color.aligned.withValues(alpha: 0.12),
                                width: 0.5,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.wifi_rounded,
                                  color: Tok.color.aligned,
                                  size: 14,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'WiFi Direct active — auto-connects nearby',
                                    style: Tok.type.bodyMedium.copyWith(
                                      fontSize: 11,
                                      color: Tok.color.aligned,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],

                      const SizedBox(height: 24),

                      // ── Open Chat button ──
                      StaggeredEntrance(
                        index: 7,
                        child: SizedBox(
                          width: double.infinity,
                          height: 52,
                          child: ElevatedButton(
                            onPressed: _goToChat,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Tok.color.primary,
                              foregroundColor: Tok.color.base,
                              shape: RoundedRectangleBorder(
                                borderRadius: Tok.radius.button,
                              ),
                              elevation: 0,
                            ),
                            child: Text(
                              'Open Chat',
                              style: Tok.type.heading.copyWith(
                                fontSize: 15,
                                color: Tok.color.base,
                              ),
                            ),
                          ),
                        ),
                      ),

                      const SizedBox(height: 32),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════
// SHARED MINI-WIDGETS
// ══════════════════════════════════════════

class _BackButton extends StatelessWidget {
  final VoidCallback onTap;
  const _BackButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: Tok.color.raised,
          borderRadius: Tok.radius.button,
          border: Border.all(color: Tok.color.border, width: 0.5),
        ),
        child: Icon(
          Icons.arrow_back_ios_new_rounded,
          color: Tok.color.textSecondary,
          size: 14,
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final String label;
  final bool active;
  const _StatusPill({required this.label, required this.active});

  @override
  Widget build(BuildContext context) {
    final color = active ? Tok.color.aligned : Tok.color.textMuted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: Tok.radius.badge,
        border: Border.all(color: color.withValues(alpha: 0.2), width: 0.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (active)
            BreathingGlow(
              child: Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          if (active) const SizedBox(width: 6),
          Text(
            label,
            style: Tok.type.label.copyWith(
              fontSize: 10,
              color: color,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }
}


