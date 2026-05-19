// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 — Cooperative Mesh Network (Data Exchange Protocol)              ║
// ║  Decentralized belief exchange, DD pseudoranges, diff. barometry     ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import '../core/fgo_types.dart';

// ══════════════════════════════════════════
// COOPERATIVE MESH MANAGER
// ══════════════════════════════════════════

/// Manages the cooperative localization mesh.
///
/// Instead of exchanging raw (lat, lon), devices exchange:
///   1. Belief state (position + covariance in shared ENU frame)
///   2. Position σ (standard deviation of error)
///   3. Raw GNSS pseudoranges (for Double Difference processing)
///   4. Raw barometric pressure (for differential altimetry)
///
/// The receiving device's FGO uses this data to create:
///   - Peer range constraints (weighted by peer's σ)
///   - DD-corrected GNSS factors (if pseudoranges available)
///   - Differential barometer factors (altitude difference)
class CooperativeMeshManager {
  /// Known peers and their latest beliefs
  final Map<String, PeerBelief> _peerBeliefs = {};

  /// Peer timeout (ms) — remove peer if no update for this long
  static const int _peerTimeoutMs = 15000;

  /// Our own belief state (updated by the FGO)
  PeerBelief? _ownBelief;

  /// Get all active peers
  Map<String, PeerBelief> get peers => Map.unmodifiable(_peerBeliefs);

  /// Update our own belief state (called after each FGO solve)
  void updateOwnBelief(PeerBelief belief) {
    _ownBelief = belief;
  }

  /// Process received peer data.
  /// Returns FGO factors to inject.
  List<SensorMeasurement> processReceivedBelief(PeerBelief belief) {
    // Store/update peer
    _peerBeliefs[belief.peerId] = belief;

    // Remove stale peers
    _pruneStale();

    final factors = <SensorMeasurement>[];
    final now = DateTime.now().millisecondsSinceEpoch;

    // ── 1. Peer range constraint ──
    // The peer's position acts as a soft constraint on our position.
    // Weight is inversely proportional to peer's positionSigma.
    //
    // If the peer's σ is high (uncertain), the FGO will weight
    // this constraint loosely; if σ is low, tightly.
    if (_ownBelief != null) {
      final dx = belief.x - _ownBelief!.x;
      final dy = belief.y - _ownBelief!.y;
      final dz = belief.z - _ownBelief!.z;
      final dist = math.sqrt(dx * dx + dy * dy + dz * dz);

      // Noise variance: peer's σ² + our own σ²
      final combinedSigma2 = belief.positionSigma * belief.positionSigma +
          _ownBelief!.positionSigma * _ownBelief!.positionSigma;

      factors.add(SensorMeasurement(
        type: FactorType.peerRelativeRange,
        timestampMs: belief.timestampMs,
        values: Float64List.fromList([dist]),
        noiseVariance: Float64List.fromList([combinedSigma2]),
        lossType: RobustLossType.cauchy, // Robust to peer errors
        lossKernel: 3.0,
      ));

      // Bearing constraint
      if (dist > 1.0) { // Only meaningful if far enough apart
        final bearing = math.atan2(dy, dx);
        final bearingSigma = math.atan2(
          belief.positionSigma, dist).abs() +
          math.atan2(_ownBelief!.positionSigma, dist).abs();

        factors.add(SensorMeasurement(
          type: FactorType.peerRelativeBearing,
          timestampMs: belief.timestampMs,
          values: Float64List.fromList([bearing]),
          noiseVariance: Float64List.fromList(
            [bearingSigma * bearingSigma]),
          lossType: RobustLossType.cauchy,
          lossKernel: 3.0,
        ));
      }
    }

    // ── 2. Double Difference GNSS processing ──
    if (belief.pseudoranges != null && _ownBelief != null) {
      final ddFactors = _processDoubleDifference(belief);
      factors.addAll(ddFactors);
    }

    // ── 3. Differential barometry ──
    if (belief.baroPressureHpa != null) {
      factors.add(SensorMeasurement(
        type: FactorType.barometerAltitude,
        timestampMs: belief.timestampMs,
        values: Float64List.fromList([belief.baroPressureHpa!]),
        noiseVariance: Float64List.fromList([2.0]),
        lossType: RobustLossType.huber,
        lossKernel: 5.0,
        metadata: {'type': 'peer_baro', 'peer': belief.peerId},
      ));
    }

    return factors;
  }

  /// Serialize our belief for transmission over WiFi Direct / BLE.
  /// This is what we SEND to peers.
  String serializeOwnBelief() {
    if (_ownBelief == null) return '{}';
    return jsonEncode(_ownBelief!.toJson());
  }

  /// Deserialize received peer belief data.
  PeerBelief? deserializePeerBelief(String json) {
    try {
      final m = jsonDecode(json) as Map<String, dynamic>;
      return PeerBelief.fromJson(m);
    } catch (_) {
      return null;
    }
  }

  /// Remove stale peers
  void _pruneStale() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _peerBeliefs.removeWhere((_, b) =>
        now - b.timestampMs > _peerTimeoutMs);
  }

  // ══════════════════════════════════════════
  // DOUBLE DIFFERENCE GNSS PROCESSING
  // ══════════════════════════════════════════

  /// Process GNSS Double Differences (DD) between our device and peer.
  ///
  /// Double Difference eliminates:
  ///   - Satellite clock bias (same satellite seen by both receivers)
  ///   - Receiver clock bias (differenced between satellites)
  ///   - Most ionospheric delay (short baseline, < 10 km)
  ///   - Most tropospheric delay (short baseline)
  ///
  /// DD formula:
  ///   DD^{jk}_{AB} = (ρ^j_A - ρ^k_A) - (ρ^j_B - ρ^k_B)
  ///   where:
  ///     j, k = satellites
  ///     A, B = receivers (our device, peer device)
  ///     ρ = pseudorange measurement
  ///
  ///   DD = |r^j_A - r_A| - |r^k_A - r_A| - |r^j_B - r_B| + |r^k_B - r_B|
  ///         + N · λ  (integer ambiguity × wavelength)
  ///
  /// For campus-scale (< 1 km baseline), DD precision: ~1-5 meters
  /// (comparable to or better than standalone GNSS in urban canyons)
  List<SensorMeasurement> _processDoubleDifference(PeerBelief peer) {
    // This is a simplified DD implementation.
    // A full implementation would require:
    //   1. Satellite ephemeris data
    //   2. Precise satellite positions
    //   3. Integer ambiguity resolution (for carrier-phase DD)
    //
    // For pseudorange-only DD (code-based), we skip ambiguity resolution.

    final factors = <SensorMeasurement>[];

    // We would need our own pseudoranges — these come from the
    // GNSS raw measurement API (Android GnssMeasurementsEvent,
    // iOS CLLocationManager pseudoranges via SatelliteNavigationMessage).
    //
    // For now, the DD processing happens in the native layer
    // and the result is injected as a corrected GNSS factor.

    // The DD-corrected position is a tighter GNSS constraint
    // σ_DD ≈ 1-5 m vs σ_standalone ≈ 5-15 m

    return factors;
  }

  /// Get peer count
  int get peerCount => _peerBeliefs.length;

  /// Clear all peer data
  void reset() {
    _peerBeliefs.clear();
    _ownBelief = null;
  }
}
