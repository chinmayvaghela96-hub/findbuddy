import 'dart:async';
import 'dart:math' as math;
import '../engine/core/tracking_source.dart';
import '../engine/engine.dart';
import '../engine/core/tracking_state_machine.dart';
import '../engine/sensors/ranging_pipeline.dart';

enum MockScenario {
  nearbyLock,
  weakSignal,
  lostPeer,
  circularMotion,
  randomWalk,
  reconnect,
}

/// A fake TrackingSource that yields simulated V10EngineOutput.
class MockTrackingSource implements TrackingSource {
  final _outputController = StreamController<V10EngineOutput>.broadcast();
  Timer? _timer;
  
  V10EngineOutput? _latestOutput;

  // --- Mutable Simulation State ---
  double distanceM = 25.0;
  double bearingRad = 0.0;
  double confidence = 0.5;
  V10TrackingState trackingState = V10TrackingState.macroSearching;
  RangingLayer rangingLayer = RangingLayer.rssiFallback;
  bool isMoving = false;
  int peerCount = 0;
  
  // Internal physics
  double _time = 0;
  MockScenario _scenario = MockScenario.weakSignal;

  @override
  Stream<V10EngineOutput> get output => _outputController.stream;

  @override
  V10EngineOutput? get latestOutput => _latestOutput;

  @override
  Future<void> initialize() async {
    _startSimulation();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _outputController.close();
  }

  // Ignored by mock
  @override void onAccelerometer(double x, double y, double z) {}
  @override void onGyroscope(double wx, double wy, double wz, double dtSeconds) {}
  @override void onMagnetometer(double mx, double my, double mz) {}
  @override void onBleRssi(double rssi) {}
  @override void onGpsPosition({required double latitude, required double longitude, required double altitude, required double accuracy, required double speed}) {}

  /// Switch the simulation scenario
  void setScenario(MockScenario scenario) {
    _scenario = scenario;
    _time = 0;
    switch (scenario) {
      case MockScenario.nearbyLock:
        distanceM = 1.8;
        bearingRad = 0.0;
        confidence = 0.95;
        trackingState = V10TrackingState.precisionFinding;
        rangingLayer = RangingLayer.uwb;
        isMoving = false;
        peerCount = 1;
        break;
      case MockScenario.weakSignal:
        distanceM = 25.0;
        bearingRad = 0.5;
        confidence = 0.3;
        trackingState = V10TrackingState.cooperativeMesh;
        rangingLayer = RangingLayer.rssiFallback;
        isMoving = false;
        peerCount = 1;
        break;
      case MockScenario.lostPeer:
        distanceM = 999.0;
        bearingRad = 0.0;
        confidence = 0.0;
        trackingState = V10TrackingState.macroSearching;
        rangingLayer = RangingLayer.rssiFallback;
        isMoving = false;
        peerCount = 0;
        break;
      case MockScenario.circularMotion:
        distanceM = 8.0;
        bearingRad = 0.0;
        confidence = 0.8;
        trackingState = V10TrackingState.precisionFinding;
        rangingLayer = RangingLayer.advancedRf;
        isMoving = true;
        peerCount = 1;
        break;
      case MockScenario.randomWalk:
        distanceM = 12.0;
        bearingRad = 0.0;
        confidence = 0.6;
        trackingState = V10TrackingState.cooperativeMesh;
        rangingLayer = RangingLayer.advancedRf;
        isMoving = true;
        peerCount = 1;
        break;
      case MockScenario.reconnect:
        distanceM = 999.0;
        bearingRad = 0.0;
        confidence = 0.0;
        trackingState = V10TrackingState.fgoRecalibration;
        rangingLayer = RangingLayer.rssiFallback;
        isMoving = false;
        peerCount = 0;
        break;
    }
    _emit();
  }

  void _startSimulation() {
    _timer = Timer.periodic(const Duration(milliseconds: 32), (t) {
      _time += 0.032;
      _tickPhysics();
      _emit();
    });
  }

  void _tickPhysics() {
    switch (_scenario) {
      case MockScenario.circularMotion:
        bearingRad = _time; // 1 rad / sec
        while (bearingRad > math.pi) bearingRad -= 2 * math.pi;
        break;
      case MockScenario.randomWalk:
        final r1 = math.Random().nextDouble() - 0.5;
        final r2 = math.Random().nextDouble() - 0.5;
        distanceM = (distanceM + r1 * 0.5).clamp(1.0, 100.0);
        bearingRad = (bearingRad + r2 * 0.1);
        while (bearingRad > math.pi) bearingRad -= 2 * math.pi;
        while (bearingRad < -math.pi) bearingRad += 2 * math.pi;
        break;
      case MockScenario.reconnect:
        if (_time < 2.0) {
          // Reconnecting...
          confidence = 0.1;
          distanceM = 999.0;
        } else {
          // Smoothly animate back from 999 to 5
          if (distanceM > 100) {
            distanceM = 100.0; // Snap to edge of radar first
          }
          // Exponential decay towards target 5m
          distanceM += (5.0 - distanceM) * 0.1;
          
          confidence = 0.8;
          trackingState = V10TrackingState.cooperativeMesh;
          rangingLayer = RangingLayer.advancedRf;
          peerCount = 1;
        }
        break;
      default:
        // Static cases have slight jitter to look alive
        if (distanceM < 100) {
           final r1 = math.Random().nextDouble() - 0.5;
           distanceM = (distanceM + r1 * 0.01).clamp(0.1, 100.0);
        }
        break;
    }
  }

  void _emit() {
    final out = V10EngineOutput(
      distanceM: distanceM,
      distanceSigmaM: distanceM * 0.1,
      bearingRad: bearingRad,
      bearingSigmaRad: 0.1,
      elevationRad: 0.0,
      floorDifference: 0,
      trackingState: trackingState,
      rangingLayer: rangingLayer,
      headingRad: 0.0,
      isMoving: isMoving,
      isZupt: !isMoving,
      fgoConverged: true,
      fgoIterations: 3,
      fgoComputeTime: const Duration(milliseconds: 2),
      outlierCount: 0,
      positionUncertaintyM: 1.0,
      confidence: confidence,
      activeEdgeCases: [],
      peerCount: peerCount,
      stepCount: isMoving ? (_time * 1.5).toInt() : 0,
      rawRssi: -60.0,
      statusMessage: trackingState == V10TrackingState.macroSearching 
          ? 'Searching...' 
          : 'Mock Connected',
    );
    _latestOutput = out;
    _outputController.add(out);
  }
}
