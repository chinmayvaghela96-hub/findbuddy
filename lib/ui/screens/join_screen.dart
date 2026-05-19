// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V14 — Join Screen                                                    ║
// ║  Code entry hero, BLE scan list, empathetic error microcopy          ║
// ║  Staggered entrance, grain overlay                                    ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../../main.dart';
import '../../core/theme/design_tokens.dart';
import '../../rendering/staggered_entrance.dart';
import '../../rendering/breathing_glow.dart';
import '../../rendering/grain_overlay.dart';

class V14JoinScreen extends StatefulWidget {
  const V14JoinScreen({super.key});

  @override
  State<V14JoinScreen> createState() => _V14JoinScreenState();
}

class _V14JoinScreenState extends State<V14JoinScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _scanCtrl;
  final _codeCtrl = TextEditingController();
  final _nameCtrl = TextEditingController(text: 'Guest');
  final List<ScanResult> _devices = [];
  bool _isScanning = false;
  bool _isConnecting = false;
  bool _nearbyActive = false;
  String _errorMsg = '';

  @override
  void initState() {
    super.initState();
    _scanCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat();

    FlutterBluePlus.scanResults.listen((r) {
      if (mounted) {
        setState(() {
          _devices.clear();
          _devices.addAll(
            r.where((d) => d.device.platformName.isNotEmpty),
          );
        });
      }
    });

    FlutterBluePlus.isScanning.listen((s) {
      if (mounted) setState(() => _isScanning = s);
    });
  }

  @override
  void dispose() {
    _scanCtrl.dispose();
    _codeCtrl.dispose();
    _nameCtrl.dispose();
    FlutterBluePlus.stopScan();
    super.dispose();
  }

  Future<void> _startScan() async {
    final lok = await PermHelper.location(context);
    if (!lok || !mounted) return;
    final btk = await PermHelper.bluetooth(context);
    if (!btk || !mounted) return;
    setState(() => _devices.clear());
    await FlutterBluePlus.startScan(timeout: const Duration(seconds: 12));
  }

  void _tryConnect(String code) {
    final name = _nameCtrl.text.trim().isEmpty ? 'Guest' : _nameCtrl.text.trim();
    setState(() {
      _errorMsg = '';
      _isConnecting = true;
    });

    Future.delayed(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      final t = code.trim().toUpperCase();
      if (RoomSession.validate(t)) {
        SharedBleState.setRoom(t, name);
        _startNearbyDiscovery(t, name);
        Navigator.pushReplacementNamed(context, '/chat', arguments: {
          'roomCode': t,
          'role': 'guest',
          'displayName': name,
        });
      } else {
        setState(() {
          _errorMsg = 'Hmm, that doesn\'t look right. Codes look like FMF-1234.';
          _isConnecting = false;
        });
      }
    });
  }

  Future<void> _startNearbyDiscovery(String code, String name) async {
    final ok = await PermHelper.nearby(context);
    if (!ok) return;
    await NearbyManager.startDiscovery(
      name, code, SharedBleState.pairedDeviceId ?? '',
    );
    if (mounted) setState(() => _nearbyActive = true);
  }

  Future<void> _pairDevice(ScanResult r) async {
    final ok = await PermHelper.bluetooth(context);
    if (!ok || !mounted) return;
    setState(() => _isConnecting = true);
    try {
      await r.device.connect(timeout: const Duration(seconds: 10));
      SharedBleState.pair(r.device, r.device.platformName);
      if (mounted) {
        setState(() => _isConnecting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Connected to ${r.device.platformName}'),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isConnecting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Couldn\'t connect — try moving closer.'),
          ),
        );
      }
    }
  }

  void _openRadar(ScanResult r) async {
    if (!SharedBleState.hasPairedDevice ||
        SharedBleState.pairedDeviceId != r.device.remoteId.str) {
      await _pairDevice(r);
      if (!SharedBleState.hasPairedDevice) return;
    }
    await FlutterBluePlus.stopScan();
    if (!mounted) return;
    Navigator.pushNamed(context, '/radar');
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
                      FlutterBluePlus.stopScan();
                      Navigator.pop(context);
                    }),
                    const Spacer(),
                    _StatusPill(
                      label: _isScanning
                          ? 'Scanning'
                          : _nearbyActive
                              ? 'Connected'
                              : 'Idle',
                      active: _isScanning || _nearbyActive,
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

                      // ── Title ──
                      StaggeredEntrance(
                        index: 0,
                        child: Text('Join Room', style: Tok.type.displayMedium),
                      ),
                      const SizedBox(height: 4),
                      StaggeredEntrance(
                        index: 1,
                        child: Text(
                          'Enter a code or scan nearby devices',
                          style: Tok.type.bodyMedium.copyWith(
                            color: Tok.color.textMuted,
                          ),
                        ),
                      ),

                      const SizedBox(height: 28),

                      // ── Name field ──
                      StaggeredEntrance(
                        index: 2,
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

                      const SizedBox(height: 12),

                      // ── Code entry ──
                      StaggeredEntrance(
                        index: 3,
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _codeCtrl,
                                textCapitalization: TextCapitalization.characters,
                                style: Tok.type.mono.copyWith(
                                  fontSize: 18,
                                  letterSpacing: 3,
                                  color: Tok.color.textPrimary,
                                ),
                                decoration: InputDecoration(
                                  hintText: 'FMF-0000',
                                  hintStyle: Tok.type.mono.copyWith(
                                    fontSize: 18,
                                    letterSpacing: 3,
                                    color: Tok.color.textMuted,
                                  ),
                                  prefixIcon: Icon(
                                    Icons.tag_rounded,
                                    color: Tok.color.textMuted,
                                    size: 18,
                                  ),
                                  errorText: _errorMsg.isNotEmpty ? _errorMsg : null,
                                  errorMaxLines: 2,
                                  errorStyle: Tok.type.bodyMedium.copyWith(
                                    fontSize: 11,
                                    color: Tok.color.danger,
                                  ),
                                ),
                                onChanged: (_) {
                                  if (_errorMsg.isNotEmpty) {
                                    setState(() => _errorMsg = '');
                                  }
                                },
                              ),
                            ),
                            const SizedBox(width: 10),
                            GestureDetector(
                              onTap: _isConnecting
                                  ? null
                                  : () => _tryConnect(_codeCtrl.text),
                              child: Container(
                                width: 52,
                                height: 52,
                                decoration: BoxDecoration(
                                  color: Tok.color.primary,
                                  borderRadius: Tok.radius.button,
                                  boxShadow: [
                                    BoxShadow(
                                      color: Tok.color.primary.withValues(alpha: 0.2),
                                      blurRadius: 16,
                                      offset: const Offset(0, 6),
                                    ),
                                  ],
                                ),
                                child: _isConnecting
                                    ? const Padding(
                                        padding: EdgeInsets.all(14),
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : Icon(
                                        Icons.arrow_forward_rounded,
                                        color: Tok.color.base,
                                        size: 20,
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      if (SharedBleState.hasPairedDevice) ...[
                        const SizedBox(height: 12),
                        StaggeredEntrance(
                          index: 4,
                          child: _PairedBanner(),
                        ),
                      ],

                      const SizedBox(height: 28),

                      // ── Nearby devices section ──
                      StaggeredEntrance(
                        index: 5,
                        child: Row(
                          children: [
                            Text(
                              'NEARBY DEVICES',
                              style: Tok.type.label.copyWith(
                                letterSpacing: 1.2,
                              ),
                            ),
                            const Spacer(),
                            GestureDetector(
                              onTap: () => _isScanning
                                  ? FlutterBluePlus.stopScan()
                                  : _startScan(),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: (_isScanning
                                          ? Tok.color.danger
                                          : Tok.color.primary)
                                      .withValues(alpha: 0.1),
                                  borderRadius: Tok.radius.badge,
                                  border: Border.all(
                                    color: (_isScanning
                                            ? Tok.color.danger
                                            : Tok.color.primary)
                                        .withValues(alpha: 0.25),
                                    width: 0.5,
                                  ),
                                ),
                                child: Text(
                                  _isScanning ? 'Stop' : 'Scan',
                                  style: Tok.type.label.copyWith(
                                    fontSize: 10,
                                    color: _isScanning
                                        ? Tok.color.danger
                                        : Tok.color.primary,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 12),

                      // ── Scan indicator ──
                      if (_isScanning)
                        Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: AnimatedBuilder(
                              animation: _scanCtrl,
                              builder: (_, __) => _ScanIndicator(
                                phase: _scanCtrl.value,
                              ),
                            ),
                          ),
                        ),

                      // ── Device list ──
                      if (_devices.isEmpty)
                        _EmptyDeviceState(isScanning: _isScanning)
                      else
                        ...List.generate(_devices.length, (i) {
                          final r = _devices[i];
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _DeviceTile(
                              name: r.device.platformName,
                              rssi: r.rssi,
                              isPaired: SharedBleState.pairedDeviceId ==
                                  r.device.remoteId.str,
                              onTap: () => _openRadar(r),
                            ),
                          );
                        }),

                      if (_devices.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            'Tap to connect and open radar',
                            style: Tok.type.bodyMedium.copyWith(
                              fontSize: 11,
                              color: Tok.color.textMuted,
                            ),
                          ),
                        ),

                      const SizedBox(height: 40),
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
// INTERNAL WIDGETS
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

class _PairedBanner extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Tok.color.aligned.withValues(alpha: 0.06),
        borderRadius: Tok.radius.button,
        border: Border.all(
          color: Tok.color.aligned.withValues(alpha: 0.15),
          width: 0.5,
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.bluetooth_connected, color: Tok.color.aligned, size: 14),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Paired: ${SharedBleState.pairedDeviceName ?? ''}',
              style: Tok.type.bodyMedium.copyWith(
                fontSize: 12,
                color: Tok.color.aligned,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScanIndicator extends StatelessWidget {
  final double phase;
  const _ScanIndicator({required this.phase});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 48,
      height: 48,
      child: CustomPaint(
        painter: _SweepPainter(phase: phase),
      ),
    );
  }
}

class _SweepPainter extends CustomPainter {
  final double phase;
  _SweepPainter({required this.phase});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2 - 2;

    // Background circle
    canvas.drawCircle(
      center,
      r,
      Paint()
        ..color = Tok.color.primary.withValues(alpha: 0.08)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    // Sweep arc
    final sweepAngle = math.pi * 0.6;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: r),
      phase * 2 * math.pi - math.pi / 2,
      sweepAngle,
      false,
      Paint()
        ..color = Tok.color.primary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round,
    );

    // Center dot
    canvas.drawCircle(
      center,
      3,
      Paint()..color = Tok.color.primary.withValues(alpha: 0.5),
    );
  }

  @override
  bool shouldRepaint(_SweepPainter old) => phase != old.phase;
}

class _DeviceTile extends StatelessWidget {
  final String name;
  final int rssi;
  final bool isPaired;
  final VoidCallback onTap;

  const _DeviceTile({
    required this.name,
    required this.rssi,
    required this.isPaired,
    required this.onTap,
  });

  int get _signalBars {
    if (rssi > -50) return 3;
    if (rssi > -70) return 2;
    return 1;
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Tok.color.raised,
          borderRadius: Tok.radius.card,
          border: Border.all(
            color: isPaired
                ? Tok.color.aligned.withValues(alpha: 0.25)
                : Tok.color.border,
            width: 0.5,
          ),
        ),
        child: Row(
          children: [
            // Signal bars
            _SignalBars(bars: _signalBars),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: Tok.type.heading.copyWith(fontSize: 14),
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    isPaired ? 'Paired' : '${rssi} dBm',
                    style: Tok.type.bodyMedium.copyWith(
                      fontSize: 11,
                      color: isPaired ? Tok.color.aligned : Tok.color.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.arrow_forward_ios_rounded,
              size: 12,
              color: Tok.color.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}

class _SignalBars extends StatelessWidget {
  final int bars;
  const _SignalBars({required this.bars});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: List.generate(3, (i) {
        final active = i < bars;
        return Container(
          width: 3,
          height: 6.0 + i * 4.0,
          margin: const EdgeInsets.only(right: 2),
          decoration: BoxDecoration(
            color: active
                ? Tok.color.aligned
                : Tok.color.textMuted.withValues(alpha: 0.2),
            borderRadius: BorderRadius.circular(1.5),
          ),
        );
      }),
    );
  }
}

class _EmptyDeviceState extends StatelessWidget {
  final bool isScanning;
  const _EmptyDeviceState({required this.isScanning});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Center(
        child: Column(
          children: [
            Icon(
              isScanning ? Icons.bluetooth_searching_rounded : Icons.bluetooth_rounded,
              color: Tok.color.textMuted.withValues(alpha: 0.3),
              size: 32,
            ),
            const SizedBox(height: 12),
            Text(
              isScanning
                  ? 'Looking for nearby devices...'
                  : 'Tap Scan to find nearby friends',
              style: Tok.type.bodyMedium.copyWith(
                color: Tok.color.textMuted,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }
}


