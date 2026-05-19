// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — Spatial Audio Engine                                           ║
// ║  SoLoud-backed stereo panning + proximity beacon                     ║
// ║  Offline waveform generation — no external audio files               ║
// ║  Preloaded during init for zero-hitch first session                  ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'package:flutter_soloud/flutter_soloud.dart';

/// Guides the user via stereo audio panning even when the screen is off.
///
/// Bearing delta → pan:
///   -π → pan = -1.0 (left ear)
///   0  → pan =  0.0 (center) + pitch/volume boost
///   +π → pan = +1.0 (right ear)
///
/// Distance → pitch/volume:
///   Close  → higher pitch, louder
///   Far    → lower pitch, quieter
///
/// Call [init] once during splash. Call [updateFromBearing] every engine tick.
class SpatialAudioEngine {
  SoLoud get _soloud => SoLoud.instance;

  AudioSource? _beaconSource;
  SoundHandle? _beaconHandle;

  bool _initialized = false;
  bool _muted = false;

  // ── Smoothing state ──
  double _currentPan = 0.0;
  double _currentVolume = 0.3;
  double _currentSpeed = 1.0;

  // ── Alignment detection ──
  static const double _alignedConeRad = 15.0 * math.pi / 180.0; // 15°

  /// Whether the engine is ready for playback.
  bool get isReady => _initialized && _beaconSource != null;

  /// Current mute state.
  bool get isMuted => _muted;

  /// Initialize the SoLoud engine and preload the beacon waveform.
  /// Call once during app splash/init. Idempotent.
  Future<void> init() async {
    if (_initialized) return;

    try {
      // Initialize the SoLoud engine
      await _soloud.init();

      // Generate a sine waveform for the beacon tone.
      // This is fully offline — no file I/O, no network.
      _beaconSource = await _soloud.loadWaveform(
        WaveForm.sin,
        true,  // superWave for richer tone
        1.0,   // scale
        0.0,   // detune
      );

      _initialized = true;
    } catch (e) {
      // Audio is non-critical — degrade gracefully
      _initialized = false;
    }
  }

  /// Start the looping beacon tone. Call when tracking begins.
  void startBeacon() {
    if (!_initialized || _beaconSource == null || _beaconHandle != null) return;

    try {
      _beaconHandle = _soloud.play(
        _beaconSource!,
        volume: _muted ? 0.0 : 0.2,
        pan: 0.0,
        looping: true,
      );

      // Set initial relative play speed (pitch)
      if (_beaconHandle != null) {
        _soloud.setRelativePlaySpeed(_beaconHandle!, 1.0);
      }
    } catch (_) {
      _beaconHandle = null;
    }
  }

  /// Stop the beacon tone. Call when tracking ends.
  void stopBeacon() {
    if (_beaconHandle != null) {
      try {
        _soloud.stop(_beaconHandle!);
      } catch (_) {}
      _beaconHandle = null;
    }
  }

  /// Update audio panning and pitch from the current bearing delta and distance.
  ///
  /// [bearingDeltaRad] — Angle between device heading and friend direction.
  ///   Negative = friend is to the left, positive = to the right.
  /// [distanceM] — Distance to friend in meters.
  void updateFromBearing(double bearingDeltaRad, double distanceM) {
    if (!_initialized || _beaconHandle == null || _muted) return;

    // ── 1. Map bearing delta → pan [-1.0, 1.0] ──
    // Normalize to [-π, π] first
    var delta = bearingDeltaRad;
    while (delta > math.pi) delta -= 2 * math.pi;
    while (delta < -math.pi) delta += 2 * math.pi;

    final targetPan = (delta / math.pi).clamp(-1.0, 1.0);

    // Smooth the pan to prevent audio jitter
    _currentPan += 0.15 * (targetPan - _currentPan);

    // ── 2. Map distance → volume ──
    // Close (0–2m): 0.8, Mid (2–20m): 0.4, Far (20+m): 0.15
    final targetVolume = _mapRange(
      distanceM.clamp(0.5, 50.0),
      0.5, 50.0,
      0.8, 0.12,
    );
    _currentVolume += 0.1 * (targetVolume - _currentVolume);

    // ── 3. Map distance → pitch (relative play speed) ──
    // Close = higher pitch (1.4×), far = lower (0.7×)
    final targetSpeed = _mapRange(
      distanceM.clamp(0.5, 50.0),
      0.5, 50.0,
      1.4, 0.7,
    );
    _currentSpeed += 0.08 * (targetSpeed - _currentSpeed);

    // ── 4. Alignment boost ──
    // When perfectly aligned (< 15° cone), boost volume + pitch
    final isAligned = delta.abs() < _alignedConeRad;
    if (isAligned) {
      _currentVolume = (_currentVolume * 1.3).clamp(0.0, 1.0);
      _currentSpeed = (_currentSpeed * 1.1).clamp(0.5, 2.0);
    }

    // ── 5. Apply to SoLoud ──
    try {
      _soloud.setPan(_beaconHandle!, _currentPan);
      _soloud.setVolume(_beaconHandle!, _currentVolume);
      _soloud.setRelativePlaySpeed(_beaconHandle!, _currentSpeed);
    } catch (_) {
      // Handle invalidated handle — beacon may have been stopped externally
      _beaconHandle = null;
    }
  }

  /// Toggle mute state.
  void toggleMute() {
    _muted = !_muted;
    if (_beaconHandle != null) {
      try {
        _soloud.setVolume(_beaconHandle!, _muted ? 0.0 : _currentVolume);
      } catch (_) {}
    }
  }

  /// Set mute state explicitly.
  void setMuted(bool muted) {
    if (_muted == muted) return;
    _muted = muted;
    if (_beaconHandle != null) {
      try {
        _soloud.setVolume(_beaconHandle!, _muted ? 0.0 : _currentVolume);
      } catch (_) {}
    }
  }

  /// Dispose all resources. Call in widget dispose().
  void dispose() {
    stopBeacon();
    if (_initialized) {
      try {
        if (_beaconSource != null) {
          _soloud.disposeSource(_beaconSource!);
        }
        _soloud.deinit();
      } catch (_) {}
    }
    _initialized = false;
    _beaconSource = null;
  }

  /// Linear map from [inMin, inMax] → [outMin, outMax].
  static double _mapRange(
    double value,
    double inMin, double inMax,
    double outMin, double outMax,
  ) {
    return outMin + (outMax - outMin) * ((value - inMin) / (inMax - inMin));
  }
}
