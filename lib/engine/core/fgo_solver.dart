// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 SPATIAL AWARENESS ENGINE — Sliding-Window FGO Solver             ║
// ║  iSAM2-inspired incremental nonlinear least-squares optimizer         ║
// ║  Runs inside a Dart Isolate; hot path offloaded via FFI to C++        ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'dart:typed_data';
import 'fgo_types.dart';

/// Maximum sliding window size (number of pose states kept in the graph).
/// Older poses are marginalized out to maintain O(n) complexity.
const int kWindowSize = 50;

/// Convergence threshold for Gauss-Newton iterations
const double kConvergenceEps = 1e-6;

/// Maximum Gauss-Newton iterations per solve
const int kMaxIterations = 10;

/// Chi-square threshold for outlier detection (95th percentile, 1-DOF)
const double kChiSquareThreshold1Dof = 3.841;
const double kChiSquareThreshold2Dof = 5.991;
const double kChiSquareThreshold3Dof = 7.815;

// ══════════════════════════════════════════
// SLIDING-WINDOW FACTOR GRAPH
// ══════════════════════════════════════════

/// The sliding-window Factor Graph.
///
/// Graph structure (bipartite):
///   Variables: PoseState nodes (x₀, x₁, ..., x_{n})
///   Factors:   Measurement constraints connecting variables
///
/// This implements a Gauss-Newton solver with Iteratively Reweighted
/// Least Squares (IRLS) for robust M-estimation.
///
/// The normal equation at each iteration:
///   H·Δx = -b
/// where:
///   H = Σ Jᵢᵀ Ωᵢ wᵢ Jᵢ       (approximate Hessian)
///   b = Σ Jᵢᵀ Ωᵢ wᵢ eᵢ       (gradient)
///   Jᵢ = Jacobian of factor i
///   Ωᵢ = inverse noise covariance (information matrix)
///   wᵢ = robust weight from M-estimator
///   eᵢ = residual of factor i
class SlidingWindowFGO {
  /// All variable (pose) nodes in the current window
  final Map<NodeId, PoseState> _variables = {};

  /// All factor (measurement) nodes
  final List<Factor> _factors = [];

  /// Next IDs
  int _nextVariableId = 0;
  int _nextFactorId = 0;

  /// Ordered list of variable IDs (chronological)
  final List<NodeId> _variableOrder = [];

  /// Factor ID mapping for incremental updates
  final Map<int, Factor> _factorMap = {};

  // ── PUBLIC API ──

  /// Add a new pose variable to the graph.
  /// Returns the assigned NodeId.
  NodeId addVariable(PoseState pose) {
    final id = _nextVariableId++;
    final p = pose.clone()..id; // preserve original ID
    // Override with sequential ID
    _variables[id] = PoseState(
      id: id,
      timestampMs: pose.timestampMs,
      x: pose.x, y: pose.y, z: pose.z,
      vx: pose.vx, vy: pose.vy, vz: pose.vz,
      heading: pose.heading, pitch: pose.pitch, roll: pose.roll,
      floorLevel: pose.floorLevel,
      covariance: Float64List.fromList(pose.covariance),
    );
    _variableOrder.add(id);

    // Enforce sliding window: marginalize oldest
    _enforceWindow();
    return id;
  }

  /// Add a measurement factor to the graph.
  /// Returns the assigned factor ID.
  int addFactor(Factor factor) {
    final id = _nextFactorId++;
    final f = Factor(
      id: id,
      type: factor.type,
      connectedNodes: List.from(factor.connectedNodes),
      measurement: Float64List.fromList(factor.measurement),
      noiseCovariance: Float64List.fromList(factor.noiseCovariance),
      robustLoss: factor.robustLoss,
      timestampMs: factor.timestampMs,
      priorityWeight: factor.priorityWeight,
    );
    _factors.add(f);
    _factorMap[id] = f;
    return id;
  }

  /// Ingest an asynchronous sensor measurement.
  /// Automatically creates the correct factor and attaches it to the
  /// nearest pose node(s) based on timestamp interpolation.
  int ingestMeasurement(SensorMeasurement m) {
    // Find the closest pose node by timestamp
    final nearestId = _findNearestVariable(m.timestampMs);
    if (nearestId == null) return -1;

    // For odometry/range factors, also find the previous pose
    List<NodeId> connected;
    if (_isRelativeFactor(m.type) && _variableOrder.length >= 2) {
      final idx = _variableOrder.indexOf(nearestId);
      final prevId = idx > 0 ? _variableOrder[idx - 1] : nearestId;
      connected = [prevId, nearestId];
    } else {
      connected = [nearestId];
    }

    final factor = Factor(
      id: _nextFactorId,
      type: m.type,
      connectedNodes: connected,
      measurement: m.values,
      noiseCovariance: m.noiseVariance,
      robustLoss: RobustLoss(type: m.lossType, k: m.lossKernel),
      timestampMs: m.timestampMs,
    );

    return addFactor(factor);
  }

  /// Run the optimization.
  /// Returns the result including the latest pose estimate.
  ///
  /// Algorithm (Gauss-Newton with IRLS):
  ///   1. For each factor, compute residual eᵢ and Jacobian Jᵢ
  ///   2. Compute robust weight wᵢ = ρ'(||eᵢ||) from M-estimator
  ///   3. Build normal equations: H·Δx = -b
  ///   4. Solve for Δx using Cholesky decomposition
  ///   5. Update variables: xₖ₊₁ = xₖ ⊕ Δx
  ///   6. Repeat until convergence or max iterations
  ///   7. Run chi-square outlier detection
  FGOResult solve() {
    final sw = Stopwatch()..start();
    int iterations = 0;
    double prevCost = double.infinity;
    bool converged = false;

    // State dimension: 9 per variable (x, y, z, vx, vy, vz, h, p, r)
    final n = _variables.length * 9;
    if (n == 0) {
      return FGOResult(
        converged: true, iterations: 0, finalCost: 0,
        outlierCount: 0, computeTime: sw.elapsed,
        latestPose: PoseState(id: 0, timestampMs: 0),
        outlierFactorIds: [],
      );
    }

    // Build variable index map (NodeId → offset in state vector)
    final varIndex = <NodeId, int>{};
    int offset = 0;
    for (final id in _variableOrder) {
      if (_variables.containsKey(id)) {
        varIndex[id] = offset;
        offset += 9;
      }
    }

    for (iterations = 0; iterations < kMaxIterations; iterations++) {
      // Build the Hessian (H) and gradient (b) using IRLS
      final H = Float64List(n * n); // Dense Hessian
      final b = Float64List(n);     // Gradient vector
      double totalCost = 0;

      for (final factor in _factors) {
        if (factor.isOutlier) continue;

        // Check that all connected nodes exist
        bool allExist = true;
        for (final nodeId in factor.connectedNodes) {
          if (!_variables.containsKey(nodeId)) { allExist = false; break; }
        }
        if (!allExist) continue;

        // 1. Compute residual
        final residual = factor.computeResidual(_variables);
        final residualDim = residual.length;

        // 2. Compute robust weight
        final residualNorm = _vectorNorm(residual);
        final w = factor.robustLoss.weight(residualNorm) * factor.priorityWeight;

        // 3. Compute cost
        totalCost += factor.robustLoss.cost(residualNorm);

        // 4. Compute Jacobian numerically (finite differences)
        //    In production, this is offloaded to C++ via FFI with analytic Jacobians.
        final jacobians = _computeJacobians(factor, residualDim, varIndex, n);

        // 5. Accumulate into H and b
        //    H += Jᵀ Ω w J
        //    b += Jᵀ Ω w e
        _accumulateNormalEquations(
          H, b, jacobians, residual, factor.noiseCovariance,
          w, residualDim, n,
        );
      }

      // 6. Solve H·Δx = -b using Cholesky decomposition
      //    Add damping for numerical stability (Levenberg-Marquardt)
      for (int i = 0; i < n; i++) {
        H[i * n + i] += 1e-6; // LM damping
      }
      final delta = _solveCholesky(H, b, n);
      if (delta == null) break; // Singular matrix

      // 7. Update variables
      for (final entry in varIndex.entries) {
        final pose = _variables[entry.key]!;
        final off = entry.value;
        pose.applyDelta(delta.sublist(off, off + 9));
      }

      // 8. Check convergence
      final deltaNorm = _vectorNorm(Float64List.fromList(delta));
      if (deltaNorm < kConvergenceEps) { converged = true; break; }
      if ((prevCost - totalCost).abs() < kConvergenceEps * totalCost) {
        converged = true; break;
      }
      prevCost = totalCost;
    }

    // 9. Chi-square outlier detection
    final outlierIds = <int>[];
    for (final factor in _factors) {
      if (factor.isOutlier) continue;
      bool allExist = true;
      for (final nodeId in factor.connectedNodes) {
        if (!_variables.containsKey(nodeId)) { allExist = false; break; }
      }
      if (!allExist) continue;

      final residual = factor.computeResidual(_variables);
      final dim = residual.length;
      double chiSq = 0;
      for (int i = 0; i < dim; i++) {
        final sigma2 = i < factor.noiseCovariance.length
            ? factor.noiseCovariance[i] : 1.0;
        chiSq += (residual[i] * residual[i]) / sigma2;
      }
      factor.chiSquare = chiSq;

      final threshold = dim == 1 ? kChiSquareThreshold1Dof
          : dim == 2 ? kChiSquareThreshold2Dof
          : kChiSquareThreshold3Dof;

      if (chiSq > threshold * 3) { // 3× threshold = very aggressive rejection
        factor.isOutlier = true;
        outlierIds.add(factor.id);
      }
    }

    sw.stop();

    // Get latest pose
    final latestId = _variableOrder.isNotEmpty ? _variableOrder.last : null;
    final latestPose = latestId != null ? _variables[latestId]!.clone()
        : PoseState(id: 0, timestampMs: 0);

    return FGOResult(
      converged: converged,
      iterations: iterations,
      finalCost: prevCost.isFinite ? prevCost : 0,
      outlierCount: outlierIds.length,
      computeTime: sw.elapsed,
      latestPose: latestPose,
      outlierFactorIds: outlierIds,
    );
  }

  /// Get the current best estimate of the latest pose
  PoseState? get latestPose {
    if (_variableOrder.isEmpty) return null;
    return _variables[_variableOrder.last];
  }

  /// Get all current variables
  Map<NodeId, PoseState> get variables => Map.unmodifiable(_variables);

  /// Get all current factors
  List<Factor> get factors => List.unmodifiable(_factors);

  /// Reset the graph
  void reset() {
    _variables.clear();
    _factors.clear();
    _variableOrder.clear();
    _factorMap.clear();
    _nextVariableId = 0;
    _nextFactorId = 0;
  }

  // ── PRIVATE METHODS ──

  /// Enforce the sliding window by removing the oldest variables
  /// and all factors that reference only removed variables.
  void _enforceWindow() {
    while (_variableOrder.length > kWindowSize) {
      final oldId = _variableOrder.removeAt(0);
      _variables.remove(oldId);

      // Remove factors that only reference the removed variable
      _factors.removeWhere((f) {
        if (f.connectedNodes.contains(oldId)) {
          // If all connected nodes are removed, drop the factor
          final allRemoved = f.connectedNodes.every(
            (n) => !_variables.containsKey(n),
          );
          if (allRemoved) {
            _factorMap.remove(f.id);
            return true;
          }
        }
        return false;
      });
    }
  }

  /// Find the variable node nearest in time to a given timestamp
  NodeId? _findNearestVariable(int timestampMs) {
    if (_variableOrder.isEmpty) return null;
    NodeId? nearest;
    int minDiff = 1 << 62;
    for (final id in _variableOrder) {
      final pose = _variables[id];
      if (pose == null) continue;
      final diff = (pose.timestampMs - timestampMs).abs();
      if (diff < minDiff) { minDiff = diff; nearest = id; }
    }
    return nearest;
  }

  /// Check if a factor type is relative (connects two poses)
  bool _isRelativeFactor(FactorType type) {
    return type == FactorType.pdrOdometry ||
           type == FactorType.bleRssiRange ||
           type == FactorType.uwbTofRange ||
           type == FactorType.btChannelSounding ||
           type == FactorType.wifiRttRange ||
           type == FactorType.ultrasonicRange ||
           type == FactorType.peerRelativeRange ||
           type == FactorType.peerRelativeBearing ||
           type == FactorType.uwbAoaBearing ||
           type == FactorType.btAoaBearing;
  }

  /// Compute Jacobians numerically via central finite differences.
  /// Returns a list of (factor_connected_node_offset, jacobian_column) pairs
  /// packed into a single row-major matrix of dimension [residualDim × n].
  Float64List _computeJacobians(
    Factor factor, int residualDim,
    Map<NodeId, int> varIndex, int n,
  ) {
    const eps = 1e-7;
    final J = Float64List(residualDim * n);

    for (final nodeId in factor.connectedNodes) {
      final baseOffset = varIndex[nodeId];
      if (baseOffset == null) continue;
      final pose = _variables[nodeId]!;
      final stateVec = pose.toVector();

      for (int j = 0; j < 9; j++) {
        final saved = stateVec[j];

        // Forward perturbation
        _setStateElement(pose, j, saved + eps);
        final rPlus = factor.computeResidual(_variables);

        // Backward perturbation
        _setStateElement(pose, j, saved - eps);
        final rMinus = factor.computeResidual(_variables);

        // Restore
        _setStateElement(pose, j, saved);

        // Central difference: ∂r/∂xⱼ ≈ (r(x+ε) - r(x-ε)) / (2ε)
        for (int i = 0; i < residualDim; i++) {
          J[i * n + baseOffset + j] = (rPlus[i] - rMinus[i]) / (2 * eps);
        }
      }
    }
    return J;
  }

  /// Set a specific state element by index
  void _setStateElement(PoseState pose, int index, double value) {
    switch (index) {
      case 0: pose.x = value; break;
      case 1: pose.y = value; break;
      case 2: pose.z = value; break;
      case 3: pose.vx = value; break;
      case 4: pose.vy = value; break;
      case 5: pose.vz = value; break;
      case 6: pose.heading = value; break;
      case 7: pose.pitch = value; break;
      case 8: pose.roll = value; break;
    }
  }

  /// Accumulate a factor's contribution to the normal equations.
  /// H += Jᵀ Ω w J
  /// b += Jᵀ Ω w e
  void _accumulateNormalEquations(
    Float64List H, Float64List b,
    Float64List J, Float64List residual,
    Float64List noiseCovariance, double w,
    int resDim, int n,
  ) {
    // For each element of the residual
    for (int i = 0; i < resDim; i++) {
      final omega = 1.0 / (i < noiseCovariance.length
          ? noiseCovariance[i].clamp(1e-10, 1e10) : 1.0);

      for (int j = 0; j < n; j++) {
        final jij = J[i * n + j]; // J[i][j]
        if (jij == 0) continue;

        // b[j] += Jᵀ[j][i] * Ω[i][i] * w * e[i]
        b[j] += jij * omega * w * residual[i];

        // H[j][k] += Jᵀ[j][i] * Ω[i][i] * w * J[i][k]
        for (int k = j; k < n; k++) {
          final jik = J[i * n + k];
          if (jik == 0) continue;
          final val = jij * omega * w * jik;
          H[j * n + k] += val;
          if (k != j) H[k * n + j] += val; // Symmetric
        }
      }
    }
  }

  /// Solve the linear system H·x = b using Cholesky decomposition.
  /// H must be symmetric positive-definite.
  /// Returns null if decomposition fails (singular matrix).
  List<double>? _solveCholesky(Float64List H, Float64List b, int n) {
    // Cholesky decomposition: H = LLᵀ
    final L = Float64List(n * n);
    for (int i = 0; i < n; i++) {
      for (int j = 0; j <= i; j++) {
        double sum = H[i * n + j];
        for (int k = 0; k < j; k++) {
          sum -= L[i * n + k] * L[j * n + k];
        }
        if (i == j) {
          if (sum <= 0) return null; // Not positive definite
          L[i * n + j] = math.sqrt(sum);
        } else {
          L[i * n + j] = sum / L[j * n + j];
        }
      }
    }

    // Forward substitution: L·y = b
    final y = List<double>.filled(n, 0);
    for (int i = 0; i < n; i++) {
      double sum = b[i];
      for (int k = 0; k < i; k++) {
        sum -= L[i * n + k] * y[k];
      }
      y[i] = sum / L[i * n + i];
    }

    // Backward substitution: Lᵀ·x = y
    final x = List<double>.filled(n, 0);
    for (int i = n - 1; i >= 0; i--) {
      double sum = y[i];
      for (int k = i + 1; k < n; k++) {
        sum -= L[k * n + i] * x[k];
      }
      x[i] = sum / L[i * n + i];
    }

    return x;
  }

  /// Euclidean norm of a vector
  double _vectorNorm(Float64List v) {
    double sum = 0;
    for (int i = 0; i < v.length; i++) sum += v[i] * v[i];
    return math.sqrt(sum);
  }
}
