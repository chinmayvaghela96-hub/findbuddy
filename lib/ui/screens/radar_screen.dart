// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — Radar Screen                                                   ║
// ║  Main screen composing all V13 subsystems:                           ║
// ║    Spatial audio, haptics, slerp arrow, proximity pulse,             ║
// ║    GPU-batched radar, liquid glass, spring cards, shimmer            ║
// ║  Asymmetric spatial layout — distance pinned left, badges floating  ║
// ║  RepaintBoundary isolation for 60/120fps rendering                   ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../engine/engine.dart';
import '../../engine/sensors/ranging_pipeline.dart';
import '../../engine/core/tracking_state_machine.dart';

import '../../core/theme/design_tokens.dart';
import '../state/engine_notifier.dart';
import '../../rendering/slerp_arrow_controller.dart';
import '../../rendering/proximity_pulse.dart';
import '../../rendering/radar_painter.dart';
import '../../rendering/shimmer_painter.dart';
import '../widgets/liquid_glass_container.dart';
import '../widgets/distance_display.dart';
import '../widgets/confidence_badge.dart';
import '../widgets/status_card.dart';

import 'package:flutter/foundation.dart' show kDebugMode;
import '../../debug/mock_peer_mode.dart';

/// The V13 Radar Screen — immersive, dark-mode, spatially layered.
///
/// Layout hierarchy (top → bottom):
///   1. Status text (top, centered)
///   2. Radar canvas (center, RepaintBoundary-isolated)
///   3. Distance readout (left-pinned, asymmetric)
///   4. Info badges (bottom, floating glass container)
///   5. Connection card (spring-animated overlay)
///   6. Mute button (top-right, minimal)
///
/// All audio + haptics are driven by the state notifier, not by this widget.
class RadarScreen extends StatefulWidget {
  /// Optional pre-initialized engine state.
  final EngineNotifier? engineState;

  const RadarScreen({super.key, this.engineState});

  @override
  State<RadarScreen> createState() => _RadarScreenState();
}

class _RadarScreenState extends State<RadarScreen>
    with TickerProviderStateMixin {
  late final EngineNotifier _state;
  bool _ownsState = false;

  // ── Animation controllers ──
  late final SlerpArrowController _arrow;
  late final ProximityPulseController _pulse;
  late final AnimationController _shimmerCtrl;
  late final AnimationController _repaintTick;

  // ── Smoothed display values ──
  double _displayedDistance = 999;
  double _displayedConfidence = 0;

  @override
  void initState() {
    super.initState();

    // ── State management ──
    if (widget.engineState != null) {
      _state = widget.engineState!;
    } else {
      _state = EngineNotifier();
      _ownsState = true;
    }
    _state.addListener(_onStateUpdate);

    // Kick off initialization (preloads audio, fonts already bundled)
    _state.initialize();

    // ── Slerp arrow (60fps via Ticker) ──
    _arrow = SlerpArrowController(k: Tok.anim.arrowK);
    _arrow.start(this);

    // ── Proximity pulse ──
    _pulse = ProximityPulseController(ringCount: 3);
    _pulse.start(this);

    // ── Shimmer for "Searching..." state ──
    _shimmerCtrl = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: Tok.anim.shimmerMs),
    )..repeat();

    // ── 60fps repaint ticker for radar ──
    _repaintTick = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 16),
    )..repeat();
    _repaintTick.addListener(_onRepaintTick);
  }

  @override
  void dispose() {
    _state.removeListener(_onStateUpdate);
    if (_ownsState) _state.dispose();
    _arrow.dispose();
    _pulse.dispose();
    _shimmerCtrl.dispose();
    _repaintTick.dispose();
    super.dispose();
  }

  // ── State update from engine ──
  void _onStateUpdate() {
    final out = _state.output;
    if (out == null) return;

    // Feed targets to animation controllers
    if (out.bearingRad != null) {
      _arrow.setTarget(out.bearingRad!);
    }
    _pulse.updateDistance(out.distanceM);

    // Start audio beacon on first output
    if (_state.hasTarget) {
      _state.startAudio();
    }

    setState(() {}); // Schedule rebuild for non-radar widgets
  }

  // ── Per-frame smoothing ──
  void _onRepaintTick() {
    final target = _state.output;
    if (target == null) return;

    _displayedDistance +=
        Tok.anim.distanceK * (target.distanceM - _displayedDistance);
    _displayedConfidence +=
        Tok.anim.confidenceK * (target.confidence - _displayedConfidence);
  }

  @override
  Widget build(BuildContext context) {
    final out = _state.output;
    final hasTarget = _state.hasTarget;
    final screenSize = MediaQuery.of(context).size;
    final radarSize = math.min(screenSize.width, screenSize.height) * 0.72;

    return Scaffold(
      backgroundColor: Tok.color.base,
      body: SafeArea(
        child: Stack(
          children: [
            // ── Main content column ──
            Column(
              children: [
                SizedBox(height: Tok.spacing.screenV),

                // ── Status bar ──
                RepaintBoundary(
                  child: _buildStatusBar(out),
                ),

                SizedBox(height: Tok.spacing.sectionSm),

                // ── Radar (RepaintBoundary-isolated) ──
                Expanded(
                  child: Center(
                    child: SizedBox(
                      width: radarSize,
                      height: radarSize,
                      child: RepaintBoundary(
                        child: _state.initialized && hasTarget
                            ? _buildRadar(radarSize)
                            : ShimmerOverlay(size: radarSize),
                      ),
                    ),
                  ),
                ),

                SizedBox(height: Tok.spacing.sectionSm),

                // ── Distance display (left-pinned, asymmetric) ──
                RepaintBoundary(
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: Tok.spacing.screenH + 4,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: DistanceDisplay(
                        distanceM: _displayedDistance,
                        sigmaM: out?.distanceSigmaM,
                        floorDifference: out?.floorDifference ?? 0,
                        hasTarget: hasTarget,
                      ),
                    ),
                  ),
                ),

                SizedBox(height: Tok.spacing.sectionSm),

                // ── Badges (floating glass) ──
                RepaintBoundary(
                  child: _buildBadges(out),
                ),

                SizedBox(height: Tok.spacing.section),
              ],
            ),

            // ── Mute button (top-right) ──
            Positioned(
              top: Tok.spacing.screenV,
              right: Tok.spacing.screenH,
              child: _buildMuteButton(),
            ),

            // ── Connection card (spring-animated, bottom) ──
            Positioned(
              left: Tok.spacing.screenH,
              right: Tok.spacing.screenH,
              bottom: Tok.spacing.section + 60,
              child: StatusCard(
                visible: out != null && out.peerCount > 0,
                title: 'Peer Connected',
                subtitle: out != null
                    ? '${out.peerCount} peer${out.peerCount > 1 ? "s" : ""} in mesh'
                    : '',
                accentColor: Tok.color.aligned,
                icon: Icons.people_rounded,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ══════════════════════════════════════════
  // SUB-BUILDERS
  // ══════════════════════════════════════════

  Widget _buildRadar(double size) {
    return ValueListenableBuilder<double>(
      valueListenable: _arrow.angle,
      builder: (context, arrowAngle, _) {
        return CustomPaint(
          painter: RadarPainter(
            arrowAngle: arrowAngle,
            pulsePhase: _pulse.phase,
            normalizedDistance:
                (_displayedDistance / 50).clamp(0.0, 1.0),
            confidence: _displayedConfidence,
            hasTarget: _state.hasTarget,
          ),
          size: Size(size, size),
        );
      },
    );
  }

  Widget _buildStatusBar(V10EngineOutput? out) {
    Widget child;
    if (out == null || !_state.initialized) {
      child = AnimatedBuilder(
        animation: _shimmerCtrl,
        builder: (context, _) {
          return Opacity(
            opacity: 0.4 + 0.6 * _shimmerCtrl.value,
            child: Text(
              'ACQUIRING SIGNAL',
              style: Tok.type.label.copyWith(
                color: Tok.color.primary,
                letterSpacing: 3,
              ),
            ),
          );
        },
      );
    } else if (out.activeEdgeCases.isNotEmpty) {
      // Edge case warning
      child = Padding(
        padding: EdgeInsets.symmetric(horizontal: Tok.spacing.screenH),
        child: Text(
          out.activeEdgeCases.first.message.toUpperCase(),
          style: Tok.type.label.copyWith(
            color: Tok.color.warning,
            letterSpacing: 2,
          ),
          textAlign: TextAlign.center,
        ),
      );
    } else {
      child = Text(
        out.statusMessage.toUpperCase(),
        style: Tok.type.label.copyWith(
          color: Tok.color.textSecondary,
          letterSpacing: 2,
        ),
      );
    }

    if (kDebugMode) {
      return GestureDetector(
        onLongPress: () {
          MockPeerModeSheet.show(context, _state);
        },
        child: child,
      );
    }
    return child;
  }

  Widget _buildBadges(V10EngineOutput? out) {
    if (out == null) return const SizedBox.shrink();

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: Tok.spacing.screenH),
      child: LiquidGlassContainer(
        depth: LiquidGlassDepth.background,
        padding: EdgeInsets.symmetric(
          horizontal: Tok.spacing.card,
          vertical: Tok.spacing.badge + 4,
        ),
        borderRadius: Tok.radius.overlay,
        child: Wrap(
          spacing: Tok.spacing.badge,
          runSpacing: Tok.spacing.badge,
          alignment: WrapAlignment.center,
          children: [
            ConfidenceBadge(
              text: _layerLabel(out.rangingLayer),
              color: _layerColor(out.rangingLayer),
            ),
            ConfidenceBadge(
              text: _stateLabel(out.trackingState),
              color: Tok.color.textSecondary,
            ),
            ConfidenceBadge(
              text: '${(out.confidence * 100).toInt()}%',
              color: _confColor(out.confidence),
            ),
            if (out.stepCount > 0)
              ConfidenceBadge(
                text: '${out.stepCount} STEPS',
                color: Tok.color.info,
                icon: Icons.directions_walk_rounded,
              ),
            if (out.isZupt)
              ConfidenceBadge(
                text: 'STILL',
                color: Tok.color.textMuted,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMuteButton() {
    return GestureDetector(
      onTap: () {
        _state.audio.toggleMute();
        setState(() {}); // Update icon
      },
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: Tok.color.raised.withValues(alpha: 0.8),
          shape: BoxShape.circle,
          border: Border.all(
            color: Tok.color.border.withValues(alpha: 0.3),
            width: 0.5,
          ),
        ),
        child: Icon(
          _state.audio.isMuted
              ? Icons.volume_off_rounded
              : Icons.volume_up_rounded,
          size: 16,
          color: _state.audio.isMuted
              ? Tok.color.textMuted
              : Tok.color.primary,
        ),
      ),
    );
  }

  // ── Label helpers ──

  String _layerLabel(RangingLayer layer) => switch (layer) {
    RangingLayer.uwb => 'UWB',
    RangingLayer.advancedRf => 'BT CS',
    RangingLayer.visualFusion => 'VISUAL',
    RangingLayer.rssiFallback => 'BLE',
  };

  Color _layerColor(RangingLayer layer) => switch (layer) {
    RangingLayer.uwb => Tok.color.aligned,
    RangingLayer.advancedRf => Tok.color.primary,
    RangingLayer.visualFusion => Tok.color.info,
    RangingLayer.rssiFallback => Tok.color.textSecondary,
  };

  String _stateLabel(V10TrackingState state) => switch (state) {
    V10TrackingState.macroSearching => 'SEARCH',
    V10TrackingState.cooperativeMesh => 'MESH',
    V10TrackingState.pdrDeadReckoning => 'PDR',
    V10TrackingState.precisionFinding => 'PRECISION',
    V10TrackingState.fgoRecalibration => 'RECAL',
    V10TrackingState.nlosRecovery => 'NLOS-REC',
  };

  Color _confColor(double c) {
    if (c > 0.70) return Tok.color.aligned;
    if (c > 0.40) return Tok.color.primary;
    return Tok.color.warning;
  }
}




