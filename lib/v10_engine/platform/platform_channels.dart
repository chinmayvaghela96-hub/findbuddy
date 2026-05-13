// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 — Platform Channel Bridges                                       ║
// ║  MethodChannel setup for UWB, CHRE, barometer, raw GNSS              ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/services.dart';

// ══════════════════════════════════════════
// UWB PLATFORM CHANNEL
// ══════════════════════════════════════════

/// Platform channel bridge for UWB ranging.
///
/// Android: Uses androidx.core.uwb.UwbManager
///   - Requires: UWB hardware (Pixel 6+, Samsung Galaxy S21+)
///   - API: UwbManager.controllerSessionScope { session ->
///            session.reconfigureRangeDataNtfConfig(...)
///            session.start(config)
///          }
///
/// iOS: Uses NearbyInteraction.NISession
///   - Requires: U1 chip (iPhone 11+)
///   - API: NISession.delegate = self
///          session.run(NIConfiguration)
///          delegate.session(_, didUpdate: [NINearbyObject])
///
/// The native layer sends updates via EventChannel:
///   { "distance": 2.3, "azimuth": 0.45, "elevation": -0.1,
///     "accuracy": 0.1, "available": true }
class UwbPlatformChannel {
  static const _methodChannel = MethodChannel(
      'com.findmyfriend.v10/uwb');
  static const _eventChannel = EventChannel(
      'com.findmyfriend.v10/uwb_events');

  /// Callback for UWB ranging updates
  Function(UwbUpdate)? onUpdate;

  /// Whether UWB is supported on this device
  bool _supported = false;
  bool get isSupported => _supported;

  /// Initialize UWB subsystem
  Future<bool> initialize() async {
    try {
      final result = await _methodChannel.invokeMethod<bool>('initialize');
      _supported = result ?? false;
      if (_supported) {
        _eventChannel.receiveBroadcastStream().listen((event) {
          if (event is Map) {
            final update = UwbUpdate(
              distance: (event['distance'] as num?)?.toDouble() ?? 0,
              azimuth: (event['azimuth'] as num?)?.toDouble() ?? 0,
              elevation: (event['elevation'] as num?)?.toDouble(),
              accuracy: (event['accuracy'] as num?)?.toDouble() ?? 1.0,
              available: event['available'] as bool? ?? true,
              timestampMs: event['timestampMs'] as int? ??
                  DateTime.now().millisecondsSinceEpoch,
            );
            onUpdate?.call(update);
          }
        });
      }
      return _supported;
    } catch (_) {
      _supported = false;
      return false;
    }
  }

  /// Start ranging session with a specific peer
  Future<void> startRanging(String peerToken) async {
    try {
      await _methodChannel.invokeMethod('startRanging', {
        'peerToken': peerToken,
      });
    } catch (_) {}
  }

  /// Stop ranging
  Future<void> stopRanging() async {
    try {
      await _methodChannel.invokeMethod('stopRanging');
    } catch (_) {}
  }

  /// Get the shareable access token for peer discovery
  Future<String?> getShareableToken() async {
    try {
      return await _methodChannel.invokeMethod<String>('getShareableToken');
    } catch (_) {
      return null;
    }
  }
}

class UwbUpdate {
  final double distance;
  final double azimuth;
  final double? elevation;
  final double accuracy;
  final bool available;
  final int timestampMs;

  const UwbUpdate({
    required this.distance,
    required this.azimuth,
    this.elevation,
    required this.accuracy,
    required this.available,
    required this.timestampMs,
  });
}

// ══════════════════════════════════════════
// CHRE (Context Hub Runtime Environment)
// ══════════════════════════════════════════

/// Platform channel for hardware-offloaded sensor batching via CHRE.
///
/// Android CHRE:
///   The Context Hub Runtime Environment runs on a dedicated low-power
///   DSP/MCU (e.g., Qualcomm Hexagon, Samsung CHUB) that continues
///   collecting IMU data even when the Application Processor (AP) sleeps.
///
///   Benefits:
///     - Battery: AP can sleep while CHRE batches accel/gyro/baro
///     - Latency: CHRE delivers batched samples on AP wake
///     - Accuracy: No missed samples during background operation
///
///   API: ContextHubManager.createClient() → NanoApp → CHRE messages
///
/// iOS Motion Coprocessor:
///   The M-series coprocessor (M1 in iPhone 5s → now integrated into SoC)
///   continuously logs accelerometer, gyroscope, barometer data.
///
///   API: CMMotionActivityManager + CMPedometer + CMSensorRecorder
///        CMAltimeter for barometric pressure
///
/// This channel receives batched IMU data:
///   { "type": "accel_batch",
///     "samples": [{"x": 0.1, "y": 9.8, "z": 0.3, "ts": 123456},...] }
class ChrePlatformChannel {
  static const _methodChannel = MethodChannel(
      'com.findmyfriend.v10/chre');
  static const _eventChannel = EventChannel(
      'com.findmyfriend.v10/chre_events');

  /// Callback for batched IMU data
  Function(ChreBatch)? onBatch;

  /// Whether CHRE/coprocessor is available
  bool _available = false;
  bool get isAvailable => _available;

  /// Initialize CHRE subsystem
  Future<bool> initialize() async {
    try {
      final result = await _methodChannel.invokeMethod<bool>('initialize');
      _available = result ?? false;
      if (_available) {
        _eventChannel.receiveBroadcastStream().listen((event) {
          if (event is Map) {
            _processBatch(event);
          }
        });
      }
      return _available;
    } catch (_) {
      _available = false;
      return false;
    }
  }

  /// Request specific sensor batching configuration
  Future<void> configureBatching({
    required int accelRateHz,
    required int gyroRateHz,
    required int baroRateHz,
    required int batchDurationMs,
  }) async {
    try {
      await _methodChannel.invokeMethod('configureBatching', {
        'accelRate': accelRateHz,
        'gyroRate': gyroRateHz,
        'baroRate': baroRateHz,
        'batchDuration': batchDurationMs,
      });
    } catch (_) {}
  }

  /// Flush any pending batched data immediately
  Future<void> flush() async {
    try {
      await _methodChannel.invokeMethod('flush');
    } catch (_) {}
  }

  void _processBatch(Map event) {
    final type = event['type'] as String?;
    if (type == null) return;

    final samples = (event['samples'] as List?)
        ?.map((s) => ChreSample(
              x: (s['x'] as num?)?.toDouble() ?? 0,
              y: (s['y'] as num?)?.toDouble() ?? 0,
              z: (s['z'] as num?)?.toDouble() ?? 0,
              timestampMs: s['ts'] as int? ?? 0,
            ))
        .toList() ?? [];

    onBatch?.call(ChreBatch(
      type: type,
      samples: samples,
      pressure: (event['pressure'] as num?)?.toDouble(),
    ));
  }
}

class ChreBatch {
  final String type;      // "accel_batch", "gyro_batch", "baro_batch"
  final List<ChreSample> samples;
  final double? pressure; // For baro batches

  const ChreBatch({
    required this.type,
    required this.samples,
    this.pressure,
  });
}

class ChreSample {
  final double x, y, z;
  final int timestampMs;

  const ChreSample({
    required this.x, required this.y, required this.z,
    required this.timestampMs,
  });
}

// ══════════════════════════════════════════
// BAROMETER PLATFORM CHANNEL
// ══════════════════════════════════════════

/// Platform channel for barometric pressure sensor.
///
/// Android: SensorManager.getDefaultSensor(Sensor.TYPE_PRESSURE)
/// iOS: CMAltimeter (provides relative altitude AND raw pressure)
class BarometerPlatformChannel {
  static const _methodChannel = MethodChannel(
      'com.findmyfriend.v10/barometer');
  static const _eventChannel = EventChannel(
      'com.findmyfriend.v10/barometer_events');

  Function(double pressureHpa, int timestampMs)? onPressure;

  bool _available = false;
  bool get isAvailable => _available;

  Future<bool> initialize() async {
    try {
      final result = await _methodChannel.invokeMethod<bool>('initialize');
      _available = result ?? false;
      if (_available) {
        _eventChannel.receiveBroadcastStream().listen((event) {
          if (event is Map) {
            final pressure = (event['pressure'] as num?)?.toDouble();
            final ts = event['timestampMs'] as int? ??
                DateTime.now().millisecondsSinceEpoch;
            if (pressure != null) {
              onPressure?.call(pressure, ts);
            }
          }
        });
      }
      return _available;
    } catch (_) {
      _available = false;
      return false;
    }
  }
}

// ══════════════════════════════════════════
// RAW GNSS PLATFORM CHANNEL
// ══════════════════════════════════════════

/// Platform channel for raw GNSS measurements (pseudoranges).
///
/// Android: GnssMeasurementsEvent (API 24+)
///   - Provides: pseudoranges, carrier phase, Doppler, CN0
///   - Required for Double Difference processing
///
/// iOS: Limited raw GNSS access; use CLLocationManager with
///      desiredAccuracy: kCLLocationAccuracyBest
class RawGnssPlatformChannel {
  static const _methodChannel = MethodChannel(
      'com.findmyfriend.v10/raw_gnss');
  static const _eventChannel = EventChannel(
      'com.findmyfriend.v10/raw_gnss_events');

  Function(RawGnssMeasurement)? onMeasurement;

  bool _available = false;
  bool get isAvailable => _available;

  Future<bool> initialize() async {
    try {
      final result = await _methodChannel.invokeMethod<bool>('initialize');
      _available = result ?? false;
      if (_available) {
        _eventChannel.receiveBroadcastStream().listen((event) {
          if (event is Map) {
            onMeasurement?.call(RawGnssMeasurement(
              timestampMs: event['timestampMs'] as int? ?? 0,
              pseudoranges: _parsePseudoranges(event['pseudoranges']),
              satellitePositions: _parseSatPositions(event['satPositions']),
            ));
          }
        });
      }
      return _available;
    } catch (_) {
      _available = false;
      return false;
    }
  }

  Map<int, double> _parsePseudoranges(dynamic data) {
    if (data is! Map) return {};
    return data.map((k, v) =>
        MapEntry(int.tryParse(k.toString()) ?? 0,
            (v as num?)?.toDouble() ?? 0));
  }

  Map<int, List<double>> _parseSatPositions(dynamic data) {
    if (data is! Map) return {};
    return data.map((k, v) =>
        MapEntry(int.tryParse(k.toString()) ?? 0,
            (v as List?)?.map((e) => (e as num).toDouble()).toList() ?? []));
  }
}

class RawGnssMeasurement {
  final int timestampMs;
  final Map<int, double> pseudoranges;       // PRN → pseudorange (meters)
  final Map<int, List<double>> satellitePositions; // PRN → [x, y, z] ECEF

  const RawGnssMeasurement({
    required this.timestampMs,
    required this.pseudoranges,
    required this.satellitePositions,
  });
}
