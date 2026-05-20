import 'dart:async';
import '../engine.dart';

/// Abstraction for a tracking source to decouple the UI from the real engine.
/// This allows safe injection of mock states for UI/UX testing.
abstract class TrackingSource {
  /// Stream of engine outputs.
  Stream<V10EngineOutput> get output;

  /// The latest output (for synchronous access).
  V10EngineOutput? get latestOutput;

  /// Initialize the tracking source.
  Future<void> initialize();

  /// Dispose resources.
  void dispose();

  // Sensor inputs
  void onAccelerometer(double x, double y, double z);
  void onGyroscope(double wx, double wy, double wz, double dtSeconds);
  void onMagnetometer(double mx, double my, double mz);
  void onBleRssi(double rssi);
  void onGpsPosition({
    required double latitude,
    required double longitude,
    required double altitude,
    required double accuracy,
    required double speed,
  });
}

/// The production implementation that wraps the real V10Engine.
class RealTrackingSource implements TrackingSource {
  final V10Engine _engine;

  RealTrackingSource(this._engine);

  @override
  Stream<V10EngineOutput> get output => _engine.output;

  @override
  V10EngineOutput? get latestOutput => _engine.latestOutput;

  @override
  Future<void> initialize() => _engine.initialize();

  @override
  void dispose() => _engine.dispose();

  @override
  void onAccelerometer(double x, double y, double z) => _engine.onAccelerometer(x, y, z);

  @override
  void onGyroscope(double wx, double wy, double wz, double dtSeconds) => _engine.onGyroscope(wx, wy, wz, dtSeconds);

  @override
  void onMagnetometer(double mx, double my, double mz) => _engine.onMagnetometer(mx, my, mz);

  @override
  void onBleRssi(double rssi) => _engine.onBleRssi(rssi);

  @override
  void onGpsPosition({
    required double latitude,
    required double longitude,
    required double altitude,
    required double accuracy,
    required double speed,
  }) => _engine.onGpsPosition(
    latitude: latitude,
    longitude: longitude,
    altitude: altitude,
    accuracy: accuracy,
    speed: speed,
  );
}
