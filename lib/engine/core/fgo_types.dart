// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 SPATIAL AWARENESS ENGINE — Factor Graph Types & Core Data         ║
// ║  Bipartite graph: Variable nodes (poses) ↔ Factor nodes (measurements)║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'dart:typed_data';

/// Unique ID for graph nodes
typedef NodeId = int;

// ══════════════════════════════════════════
// 3D POSE STATE — Variable node in the FGO
// ══════════════════════════════════════════

/// A full 6-DOF pose + velocity state vector.
/// State: [x, y, z, vx, vy, vz, heading, pitch, roll]
/// This is the "variable" in the bipartite factor graph.
class PoseState {
  final int id;
  final int timestampMs;

  double x, y, z;         // ENU position (meters from origin)
  double vx, vy, vz;      // velocity m/s
  double heading;          // radians, 0 = North
  double pitch, roll;      // radians

  /// 9×9 covariance matrix, stored row-major
  final Float64List covariance;

  /// Floor level (integer)
  int floorLevel;

  PoseState({
    required this.id,
    required this.timestampMs,
    this.x = 0, this.y = 0, this.z = 0,
    this.vx = 0, this.vy = 0, this.vz = 0,
    this.heading = 0, this.pitch = 0, this.roll = 0,
    this.floorLevel = 0,
    Float64List? covariance,
  }) : covariance = covariance ?? _identity9();

  static Float64List _identity9() {
    final m = Float64List(81);
    for (int i = 0; i < 9; i++) m[i * 9 + i] = 1.0;
    return m;
  }

  /// Get the position uncertainty (trace of position block)
  double get positionUncertainty =>
      math.sqrt(covariance[0] + covariance[10] + covariance[20]);

  /// Deep copy
  PoseState clone() => PoseState(
    id: id, timestampMs: timestampMs,
    x: x, y: y, z: z, vx: vx, vy: vy, vz: vz,
    heading: heading, pitch: pitch, roll: roll,
    floorLevel: floorLevel,
    covariance: Float64List.fromList(covariance),
  );

  /// State vector as list
  List<double> toVector() => [x, y, z, vx, vy, vz, heading, pitch, roll];

  /// Apply delta
  void applyDelta(List<double> delta) {
    assert(delta.length == 9);
    x += delta[0]; y += delta[1]; z += delta[2];
    vx += delta[3]; vy += delta[4]; vz += delta[5];
    heading = _wrapAngle(heading + delta[6]);
    pitch += delta[7]; roll += delta[8];
  }

  static double _wrapAngle(double a) {
    while (a > math.pi) a -= 2 * math.pi;
    while (a < -math.pi) a += 2 * math.pi;
    return a;
  }
}

// ══════════════════════════════════════════
// FACTOR TYPES — Measurement constraints
// ══════════════════════════════════════════

/// Types of factors (measurements) that constrain the graph
enum FactorType {
  gnssAbsolute,       // GNSS position fix
  gnssPseudorange,    // Raw pseudorange for DD processing
  pdrOdometry,        // PDR step constraint (between two poses)
  bleRssiRange,       // BLE RSSI range estimate
  uwbTofRange,        // UWB Time-of-Flight range
  uwbAoaBearing,      // UWB Angle-of-Arrival
  btAoaBearing,       // BT 5.1 AoA bearing
  btChannelSounding,  // BT Channel Sounding range
  wifiRttRange,       // WiFi RTT range
  ultrasonicRange,    // Ultrasonic acoustic ranging
  visualOdometry,     // ARKit/ARCore visual odometry
  magnetometerHeading,// Compass heading
  barometerAltitude,  // Barometric altitude
  peerRelativeRange,  // Cooperative peer range constraint
  peerRelativeBearing,// Cooperative peer bearing constraint
  zuptVelocity,       // Zero-velocity update (velocity = 0)
  floorConstraint,    // Floor level constraint
  gravityAlignment,   // IMU gravity vector alignment
  gpPrior,            // V11: GP motion prior between consecutive knots
  gpInterpolated,     // V11: Measurement at interpolated GP timestamp
}

/// Robust loss function types for M-estimation
enum RobustLossType {
  none,         // L2 (standard least squares)
  huber,        // Huber function: L2 for small residuals, L1 for large
  cauchy,       // Cauchy (Lorentzian): heavy-tailed, very robust
  gemanMcClure, // Geman-McClure: suppresses outliers even more aggressively
  tukey,        // Tukey bisquare: completely rejects beyond threshold
  barron,       // V11: Barron adaptive loss (α parameter controls shape)
}

// ══════════════════════════════════════════
// ROBUST LOSS FUNCTIONS — M-Estimators
// ══════════════════════════════════════════

/// Implements robust loss functions (M-estimators) to reject heavy-tailed noise.
///
/// Given a squared residual r², returns the robustified cost ρ(r²)
/// and the weight function w(r²) such that w(r²)·r² ≈ ρ(r²).
///
/// Math reference:
///   Huber:  ρ(r) = { r²/2          if |r| ≤ k
///                  { k·|r| - k²/2   otherwise
///
///   Cauchy: ρ(r) = (k²/2) · ln(1 + (r/k)²)
///
///   Geman-McClure: ρ(r) = r² / (2·(1 + r²))   (using normalized r/k)
///
class RobustLoss {
  final RobustLossType type;
  final double k; // Tuning parameter (kernel width)

  const RobustLoss({this.type = RobustLossType.huber, this.k = 1.345});

  /// Returns the weight w ∈ (0, 1] to apply to the squared residual.
  /// Residual `r` is the raw (unsigned) residual magnitude.
  double weight(double r) {
    final absR = r.abs();
    switch (type) {
      case RobustLossType.none:
        return 1.0;

      case RobustLossType.huber:
        // w(r) = { 1        if |r| ≤ k
        //        { k/|r|    otherwise
        if (absR <= k) return 1.0;
        return k / absR;

      case RobustLossType.cauchy:
        // w(r) = 1 / (1 + (r/k)²)
        final s = r / k;
        return 1.0 / (1.0 + s * s);

      case RobustLossType.gemanMcClure:
        // w(r) = 1 / (1 + (r/k)²)²
        final s = r / k;
        final d = 1.0 + s * s;
        return 1.0 / (d * d);

      case RobustLossType.tukey:
        // w(r) = { (1 - (r/k)²)²   if |r| ≤ k
        //        { 0                 otherwise
        if (absR > k) return 0.0;
        final s = r / k;
        final t = 1.0 - s * s;
        return t * t;

      case RobustLossType.barron:
        // Delegate to BarronLoss with default α=1.0
        return BarronLoss(alpha: 1.0, c: k).weight(r);
    }
  }

  /// Returns the robustified cost ρ(r)
  double cost(double r) {
    final absR = r.abs();
    switch (type) {
      case RobustLossType.none:
        return 0.5 * r * r;

      case RobustLossType.huber:
        if (absR <= k) return 0.5 * r * r;
        return k * absR - 0.5 * k * k;

      case RobustLossType.cauchy:
        final s = r / k;
        return 0.5 * k * k * math.log(1.0 + s * s);

      case RobustLossType.gemanMcClure:
        final s = r / k;
        return 0.5 * s * s / (1.0 + s * s);

      case RobustLossType.tukey:
        if (absR > k) return k * k / 6.0;
        final s = r / k;
        final t = 1.0 - s * s;
        return (k * k / 6.0) * (1.0 - t * t * t);

      case RobustLossType.barron:
        return BarronLoss(alpha: 1.0, c: k).cost(r);
    }
  }
}

// ══════════════════════════════════════════
// FACTOR — A single measurement constraint
// ══════════════════════════════════════════

/// A factor connects one or two variable nodes with a measurement.
///
/// Unary factors: GNSS, barometer, magnetometer, ZUPT
///   → Constrain a single pose node to an absolute measurement.
///
/// Binary factors: PDR odometry, BLE range, UWB range, peer range
///   → Constrain the relationship between two pose nodes.
class Factor {
  final int id;
  final FactorType type;

  /// Connected variable node IDs.
  /// Unary: [poseId], Binary: [poseId_i, poseId_j]
  final List<NodeId> connectedNodes;

  /// The measurement vector.
  /// Varies by type:
  ///   GNSS: [lat, lon, alt]
  ///   PDR:  [dx, dy, dz]
  ///   Range: [distance_meters]
  ///   Bearing: [angle_rad]
  ///   Baro: [altitude_m]
  ///   ZUPT: [0, 0, 0] (velocity should be zero)
  final Float64List measurement;

  /// Measurement noise covariance (diagonal or full).
  /// For a scalar measurement: [σ²]
  /// For a 3D measurement: [σ²_x, σ²_y, σ²_z] (diagonal assumed)
  final Float64List noiseCovariance;

  /// Robust loss function for outlier rejection
  final RobustLoss robustLoss;

  /// Timestamp of the measurement
  final int timestampMs;

  /// Priority weight override (0.0 = disabled, 1.0 = normal)
  double priorityWeight;

  /// Whether this factor has been marked as an outlier
  bool isOutlier;

  /// Chi-square test statistic (filled after optimization)
  double chiSquare;

  Factor({
    required this.id,
    required this.type,
    required this.connectedNodes,
    required this.measurement,
    required this.noiseCovariance,
    this.robustLoss = const RobustLoss(),
    required this.timestampMs,
    this.priorityWeight = 1.0,
    this.isOutlier = false,
    this.chiSquare = 0,
  });

  bool get isUnary => connectedNodes.length == 1;
  bool get isBinary => connectedNodes.length == 2;

  /// Compute the residual vector given current variable estimates.
  /// This is the core "error function" e(x) for each factor type.
  Float64List computeResidual(Map<NodeId, PoseState> states) {
    switch (type) {
      case FactorType.gnssAbsolute:
        return _gnssResidual(states);
      case FactorType.pdrOdometry:
        return _pdrResidual(states);
      case FactorType.bleRssiRange:
      case FactorType.uwbTofRange:
      case FactorType.btChannelSounding:
      case FactorType.wifiRttRange:
      case FactorType.ultrasonicRange:
      case FactorType.peerRelativeRange:
        return _rangeResidual(states);
      case FactorType.uwbAoaBearing:
      case FactorType.btAoaBearing:
      case FactorType.peerRelativeBearing:
        return _bearingResidual(states);
      case FactorType.magnetometerHeading:
        return _headingResidual(states);
      case FactorType.barometerAltitude:
        return _baroResidual(states);
      case FactorType.zuptVelocity:
        return _zuptResidual(states);
      case FactorType.gravityAlignment:
        return _gravityResidual(states);
      default:
        return Float64List.fromList([0]);
    }
  }

  // ── GNSS: residual = measured_position - estimated_position
  Float64List _gnssResidual(Map<NodeId, PoseState> states) {
    final s = states[connectedNodes[0]]!;
    return Float64List.fromList([
      measurement[0] - s.x,
      measurement[1] - s.y,
      measurement[2] - s.z,
    ]);
  }

  // ── PDR: residual = measured_displacement - (pose_j - pose_i)
  Float64List _pdrResidual(Map<NodeId, PoseState> states) {
    final si = states[connectedNodes[0]]!;
    final sj = states[connectedNodes[1]]!;
    return Float64List.fromList([
      measurement[0] - (sj.x - si.x),
      measurement[1] - (sj.y - si.y),
      measurement[2] - (sj.z - si.z),
    ]);
  }

  // ── Range: residual = measured_distance - ||pos_j - pos_i||
  Float64List _rangeResidual(Map<NodeId, PoseState> states) {
    if (isUnary) {
      // Absolute range from a known reference
      return Float64List.fromList([measurement[0]]);
    }
    final si = states[connectedNodes[0]]!;
    final sj = states[connectedNodes[1]]!;
    final dx = sj.x - si.x;
    final dy = sj.y - si.y;
    final dz = sj.z - si.z;
    final dist = math.sqrt(dx * dx + dy * dy + dz * dz);
    return Float64List.fromList([measurement[0] - dist]);
  }

  // ── Bearing: residual = measured_angle - atan2(dy, dx)
  Float64List _bearingResidual(Map<NodeId, PoseState> states) {
    if (isUnary) return Float64List.fromList([0]);
    final si = states[connectedNodes[0]]!;
    final sj = states[connectedNodes[1]]!;
    final dx = sj.x - si.x;
    final dy = sj.y - si.y;
    final estimatedBearing = math.atan2(dy, dx);
    var residual = measurement[0] - estimatedBearing;
    // Wrap to [-π, π]
    while (residual > math.pi) residual -= 2 * math.pi;
    while (residual < -math.pi) residual += 2 * math.pi;
    return Float64List.fromList([residual]);
  }

  // ── Heading: residual = measured_heading - estimated_heading
  Float64List _headingResidual(Map<NodeId, PoseState> states) {
    final s = states[connectedNodes[0]]!;
    var residual = measurement[0] - s.heading;
    while (residual > math.pi) residual -= 2 * math.pi;
    while (residual < -math.pi) residual += 2 * math.pi;
    return Float64List.fromList([residual]);
  }

  // ── Barometer: residual = measured_altitude - estimated_z
  Float64List _baroResidual(Map<NodeId, PoseState> states) {
    final s = states[connectedNodes[0]]!;
    return Float64List.fromList([measurement[0] - s.z]);
  }

  // ── ZUPT: residual = [vx, vy, vz] (should be zero)
  Float64List _zuptResidual(Map<NodeId, PoseState> states) {
    final s = states[connectedNodes[0]]!;
    return Float64List.fromList([s.vx, s.vy, s.vz]);
  }

  // ── Gravity alignment: pitch and roll should match accelerometer
  Float64List _gravityResidual(Map<NodeId, PoseState> states) {
    final s = states[connectedNodes[0]]!;
    return Float64List.fromList([
      measurement[0] - s.pitch,
      measurement[1] - s.roll,
    ]);
  }
}

// ══════════════════════════════════════════
// PEER BELIEF — Exchanged between devices
// ══════════════════════════════════════════

/// Information exchanged in the cooperative mesh.
/// This is NOT raw lat/lon — it's the full belief state.
class PeerBelief {
  final String peerId;
  final int timestampMs;

  /// Position in shared ENU frame (requires alignment)
  final double x, y, z;

  /// Standard deviation of position error (meters)
  /// The receiving FGO uses σ to set factor noise covariance.
  final double positionSigma;

  /// Heading (radians, ENU)
  final double heading;

  /// Velocity (m/s)
  final double vx, vy, vz;

  /// Floor level
  final int floorLevel;

  /// Raw barometric pressure (hPa) for differential barometry
  final double? baroPressureHpa;

  /// Raw GNSS pseudoranges for DD processing (satellite PRN → pseudorange)
  final Map<int, double>? pseudoranges;

  /// Raw GNSS satellite positions for DD processing
  final Map<int, List<double>>? satellitePositions;

  PeerBelief({
    required this.peerId,
    required this.timestampMs,
    required this.x, required this.y, required this.z,
    required this.positionSigma,
    required this.heading,
    this.vx = 0, this.vy = 0, this.vz = 0,
    this.floorLevel = 0,
    this.baroPressureHpa,
    this.pseudoranges,
    this.satellitePositions,
  });

  Map<String, dynamic> toJson() => {
    'pid': peerId,
    'ts': timestampMs,
    'x': x, 'y': y, 'z': z,
    'sig': positionSigma,
    'h': heading,
    'vx': vx, 'vy': vy, 'vz': vz,
    'fl': floorLevel,
    'bp': baroPressureHpa,
    'pr': pseudoranges?.map((k, v) => MapEntry(k.toString(), v)),
    'sp': satellitePositions?.map((k, v) => MapEntry(k.toString(), v)),
  };

  factory PeerBelief.fromJson(Map<String, dynamic> m) => PeerBelief(
    peerId: m['pid'] ?? '',
    timestampMs: m['ts'] ?? 0,
    x: (m['x'] ?? 0).toDouble(),
    y: (m['y'] ?? 0).toDouble(),
    z: (m['z'] ?? 0).toDouble(),
    positionSigma: (m['sig'] ?? 999).toDouble(),
    heading: (m['h'] ?? 0).toDouble(),
    vx: (m['vx'] ?? 0).toDouble(),
    vy: (m['vy'] ?? 0).toDouble(),
    vz: (m['vz'] ?? 0).toDouble(),
    floorLevel: m['fl'] ?? 0,
    baroPressureHpa: m['bp']?.toDouble(),
    pseudoranges: (m['pr'] as Map<String, dynamic>?)?.map(
        (k, v) => MapEntry(int.parse(k), (v as num).toDouble())),
    satellitePositions: (m['sp'] as Map<String, dynamic>?)?.map(
        (k, v) => MapEntry(int.parse(k),
            (v as List).map((e) => (e as num).toDouble()).toList())),
  );
}

// ══════════════════════════════════════════
// SENSOR MEASUREMENT — Async input envelope
// ══════════════════════════════════════════

/// Wraps any asynchronous sensor reading with timing metadata.
/// The FGO ingests these and creates Factor nodes at the correct
/// graph position based on timestamp interpolation.
class SensorMeasurement {
  final FactorType type;
  final int timestampMs;
  final Float64List values;
  final Float64List noiseVariance;
  final RobustLossType lossType;
  final double lossKernel;
  final Map<String, dynamic>? metadata;

  SensorMeasurement({
    required this.type,
    required this.timestampMs,
    required this.values,
    required this.noiseVariance,
    this.lossType = RobustLossType.huber,
    this.lossKernel = 1.345,
    this.metadata,
  });
}

// ══════════════════════════════════════════
// OPTIMIZATION RESULT
// ══════════════════════════════════════════

class FGOResult {
  final bool converged;
  final int iterations;
  final double finalCost;
  final int outlierCount;
  final Duration computeTime;
  final PoseState latestPose;
  final List<int> outlierFactorIds;

  const FGOResult({
    required this.converged,
    required this.iterations,
    required this.finalCost,
    required this.outlierCount,
    required this.computeTime,
    required this.latestPose,
    required this.outlierFactorIds,
  });
}

// ══════════════════════════════════════════
// V11: BARRON ADAPTIVE LOSS FUNCTION
// ══════════════════════════════════════════

/// Barron's general adaptive loss function.
///
/// Unifies L2, L1-L2, Cauchy, Geman-McClure, Welsch, and more
/// under a single continuous family controlled by shape parameter α:
///
///   ρ(r, α, c) = |α-2|/α · ((r/c)²/|α-2| + 1)^(α/2) - 1)
///
///   Special cases:
///     α = 2  → L2 (quadratic)
///     α = 1  → pseudo-Huber / Charbonnier
///     α = 0  → Cauchy / Lorentzian (log)
///     α = -2 → Geman-McClure
///     α → -∞ → Welsch (exp)
///
/// The key innovation: α can be adapted per-factor based on
/// real-time noise statistics, allowing the optimizer to
/// automatically tune its outlier rejection aggressiveness.
///
/// Reference: Barron, J.T. "A General and Adaptive Robust Loss
///            Function" (CVPR 2019)
class BarronLoss {
  /// Shape parameter. Higher = trust data more. Lower = reject outliers more.
  double alpha;

  /// Scale parameter (kernel width). Controls the transition point.
  final double c;

  BarronLoss({this.alpha = 1.0, this.c = 1.0});

  /// Compute the robustified cost ρ(r).
  double cost(double r) {
    final x = (r / c) * (r / c);

    // Handle special cases to avoid numerical issues
    if ((alpha - 2.0).abs() < 1e-8) {
      // α = 2 → L2: ρ = 0.5 · x
      return 0.5 * x;
    }
    if (alpha.abs() < 1e-8) {
      // α = 0 → Cauchy: ρ = log(0.5·x + 1)
      return math.log(0.5 * x + 1.0);
    }
    if ((alpha + 2.0).abs() < 1e-30) {
      // α → -∞ → Welsch: ρ = 1 - exp(-0.5·x)
      return 1.0 - math.exp(-0.5 * x);
    }

    // General case:
    //   ρ = |α-2|/α · ((x/|α-2| + 1)^(α/2) - 1)
    final absAm2 = (alpha - 2.0).abs();
    final base = x / absAm2 + 1.0;
    return absAm2 / alpha * (math.pow(base, alpha / 2.0) - 1.0);
  }

  /// Compute the weight w(r) for IRLS (Iteratively Reweighted Least Squares).
  ///
  /// w(r) = ρ'(r²) = (x/|α-2| + 1)^(α/2 - 1)
  ///   where x = (r/c)²
  double weight(double r) {
    final x = (r / c) * (r / c);

    if ((alpha - 2.0).abs() < 1e-8) return 1.0; // L2
    if (alpha.abs() < 1e-8) return 1.0 / (0.5 * x + 1.0); // Cauchy
    if ((alpha + 2.0).abs() < 1e-30) return math.exp(-0.5 * x); // Welsch

    final absAm2 = (alpha - 2.0).abs();
    return math.pow(x / absAm2 + 1.0, alpha / 2.0 - 1.0).toDouble();
  }

  /// Adapt α based on running noise statistics.
  ///
  /// Logic: If the running NIS (Normalized Innovation Squared) is high,
  /// decrease α to reject outliers more aggressively.
  ///
  ///   α = α_base + Δα · sigmoid(NIS_threshold - NIS_avg)
  ///
  /// Clean: α → 2.0 (trust data)
  /// Noisy: α → 0.0 (Cauchy-like)
  /// NLOS:  α → -2.0 (near-total rejection)
  void adaptAlpha({
    required double nisRunningAvg,
    double alphaBase = 1.0,
    double deltaAlpha = 2.0,
    double nisThreshold = 3.841,
  }) {
    final sigmoid = 1.0 / (1.0 + math.exp(nisRunningAvg - nisThreshold));
    alpha = (alphaBase - deltaAlpha + 2.0 * deltaAlpha * sigmoid)
        .clamp(-4.0, 2.0);
  }
}

// ══════════════════════════════════════════
// V11: KNOT STATE — Continuous-Time GP node
// ══════════════════════════════════════════

/// A knot in the continuous-time factor graph.
///
/// Each knot stores position, velocity, and acceleration per axis
/// (the GP state), plus heading states.
///
/// State vector: [x, ẋ, ẍ, y, ẏ, ÿ, z, ż, z̈, ψ, ψ̇, ψ̈]
///                pos vel acc  for each of x, y, z, heading
///
/// Total: 12 elements (3 per axis × 3 axes + 3 heading)
class KnotState {
  final int timestampMs;

  /// Position (m)
  double x, y, z;

  /// Velocity (m/s)
  double vx, vy, vz;

  /// Acceleration (m/s²)
  double ax, ay, az;

  /// Heading and its derivatives
  double heading;       // rad
  double headingRate;   // rad/s
  double headingAccel;  // rad/s²

  /// Floor level
  int floorLevel;

  KnotState({
    required this.timestampMs,
    this.x = 0, this.y = 0, this.z = 0,
    this.vx = 0, this.vy = 0, this.vz = 0,
    this.ax = 0, this.ay = 0, this.az = 0,
    this.heading = 0, this.headingRate = 0, this.headingAccel = 0,
    this.floorLevel = 0,
  });

  /// Full 12-element state vector.
  Float64List toVector() => Float64List.fromList([
    x, vx, ax,
    y, vy, ay,
    z, vz, az,
    heading, headingRate, headingAccel,
  ]);

  /// Create from 12-element vector.
  factory KnotState.fromVector(Float64List v, int timestampMs, {int floorLevel = 0}) {
    assert(v.length == 12);
    return KnotState(
      timestampMs: timestampMs,
      x: v[0], vx: v[1], ax: v[2],
      y: v[3], vy: v[4], ay: v[5],
      z: v[6], vz: v[7], az: v[8],
      heading: v[9], headingRate: v[10], headingAccel: v[11],
      floorLevel: floorLevel,
    );
  }

  /// Per-axis state: [pos, vel, accel] for a given axis index (0=x, 1=y, 2=z, 3=heading).
  Float64List axisState(int axis) {
    switch (axis) {
      case 0: return Float64List.fromList([x, vx, ax]);
      case 1: return Float64List.fromList([y, vy, ay]);
      case 2: return Float64List.fromList([z, vz, az]);
      case 3: return Float64List.fromList([heading, headingRate, headingAccel]);
      default: throw ArgumentError('axis must be 0-3, got $axis');
    }
  }

  /// Set per-axis state.
  void setAxisState(int axis, Float64List s) {
    assert(s.length == 3);
    switch (axis) {
      case 0: x = s[0]; vx = s[1]; ax = s[2];
      case 1: y = s[0]; vy = s[1]; ay = s[2];
      case 2: z = s[0]; vz = s[1]; az = s[2];
      case 3: heading = s[0]; headingRate = s[1]; headingAccel = s[2];
    }
  }

  /// Apply a 12-element delta to this state.
  void applyDelta(Float64List delta) {
    assert(delta.length == 12);
    x += delta[0]; vx += delta[1]; ax += delta[2];
    y += delta[3]; vy += delta[4]; ay += delta[5];
    z += delta[6]; vz += delta[7]; az += delta[8];
    heading += delta[9]; headingRate += delta[10]; headingAccel += delta[11];
    // Wrap heading
    while (heading > math.pi) heading -= 2 * math.pi;
    while (heading < -math.pi) heading += 2 * math.pi;
  }

  /// Convert to legacy PoseState for UI compatibility.
  PoseState toPoseState(int id) => PoseState(
    id: id,
    timestampMs: timestampMs,
    x: x, y: y, z: z,
    vx: vx, vy: vy, vz: vz,
    heading: heading,
    pitch: 0, roll: 0,
    floorLevel: floorLevel,
  );

  KnotState clone() => KnotState(
    timestampMs: timestampMs,
    x: x, y: y, z: z,
    vx: vx, vy: vy, vz: vz,
    ax: ax, ay: ay, az: az,
    heading: heading, headingRate: headingRate, headingAccel: headingAccel,
    floorLevel: floorLevel,
  );
}

// ══════════════════════════════════════════
// V11: CT-FGO RESULT
// ══════════════════════════════════════════

/// Result from the Continuous-Time FGO solver.
class CTFGOResult {
  final bool converged;
  final int iterations;
  final double finalCost;
  final int outlierCount;
  final Duration computeTime;
  final KnotState latestKnot;
  final List<int> outlierFactorIds;

  /// Average Barron α across all factors (indicates noise regime)
  final double avgBarronAlpha;

  /// Number of knots in the current window
  final int knotCount;

  const CTFGOResult({
    required this.converged,
    required this.iterations,
    required this.finalCost,
    required this.outlierCount,
    required this.computeTime,
    required this.latestKnot,
    required this.outlierFactorIds,
    required this.avgBarronAlpha,
    required this.knotCount,
  });

  /// Convert to legacy FGOResult for backward compatibility.
  FGOResult toFGOResult() => FGOResult(
    converged: converged,
    iterations: iterations,
    finalCost: finalCost,
    outlierCount: outlierCount,
    computeTime: computeTime,
    latestPose: latestKnot.toPoseState(0),
    outlierFactorIds: outlierFactorIds,
  );
}
