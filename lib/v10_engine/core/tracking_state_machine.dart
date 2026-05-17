// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 — Tracking State Machine                                         ║
// ║  Governs sensor priority, mode transitions, and degradation           ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;

// ══════════════════════════════════════════
// TRACKING STATES
// ══════════════════════════════════════════

/// V10 tracking states with exact entry/exit conditions.
enum V10TrackingState {
  /// GNSS + BLE discovery active. Initial state or after long signal loss.
  macroSearching,

  /// WiFi Direct mesh active, exchanging belief + pressure data.
  cooperativeMesh,

  /// GNSS denied, moving via IMU + ZUPT PDR.
  pdrDeadReckoning,

  /// Close range (<5m), UWB/AoA active for centimeter precision.
  precisionFinding,

  /// Recovering from massive sensor conflict (FGO divergence).
  fgoRecalibration,

  /// V11: Transitioning from full-NLOS back to RF-fused.
  /// Entry: exiting fullNlosMode (NLOS ratio < 30% for 3 seconds).
  /// Exit: RF trust fully restored after 2-second ramp.
  /// Sensor weights: PDR decreasing, RF increasing linearly over 2s.
  nlosRecovery,
}

// ══════════════════════════════════════════
// SENSOR AVAILABILITY FLAGS
// ══════════════════════════════════════════

class SensorAvailability {
  bool gnssAvailable;
  double gnssAccuracyM;
  bool bleConnected;
  double bleRangeM;
  bool uwbAvailable;
  double uwbRangeM;
  bool wifiDirectConnected;
  bool imuActive;
  bool barometerActive;
  bool magnetometerReliable;
  bool visualOdometryAvailable;
  bool btAoaAvailable;
  bool btChannelSoundingAvailable;
  bool wifiRttAvailable;
  double fgoCost;          // Current FGO optimization cost
  double fgoDivergence;    // Rate of cost increase
  int outlierCount;        // Number of rejected factors
  bool isMoving;
  int peerCount;           // Number of cooperative mesh peers

  SensorAvailability({
    this.gnssAvailable = false,
    this.gnssAccuracyM = 999,
    this.bleConnected = false,
    this.bleRangeM = 999,
    this.uwbAvailable = false,
    this.uwbRangeM = 999,
    this.wifiDirectConnected = false,
    this.imuActive = false,
    this.barometerActive = false,
    this.magnetometerReliable = true,
    this.visualOdometryAvailable = false,
    this.btAoaAvailable = false,
    this.btChannelSoundingAvailable = false,
    this.wifiRttAvailable = false,
    this.fgoCost = 0,
    this.fgoDivergence = 0,
    this.outlierCount = 0,
    this.isMoving = false,
    this.peerCount = 0,
  });
}

// ══════════════════════════════════════════
// STATE MACHINE
// ══════════════════════════════════════════

/// The V10 Tracking State Machine determines which sensors to trust
/// and how to weight them in the FGO based on environmental conditions.
///
/// State diagram:
/// ```
///   ┌─────────────────┐
///   │ MACRO_SEARCHING  │◄────── (initial / total loss)
///   └───────┬─────────┘
///           │ BLE discovered OR WiFi Direct connected
///           ▼
///   ┌─────────────────┐       ┌────────────────────┐
///   │COOPERATIVE_MESH │◄─────►│ PDR_DEAD_RECKONING │
///   └───────┬─────────┘       └────────────────────┘
///           │ UWB available AND range < 5m
///           ▼
///   ┌─────────────────┐
///   │PRECISION_FINDING│
///   └───────┬─────────┘
///           │ FGO cost spike > 10× baseline
///           ▼
///   ┌─────────────────┐
///   │FGO_RECALIBRATION│───► (any state based on recovery)
///   └─────────────────┘
/// ```
class TrackingStateMachine {
  V10TrackingState _state = V10TrackingState.macroSearching;
  V10TrackingState _previousState = V10TrackingState.macroSearching;
  DateTime _lastTransition = DateTime.now();
  DateTime _stateEntryTime = DateTime.now();

  /// Minimum dwell time before allowing another transition (hysteresis)
  static const Duration _minDwell = Duration(seconds: 3);

  /// FGO cost baseline (rolling average of "good" costs)
  double _baselineCost = 0;
  int _baselineSamples = 0;

  /// Consecutive frames in current candidate state before transitioning
  int _candidateFrames = 0;
  V10TrackingState? _candidateState;
  static const int _requiredFrames = 5;

  V10TrackingState get state => _state;
  V10TrackingState get previousState => _previousState;
  Duration get timeInState => DateTime.now().difference(_stateEntryTime);

  /// Evaluate sensor availability and return the current state.
  /// This is called every sensor fusion tick (~10 Hz).
  V10TrackingState evaluate(SensorAvailability sensors) {
    // ── FGO RECALIBRATION CHECK (highest priority) ──
    // Entry: FGO cost > 10× baseline AND outlier count > 30% of factors
    if (_state != V10TrackingState.fgoRecalibration) {
      if (_baselineSamples > 10 &&
          sensors.fgoCost > _baselineCost * 10 &&
          sensors.outlierCount > 5) {
        _transitionTo(V10TrackingState.fgoRecalibration);
        return _state;
      }
    }

    // ── Update FGO cost baseline during stable states ──
    if (_state != V10TrackingState.fgoRecalibration && sensors.fgoCost > 0) {
      _baselineCost = (_baselineCost * _baselineSamples + sensors.fgoCost) /
          (_baselineSamples + 1);
      _baselineSamples = math.min(_baselineSamples + 1, 100);
    }

    // ── State-specific transitions ──
    final desired = _computeDesiredState(sensors);
    _applyHysteresis(desired);
    return _state;
  }

  /// Compute the desired state purely from sensor availability
  V10TrackingState _computeDesiredState(SensorAvailability sensors) {
    // PRECISION_FINDING: UWB available AND close range
    // Entry: uwbAvailable AND uwbRangeM < 5.0
    // Exit: uwbRangeM > 8.0 OR !uwbAvailable (with hysteresis)
    if (_state == V10TrackingState.precisionFinding) {
      if (sensors.uwbAvailable && sensors.uwbRangeM < 8.0) {
        return V10TrackingState.precisionFinding; // Stay
      }
      // Fall through to check other states
    }
    if (sensors.uwbAvailable && sensors.uwbRangeM < 5.0) {
      return V10TrackingState.precisionFinding;
    }

    // FGO_RECALIBRATION: Recovery
    // Exit: fgoCost < 2× baseline AND outlierCount < 3
    if (_state == V10TrackingState.fgoRecalibration) {
      if (sensors.fgoCost < _baselineCost * 2 && sensors.outlierCount < 3) {
        // Recovered — return to appropriate state
        return _computeNonRecalibrationState(sensors);
      }
      return V10TrackingState.fgoRecalibration; // Stay
    }

    return _computeNonRecalibrationState(sensors);
  }

  V10TrackingState _computeNonRecalibrationState(SensorAvailability sensors) {
    // PDR_DEAD_RECKONING: GNSS denied, must rely on IMU
    // Entry: !gnssAvailable AND imuActive AND isMoving AND !uwbAvailable
    // Exit: gnssAvailable AND gnssAccuracyM < 15
    if (!sensors.gnssAvailable && sensors.imuActive && sensors.isMoving) {
      if (!sensors.uwbAvailable || sensors.uwbRangeM > 10) {
        return V10TrackingState.pdrDeadReckoning;
      }
    }

    // COOPERATIVE_MESH: WiFi Direct connected with peers
    // Entry: wifiDirectConnected AND peerCount > 0
    // Exit: !wifiDirectConnected AND peerCount == 0 for > 10s
    if (sensors.wifiDirectConnected && sensors.peerCount > 0) {
      return V10TrackingState.cooperativeMesh;
    }

    // MACRO_SEARCHING: Default / initial state
    // Entry: No BLE, no WiFi Direct, using GNSS + discovery
    // Exit: bleConnected OR wifiDirectConnected
    if (!sensors.bleConnected && !sensors.wifiDirectConnected) {
      return V10TrackingState.macroSearching;
    }

    // BLE connected but no WiFi Direct — still cooperative mesh
    // if we're getting peer data via BLE
    if (sensors.bleConnected && sensors.bleRangeM < 30) {
      return V10TrackingState.cooperativeMesh;
    }

    return V10TrackingState.macroSearching;
  }

  /// Apply hysteresis: require N consecutive frames in the candidate
  /// state before actually transitioning.
  void _applyHysteresis(V10TrackingState desired) {
    if (desired == _state) {
      _candidateState = null;
      _candidateFrames = 0;
      return;
    }

    // Check minimum dwell time
    if (DateTime.now().difference(_lastTransition) < _minDwell) return;

    if (desired == _candidateState) {
      _candidateFrames++;
      if (_candidateFrames >= _requiredFrames) {
        _transitionTo(desired);
        _candidateState = null;
        _candidateFrames = 0;
      }
    } else {
      _candidateState = desired;
      _candidateFrames = 1;
    }
  }

  void _transitionTo(V10TrackingState newState) {
    _previousState = _state;
    _state = newState;
    _lastTransition = DateTime.now();
    _stateEntryTime = DateTime.now();
  }

  /// Force a specific state (for edge case handling)
  void forceState(V10TrackingState state) {
    _transitionTo(state);
  }

  /// Get sensor weights for the current state.
  /// Returns a map of FactorType → weight multiplier.
  Map<String, double> get sensorWeights {
    switch (_state) {
      case V10TrackingState.macroSearching:
        return {
          'gnss': 1.0,
          'ble_rssi': 0.3,     // Loose constraint only
          'pdr': 0.5,
          'magnetometer': 0.7,
          'barometer': 0.5,
          'uwb': 0.0,          // Not available
          'visual': 0.0,
        };
      case V10TrackingState.cooperativeMesh:
        return {
          'gnss': 0.8,
          'ble_rssi': 0.5,
          'pdr': 0.7,
          'magnetometer': 0.7,
          'barometer': 0.8,    // Differential baro with peer
          'uwb': 0.0,
          'visual': 0.3,
          'peer_range': 0.9,
          'peer_bearing': 0.7,
          'pseudorange_dd': 0.95,
        };
      case V10TrackingState.pdrDeadReckoning:
        return {
          'gnss': 0.0,
          'ble_rssi': 0.4,
          'pdr': 1.0,          // Primary source
          'magnetometer': 0.5, // Reduced trust indoors
          'barometer': 0.9,
          'uwb': 0.0,
          'visual': 0.6,
          'zupt': 1.0,
        };
      case V10TrackingState.precisionFinding:
        return {
          'gnss': 0.2,         // Low weight, UWB dominates
          'ble_rssi': 0.1,     // Very low, UWB is better
          'pdr': 0.3,
          'magnetometer': 0.5,
          'barometer': 0.7,
          'uwb_tof': 1.0,     // Highest trust
          'uwb_aoa': 0.95,
          'visual': 0.5,
        };
      case V10TrackingState.fgoRecalibration:
        return {
          'gnss': 0.5,         // Only trust GNSS and strong signals
          'ble_rssi': 0.1,
          'pdr': 0.2,          // Reduce IMU trust during recal
          'magnetometer': 0.0, // Zero — could be the source of conflict
          'barometer': 0.3,
          'uwb': 0.5,
          'visual': 0.2,
        };
      case V10TrackingState.nlosRecovery:
        return {
          'gnss': 0.3,
          'ble_rssi': 0.2,     // Gradually increasing
          'pdr': 0.9,          // Still high trust in PDR
          'magnetometer': 0.5,
          'barometer': 0.6,
          'uwb': 0.3,          // Gradually increasing
          'visual': 0.3,
        };
    }
  }

  /// Get a human-readable label for the current state
  String get label {
    switch (_state) {
      case V10TrackingState.macroSearching: return 'SEARCHING';
      case V10TrackingState.cooperativeMesh: return 'MESH';
      case V10TrackingState.pdrDeadReckoning: return 'PDR';
      case V10TrackingState.precisionFinding: return 'PRECISION';
      case V10TrackingState.fgoRecalibration: return 'RECAL';
      case V10TrackingState.nlosRecovery: return 'NLOS-RECOVERY';
    }
  }
}
