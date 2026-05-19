// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 — Edge Case Handler                                              ║
// ║  Bag-of-Water, Elevator Drop, Server Rack, Multi-Floor Ghost,        ║
// ║  Rotation Problem                                                     ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import '../core/fgo_types.dart';

// ══════════════════════════════════════════
// EDGE CASE DETECTOR
// ══════════════════════════════════════════

/// Detects and handles brutal edge cases that would break naive tracking.
class EdgeCaseHandler {
  // ── State tracking ──

  final List<_RssiSnapshot> _rssiHistory = [];
  final List<_BaroSnapshot> _baroHistory = [];
  final List<_MagSnapshot> _magHistory = [];
  final List<_GyroSnapshot> _gyroHistory = [];

  /// Active edge case flags
  bool bagOfWaterActive = false;
  bool elevatorDropActive = false;
  bool serverRackActive = false;
  bool multiFloorGhostActive = false;
  bool rotationProblemActive = false;

  /// Edge case detection results
  EdgeCaseResult? lastResult;

  // ══════════════════════════════════════════
  // 1. "BAG OF WATER" EFFECT
  // ══════════════════════════════════════════

  /// The peer's phone is in their back pocket, absorbing 2.4 GHz signals.
  /// The human body (70% water) attenuates 2.4 GHz by 15-25 dB,
  /// causing a false distance jump from 2m to 15m+ instantaneously.
  ///
  /// Detection:
  ///   1. RSSI drops > 15 dB in < 1 second
  ///   2. Previous RSSI was stable (σ < 3 dB over last 5s)
  ///   3. IMU shows no significant movement (user didn't actually walk away)
  ///   4. GPS (if available) confirms no position change
  ///
  /// Handling:
  ///   1. Flag the RSSI readings as "body-absorbed"
  ///   2. Set BLE RSSI factor weight to 0.05 (nearly zero)
  ///   3. If UWB available → trust UWB (900 MHz+ is less affected)
  ///   4. If PDR running → maintain PDR position, ignore RSSI
  ///   5. Wait for 3 consecutive "normal" readings before recovery
  ///
  /// Recovery:
  ///   RSSI returns within 5 dB of pre-drop median for 3 readings
  void detectBagOfWater({
    required double currentRssi,
    required bool isMoving,
    required bool gpsPositionChanged,
    required int timestampMs,
  }) {
    _rssiHistory.add(_RssiSnapshot(rssi: currentRssi, timestampMs: timestampMs));
    if (_rssiHistory.length > 50) _rssiHistory.removeAt(0);

    if (_rssiHistory.length < 10) return;

    // Compute recent median and stability
    final recent5s = _rssiHistory.where(
        (s) => timestampMs - s.timestampMs < 5000).toList();
    if (recent5s.length < 5) return;

    final sorted = recent5s.map((s) => s.rssi).toList()..sort();
    final median = sorted[sorted.length ~/ 2];
    final mean = sorted.fold<double>(0, (s, v) => s + v) / sorted.length;
    final variance = sorted.fold<double>(0,
        (s, v) => s + (v - mean) * (v - mean)) / sorted.length;
    final sigma = math.sqrt(variance);

    if (!bagOfWaterActive) {
      // Detection: sudden drop + was stable + not actually moving
      final prevMedian = _getMedian(_rssiHistory.sublist(
          math.max(0, _rssiHistory.length - 15),
          math.max(0, _rssiHistory.length - 5)));

      if (prevMedian != null &&
          currentRssi - prevMedian < -15 &&  // > 15 dB drop
          sigma < 3.0 &&                       // Was stable before
          !isMoving &&                         // User didn't walk away
          !gpsPositionChanged) {               // GPS confirms no movement
        bagOfWaterActive = true;
        lastResult = EdgeCaseResult(
          type: EdgeCaseType.bagOfWater,
          action: EdgeCaseAction.suppressSensor,
          sensorToSuppress: FactorType.bleRssiRange,
          suppressionWeight: 0.05,
          message: 'Body absorption detected — RSSI suppressed',
        );
      }
    } else {
      // Recovery: 3 readings close to pre-drop level
      final preDropMedian = _getPreDropMedian();
      if (preDropMedian != null && (currentRssi - preDropMedian).abs() < 5) {
        _recoveryCount++;
        if (_recoveryCount >= 3) {
          bagOfWaterActive = false;
          _recoveryCount = 0;
          lastResult = EdgeCaseResult(
            type: EdgeCaseType.bagOfWater,
            action: EdgeCaseAction.recover,
            message: 'Body absorption cleared',
          );
        }
      } else {
        _recoveryCount = 0;
      }
    }
  }

  int _recoveryCount = 0;
  double? _preDropMedianCache;

  double? _getPreDropMedian() {
    if (_preDropMedianCache != null) return _preDropMedianCache;
    // Find the median before the drop event
    if (_rssiHistory.length < 15) return null;
    final preDropWindow = _rssiHistory.sublist(0,
        math.min(10, _rssiHistory.length));
    _preDropMedianCache = _getMedian(preDropWindow);
    return _preDropMedianCache;
  }

  // ══════════════════════════════════════════
  // 2. ELEVATOR DROP
  // ══════════════════════════════════════════

  /// User enters an elevator: barometer pressure spikes rapidly
  /// while GNSS is simultaneously lost (steel elevator cage blocks signal).
  ///
  /// Detection:
  ///   1. Barometric pressure change rate > 0.5 hPa/s
  ///      (normal walking: < 0.1 hPa/s, elevator: 1-3 hPa/s)
  ///   2. Simultaneous GNSS loss or accuracy degradation > 50m
  ///   3. IMU shows no horizontal movement (stillness in X/Y)
  ///   4. Vertical acceleration spike (elevator start/stop)
  ///
  /// Handling:
  ///   1. Lock horizontal position (don't let barometer affect X/Y)
  ///   2. Set GNSS factor weight to 0.0 (it's going to be multipath garbage)
  ///   3. Let barometer drive Z only (altitude change)
  ///   4. Track floor changes from pressure delta:
  ///      Δfloor = round(ΔP × 8.43 / floor_height)
  ///   5. Apply ZUPT for horizontal velocity (user is standing still)
  ///
  /// Recovery:
  ///   Barometer pressure rate < 0.1 hPa/s for 5 seconds AND
  ///   GNSS reacquired with accuracy < 20m
  void detectElevatorDrop({
    required double baroPressureHpa,
    required bool gnssAvailable,
    required double gnssAccuracyM,
    required bool isMovingHorizontally,
    required int timestampMs,
  }) {
    _baroHistory.add(_BaroSnapshot(
        pressure: baroPressureHpa, timestampMs: timestampMs));
    if (_baroHistory.length > 100) _baroHistory.removeAt(0);

    if (_baroHistory.length < 5) return;

    // Compute pressure change rate (hPa/s)
    final pressureRate = _computePressureRate();

    if (!elevatorDropActive) {
      if (pressureRate.abs() > 0.5 &&           // Rapid pressure change
          (!gnssAvailable || gnssAccuracyM > 50) && // GNSS degraded
          !isMovingHorizontally) {                // Not walking
        elevatorDropActive = true;
        lastResult = EdgeCaseResult(
          type: EdgeCaseType.elevatorDrop,
          action: EdgeCaseAction.lockHorizontal,
          sensorToSuppress: FactorType.gnssAbsolute,
          suppressionWeight: 0.0,
          message: 'Elevator detected — horizontal locked, tracking altitude',
          metadata: {'pressureRate': pressureRate},
        );
      }
    } else {
      // Recovery
      if (pressureRate.abs() < 0.1 &&
          gnssAvailable && gnssAccuracyM < 20) {
        _elevatorStableFrames++;
        if (_elevatorStableFrames > 50) { // ~5 seconds at 10 Hz
          elevatorDropActive = false;
          _elevatorStableFrames = 0;
          lastResult = EdgeCaseResult(
            type: EdgeCaseType.elevatorDrop,
            action: EdgeCaseAction.recover,
            message: 'Elevator exit detected',
          );
        }
      } else {
        _elevatorStableFrames = 0;
      }
    }
  }

  int _elevatorStableFrames = 0;

  double _computePressureRate() {
    if (_baroHistory.length < 3) return 0;
    final latest = _baroHistory.last;
    final older = _baroHistory[_baroHistory.length - 3];
    final dt = (latest.timestampMs - older.timestampMs) / 1000.0;
    if (dt < 0.01) return 0;
    return (latest.pressure - older.pressure) / dt;
  }

  // ══════════════════════════════════════════
  // 3. SERVER RACK (MAGNETIC INTERFERENCE)
  // ══════════════════════════════════════════

  /// User walks past massive magnetic interference (server room, industrial
  /// equipment, rebar in concrete, car engine, etc.) destroying the compass.
  ///
  /// Detection (via CompassCalibrator's Chi-Square test):
  ///   1. Magnetometer magnitude deviates > 30% from Earth field
  ///   2. Heading change rate > 90°/s without corresponding gyro rotation
  ///   3. Chi-square test fails (handled by CompassCalibrator)
  ///
  /// Handling:
  ///   1. Drop magnetometer factor weight to 0.0 immediately
  ///   2. Rely PURELY on gyro integration for heading
  ///   3. If PDR active → gyro provides heading, PDR provides displacement
  ///   4. If GNSS available → use course-over-ground as heading backup
  ///
  /// Recovery:
  ///   Magnetometer magnitude returns within 10% of expected Earth field
  ///   for > 5 consecutive readings
  void detectServerRack({
    required double magX, required double magY, required double magZ,
    required double expectedEarthField,
    required double gyroYawRate,
    required double compassHeadingRate,
    required int timestampMs,
  }) {
    final mag = math.sqrt(magX * magX + magY * magY + magZ * magZ);
    _magHistory.add(_MagSnapshot(
      magnitude: mag, timestampMs: timestampMs));
    if (_magHistory.length > 50) _magHistory.removeAt(0);

    if (!serverRackActive) {
      // Detection: magnitude way off OR heading spinning without gyro
      final magDeviation = (mag - expectedEarthField).abs() /
          expectedEarthField;

      final headingVsGyro = (compassHeadingRate - gyroYawRate).abs();

      if (magDeviation > 0.30 || headingVsGyro > math.pi / 2) {
        _serverRackFrames++;
        if (_serverRackFrames >= 3) {
          serverRackActive = true;
          lastResult = EdgeCaseResult(
            type: EdgeCaseType.serverRack,
            action: EdgeCaseAction.suppressSensor,
            sensorToSuppress: FactorType.magnetometerHeading,
            suppressionWeight: 0.0,
            message: 'Magnetic interference — compass disabled, using gyro',
          );
        }
      } else {
        _serverRackFrames = 0;
      }
    } else {
      // Recovery: magnitude back to normal
      final magDeviation = (mag - expectedEarthField).abs() /
          expectedEarthField;
      if (magDeviation < 0.10) {
        _serverRackRecovery++;
        if (_serverRackRecovery >= 5) {
          serverRackActive = false;
          _serverRackRecovery = 0;
          _serverRackFrames = 0;
          lastResult = EdgeCaseResult(
            type: EdgeCaseType.serverRack,
            action: EdgeCaseAction.recover,
            message: 'Magnetic field normal — compass re-enabled',
          );
        }
      } else {
        _serverRackRecovery = 0;
      }
    }
  }

  int _serverRackFrames = 0;
  int _serverRackRecovery = 0;

  // ══════════════════════════════════════════
  // 4. MULTI-FLOOR GHOST
  // ══════════════════════════════════════════

  /// Peer appears ~2 meters away on the 2D map, but is actually
  /// 1 floor directly above/below.
  ///
  /// Detection:
  ///   1. BLE RSSI suggests < 5m distance
  ///   2. Differential barometer shows Δh > 2.5m (≈ 1 floor)
  ///   3. UWB (if available) shows significant elevation angle
  ///   4. 2D bearing is "straight ahead" but user can't see peer
  ///
  /// Handling:
  ///   1. Show "Different Floor" indicator in UI
  ///   2. Add floor level to distance display: "2m away, 1 floor up"
  ///   3. Modify FGO: Add a floor constraint factor that prevents
  ///      the solver from collapsing the 3D distance to 2D
  ///   4. True 3D distance = √(d_horizontal² + Δh²)
  ///   5. If UWB AoA available: use elevation angle to confirm floor
  ///
  /// This does NOT suppress any sensors — it adds contextual information.
  ({bool detected, int floorDiff, double trueDistance3D})
  detectMultiFloorGhost({
    required double estimatedDistance2D,
    required double deltaH,
    required double floorHeight,
  }) {
    final absDeltaH = deltaH.abs();
    final floorDiff = (deltaH / floorHeight).round();
    final trueDistance3D = math.sqrt(
        estimatedDistance2D * estimatedDistance2D + deltaH * deltaH);

    // Ghost detection: close in 2D but on different floor
    if (estimatedDistance2D < 5.0 && absDeltaH > floorHeight * 0.7) {
      multiFloorGhostActive = true;
      lastResult = EdgeCaseResult(
        type: EdgeCaseType.multiFloorGhost,
        action: EdgeCaseAction.addContext,
        message: floorDiff > 0
            ? 'Peer is $floorDiff floor(s) above'
            : 'Peer is ${floorDiff.abs()} floor(s) below',
        metadata: {
          'floorDiff': floorDiff,
          'trueDistance3D': trueDistance3D,
          'deltaH': deltaH,
        },
      );
      return (detected: true, floorDiff: floorDiff,
          trueDistance3D: trueDistance3D);
    }

    multiFloorGhostActive = false;
    return (detected: false, floorDiff: 0,
        trueDistance3D: estimatedDistance2D);
  }

  // ══════════════════════════════════════════
  // 5. ROTATION PROBLEM
  // ══════════════════════════════════════════

  /// User is rapidly spinning in circles while running.
  /// This creates:
  ///   - Gyro integration drift (accumulates with each revolution)
  ///   - Magnetometer whipping (centripetal effects on reading)
  ///   - RSSI antenna pattern modulation (signal varies with body orientation)
  ///   - PDR step detection false positives (centripetal acceleration)
  ///
  /// Detection:
  ///   1. Gyro yaw rate > 180°/s sustained for > 1 second
  ///   2. Compass heading changing > 360° in < 2 seconds
  ///
  /// Handling:
  ///   1. Freeze bearing display (show last stable bearing)
  ///   2. Reduce magnetometer weight to 0.1 (gyro drift is better than spinning)
  ///   3. Increase PDR step detection threshold (reject centripetal accel)
  ///   4. Average RSSI over full rotation (antenna pattern averages out)
  ///   5. When rotation stops: allow 2-second settling period before
  ///      re-enabling normal heading
  ///
  /// Recovery:
  ///   Gyro yaw rate < 30°/s for 2 consecutive seconds
  void detectRotationProblem({
    required double gyroYawRate, // rad/s
    required int timestampMs,
  }) {
    _gyroHistory.add(_GyroSnapshot(
        yawRate: gyroYawRate, timestampMs: timestampMs));
    if (_gyroHistory.length > 100) _gyroHistory.removeAt(0);

    if (!rotationProblemActive) {
      // Detection: sustained high yaw rate
      final recent1s = _gyroHistory.where(
          (s) => timestampMs - s.timestampMs < 1000).toList();
      if (recent1s.length >= 10) {
        final avgYawRate = recent1s
            .fold<double>(0, (s, g) => s + g.yawRate.abs()) / recent1s.length;
        if (avgYawRate > math.pi) { // > 180°/s
          rotationProblemActive = true;
          _rotationStopMs = null;
          lastResult = EdgeCaseResult(
            type: EdgeCaseType.rotationProblem,
            action: EdgeCaseAction.freezeBearing,
            message: 'Rapid rotation — bearing frozen',
          );
        }
      }
    } else {
      // Recovery: low yaw rate for 2 seconds
      if (gyroYawRate.abs() < math.pi / 6) { // < 30°/s
        _rotationStopMs ??= timestampMs;
        if (timestampMs - _rotationStopMs! > 2000) {
          rotationProblemActive = false;
          _rotationStopMs = null;
          lastResult = EdgeCaseResult(
            type: EdgeCaseType.rotationProblem,
            action: EdgeCaseAction.recover,
            message: 'Rotation stopped — bearing active',
          );
        }
      } else {
        _rotationStopMs = null;
      }
    }
  }

  int? _rotationStopMs;

  // ── Utility ──

  double? _getMedian(List<_RssiSnapshot> snapshots) {
    if (snapshots.isEmpty) return null;
    final sorted = snapshots.map((s) => s.rssi).toList()..sort();
    return sorted[sorted.length ~/ 2];
  }

  /// Apply edge case modifications to sensor weights.
  /// Called by the state machine to get adjusted weights.
  Map<FactorType, double> getWeightOverrides() {
    final overrides = <FactorType, double>{};

    if (bagOfWaterActive) {
      overrides[FactorType.bleRssiRange] = 0.05;
    }
    if (elevatorDropActive) {
      overrides[FactorType.gnssAbsolute] = 0.0;
      overrides[FactorType.gnssPseudorange] = 0.0;
    }
    if (serverRackActive) {
      overrides[FactorType.magnetometerHeading] = 0.0;
    }
    if (rotationProblemActive) {
      overrides[FactorType.magnetometerHeading] = 0.1;
    }

    return overrides;
  }

  /// Reset all edge case state
  void reset() {
    _rssiHistory.clear();
    _baroHistory.clear();
    _magHistory.clear();
    _gyroHistory.clear();
    bagOfWaterActive = false;
    elevatorDropActive = false;
    serverRackActive = false;
    multiFloorGhostActive = false;
    rotationProblemActive = false;
    _recoveryCount = 0;
    _elevatorStableFrames = 0;
    _serverRackFrames = 0;
    _serverRackRecovery = 0;
    _rotationStopMs = null;
    _preDropMedianCache = null;
  }
}

// ══════════════════════════════════════════
// EDGE CASE TYPES & RESULTS
// ══════════════════════════════════════════

enum EdgeCaseType {
  bagOfWater,
  elevatorDrop,
  serverRack,
  multiFloorGhost,
  rotationProblem,
}

enum EdgeCaseAction {
  suppressSensor,   // Reduce a specific sensor's weight
  lockHorizontal,   // Freeze horizontal position
  freezeBearing,    // Freeze bearing display
  addContext,        // Add contextual information (e.g., floor indicator)
  recover,          // Edge case resolved, normal operation
}

class EdgeCaseResult {
  final EdgeCaseType type;
  final EdgeCaseAction action;
  final FactorType? sensorToSuppress;
  final double suppressionWeight;
  final String message;
  final Map<String, dynamic>? metadata;

  const EdgeCaseResult({
    required this.type,
    required this.action,
    this.sensorToSuppress,
    this.suppressionWeight = 1.0,
    required this.message,
    this.metadata,
  });
}

// ── Internal snapshot types ──

class _RssiSnapshot {
  final double rssi;
  final int timestampMs;
  const _RssiSnapshot({required this.rssi, required this.timestampMs});
}

class _BaroSnapshot {
  final double pressure;
  final int timestampMs;
  const _BaroSnapshot({required this.pressure, required this.timestampMs});
}

class _MagSnapshot {
  final double magnitude;
  final int timestampMs;
  const _MagSnapshot({required this.magnitude, required this.timestampMs});
}

class _GyroSnapshot {
  final double yawRate;
  final int timestampMs;
  const _GyroSnapshot({required this.yawRate, required this.timestampMs});
}
