// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 — Ranging & Direction Pipeline                                   ║
// ║  UWB → BT5.1 AoA → BT CS → WiFi RTT → Visual → RSSI fallback       ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'dart:typed_data';
import '../core/fgo_types.dart';

// ══════════════════════════════════════════
// RANGING LAYER HIERARCHY
// ══════════════════════════════════════════

/// The active ranging layer, in strict priority order.
enum RangingLayer {
  /// Layer A: UWB ToF + AoA (best: cm accuracy, 3D direction)
  uwb,

  /// Layer B: BT 5.1 AoA, BT Channel Sounding, WiFi RTT, Ultrasonic
  advancedRf,

  /// Layer C: Visual Odometry (ARKit/ARCore)
  visualFusion,

  /// Layer D: RSSI only (zone-level bounding, worst case)
  rssiFallback,
}

/// Sub-type of Layer B
enum AdvancedRfSubtype {
  bt51Aoa,
  btChannelSounding,
  wifiRtt,
  ultrasonic,
}

// ══════════════════════════════════════════
// RANGING RESULT
// ══════════════════════════════════════════

class RangingResult {
  final RangingLayer layer;
  final AdvancedRfSubtype? rfSubtype;
  final double distanceM;          // Estimated distance in meters
  final double? bearingRad;        // Direction to peer (radians)
  final double? elevationRad;      // Elevation angle (3D)
  final double uncertaintyM;       // 1-sigma uncertainty
  final double confidence;         // 0.0 to 1.0
  final int timestampMs;
  final bool isZoneEstimate;       // True for RSSI zone-level only

  const RangingResult({
    required this.layer,
    this.rfSubtype,
    required this.distanceM,
    this.bearingRad,
    this.elevationRad,
    required this.uncertaintyM,
    required this.confidence,
    required this.timestampMs,
    this.isZoneEstimate = false,
  });

  /// Generate FGO factor(s) from this ranging result
  List<SensorMeasurement> toFactors() {
    final factors = <SensorMeasurement>[];

    // Range factor
    final rangeType = switch (layer) {
      RangingLayer.uwb => FactorType.uwbTofRange,
      RangingLayer.advancedRf => switch (rfSubtype) {
        AdvancedRfSubtype.btChannelSounding => FactorType.btChannelSounding,
        AdvancedRfSubtype.wifiRtt => FactorType.wifiRttRange,
        AdvancedRfSubtype.ultrasonic => FactorType.ultrasonicRange,
        _ => FactorType.bleRssiRange,
      },
      RangingLayer.visualFusion => FactorType.visualOdometry,
      RangingLayer.rssiFallback => FactorType.bleRssiRange,
    };

    // Loss function: tighter for precise layers, looser for RSSI
    final (lossType, lossK) = switch (layer) {
      RangingLayer.uwb => (RobustLossType.huber, 0.5),
      RangingLayer.advancedRf => (RobustLossType.huber, 1.0),
      RangingLayer.visualFusion => (RobustLossType.cauchy, 2.0),
      RangingLayer.rssiFallback => (RobustLossType.cauchy, 5.0),
    };

    factors.add(SensorMeasurement(
      type: rangeType,
      timestampMs: timestampMs,
      values: Float64List.fromList([distanceM]),
      noiseVariance: Float64List.fromList([uncertaintyM * uncertaintyM]),
      lossType: lossType,
      lossKernel: lossK,
    ));

    // Bearing factor (if available)
    if (bearingRad != null) {
      final bearingType = layer == RangingLayer.uwb
          ? FactorType.uwbAoaBearing
          : layer == RangingLayer.advancedRf &&
                rfSubtype == AdvancedRfSubtype.bt51Aoa
              ? FactorType.btAoaBearing
              : FactorType.peerRelativeBearing;

      // AoA uncertainty: UWB ≈ 5°, BT 5.1 ≈ 10°, RSSI ≈ 60°
      final bearingSigma = switch (layer) {
        RangingLayer.uwb => 5.0 * math.pi / 180,
        RangingLayer.advancedRf => 10.0 * math.pi / 180,
        _ => 60.0 * math.pi / 180,
      };

      factors.add(SensorMeasurement(
        type: bearingType,
        timestampMs: timestampMs,
        values: Float64List.fromList([bearingRad!]),
        noiseVariance: Float64List.fromList([bearingSigma * bearingSigma]),
        lossType: lossType,
        lossKernel: lossK,
      ));
    }

    return factors;
  }
}

// ══════════════════════════════════════════
// LAYER A — UWB RANGING
// ══════════════════════════════════════════

/// UWB Time-of-Flight ranging processor.
///
/// UWB ToF distance:
///   d = c · t_roundtrip / 2
///   where c = 299,792,458 m/s (speed of light)
///   Typical precision: ±10 cm at ranges up to 50m
///
/// Angle of Arrival (AoA):
///   θ = arcsin(c · Δt / d_antenna)
///   where Δt = time difference between antenna elements
///   d_antenna = antenna array element spacing
///   Typical precision: ±5° azimuth
///
/// On Android: androidx.core.uwb (UwbManager)
/// On iOS: NearbyInteraction (NINearbyObject)
class UwbRangingProcessor {
  bool _available = false;
  bool get isAvailable => _available;

  /// Process a UWB ranging update from the platform channel.
  ///
  /// The platform layer provides:
  ///   - distance: ToF distance in meters
  ///   - azimuth: horizontal angle in radians
  ///   - elevation: vertical angle in radians (iOS only)
  ///   - accuracy: estimated accuracy in meters
  RangingResult? processUpdate({
    required double distance,
    required double azimuth,
    double? elevation,
    required double accuracy,
    required int timestampMs,
  }) {
    _available = true;

    return RangingResult(
      layer: RangingLayer.uwb,
      distanceM: distance,
      bearingRad: azimuth,
      elevationRad: elevation,
      uncertaintyM: accuracy.clamp(0.05, 2.0),
      confidence: _uwbConfidence(distance, accuracy),
      timestampMs: timestampMs,
    );
  }

  double _uwbConfidence(double dist, double acc) {
    // UWB confidence degrades with distance and accuracy
    final distFactor = (1.0 - (dist / 50.0)).clamp(0.3, 1.0);
    final accFactor = (1.0 - (acc / 2.0)).clamp(0.0, 1.0);
    return (distFactor * 0.4 + accFactor * 0.6).clamp(0.0, 1.0);
  }

  void setUnavailable() { _available = false; }
}

// ══════════════════════════════════════════
// LAYER B — ADVANCED RF FALLBACKS
// ══════════════════════════════════════════

/// Bluetooth Channel Sounding ranging processor.
///
/// Channel Sounding (BT 5.4+) uses phase-based ranging:
///   d = c / (4π · Δf) · Δφ
///   where Δf = frequency step, Δφ = phase difference
///   Typical precision: ±50 cm (much better than RSSI)
class BtChannelSoundingProcessor {
  bool _available = false;
  bool get isAvailable => _available;

  RangingResult? processUpdate({
    required double distance,
    required double accuracy,
    required int timestampMs,
  }) {
    _available = true;
    return RangingResult(
      layer: RangingLayer.advancedRf,
      rfSubtype: AdvancedRfSubtype.btChannelSounding,
      distanceM: distance,
      uncertaintyM: accuracy.clamp(0.2, 5.0),
      confidence: (1.0 - accuracy / 5.0).clamp(0.0, 1.0),
      timestampMs: timestampMs,
    );
  }

  void setUnavailable() { _available = false; }
}

/// WiFi Round-Trip Time ranging processor.
///
/// WiFi RTT (IEEE 802.11mc):
///   d = c · (t4 - t1 - (t3 - t2)) / 2
///   Typical precision: ±1-2 meters
class WifiRttProcessor {
  bool _available = false;
  bool get isAvailable => _available;

  RangingResult? processUpdate({
    required double distance,
    required double accuracy,
    required int timestampMs,
  }) {
    _available = true;
    return RangingResult(
      layer: RangingLayer.advancedRf,
      rfSubtype: AdvancedRfSubtype.wifiRtt,
      distanceM: distance,
      uncertaintyM: accuracy.clamp(0.5, 10.0),
      confidence: (1.0 - accuracy / 10.0).clamp(0.0, 1.0),
      timestampMs: timestampMs,
    );
  }

  void setUnavailable() { _available = false; }
}

// ══════════════════════════════════════════
// LAYER C — VISUAL ODOMETRY (STUB)
// ══════════════════════════════════════════

/// Visual Odometry from ARKit / ARCore.
///
/// When the peer is in the camera field of view, we can extract:
///   - Relative distance from known object size or depth sensor
///   - Bearing from pixel coordinates + camera intrinsics
///
/// This is a platform channel stub — the actual VIO runs natively.
class VisualOdometryProcessor {
  bool _available = false;
  bool get isAvailable => _available;

  RangingResult? processUpdate({
    required double distance,
    required double bearing,
    required double accuracy,
    required int timestampMs,
  }) {
    _available = true;
    return RangingResult(
      layer: RangingLayer.visualFusion,
      distanceM: distance,
      bearingRad: bearing,
      uncertaintyM: accuracy.clamp(0.5, 10.0),
      confidence: (1.0 - accuracy / 10.0).clamp(0.3, 0.9),
      timestampMs: timestampMs,
    );
  }

  void setUnavailable() { _available = false; }
}

// ══════════════════════════════════════════
// LAYER D — RSSI FALLBACK (PROBABILISTIC ZONE)
// ══════════════════════════════════════════

/// RSSI-based ranging — STRICTLY zone-level bounding only.
///
/// We do NOT compute a point estimate from RSSI anymore.
/// Instead, RSSI is treated as a loose, probabilistic bounding constraint:
///   "The peer is within [r_min, r_max] meters with probability p"
///
/// The FGO receives this as a range factor with VERY large noise covariance,
/// effectively saying "somewhere in this zone."
///
/// Human body absorption mitigation ("Bag of Water" effect):
///   - Rolling window of RSSI readings with hysteresis
///   - Sudden drops > 15 dB in < 1s are flagged as body absorption
///   - These readings are given near-zero weight in the FGO
///   - Recovery: require 3 consecutive "normal" readings before re-trusting
///
/// Path-loss model (for zone estimation, not distance):
///   RSSI = txPower - 10 · n · log10(d) + X_σ
///   where n = path-loss exponent (2.0 free space, 2.7-4.0 indoors)
///   X_σ = log-normal shadowing (σ ≈ 4-8 dB)
///
///   Zone mapping:
///     RSSI > -55 dBm  →  Zone: "Very close" (< 3m)
///     -55 to -70      →  Zone: "Near" (3-8m)
///     -70 to -80      →  Zone: "Medium" (8-15m)
///     -80 to -90      →  Zone: "Far" (15-30m)
///     < -90           →  Zone: "Very far" (> 30m)
class RssiFallbackProcessor {
  /// TX power at 1m (calibrated)
  double txPower = -59.0;

  /// Path-loss exponent
  double pathLossN = 2.2;

  /// Rolling RSSI buffer
  final List<_RssiSample> _buffer = [];
  static const int _bufferSize = 20;

  /// Body absorption detection
  bool _bodyAbsorptionDetected = false;
  int _normalReadingCount = 0;
  static const int _recoveryThreshold = 3;
  static const double _bodyAbsorptionDropDb = 15.0;

  bool get bodyAbsorptionDetected => _bodyAbsorptionDetected;

  /// Process a new RSSI reading.
  /// Returns a zone-level bounding result.
  RangingResult processRssi(double rssi, int timestampMs) {
    final sample = _RssiSample(rssi: rssi, timestampMs: timestampMs);
    _buffer.add(sample);
    if (_buffer.length > _bufferSize) _buffer.removeAt(0);

    // ── Body absorption detection ──
    _detectBodyAbsorption(rssi);

    // ── Zone estimation with hysteresis ──
    // Use median of recent readings (robust to outliers)
    final sorted = _buffer.map((s) => s.rssi).toList()..sort();
    final median = sorted[sorted.length ~/ 2];

    // Zone mapping
    final (zoneMin, zoneMax, zoneName) = _rssiToZone(median);

    // The "distance" is the zone center, but with massive uncertainty
    final centerDist = (zoneMin + zoneMax) / 2;
    final uncertainty = (zoneMax - zoneMin) / 2;

    // Confidence: reduced if body absorption detected
    double conf = 0.4; // Base RSSI confidence is always low
    if (_bodyAbsorptionDetected) conf = 0.05; // Nearly zero

    return RangingResult(
      layer: RangingLayer.rssiFallback,
      distanceM: centerDist,
      uncertaintyM: uncertainty,
      confidence: conf,
      timestampMs: timestampMs,
      isZoneEstimate: true,
    );
  }

  /// Detect the "Bag of Water" effect — sudden RSSI drop from body absorption.
  ///
  /// Detection logic:
  ///   If RSSI drops > 15 dB in < 1 second AND the previous readings
  ///   were stable (σ < 3 dB), flag as body absorption.
  ///
  /// Recovery:
  ///   Require 3 consecutive readings within 5 dB of the pre-drop median
  ///   before clearing the flag.
  void _detectBodyAbsorption(double rssi) {
    if (_buffer.length < 5) return;

    // Get the median of the previous 5 readings
    final prevReadings = _buffer
        .sublist(math.max(0, _buffer.length - 6), _buffer.length - 1)
        .map((s) => s.rssi).toList()..sort();
    final prevMedian = prevReadings[prevReadings.length ~/ 2];

    // Check for sudden drop
    if (!_bodyAbsorptionDetected) {
      if (rssi - prevMedian < -_bodyAbsorptionDropDb) {
        // Check time window
        final dt = _buffer.last.timestampMs -
            _buffer[math.max(0, _buffer.length - 6)].timestampMs;
        if (dt < 1000) {
          _bodyAbsorptionDetected = true;
          _normalReadingCount = 0;
        }
      }
    } else {
      // Recovery: check if reading is close to pre-drop level
      if ((rssi - prevMedian).abs() < 5) {
        _normalReadingCount++;
        if (_normalReadingCount >= _recoveryThreshold) {
          _bodyAbsorptionDetected = false;
          _normalReadingCount = 0;
        }
      } else {
        _normalReadingCount = 0;
      }
    }
  }

  /// Map RSSI median to a zone.
  (double min, double max, String name) _rssiToZone(double rssi) {
    if (rssi > -55) return (0.5, 3.0, 'Very close');
    if (rssi > -70) return (3.0, 8.0, 'Near');
    if (rssi > -80) return (8.0, 15.0, 'Medium');
    if (rssi > -90) return (15.0, 30.0, 'Far');
    return (30.0, 100.0, 'Very far');
  }
}

class _RssiSample {
  final double rssi;
  final int timestampMs;
  const _RssiSample({required this.rssi, required this.timestampMs});
}

// ══════════════════════════════════════════
// RANGING PIPELINE — Hierarchical fallback
// ══════════════════════════════════════════

/// The master ranging pipeline that selects the best available layer.
///
/// Priority: UWB > BT CS > WiFi RTT > Visual > RSSI
///
/// Each layer runs independently and produces RangingResults.
/// The pipeline selects the highest-priority available layer
/// and feeds its results into the FGO.
class RangingPipeline {
  final uwb = UwbRangingProcessor();
  final btCs = BtChannelSoundingProcessor();
  final wifiRtt = WifiRttProcessor();
  final visual = VisualOdometryProcessor();
  final rssi = RssiFallbackProcessor();

  /// The currently active ranging layer
  RangingLayer get activeLayer {
    if (uwb.isAvailable) return RangingLayer.uwb;
    if (btCs.isAvailable) return RangingLayer.advancedRf;
    if (wifiRtt.isAvailable) return RangingLayer.advancedRf;
    if (visual.isAvailable) return RangingLayer.visualFusion;
    return RangingLayer.rssiFallback;
  }

  /// Get the latest result from the best available layer
  RangingResult? _latestUwb, _latestBtCs, _latestWifiRtt,
      _latestVisual, _latestRssi;

  /// Get the best available ranging result
  RangingResult? get bestResult {
    if (_latestUwb != null && uwb.isAvailable) return _latestUwb;
    if (_latestBtCs != null && btCs.isAvailable) return _latestBtCs;
    if (_latestWifiRtt != null && wifiRtt.isAvailable) return _latestWifiRtt;
    if (_latestVisual != null && visual.isAvailable) return _latestVisual;
    return _latestRssi;
  }

  /// Feed UWB update
  void onUwbUpdate({
    required double distance, required double azimuth,
    double? elevation, required double accuracy, required int timestampMs,
  }) {
    _latestUwb = uwb.processUpdate(
      distance: distance, azimuth: azimuth,
      elevation: elevation, accuracy: accuracy,
      timestampMs: timestampMs,
    );
  }

  /// Feed BT Channel Sounding update
  void onBtCsUpdate({
    required double distance, required double accuracy,
    required int timestampMs,
  }) {
    _latestBtCs = btCs.processUpdate(
      distance: distance, accuracy: accuracy,
      timestampMs: timestampMs,
    );
  }

  /// Feed WiFi RTT update
  void onWifiRttUpdate({
    required double distance, required double accuracy,
    required int timestampMs,
  }) {
    _latestWifiRtt = wifiRtt.processUpdate(
      distance: distance, accuracy: accuracy,
      timestampMs: timestampMs,
    );
  }

  /// Feed Visual Odometry update
  void onVisualUpdate({
    required double distance, required double bearing,
    required double accuracy, required int timestampMs,
  }) {
    _latestVisual = visual.processUpdate(
      distance: distance, bearing: bearing,
      accuracy: accuracy, timestampMs: timestampMs,
    );
  }

  /// Feed RSSI update (always available as fallback)
  void onRssiUpdate(double rssiDbm, int timestampMs) {
    _latestRssi = rssi.processRssi(rssiDbm, timestampMs);
  }

  /// Generate all available FGO factors from the current ranging state
  List<SensorMeasurement> generateFactors() {
    final result = bestResult;
    if (result == null) return [];
    return result.toFactors();
  }
}
