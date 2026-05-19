// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 — Pedestrian Dead Reckoning (PDR) + ZUPT + Stride Estimation     ║
// ║  AI-PDR with Zero-Velocity Updates and dynamic stride length          ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'dart:typed_data';
import '../core/fgo_types.dart';

// ══════════════════════════════════════════
// PDR ENGINE
// ══════════════════════════════════════════

/// Pedestrian Dead Reckoning engine with:
/// 1. Step detection via peak detection on accelerometer norm
/// 2. Dynamic stride length estimation from accelerometer variance
/// 3. Zero-Velocity Updates (ZUPT) to halt velocity drift
/// 4. Heading from gyro integration + magnetometer correction
///
/// Mathematical model:
///   Position update per step:
///     x_{k+1} = x_k + stride_k · cos(heading_k)
///     y_{k+1} = y_k + stride_k · sin(heading_k)
///
///   Dynamic stride estimation (Weinberg model):
///     stride = K · (a_max - a_min)^(1/4)
///     where K ≈ 0.37 (calibration constant)
///     a_max, a_min = max/min accelerometer norm in step window
///
///   ZUPT condition:
///     σ²(a) < threshold  ⟹  velocity = [0, 0, 0]
///     where σ²(a) = variance of accelerometer norm over 50ms window
class PDREngine {
  // ── Configuration ──

  /// Weinberg stride constant K (calibrated per user)
  double strideConstantK = 0.37;

  /// Step detection: minimum peak prominence (m/s²)
  double stepPeakThreshold = 2.0;

  /// ZUPT: maximum accelerometer variance for zero-velocity (m/s²)²
  double zuptVarianceThreshold = 0.15;

  /// Minimum time between steps (ms)
  int minStepIntervalMs = 250;

  /// Maximum time between steps (ms) — beyond this, assume stopped
  int maxStepIntervalMs = 2000;

  // ── State ──

  /// Current PDR position (ENU, meters from origin)
  double _x = 0, _y = 0, _z = 0;

  /// Current velocity (m/s)
  double _vx = 0, _vy = 0, _vz = 0;

  /// Current heading (radians, 0 = East in ENU, π/2 = North)
  double _heading = 0;

  /// Gyro-integrated heading (radians, no magnetometer)
  double _gyroHeading = 0;

  /// Step count
  int _stepCount = 0;

  /// Last step timestamp
  int _lastStepMs = 0;

  /// Is the user currently stationary? (ZUPT active)
  bool _isZupt = false;

  /// Rolling accelerometer buffer for step detection
  final List<_AccelSample> _accelBuffer = [];
  static const int _accelBufferSize = 50; // ~500ms at 100 Hz

  /// Rolling variance buffer for ZUPT detection
  final List<double> _varianceBuffer = [];
  static const int _varianceBufferSize = 10;

  /// Pending measurements to inject into FGO
  final List<SensorMeasurement> _pendingMeasurements = [];

  // ── Public Getters ──

  double get x => _x;
  double get y => _y;
  double get z => _z;
  double get heading => _heading;
  int get stepCount => _stepCount;
  bool get isZupt => _isZupt;
  double get currentStrideLength => _lastStride;
  double _lastStride = 0.72; // Default human stride

  /// Get and clear pending FGO measurements
  List<SensorMeasurement> drainPendingMeasurements() {
    final result = List<SensorMeasurement>.from(_pendingMeasurements);
    _pendingMeasurements.clear();
    return result;
  }

  // ── Core Update ──

  /// Process a new accelerometer reading.
  /// Called at IMU rate (~100 Hz).
  void processAccelerometer(double ax, double ay, double az, int timestampMs) {
    final norm = math.sqrt(ax * ax + ay * ay + az * az);
    _accelBuffer.add(_AccelSample(norm: norm, timestampMs: timestampMs));
    if (_accelBuffer.length > _accelBufferSize) _accelBuffer.removeAt(0);

    // ── ZUPT Detection ──
    // Compute variance of accelerometer norm over recent window
    _updateZupt(norm, timestampMs);

    // ── Step Detection ──
    _detectStep(timestampMs);
  }

  /// Process a new gyroscope reading for heading integration.
  /// Called at IMU rate (~100 Hz).
  ///
  /// Gyro heading integration:
  ///   heading += ωz · Δt
  /// where ωz is the angular velocity around the vertical axis.
  void processGyroscope(double wx, double wy, double wz,
      double dt, int timestampMs) {
    // Integrate yaw (wz) into heading
    // In a phone held upright, z-axis gyro ≈ yaw
    _gyroHeading += wz * dt;

    // Normalize to [-π, π]
    while (_gyroHeading > math.pi) _gyroHeading -= 2 * math.pi;
    while (_gyroHeading < -math.pi) _gyroHeading += 2 * math.pi;
  }

  /// Update heading from magnetometer (when reliable).
  /// The heading is fused: primarily gyro-integrated, with
  /// magnetometer correction when χ² test passes.
  ///
  /// Fusion formula:
  ///   heading = α · magnetometer + (1 - α) · gyro_integrated
  ///   α = magnetometerWeight (0.0 when compass is unreliable)
  void updateMagnetometerHeading(double magHeadingRad,
      double magnetometerWeight) {
    // Weighted fusion of gyro-integrated and magnetometer heading
    double diff = magHeadingRad - _gyroHeading;
    while (diff > math.pi) diff -= 2 * math.pi;
    while (diff < -math.pi) diff += 2 * math.pi;

    _heading = _gyroHeading + magnetometerWeight * diff;
    while (_heading > math.pi) _heading -= 2 * math.pi;
    while (_heading < -math.pi) _heading += 2 * math.pi;

    // Slowly correct gyro heading toward fused heading
    _gyroHeading += 0.01 * diff;
  }

  /// Set position from external source (e.g., GNSS fix or FGO solution)
  void setPosition(double x, double y, double z) {
    _x = x; _y = y; _z = z;
  }

  /// Set heading from external source
  void setHeading(double headingRad) {
    _heading = headingRad;
    _gyroHeading = headingRad;
  }

  /// Reset PDR state
  void reset() {
    _x = 0; _y = 0; _z = 0;
    _vx = 0; _vy = 0; _vz = 0;
    _heading = 0; _gyroHeading = 0;
    _stepCount = 0; _lastStepMs = 0;
    _isZupt = false;
    _accelBuffer.clear();
    _varianceBuffer.clear();
    _pendingMeasurements.clear();
  }

  // ── Private Methods ──

  /// Detect zero-velocity condition (ZUPT).
  ///
  /// ZUPT condition:
  ///   σ²(||a||) < zuptVarianceThreshold
  ///
  /// When ZUPT fires, emit a velocity-zero factor for the FGO:
  ///   measurement = [0, 0, 0]
  ///   noise = diag(0.01, 0.01, 0.01)  // Very tight constraint
  void _updateZupt(double norm, int timestampMs) {
    if (_accelBuffer.length < 10) return;

    // Compute variance of recent norms
    final recent = _accelBuffer.sublist(
        math.max(0, _accelBuffer.length - 10));
    final mean = recent.fold<double>(0, (s, e) => s + e.norm) / recent.length;
    final variance = recent.fold<double>(0,
        (s, e) => s + (e.norm - mean) * (e.norm - mean)) / recent.length;

    _varianceBuffer.add(variance);
    if (_varianceBuffer.length > _varianceBufferSize) {
      _varianceBuffer.removeAt(0);
    }

    final avgVariance = _varianceBuffer.fold<double>(0, (s, v) => s + v) /
        _varianceBuffer.length;

    final wasZupt = _isZupt;
    _isZupt = avgVariance < zuptVarianceThreshold;

    // Emit ZUPT factor when transitioning to stationary
    if (_isZupt && !wasZupt) {
      _vx = 0; _vy = 0; _vz = 0;
      _pendingMeasurements.add(SensorMeasurement(
        type: FactorType.zuptVelocity,
        timestampMs: timestampMs,
        values: Float64List.fromList([0, 0, 0]),
        noiseVariance: Float64List.fromList([0.01, 0.01, 0.01]),
        lossType: RobustLossType.none, // ZUPT is always trusted
      ));
    }
  }

  /// Detect steps using peak detection on accelerometer norm.
  ///
  /// Algorithm:
  ///   1. Find local maxima in the norm buffer
  ///   2. Require prominence > stepPeakThreshold
  ///   3. Enforce minimum interval between steps
  ///   4. On step detected:
  ///     a. Compute stride length (Weinberg model)
  ///     b. Update position
  ///     c. Emit PDR odometry factor
  void _detectStep(int timestampMs) {
    if (_accelBuffer.length < 15) return;
    if (_isZupt) return; // No steps during ZUPT
    if (timestampMs - _lastStepMs < minStepIntervalMs) return;

    // Look for a peak in the last ~150ms of data
    final windowStart = math.max(0, _accelBuffer.length - 15);
    final window = _accelBuffer.sublist(windowStart);

    // Find the maximum in the window
    double maxNorm = 0;
    int maxIdx = -1;
    for (int i = 1; i < window.length - 1; i++) {
      if (window[i].norm > maxNorm) {
        maxNorm = window[i].norm;
        maxIdx = i;
      }
    }

    // Check if it's a valid peak (local maximum with sufficient prominence)
    if (maxIdx <= 0 || maxIdx >= window.length - 1) return;
    final isLocalMax = window[maxIdx].norm > window[maxIdx - 1].norm &&
                       window[maxIdx].norm > window[maxIdx + 1].norm;
    if (!isLocalMax) return;

    // Find minimum in the window
    double minNorm = double.infinity;
    for (final s in window) {
      if (s.norm < minNorm) minNorm = s.norm;
    }

    final prominence = maxNorm - minNorm;
    if (prominence < stepPeakThreshold) return;

    // ── Step detected! ──
    _stepCount++;
    _lastStepMs = timestampMs;

    // ── Compute stride length (Weinberg model) ──
    // stride = K · (a_max - a_min)^(1/4)
    _lastStride = strideConstantK *
        math.pow(maxNorm - minNorm, 0.25);

    // Clamp to reasonable human stride range
    _lastStride = _lastStride.clamp(0.3, 1.2);

    // ── Update position ──
    final dx = _lastStride * math.cos(_heading);
    final dy = _lastStride * math.sin(_heading);

    _x += dx;
    _y += dy;

    // ── Emit PDR odometry factor for FGO ──
    // Noise model: stride uncertainty + heading uncertainty propagation
    //   σ_position ≈ stride · σ_heading + σ_stride
    //   Typical: σ_heading ≈ 5° = 0.087 rad
    //            σ_stride ≈ 0.15 m
    final sigmaHeading = 0.087; // 5 degrees
    final sigmaStride = 0.15;   // 15 cm
    final sigmaX = math.sqrt(
        sigmaStride * sigmaStride +
        (_lastStride * sigmaHeading) * (_lastStride * sigmaHeading));
    final sigmaY = sigmaX;
    final sigmaZ = 0.5; // 50 cm vertical uncertainty for step

    _pendingMeasurements.add(SensorMeasurement(
      type: FactorType.pdrOdometry,
      timestampMs: timestampMs,
      values: Float64List.fromList([dx, dy, 0]),
      noiseVariance: Float64List.fromList([
        sigmaX * sigmaX, sigmaY * sigmaY, sigmaZ * sigmaZ]),
      lossType: RobustLossType.huber,
      lossKernel: 1.0,
    ));
  }
}

/// Internal accelerometer sample
class _AccelSample {
  final double norm;
  final int timestampMs;
  const _AccelSample({required this.norm, required this.timestampMs});
}

// ══════════════════════════════════════════
// COMPASS ANOMALY MITIGATION
// ══════════════════════════════════════════

/// Real-time magnetometer calibration using Ellipsoid Fitting.
///
/// The raw magnetometer readings trace an ellipsoid due to hard-iron
/// and soft-iron distortions. We fit the ellipsoid to recover:
///   - Hard-iron bias: b = [bx, by, bz] (offset)
///   - Soft-iron matrix: A (3×3 transformation)
///
/// Calibrated reading: m_cal = A · (m_raw - b)
///
/// Chi-Square consistency test:
///   χ² = (||m_cal|| - B_earth)² / σ²_m
///   If χ² > threshold → hard-iron spike detected
///   → Drop magnetometer weight to 0, rely on gyro integration
class CompassCalibrator {
  /// Hard-iron bias vector [bx, by, bz]
  double bx = 0, by = 0, bz = 0;

  /// Expected Earth magnetic field magnitude (μT)
  double earthFieldMagnitude = 50.0;

  /// Chi-square threshold for anomaly detection (1-DOF, 95%)
  static const double chiSquareThreshold = 3.841;

  /// Magnetometer noise standard deviation (μT)
  double sigmaMag = 5.0;

  /// Rolling buffer of raw magnetometer readings for fitting
  final List<List<double>> _readings = [];
  static const int _maxReadings = 200;
  static const int _minReadingsForFit = 50;

  /// Is the magnetometer currently considered reliable?
  bool _reliable = true;

  /// Consecutive anomaly frames
  int _anomalyFrames = 0;
  static const int _anomalyThreshold = 5;

  bool get isReliable => _reliable;

  /// Current magnetometer weight for FGO (0.0 to 1.0)
  double get weight => _reliable ? 1.0 : 0.0;

  /// Process a new raw magnetometer reading.
  /// Returns the calibrated heading (radians) or null if unreliable.
  double? processReading(double mx, double my, double mz) {
    // Store for ellipsoid fitting
    _readings.add([mx, my, mz]);
    if (_readings.length > _maxReadings) _readings.removeAt(0);

    // Run ellipsoid fitting periodically
    if (_readings.length >= _minReadingsForFit &&
        _readings.length % 20 == 0) {
      _fitEllipsoid();
    }

    // Apply hard-iron correction
    final cx = mx - bx;
    final cy = my - by;
    final cz = mz - bz;

    // Compute calibrated magnitude
    final mag = math.sqrt(cx * cx + cy * cy + cz * cz);

    // ── Chi-Square consistency test ──
    // χ² = (||m_cal|| - B_earth)² / σ²_m
    final residual = mag - earthFieldMagnitude;
    final chiSquare = (residual * residual) / (sigmaMag * sigmaMag);

    if (chiSquare > chiSquareThreshold) {
      _anomalyFrames++;
      if (_anomalyFrames >= _anomalyThreshold) {
        _reliable = false;
      }
      return null; // Don't trust this reading
    } else {
      _anomalyFrames = 0;
      _reliable = true;
    }

    // Compute heading from calibrated X/Y
    // heading = atan2(-cy, cx) for NED frame
    // Convert to ENU: heading = atan2(cx, cy)
    final heading = math.atan2(cx, cy);
    return heading;
  }

  /// Simplified ellipsoid fitting (sphere fit with bias estimation).
  ///
  /// Full DAEPSO (Differential Adaptive Evolutionary Particle Swarm
  /// Optimization) is too heavy for real-time. We use a simpler approach:
  ///
  /// Minimize: Σ (||m_i - b||² - R²)²
  /// Closed-form solution for sphere center:
  ///   b = mean(m_i) + correction_from_least_squares
  void _fitEllipsoid() {
    if (_readings.length < _minReadingsForFit) return;

    // Compute mean
    double sx = 0, sy = 0, sz = 0;
    for (final r in _readings) {
      sx += r[0]; sy += r[1]; sz += r[2];
    }
    final n = _readings.length.toDouble();
    final meanX = sx / n, meanY = sy / n, meanZ = sz / n;

    // The centroid is a reasonable estimate of hard-iron bias
    // for a roughly uniform distribution of headings
    bx = meanX;
    by = meanY;
    bz = meanZ;

    // Estimate Earth field magnitude from calibrated readings
    double sumMag = 0;
    for (final r in _readings) {
      final dx = r[0] - bx, dy = r[1] - by, dz = r[2] - bz;
      sumMag += math.sqrt(dx * dx + dy * dy + dz * dz);
    }
    earthFieldMagnitude = sumMag / n;
  }

  /// Force unreliable (e.g., detected magnetic interference)
  void forceUnreliable() {
    _reliable = false;
    _anomalyFrames = _anomalyThreshold;
  }

  /// Reset calibration
  void reset() {
    bx = 0; by = 0; bz = 0;
    _readings.clear();
    _reliable = true;
    _anomalyFrames = 0;
  }
}

// ══════════════════════════════════════════
// DIFFERENTIAL BAROMETRIC ALTIMETRY
// ══════════════════════════════════════════

/// Computes relative altitude between this device and a peer
/// using raw barometric pressure exchange.
///
/// Formula (hypsometric equation):
///   Δh = (T / α) · [1 - (P₂/P₁)^(R·α / (g·M))]
///
/// Simplified (for small Δh, near sea level):
///   Δh ≈ 44330 · [1 - (P₂/P₁)^(1/5.255)]
///
/// Or more practically (linear approximation, valid for < 1000m):
///   Δh ≈ (P₁ - P₂) / (ρ · g)
///   where ρ ≈ 1.225 kg/m³, g ≈ 9.80665 m/s²
///   Simplifies to: Δh ≈ (P₁ - P₂) · 8.43 meters per hPa
///
/// Advantage of DIFFERENTIAL barometry:
///   Both devices share the same weather system, so systematic
///   pressure drift (weather, HVAC) cancels out:
///   Δh_true = (P_self - P_peer) · 8.43
///   Weather error ε_weather is identical → cancels in subtraction.
///
/// Floor detection:
///   floor_difference = round(Δh / floor_height)
///   Typical floor_height = 3.0 meters (adjustable)
class DifferentialBarometer {
  /// Floor height (meters)
  double floorHeight = 3.0;

  /// Noise threshold for floor detection (meters)
  double floorDetectionThreshold = 1.0;

  /// Local pressure buffer for smoothing
  final List<double> _localPressures = [];
  static const int _pressureBufferSize = 20;

  /// Conversion constant: meters per hPa (approximate)
  /// Derived from: 1 hPa ≈ 8.43 m at sea level
  static const double _metersPerHpa = 8.43;

  /// Current smoothed local pressure (hPa)
  double _smoothedLocal = 0;

  double get smoothedPressure => _smoothedLocal;

  /// Update with a new local barometer reading (hPa)
  void updateLocalPressure(double pressureHpa) {
    _localPressures.add(pressureHpa);
    if (_localPressures.length > _pressureBufferSize) {
      _localPressures.removeAt(0);
    }
    _smoothedLocal = _localPressures.fold<double>(0, (s, p) => s + p) /
        _localPressures.length;
  }

  /// Compute relative altitude to peer.
  /// Returns (Δh in meters, floor difference).
  ///
  /// Δh > 0 means peer is ABOVE this device.
  /// Δh < 0 means peer is BELOW this device.
  ({double deltaH, int floorDiff}) computeRelativeAltitude(
      double peerPressureHpa) {
    if (_smoothedLocal == 0) {
      return (deltaH: 0, floorDiff: 0);
    }

    // Δh = (P_self - P_peer) × 8.43
    // If P_self > P_peer, peer is ABOVE (higher altitude = lower pressure)
    final deltaH = (_smoothedLocal - peerPressureHpa) * _metersPerHpa;

    // Floor detection with hysteresis
    int floorDiff = 0;
    if (deltaH.abs() > floorDetectionThreshold) {
      floorDiff = (deltaH / floorHeight).round();
    }

    return (deltaH: deltaH, floorDiff: floorDiff);
  }

  /// Generate a barometer altitude factor for FGO
  SensorMeasurement? generateFactor(double peerPressureHpa, int timestampMs) {
    final result = computeRelativeAltitude(peerPressureHpa);
    if (_smoothedLocal == 0) return null;

    return SensorMeasurement(
      type: FactorType.barometerAltitude,
      timestampMs: timestampMs,
      values: Float64List.fromList([result.deltaH]),
      // Noise: ±0.5 hPa typical → ±4.2m → σ² ≈ 17.6
      // But differential cancels systematic errors → σ² ≈ 2.0
      noiseVariance: Float64List.fromList([2.0]),
      lossType: RobustLossType.huber,
      lossKernel: 5.0,
    );
  }
}
