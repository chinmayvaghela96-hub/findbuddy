// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V11 — Adaptive NLOS Mitigation                                       ║
// ║  NIS-based detection, adaptive covariance inflation, PDR fallback     ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;

// ══════════════════════════════════════════
// NLOS CLASSIFICATION
// ══════════════════════════════════════════

enum NlosClassification {
  /// Line-of-Sight: NIS < χ²(1, 0.95) = 3.841
  los,
  /// Soft NLOS: 3.841 ≤ NIS < 6.635 — moderate multipath
  softNlos,
  /// Hard NLOS: NIS ≥ 6.635 — completely blocked signal
  hardNlos,
}

/// Overall NLOS operating mode for the engine.
enum NlosMode {
  /// Normal operation — RF sensors trusted
  normal,
  /// Full NLOS — all RF blocked, PDR-only
  fullNlos,
  /// Recovery — transitioning from NLOS back to normal
  recovering,
}

// ══════════════════════════════════════════
// NLOS DETECTOR
// ══════════════════════════════════════════

/// Per-sensor NLOS state machine with adaptive covariance scaling.
///
/// Detection uses Normalized Innovation Squared (NIS):
///
///   innovation = r_measured - r_predicted
///   innovation_var = σ²_measurement + σ²_prediction
///   NIS = innovation² / innovation_var
///
///   NIS < 3.841  → LOS
///   NIS < 6.635  → Soft-NLOS
///   NIS ≥ 6.635  → Hard-NLOS
///
/// Covariance inflation:
///   LOS:       σ²_adj = σ²_orig × 1.0
///   Soft-NLOS: σ²_adj = σ²_orig × (1 + 2·NIS)
///   Hard-NLOS: σ²_adj = σ²_orig × 100.0
///
/// Full-NLOS mode:
///   If >60% of last 20 readings are NLOS → fullNlosMode
///   Recovery: <30% for 3 seconds → gradual trust ramp (2s)
class NlosDetector {
  static const double _chi2_95 = 3.841;
  static const double _chi2_99 = 6.635;
  static const double _softNlosScaleFactor = 2.0;
  static const double _hardNlosScaleMax = 100.0;
  static const int _historySize = 20;
  static const double _fullNlosEntryRatio = 0.6;
  static const double _fullNlosExitRatio = 0.3;
  static const int _recoveryDurationMs = 3000;
  static const int _rampDurationMs = 2000;

  final List<NlosClassification> _history = [];
  NlosMode _mode = NlosMode.normal;
  int _recoveryStartMs = 0;
  int _lastUpdateMs = 0;
  int _normalStreakStartMs = 0;
  int _consecutiveLos = 0;

  NlosMode get mode => _mode;

  /// Classify a single RF measurement.
  NlosClassification classify({
    required double measuredRange,
    required double predictedRange,
    required double measurementSigma,
    required double predictionSigma,
    required int timestampMs,
  }) {
    _lastUpdateMs = timestampMs;
    final innovation = measuredRange - predictedRange;
    final innovationVar = measurementSigma * measurementSigma +
        predictionSigma * predictionSigma;
    final nis = innovationVar > 1e-10 ? (innovation * innovation) / innovationVar : 0.0;

    NlosClassification cls;
    if (nis < _chi2_95) {
      cls = NlosClassification.los;
      _consecutiveLos++;
    } else if (nis < _chi2_99) {
      cls = NlosClassification.softNlos;
      _consecutiveLos = 0;
    } else {
      cls = NlosClassification.hardNlos;
      _consecutiveLos = 0;
    }

    // Update history
    _history.add(cls);
    if (_history.length > _historySize) _history.removeAt(0);

    // Update mode
    _updateMode(timestampMs);

    return cls;
  }

  /// Get the adaptive covariance scale factor for this measurement.
  double adaptiveCovariance(double baseSigma2, NlosClassification cls) {
    switch (cls) {
      case NlosClassification.los:
        // During recovery, gradually reduce inflation
        if (_mode == NlosMode.recovering) {
          final rampProgress = _rampProgress();
          return baseSigma2 * (1.0 + (10.0 - 1.0) * (1.0 - rampProgress));
        }
        return baseSigma2;
      case NlosClassification.softNlos:
        // Inflate based on NIS severity
        return baseSigma2 * (1.0 + _softNlosScaleFactor * _chi2_95);
      case NlosClassification.hardNlos:
        return baseSigma2 * _hardNlosScaleMax;
    }
  }

  /// Get the current RF trust weight [0.0 = zero trust, 1.0 = full trust].
  /// Used by the state machine to blend PDR and RF.
  double get rfTrustWeight {
    switch (_mode) {
      case NlosMode.normal:
        return 1.0;
      case NlosMode.fullNlos:
        return 0.0;
      case NlosMode.recovering:
        return _rampProgress();
    }
  }

  /// Get the current PDR trust weight (inverse of RF trust).
  double get pdrTrustWeight => 1.0 - rfTrustWeight * 0.7; // PDR always ≥ 0.3

  void _updateMode(int timestampMs) {
    if (_history.length < 5) return;
    final nlosCount = _history.where((c) => c != NlosClassification.los).length;
    final nlosRatio = nlosCount / _history.length;

    switch (_mode) {
      case NlosMode.normal:
        if (nlosRatio >= _fullNlosEntryRatio) {
          _mode = NlosMode.fullNlos;
          _normalStreakStartMs = 0;
        }
      case NlosMode.fullNlos:
        if (nlosRatio < _fullNlosExitRatio) {
          if (_normalStreakStartMs == 0) {
            _normalStreakStartMs = timestampMs;
          } else if (timestampMs - _normalStreakStartMs >= _recoveryDurationMs) {
            _mode = NlosMode.recovering;
            _recoveryStartMs = timestampMs;
            _normalStreakStartMs = 0;
          }
        } else {
          _normalStreakStartMs = 0;
        }
      case NlosMode.recovering:
        if (_rampProgress() >= 1.0) {
          _mode = NlosMode.normal;
        }
        // If NLOS spikes again during recovery, go back
        if (nlosRatio >= _fullNlosEntryRatio) {
          _mode = NlosMode.fullNlos;
        }
    }
  }

  double _rampProgress() {
    if (_recoveryStartMs == 0) return 0.0;
    final elapsed = _lastUpdateMs - _recoveryStartMs;
    return (elapsed / _rampDurationMs).clamp(0.0, 1.0);
  }

  /// Reset state.
  void reset() {
    _history.clear();
    _mode = NlosMode.normal;
    _recoveryStartMs = 0;
    _consecutiveLos = 0;
    _normalStreakStartMs = 0;
  }
}

// ══════════════════════════════════════════
// NLOS RECOVERY MANAGER (multi-sensor)
// ══════════════════════════════════════════

/// Manages NLOS state across all RF sensors (BLE, UWB, WiFi).
/// The engine enters PDR-only mode only if ALL RF sensors are in NLOS.
class NlosRecoveryManager {
  final Map<String, NlosDetector> _detectors = {};

  /// Get or create a detector for a sensor.
  NlosDetector detector(String sensorId) {
    return _detectors.putIfAbsent(sensorId, () => NlosDetector());
  }

  /// Check if ANY sensor has line-of-sight.
  bool get anyLos => _detectors.values.any((d) => d.mode == NlosMode.normal);

  /// Check if ALL sensors are in full NLOS mode.
  bool get allNlos => _detectors.isNotEmpty &&
      _detectors.values.every((d) => d.mode == NlosMode.fullNlos);

  /// Get the best (highest) RF trust weight across all sensors.
  double get bestRfTrust {
    if (_detectors.isEmpty) return 1.0;
    return _detectors.values.map((d) => d.rfTrustWeight).reduce(math.max);
  }

  /// Overall NLOS mode (worst case across sensors).
  NlosMode get overallMode {
    if (_detectors.isEmpty) return NlosMode.normal;
    if (allNlos) return NlosMode.fullNlos;
    if (_detectors.values.any((d) => d.mode == NlosMode.recovering)) {
      return NlosMode.recovering;
    }
    return NlosMode.normal;
  }

  void reset() {
    for (final d in _detectors.values) d.reset();
    _detectors.clear();
  }
}
