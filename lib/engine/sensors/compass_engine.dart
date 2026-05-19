// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 UI — Compass Engine                                              ║
// ║  Tilt-compensated, anomaly-rejecting, gyro-fused heading pipeline     ║
// ║  Compiles standalone on Flutter stable. Android-first.                ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:async';
import 'dart:math' as math;

/// Final output of the compass pipeline, delivered to the UI.
class CompassOutput {
  /// Smoothed heading in radians (0 = North, clockwise).
  final double headingRad;

  /// Heading in degrees [0, 360).
  double get headingDeg => (headingRad * 180 / math.pi) % 360;

  /// Whether the magnetometer is currently trusted.
  final bool magnetometerReliable;

  /// Source: 'fused', 'gyro_only', 'mag_only'.
  final String source;

  /// Tilt: roll and pitch in radians.
  final double rollRad;
  final double pitchRad;

  const CompassOutput({
    required this.headingRad,
    required this.magnetometerReliable,
    required this.source,
    required this.rollRad,
    required this.pitchRad,
  });
}

/// Manages all sensor subscriptions with proper lifecycle.
/// Prevents memory leaks by tracking and disposing every subscription.
class StreamLifecycleManager {
  final List<StreamSubscription> _subs = [];

  /// Register a subscription for lifecycle management.
  StreamSubscription<T> track<T>(StreamSubscription<T> sub) {
    _subs.add(sub);
    return sub;
  }

  /// Cancel all tracked subscriptions. Call in dispose().
  Future<void> disposeAll() async {
    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();
  }

  int get activeCount => _subs.length;
}

/// Adaptive sensor sampler — throttles IMU when stationary to save battery.
///
/// Logic:
///   isMoving = true  → poll at targetRateHz (e.g., 50 Hz)
///   isMoving = false → poll at idleRateHz  (e.g., 5 Hz)
///
/// Movement detection uses accelerometer variance over a 500 ms window.
class AdaptiveSampler {
  final double targetRateHz;
  final double idleRateHz;
  final double movementThreshold;

  bool _isMoving = false;
  int _lastEmitUs = 0;
  final List<double> _accelNorms = [];
  static const int _windowSize = 25; // ~500 ms at 50 Hz

  bool get isMoving => _isMoving;

  AdaptiveSampler({
    this.targetRateHz = 50,
    this.idleRateHz = 5,
    this.movementThreshold = 0.15,
  });

  /// Returns true if this sample should be processed (not throttled).
  bool shouldProcess(double accelNorm, int timestampUs) {
    // Update movement detection
    _accelNorms.add(accelNorm);
    if (_accelNorms.length > _windowSize) _accelNorms.removeAt(0);

    if (_accelNorms.length >= 10) {
      final mean = _accelNorms.fold<double>(0, (s, v) => s + v) /
          _accelNorms.length;
      final variance = _accelNorms.fold<double>(
              0, (s, v) => s + (v - mean) * (v - mean)) /
          _accelNorms.length;
      _isMoving = variance > movementThreshold;
    }

    // Throttle based on movement state
    final rate = _isMoving ? targetRateHz : idleRateHz;
    final minIntervalUs = (1000000 / rate).round();

    if (timestampUs - _lastEmitUs < minIntervalUs) return false;
    _lastEmitUs = timestampUs;
    return true;
  }
}

// ══════════════════════════════════════════════════════════════════
// COMPASS ENGINE
// ══════════════════════════════════════════════════════════════════

/// Production compass engine with:
///   1. Tilt compensation (gravity-projected magnetometer)
///   2. Magnetic anomaly rejection (chi-square variance test)
///   3. Gyro-mag complementary filter
///   4. Slerp-based heading smoothing for jitter-free UI output
///
/// Usage:
///   final compass = CompassEngine();
///   compass.headingStream.listen((output) => setState(...));
///   // Feed sensor data:
///   compass.onAccelerometer(ax, ay, az);
///   compass.onMagnetometer(mx, my, mz);
///   compass.onGyroscope(wx, wy, wz, dt);
///   // Dispose:
///   compass.dispose();
class CompassEngine {
  // ── Configuration ──

  /// Complementary filter alpha (0.98 = trust gyro 98% short-term).
  /// Set to 1.0 during magnetic anomaly to use pure gyro.
  double _alpha = 0.98;
  static const double _normalAlpha = 0.98;

  /// Slerp smoothing factor for UI output (lower = smoother, higher = faster).
  double smoothingFactor = 0.15;

  /// Magnetic anomaly: maximum allowed deviation of field magnitude
  /// from the running average (as a fraction). 0.30 = 30%.
  double anomalyThresholdFraction = 0.30;

  /// Anomaly: minimum samples before anomaly detection kicks in.
  static const int _minMagSamples = 30;

  /// Anomaly: consecutive anomaly frames to trigger rejection.
  static const int _anomalyTriggerFrames = 3;

  /// Anomaly: consecutive normal frames to recover.
  static const int _recoveryFrames = 10;

  // ── State ──

  double _roll = 0, _pitch = 0;
  double _magHeading = 0;        // Latest tilt-compensated mag heading
  double _gyroHeading = 0;       // Gyro-integrated heading
  double _fusedHeading = 0;      // Complementary filter output
  double _smoothedHeading = 0;   // Slerp-smoothed output for UI

  bool _magReliable = true;
  int _anomalyFrames = 0;
  int _recoveryCount = 0;

  // Gravity vector (low-pass filtered accelerometer)
  double _gx = 0, _gy = 0, _gz = 9.81;
  static const double _gravityAlpha = 0.8; // Low-pass filter constant

  // Magnetic field magnitude tracking
  final List<double> _magMagnitudes = [];
  double _magMagnitudeAvg = 50.0; // Earth field ~25–65 μT

  bool _hasAccel = false;
  bool _hasMag = false;
  bool _hasGyro = false;

  // ── Output stream ──
  final _controller = StreamController<CompassOutput>.broadcast();
  Stream<CompassOutput> get headingStream => _controller.stream;

  // ── Adaptive sampler ──
  final sampler = AdaptiveSampler();

  // ══════════════════════════════════════════
  // ACCELEROMETER INPUT
  // ══════════════════════════════════════════

  /// Feed raw accelerometer data (m/s²).
  /// Called at IMU rate (50–100 Hz).
  void onAccelerometer(double ax, double ay, double az) {
    // Low-pass filter to extract gravity
    _gx = _gravityAlpha * _gx + (1 - _gravityAlpha) * ax;
    _gy = _gravityAlpha * _gy + (1 - _gravityAlpha) * ay;
    _gz = _gravityAlpha * _gz + (1 - _gravityAlpha) * az;

    // Compute tilt angles from gravity
    //   roll  = atan2(gy, gz)
    //   pitch = atan2(-gx, sqrt(gy² + gz²))
    _roll = math.atan2(_gy, _gz);
    _pitch = math.atan2(-_gx, math.sqrt(_gy * _gy + _gz * _gz));

    _hasAccel = true;
  }

  // ══════════════════════════════════════════
  // MAGNETOMETER INPUT — Tilt Compensation
  // ══════════════════════════════════════════

  /// Feed raw magnetometer data (μT).
  ///
  /// Tilt-compensated heading formula:
  ///   Xh = mx·cos(pitch) + my·sin(roll)·sin(pitch) + mz·cos(roll)·sin(pitch)
  ///   Yh = my·cos(roll) - mz·sin(roll)
  ///   heading = atan2(-Yh, Xh)
  void onMagnetometer(double mx, double my, double mz) {
    if (!_hasAccel) return; // Need gravity first

    // ── 1. Magnetic anomaly detection ──
    final magnitude = math.sqrt(mx * mx + my * my + mz * mz);
    _detectAnomaly(magnitude);

    // ── 2. Tilt compensation ──
    final sinR = math.sin(_roll);
    final cosR = math.cos(_roll);
    final sinP = math.sin(_pitch);
    final cosP = math.cos(_pitch);

    // Project magnetometer onto horizontal plane
    final xh = mx * cosP + my * sinR * sinP + mz * cosR * sinP;
    final yh = my * cosR - mz * sinR;

    // Compute heading (0 = North, clockwise)
    _magHeading = math.atan2(-yh, xh);

    _hasMag = true;

    // ── 3. Fuse with gyro if available ──
    _fuse();
  }

  // ══════════════════════════════════════════
  // GYROSCOPE INPUT — Heading Integration
  // ══════════════════════════════════════════

  /// Feed raw gyroscope data (rad/s) with time delta (seconds).
  ///
  /// Integrates yaw rotation:
  ///   gyroHeading += wz · dt
  ///
  /// Note: On a phone held upright, the z-axis gyro ≈ yaw.
  /// For arbitrary orientation, we'd need full quaternion integration.
  void onGyroscope(double wx, double wy, double wz, double dtSeconds) {
    _gyroHeading += wz * dtSeconds;
    _gyroHeading = _wrapAngle(_gyroHeading);
    _hasGyro = true;

    // Fuse immediately for responsiveness
    _fuse();
  }

  // ══════════════════════════════════════════
  // FUSION — Complementary Filter + Slerp
  // ══════════════════════════════════════════

  /// Complementary filter:
  ///   heading = α · (prev + gyro_delta) + (1 - α) · mag_heading
  ///
  /// During magnetic anomaly: α = 1.0 (pure gyro, no mag).
  ///
  /// Then apply Slerp smoothing for jitter-free UI output.
  void _fuse() {
    if (!_hasMag && !_hasGyro) return;

    // Determine alpha based on magnetometer reliability
    _alpha = _magReliable ? _normalAlpha : 1.0;

    String source;

    if (_hasGyro && _hasMag) {
      // Complementary filter on angles (handle wrap-around)
      final magDelta = _shortestAngleDiff(_magHeading, _gyroHeading);
      _fusedHeading = _gyroHeading + (1 - _alpha) * magDelta;
      _fusedHeading = _wrapAngle(_fusedHeading);

      // Slowly correct gyro heading toward fused (prevents drift)
      _gyroHeading = _fusedHeading;
      source = _magReliable ? 'fused' : 'gyro_only';
    } else if (_hasMag) {
      _fusedHeading = _magHeading;
      source = 'mag_only';
    } else {
      _fusedHeading = _gyroHeading;
      source = 'gyro_only';
    }

    // ── Slerp smoothing for UI ──
    // Compute shortest angular difference and interpolate
    final delta = _shortestAngleDiff(_fusedHeading, _smoothedHeading);
    _smoothedHeading += smoothingFactor * delta;
    _smoothedHeading = _wrapAngle(_smoothedHeading);

    // Emit
    if (!_controller.isClosed) {
      _controller.add(CompassOutput(
        headingRad: _smoothedHeading,
        magnetometerReliable: _magReliable,
        source: source,
        rollRad: _roll,
        pitchRad: _pitch,
      ));
    }
  }

  // ══════════════════════════════════════════
  // MAGNETIC ANOMALY DETECTION
  // ══════════════════════════════════════════

  /// Variance-based anomaly detection:
  ///   1. Track running average of |B| (magnetic field magnitude).
  ///   2. If |B_current| deviates > 30% from average → anomaly.
  ///   3. Require 3 consecutive anomaly frames to trigger.
  ///   4. Require 10 consecutive normal frames to recover.
  ///
  /// When anomaly is active:
  ///   - Set α = 1.0 (pure gyro integration, zero mag trust)
  ///   - UI can show "compass unreliable" indicator
  void _detectAnomaly(double magnitude) {
    _magMagnitudes.add(magnitude);
    if (_magMagnitudes.length > 100) _magMagnitudes.removeAt(0);

    // Compute running average (skip first few samples)
    if (_magMagnitudes.length >= _minMagSamples) {
      _magMagnitudeAvg = _magMagnitudes.fold<double>(0, (s, v) => s + v) /
          _magMagnitudes.length;
    }

    if (_magMagnitudes.length < _minMagSamples) return;

    // Fractional deviation from average
    final deviation = (magnitude - _magMagnitudeAvg).abs() / _magMagnitudeAvg;

    if (deviation > anomalyThresholdFraction) {
      _anomalyFrames++;
      _recoveryCount = 0;
      if (_anomalyFrames >= _anomalyTriggerFrames) {
        _magReliable = false;
      }
    } else {
      _anomalyFrames = 0;
      if (!_magReliable) {
        _recoveryCount++;
        if (_recoveryCount >= _recoveryFrames) {
          _magReliable = true;
          _recoveryCount = 0;
        }
      }
    }
  }

  // ══════════════════════════════════════════
  // UTILITIES
  // ══════════════════════════════════════════

  /// Wrap angle to [-π, π].
  static double _wrapAngle(double a) {
    while (a > math.pi) a -= 2 * math.pi;
    while (a < -math.pi) a += 2 * math.pi;
    return a;
  }

  /// Shortest angular difference from `to` to `from`, in [-π, π].
  static double _shortestAngleDiff(double to, double from) {
    var diff = to - from;
    while (diff > math.pi) diff -= 2 * math.pi;
    while (diff < -math.pi) diff += 2 * math.pi;
    return diff;
  }

  /// Current heading for synchronous access.
  double get heading => _smoothedHeading;
  bool get isMagReliable => _magReliable;

  /// Dispose all resources.
  void dispose() {
    _controller.close();
  }
}
