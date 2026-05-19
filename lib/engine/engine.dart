// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 SPATIAL AWARENESS ENGINE — Master Orchestrator                   ║
// ║  Integrates FGO, State Machine, PDR, Ranging, Mesh, Edge Cases       ║
// ║  Drop-in replacement for SmartFusion + KalmanFilter + IMUTracker     ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'core/fgo_types.dart';
import 'core/fgo_solver.dart';
import 'core/tracking_state_machine.dart';
import 'sensors/pdr_engine.dart';
import 'sensors/ranging_pipeline.dart';
import 'mesh/cooperative_mesh.dart';
import 'edge_cases/edge_case_handler.dart';
import '../network/platform_channels.dart';
import '../network/ffi_bridge.dart';

// ══════════════════════════════════════════
// ENGINE OUTPUT — What the UI consumes
// ══════════════════════════════════════════

/// The V10 engine output, consumed by the UI every tick.
/// This replaces the old SmartFusion/KalmanFilter output.
class V10EngineOutput {
  /// Estimated distance to peer (meters)
  final double distanceM;

  /// Distance uncertainty (1-sigma, meters)
  final double distanceSigmaM;

  /// Bearing to peer (radians, relative to device heading)
  final double? bearingRad;

  /// Bearing uncertainty (radians)
  final double? bearingSigmaRad;

  /// Elevation angle to peer (radians, positive = above)
  final double? elevationRad;

  /// Floor difference (positive = peer is above)
  final int floorDifference;

  /// Current tracking state
  final V10TrackingState trackingState;

  /// Active ranging layer
  final RangingLayer rangingLayer;

  /// Compass heading (calibrated, radians)
  final double headingRad;

  /// Is the user moving?
  final bool isMoving;

  /// Is ZUPT active? (zero velocity)
  final bool isZupt;

  /// FGO convergence info
  final bool fgoConverged;
  final int fgoIterations;
  final Duration fgoComputeTime;
  final int outlierCount;

  /// Position uncertainty (meters)
  final double positionUncertaintyM;

  /// Overall confidence (0.0 to 1.0)
  final double confidence;

  /// Active edge cases
  final List<EdgeCaseResult> activeEdgeCases;

  /// Peer count in mesh
  final int peerCount;

  /// Step count
  final int stepCount;

  /// Raw RSSI (for debug display)
  final double rawRssi;

  /// Human-readable status
  final String statusMessage;

  const V10EngineOutput({
    required this.distanceM,
    required this.distanceSigmaM,
    this.bearingRad,
    this.bearingSigmaRad,
    this.elevationRad,
    required this.floorDifference,
    required this.trackingState,
    required this.rangingLayer,
    required this.headingRad,
    required this.isMoving,
    required this.isZupt,
    required this.fgoConverged,
    required this.fgoIterations,
    required this.fgoComputeTime,
    required this.outlierCount,
    required this.positionUncertaintyM,
    required this.confidence,
    required this.activeEdgeCases,
    required this.peerCount,
    required this.stepCount,
    required this.rawRssi,
    required this.statusMessage,
  });
}

// ══════════════════════════════════════════
// V10 ENGINE
// ══════════════════════════════════════════

/// The V10 Spatial Awareness Engine.
///
/// This is the single entry point that replaces:
///   - SmartFusion (Kalman + RSSI distance)
///   - IMUTracker (simple movement detection)
///   - CompassFilter (simple low-pass)
///   - DirectionEngine (RSSI trend + GPS bearing)
///   - ConfidenceScorer (heuristic scoring)
///   - ModeSwitcher (threshold-based mode switching)
///
/// Architecture:
/// ```
///   Sensor Inputs ──► V10Engine ──► V10EngineOutput
///        │                │
///        │    ┌───────────┼───────────────┐
///        │    │           │               │
///        ▼    ▼           ▼               ▼
///   RangingPipeline   PDREngine    CoopMesh    EdgeCaseHandler
///     (UWB/BLE/RF)   (Step/ZUPT)  (Beliefs)   (Anomalies)
///        │              │             │              │
///        └──────────────┴─────────────┴──────────────┘
///                        │
///                        ▼
///            TrackingStateMachine ──► Sensor Weights
///                        │
///                        ▼
///               SlidingWindowFGO (in Isolate)
///                        │
///                        ▼
///                   PoseState (optimized)
/// ```
class V10Engine {
  // ── Sub-systems ──
  final _fgo = SlidingWindowFGO();
  final _stateMachine = TrackingStateMachine();
  final _pdr = PDREngine();
  final _compassCal = CompassCalibrator();
  final _diffBaro = DifferentialBarometer();
  final _ranging = RangingPipeline();
  final _mesh = CooperativeMeshManager();
  final _edgeCases = EdgeCaseHandler();

  // ── Platform channels ──
  final _uwbChannel = UwbPlatformChannel();
  final _chreChannel = ChrePlatformChannel();
  final _baroChannel = BarometerPlatformChannel();
  final _gnssChannel = RawGnssPlatformChannel();

  // ── Isolate runner ──
  final _isolateRunner = IsolateFGORunner();

  // ── State ──
  double _lastRawRssi = -100;
  double _lastDistance = 999;
  double _lastBearing = 0;
  double _compassHeading = 0;
  bool _isMoving = false;
  int _currentFloor = 0;
  double _lastGpsAccuracy = 999;
  bool _gnssAvailable = false;
  int _poseCounter = 0;
  DateTime _lastFgoSolve = DateTime.now();
  FGOResult? _lastFgoResult;
  V10EngineOutput? _lastOutput;

  // ── FGO solve rate ──
  static const Duration _fgoSolveInterval = Duration(milliseconds: 100);

  // ── Output stream ──
  final _outputController = StreamController<V10EngineOutput>.broadcast();

  /// Stream of engine outputs (subscribe from UI)
  Stream<V10EngineOutput> get output => _outputController.stream;

  /// Latest output (for synchronous access)
  V10EngineOutput? get latestOutput => _lastOutput;

  /// Current tracking state
  V10TrackingState get trackingState => _stateMachine.state;

  /// Initialize the engine (call once at startup)
  Future<void> initialize() async {
    // Start the FGO isolate
    await _isolateRunner.start();

    // Initialize platform channels (non-fatal if unsupported)
    await _uwbChannel.initialize();
    await _chreChannel.initialize();
    await _baroChannel.initialize();
    await _gnssChannel.initialize();

    // Configure CHRE sensor batching if available
    if (_chreChannel.isAvailable) {
      await _chreChannel.configureBatching(
        accelRateHz: 100,
        gyroRateHz: 100,
        baroRateHz: 10,
        batchDurationMs: 1000,
      );
    }

    // Subscribe to platform channel events
    _uwbChannel.onUpdate = _onUwbUpdate;
    _chreChannel.onBatch = _onChreBatch;
    _baroChannel.onPressure = _onBaroPressure;
    _gnssChannel.onMeasurement = _onRawGnss;

    // Subscribe to FGO results
    _isolateRunner.results.listen(_onFgoResult);

    // Add initial pose variable
    _addPoseVariable();
  }

  /// Dispose all resources
  void dispose() {
    _isolateRunner.stop();
    _outputController.close();
  }

  // ══════════════════════════════════════════
  // SENSOR INPUT API — Called by the UI layer
  // ══════════════════════════════════════════

  /// Process accelerometer reading (from sensors_plus)
  void onAccelerometer(double x, double y, double z) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _pdr.processAccelerometer(x, y, z, now);
    _isMoving = !_pdr.isZupt;

    // Edge case: rotation detection
    // (gyro yaw rate is processed separately)

    // Drain PDR measurements into FGO
    final pdrMeasurements = _pdr.drainPendingMeasurements();
    for (final m in pdrMeasurements) {
      _isolateRunner.sendMeasurement(m);
    }
  }

  /// Process gyroscope reading
  void onGyroscope(double wx, double wy, double wz, double dtSeconds) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _pdr.processGyroscope(wx, wy, wz, dtSeconds, now);

    // Edge case: rotation problem
    _edgeCases.detectRotationProblem(
      gyroYawRate: wz,
      timestampMs: now,
    );
  }

  /// Process magnetometer reading
  void onMagnetometer(double mx, double my, double mz) {
    final now = DateTime.now().millisecondsSinceEpoch;

    // Edge case: server rack (magnetic interference)
    _edgeCases.detectServerRack(
      magX: mx, magY: my, magZ: mz,
      expectedEarthField: _compassCal.earthFieldMagnitude,
      gyroYawRate: 0, // TODO: pipe from gyro
      compassHeadingRate: 0, // TODO: compute
      timestampMs: now,
    );

    // Compass calibration + chi-square test
    final calibratedHeading = _compassCal.processReading(mx, my, mz);
    if (calibratedHeading != null && !_edgeCases.serverRackActive) {
      _compassHeading = calibratedHeading;
      _pdr.updateMagnetometerHeading(
        calibratedHeading,
        _edgeCases.rotationProblemActive ? 0.05 : _compassCal.weight,
      );

      // Add magnetometer factor to FGO
      final weight = _stateMachine.sensorWeights['magnetometer'] ?? 0.7;
      if (weight > 0.01) {
        _isolateRunner.sendMeasurement(SensorMeasurement(
          type: FactorType.magnetometerHeading,
          timestampMs: now,
          values: Float64List.fromList([calibratedHeading]),
          noiseVariance: Float64List.fromList([
            (0.087 / weight) * (0.087 / weight)]), // ~5° base noise
          lossType: RobustLossType.huber,
          lossKernel: 0.5,
        ));
      }
    }
  }

  /// Process compass heading (from flutter_compass)
  void onCompassHeading(double headingDegrees) {
    _compassHeading = headingDegrees * math.pi / 180;
  }

  /// Process BLE RSSI reading
  void onBleRssi(double rssi) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _lastRawRssi = rssi;

    // Feed to RSSI fallback processor
    _ranging.onRssiUpdate(rssi, now);

    // Edge case: bag of water
    _edgeCases.detectBagOfWater(
      currentRssi: rssi,
      isMoving: _isMoving,
      gpsPositionChanged: false, // TODO: track GPS changes
      timestampMs: now,
    );

    // Generate FGO factors from ranging pipeline
    final factors = _ranging.generateFactors();
    final edgeWeights = _edgeCases.getWeightOverrides();

    for (final f in factors) {
      // Apply edge case weight overrides
      final override = edgeWeights[f.type];
      if (override != null && override < 0.01) continue; // Suppressed

      // Apply state machine weight
      final smWeight = _getStateMachineWeight(f.type);
      final adjusted = SensorMeasurement(
        type: f.type,
        timestampMs: f.timestampMs,
        values: f.values,
        noiseVariance: Float64List.fromList(
          f.noiseVariance.map((v) => v / (smWeight * smWeight + 0.001)).toList(),
        ),
        lossType: f.lossType,
        lossKernel: f.lossKernel,
      );
      _isolateRunner.sendMeasurement(adjusted);
    }

    // Trigger FGO solve if enough time has passed
    _maybeSolve();
  }

  /// Process GPS position fix
  void onGpsPosition({
    required double latitude,
    required double longitude,
    required double altitude,
    required double accuracy,
    required double speed,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _gnssAvailable = true;
    _lastGpsAccuracy = accuracy;

    // Convert lat/lon to ENU (simplified — in production, use a proper
    // geodetic library with WGS84 → ENU conversion)
    // For campus-scale, we use a local tangent plane approximation
    final enu = _llaToEnu(latitude, longitude, altitude);

    // Edge case: elevator drop
    _edgeCases.detectElevatorDrop(
      baroPressureHpa: _diffBaro.smoothedPressure,
      gnssAvailable: true,
      gnssAccuracyM: accuracy,
      isMovingHorizontally: _isMoving,
      timestampMs: now,
    );

    // Don't inject GNSS during elevator drop
    if (_edgeCases.elevatorDropActive) return;

    // GNSS factor
    final weight = _stateMachine.sensorWeights['gnss'] ?? 0.8;
    if (weight > 0.01) {
      _isolateRunner.sendMeasurement(SensorMeasurement(
        type: FactorType.gnssAbsolute,
        timestampMs: now,
        values: Float64List.fromList([enu.x, enu.y, enu.z]),
        noiseVariance: Float64List.fromList([
          accuracy * accuracy / (weight * weight),
          accuracy * accuracy / (weight * weight),
          (accuracy * 2) * (accuracy * 2), // Vertical is worse
        ]),
        lossType: RobustLossType.cauchy, // Robust to multipath
        lossKernel: 10.0,
      ));
    }

    _maybeSolve();
  }

  /// Process GPS signal loss
  void onGpsLost() {
    _gnssAvailable = false;
    _lastGpsAccuracy = 999;
  }

  /// Process peer data received via WiFi Direct / BLE
  void onPeerBelief(PeerBelief belief) {
    // Process through cooperative mesh
    final factors = _mesh.processReceivedBelief(belief);
    for (final f in factors) {
      _isolateRunner.sendMeasurement(f);
    }

    // Differential barometry
    if (belief.baroPressureHpa != null) {
      final result = _diffBaro.computeRelativeAltitude(
          belief.baroPressureHpa!);

      // Multi-floor ghost detection
      final ghostResult = _edgeCases.detectMultiFloorGhost(
        estimatedDistance2D: _lastDistance,
        deltaH: result.deltaH,
        floorHeight: _diffBaro.floorHeight,
      );
      _currentFloor = ghostResult.floorDiff;
    }

    _maybeSolve();
  }

  /// Process barometer pressure
  void _onBaroPressure(double pressureHpa, int timestampMs) {
    _diffBaro.updateLocalPressure(pressureHpa);

    // Edge case: elevator drop
    _edgeCases.detectElevatorDrop(
      baroPressureHpa: pressureHpa,
      gnssAvailable: _gnssAvailable,
      gnssAccuracyM: _lastGpsAccuracy,
      isMovingHorizontally: _isMoving,
      timestampMs: timestampMs,
    );
  }

  // ══════════════════════════════════════════
  // PLATFORM CHANNEL CALLBACKS
  // ══════════════════════════════════════════

  void _onUwbUpdate(UwbUpdate update) {
    _ranging.onUwbUpdate(
      distance: update.distance,
      azimuth: update.azimuth,
      elevation: update.elevation,
      accuracy: update.accuracy,
      timestampMs: update.timestampMs,
    );

    // Generate and inject UWB factors
    final factors = _ranging.generateFactors();
    for (final f in factors) {
      _isolateRunner.sendMeasurement(f);
    }
    _maybeSolve();
  }

  void _onChreBatch(ChreBatch batch) {
    // Process batched IMU data from CHRE / motion coprocessor
    for (final sample in batch.samples) {
      switch (batch.type) {
        case 'accel_batch':
          _pdr.processAccelerometer(sample.x, sample.y, sample.z,
              sample.timestampMs);
          break;
        case 'gyro_batch':
          // Assuming 100 Hz → dt = 10ms
          _pdr.processGyroscope(sample.x, sample.y, sample.z,
              0.01, sample.timestampMs);
          break;
      }
    }

    // Drain PDR measurements
    final pdrMeasurements = _pdr.drainPendingMeasurements();
    for (final m in pdrMeasurements) {
      _isolateRunner.sendMeasurement(m);
    }
  }

  void _onRawGnss(RawGnssMeasurement measurement) {
    // Store pseudoranges for cooperative mesh exchange
    // The DD processing happens when peer data arrives
  }

  // ══════════════════════════════════════════
  // FGO SOLVE LOOP
  // ══════════════════════════════════════════

  void _maybeSolve() {
    final now = DateTime.now();
    if (now.difference(_lastFgoSolve) < _fgoSolveInterval) return;
    _lastFgoSolve = now;

    // Add a new pose variable at each solve
    _addPoseVariable();

    // Request solve from isolate
    _isolateRunner.requestSolve();
  }

  void _addPoseVariable() {
    final pose = PoseState(
      id: _poseCounter++,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      x: _pdr.x, y: _pdr.y, z: _pdr.z,
      heading: _pdr.heading,
      floorLevel: _currentFloor,
    );
    _isolateRunner.addVariable(pose);
  }

  void _onFgoResult(FGOResult result) {
    _lastFgoResult = result;

    // Update state machine
    final sensors = SensorAvailability(
      gnssAvailable: _gnssAvailable,
      gnssAccuracyM: _lastGpsAccuracy,
      bleConnected: _lastRawRssi > -100,
      bleRangeM: _lastDistance,
      uwbAvailable: _uwbChannel.isSupported && _ranging.uwb.isAvailable,
      uwbRangeM: _ranging.bestResult?.distanceM ?? 999,
      wifiDirectConnected: _mesh.peerCount > 0,
      imuActive: true,
      barometerActive: _baroChannel.isAvailable,
      magnetometerReliable: _compassCal.isReliable,
      fgoCost: result.finalCost,
      outlierCount: result.outlierCount,
      isMoving: _isMoving,
      peerCount: _mesh.peerCount,
    );
    _stateMachine.evaluate(sensors);

    // Extract distance and bearing from FGO result
    final pose = result.latestPose;
    final dist = math.sqrt(pose.x * pose.x + pose.y * pose.y + pose.z * pose.z);
    final bearing = math.atan2(pose.y, pose.x) - _compassHeading;

    // Use ranging pipeline's best result for distance if available
    final rangingResult = _ranging.bestResult;
    final double effectiveDistance = rangingResult != null
        ? rangingResult.distanceM
        : dist.clamp(0.5, 999.0).toDouble();

    _lastDistance = effectiveDistance;
    _lastBearing = bearing;

    // Compute confidence
    final confidence = _computeConfidence(result, rangingResult);

    // Build active edge cases list
    final activeEdgeCases = <EdgeCaseResult>[];
    if (_edgeCases.bagOfWaterActive && _edgeCases.lastResult != null) {
      activeEdgeCases.add(_edgeCases.lastResult!);
    }
    if (_edgeCases.elevatorDropActive && _edgeCases.lastResult != null) {
      activeEdgeCases.add(_edgeCases.lastResult!);
    }
    if (_edgeCases.serverRackActive && _edgeCases.lastResult != null) {
      activeEdgeCases.add(_edgeCases.lastResult!);
    }
    if (_edgeCases.multiFloorGhostActive && _edgeCases.lastResult != null) {
      activeEdgeCases.add(_edgeCases.lastResult!);
    }
    if (_edgeCases.rotationProblemActive && _edgeCases.lastResult != null) {
      activeEdgeCases.add(_edgeCases.lastResult!);
    }

    // Build output
    final output = V10EngineOutput(
      distanceM: effectiveDistance.toDouble(),
      distanceSigmaM: (rangingResult?.uncertaintyM ??
          pose.positionUncertainty).toDouble(),
      bearingRad: _edgeCases.rotationProblemActive
          ? null // Frozen during rotation
          : rangingResult?.bearingRad ?? bearing,
      bearingSigmaRad: rangingResult?.layer == RangingLayer.uwb
          ? 0.087 : 0.52,
      elevationRad: rangingResult?.elevationRad,
      floorDifference: _currentFloor,
      trackingState: _stateMachine.state,
      rangingLayer: _ranging.activeLayer,
      headingRad: _compassHeading,
      isMoving: _isMoving,
      isZupt: _pdr.isZupt,
      fgoConverged: result.converged,
      fgoIterations: result.iterations,
      fgoComputeTime: result.computeTime,
      outlierCount: result.outlierCount,
      positionUncertaintyM: pose.positionUncertainty,
      confidence: confidence,
      activeEdgeCases: activeEdgeCases,
      peerCount: _mesh.peerCount,
      stepCount: _pdr.stepCount,
      rawRssi: _lastRawRssi,
      statusMessage: _buildStatusMessage(),
    );

    _lastOutput = output;
    _outputController.add(output);
  }

  // ══════════════════════════════════════════
  // HELPERS
  // ══════════════════════════════════════════

  double _computeConfidence(FGOResult fgo, RangingResult? ranging) {
    double conf = 0.5; // Base

    // FGO convergence bonus
    if (fgo.converged) conf += 0.1;
    if (fgo.outlierCount == 0) conf += 0.1;

    // Ranging layer bonus
    switch (_ranging.activeLayer) {
      case RangingLayer.uwb: conf += 0.3; break;
      case RangingLayer.advancedRf: conf += 0.2; break;
      case RangingLayer.visualFusion: conf += 0.1; break;
      case RangingLayer.rssiFallback: conf -= 0.1; break;
    }

    // State machine stability
    if (_stateMachine.timeInState.inSeconds > 10) conf += 0.05;

    // Edge case penalties
    if (_edgeCases.bagOfWaterActive) conf -= 0.2;
    if (_edgeCases.elevatorDropActive) conf -= 0.15;
    if (_edgeCases.serverRackActive) conf -= 0.1;
    if (_edgeCases.rotationProblemActive) conf -= 0.1;

    return conf.clamp(0.0, 1.0);
  }

  String _buildStatusMessage() {
    if (_edgeCases.elevatorDropActive) return 'Elevator — tracking altitude';
    if (_edgeCases.bagOfWaterActive) return 'Body absorption detected';
    if (_edgeCases.serverRackActive) return 'Magnetic interference';
    if (_edgeCases.rotationProblemActive) return 'Rotation — bearing frozen';

    switch (_stateMachine.state) {
      case V10TrackingState.macroSearching: return 'Searching...';
      case V10TrackingState.cooperativeMesh:
        return 'Mesh active (${_mesh.peerCount} peers)';
      case V10TrackingState.pdrDeadReckoning: return 'PDR active';
      case V10TrackingState.precisionFinding: return 'Precision mode';
      case V10TrackingState.fgoRecalibration: return 'Recalibrating...';
      case V10TrackingState.nlosRecovery: return 'NLOS recovery...';
    }
  }

  double _getStateMachineWeight(FactorType type) {
    final weights = _stateMachine.sensorWeights;
    return switch (type) {
      FactorType.gnssAbsolute => weights['gnss'] ?? 0.5,
      FactorType.bleRssiRange => weights['ble_rssi'] ?? 0.3,
      FactorType.uwbTofRange => weights['uwb_tof'] ?? weights['uwb'] ?? 1.0,
      FactorType.uwbAoaBearing => weights['uwb_aoa'] ?? weights['uwb'] ?? 1.0,
      FactorType.pdrOdometry => weights['pdr'] ?? 0.5,
      FactorType.magnetometerHeading => weights['magnetometer'] ?? 0.5,
      FactorType.barometerAltitude => weights['barometer'] ?? 0.5,
      FactorType.zuptVelocity => weights['zupt'] ?? 1.0,
      FactorType.peerRelativeRange => weights['peer_range'] ?? 0.5,
      FactorType.peerRelativeBearing => weights['peer_bearing'] ?? 0.5,
      _ => 0.5,
    };
  }

  /// Convert LLA (latitude, longitude, altitude) to local ENU.
  /// Uses a local tangent plane approximation around the first fix.
  static ({double x, double y, double z}) _llaToEnu(
      double lat, double lon, double alt) {
    // For campus-scale, we use the first fix as origin
    // In production, store _originLat, _originLon, _originAlt
    // and compute ENU offsets from there.
    //
    // ENU (East-North-Up):
    //   x_e = (lon - lon0) · cos(lat0) · R_earth · π/180
    //   y_n = (lat - lat0) · R_earth · π/180
    //   z_u = alt - alt0
    //
    // For now, return directly (assuming origin is set)
    return (x: lat, y: lon, z: alt);
  }

  /// Reset the engine
  void reset() {
    _fgo.reset();
    _pdr.reset();
    _compassCal.reset();
    _edgeCases.reset();
    _mesh.reset();
    _poseCounter = 0;
    _lastDistance = 999;
    _lastRawRssi = -100;
  }
}
