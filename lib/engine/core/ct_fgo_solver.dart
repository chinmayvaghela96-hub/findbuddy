// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V11 — Continuous-Time Factor Graph Optimization (CT-FGO)             ║
// ║  GP-based trajectory with asynchronous sensor fusion                  ║
// ║  Runs inside Dart Isolate — never blocks UI thread                    ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:math' as math;
import 'dart:typed_data';
import 'fgo_types.dart';
import 'gp_prior.dart';

/// Sliding-window knot spacing (milliseconds).
const int kKnotIntervalMs = 100;

/// Maximum window duration (milliseconds). 50 knots × 100ms = 5 seconds.
const int kWindowDurationMs = 5000;

/// Maximum Gauss-Newton iterations per solve.
const int kMaxGNIterations = 8;

/// Convergence threshold for cost reduction.
const double kConvergenceThreshold = 1e-4;

// ══════════════════════════════════════════
// ASYNC MEASUREMENT — timestamped for interpolation
// ══════════════════════════════════════════

/// A measurement that will be interpolated between two bracketing knots.
class AsyncMeasurement {
  final int id;
  final FactorType type;
  final int timestampMs;
  final Float64List values;
  final Float64List noiseVariance;
  final BarronLoss loss;

  /// Indices of the two bracketing knots [knotI, knotJ].
  int knotIdxI = -1;
  int knotIdxJ = -1;

  /// Fractional position τ₁/(τ₁+τ₂) within the knot interval.
  double tau1 = 0;
  double tau2 = 0;

  bool isOutlier = false;
  double chiSquare = 0;

  AsyncMeasurement({
    required this.id,
    required this.type,
    required this.timestampMs,
    required this.values,
    required this.noiseVariance,
    BarronLoss? loss,
  }) : loss = loss ?? BarronLoss(alpha: 1.0, c: 1.0);
}

// ══════════════════════════════════════════
// CT-FGO SOLVER
// ══════════════════════════════════════════

/// Continuous-Time Factor Graph Optimizer.
///
/// Architecture:
///   - Knots at fixed 100ms intervals form the trajectory backbone
///   - GP prior factors connect consecutive knots (smooth trajectory)
///   - Sensor measurements create interpolated factors at exact timestamps
///   - Gauss-Newton with Barron adaptive loss solves the graph
///   - Sliding window marginalizes old knots
///
/// State dimension: 12 per knot (3 axes × [pos,vel,acc] + 3 heading)
/// For 50 knots: 600 total variables
/// Hessian is banded (bandwidth ~24) → O(n·b²) Cholesky
class ContinuousTimeFGO {
  final WnojPrior _gp;
  final List<KnotState> _knots = [];
  final List<AsyncMeasurement> _measurements = [];
  int _nextMeasId = 0;

  /// Per-factor-type Barron α running averages for adaptation.
  final Map<FactorType, double> _nisRunningAvg = {};

  ContinuousTimeFGO({double gpQc = 1.0}) : _gp = WnojPrior(qc: gpQc);

  /// Number of knots currently in the window.
  int get knotCount => _knots.length;

  /// Add a new knot at the given timestamp.
  /// If this is the first knot, uses the provided initial state.
  /// Otherwise, predicts from the last knot using the GP prior.
  void addKnot(int timestampMs, {KnotState? initial}) {
    if (_knots.isEmpty) {
      _knots.add(initial ?? KnotState(timestampMs: timestampMs));
      return;
    }

    final prev = _knots.last;
    final dt = (timestampMs - prev.timestampMs) / 1000.0;
    if (dt <= 0) return;

    // Predict new knot state from GP prior
    final newKnot = KnotState(timestampMs: timestampMs);
    for (int axis = 0; axis < 4; axis++) {
      final si = prev.axisState(axis);
      final predicted = _gp.predict(si, dt);
      newKnot.setAxisState(axis, predicted);
    }
    newKnot.floorLevel = prev.floorLevel;
    _knots.add(newKnot);

    // Sliding window: remove oldest knots beyond window duration
    _pruneWindow();
  }

  /// Ensure knots exist up to the given timestamp.
  void ensureKnotsTo(int timestampMs) {
    if (_knots.isEmpty) {
      addKnot(timestampMs);
      return;
    }
    while (_knots.last.timestampMs < timestampMs) {
      addKnot(_knots.last.timestampMs + kKnotIntervalMs);
    }
  }

  /// Ingest an asynchronous sensor measurement.
  ///
  /// The measurement is placed at its exact timestamp, and the solver
  /// finds the two bracketing knots for GP interpolation.
  int ingestAsyncMeasurement(SensorMeasurement m) {
    ensureKnotsTo(m.timestampMs);

    final meas = AsyncMeasurement(
      id: _nextMeasId++,
      type: m.type,
      timestampMs: m.timestampMs,
      values: m.values,
      noiseVariance: m.noiseVariance,
      loss: BarronLoss(
        alpha: m.lossType == RobustLossType.barron ? 1.0 : _lossTypeToAlpha(m.lossType),
        c: m.lossKernel,
      ),
    );

    // Find bracketing knots
    _assignBracketingKnots(meas);
    if (meas.knotIdxI >= 0) {
      _measurements.add(meas);
    }
    return meas.id;
  }

  /// Run the Gauss-Newton optimizer.
  CTFGOResult solve() {
    if (_knots.length < 2) {
      return _emptyResult();
    }

    final sw = Stopwatch()..start();
    final n = _knots.length;
    final stateDim = n * 12; // 12 per knot

    double prevCost = double.infinity;
    int iterations = 0;
    bool converged = false;

    for (int iter = 0; iter < kMaxGNIterations; iter++) {
      iterations = iter + 1;

      // Build the linear system H·δ = -g (normal equations)
      // H is banded, so we store it as dense for simplicity on small windows
      final h = Float64List(stateDim * stateDim);
      final g = Float64List(stateDim);
      double totalCost = 0;

      // 1. GP prior factors between consecutive knots
      for (int k = 0; k < n - 1; k++) {
        totalCost += _addPriorFactor(k, h, g, stateDim);
      }

      // 2. Measurement factors (interpolated)
      int outliers = 0;
      for (final meas in _measurements) {
        if (meas.knotIdxI < 0 || meas.knotIdxJ >= n) continue;
        final measCost = _addMeasurementFactor(meas, h, g, stateDim);
        totalCost += measCost;
        if (meas.isOutlier) outliers++;
      }

      // Check convergence
      if (iter > 0 && (prevCost - totalCost).abs() / (prevCost.abs() + 1e-10) < kConvergenceThreshold) {
        converged = true;
        break;
      }
      prevCost = totalCost;

      // Solve H·δ = -g via Cholesky (dense for now, banded in C++ FFI)
      final delta = _solveCholesky(h, g, stateDim);
      if (delta == null) break; // Singular

      // Apply delta with damping
      const dampingFactor = 0.7;
      for (int k = 0; k < n; k++) {
        final d = Float64List(12);
        for (int i = 0; i < 12; i++) {
          d[i] = delta[k * 12 + i] * dampingFactor;
        }
        _knots[k].applyDelta(d);
      }
    }

    // Adapt Barron α per factor type
    _adaptBarronAlphas();

    sw.stop();
    final outlierIds = _measurements.where((m) => m.isOutlier).map((m) => m.id).toList();
    final avgAlpha = _nisRunningAvg.isEmpty ? 1.0
        : _nisRunningAvg.values.fold<double>(0, (s, v) => s + v) / _nisRunningAvg.length;

    return CTFGOResult(
      converged: converged,
      iterations: iterations,
      finalCost: prevCost,
      outlierCount: outlierIds.length,
      computeTime: sw.elapsed,
      latestKnot: _knots.last.clone(),
      outlierFactorIds: outlierIds,
      avgBarronAlpha: avgAlpha,
      knotCount: n,
    );
  }

  /// Query state at any arbitrary timestamp via GP interpolation.
  KnotState queryStateAt(int timestampMs) {
    if (_knots.isEmpty) return KnotState(timestampMs: timestampMs);
    if (_knots.length == 1) return _knots.first.clone();

    // Before first knot: extrapolate backward
    if (timestampMs <= _knots.first.timestampMs) {
      return _knots.first.clone();
    }
    // After last knot: extrapolate forward
    if (timestampMs >= _knots.last.timestampMs) {
      final last = _knots.last;
      final dt = (timestampMs - last.timestampMs) / 1000.0;
      final result = KnotState(timestampMs: timestampMs, floorLevel: last.floorLevel);
      for (int axis = 0; axis < 4; axis++) {
        result.setAxisState(axis, _gp.predict(last.axisState(axis), dt));
      }
      return result;
    }

    // Find bracketing knots
    int idxI = 0;
    for (int k = 0; k < _knots.length - 1; k++) {
      if (_knots[k + 1].timestampMs >= timestampMs) {
        idxI = k;
        break;
      }
    }
    final knotI = _knots[idxI];
    final knotJ = _knots[idxI + 1];
    final tau1 = (timestampMs - knotI.timestampMs) / 1000.0;
    final tau2 = (knotJ.timestampMs - timestampMs) / 1000.0;

    final result = KnotState(timestampMs: timestampMs, floorLevel: knotI.floorLevel);
    for (int axis = 0; axis < 4; axis++) {
      final interp = _gp.interpolate(knotI.axisState(axis), knotJ.axisState(axis), tau1, tau2);
      result.setAxisState(axis, interp);
    }
    return result;
  }

  /// Reset the solver.
  void reset() {
    _knots.clear();
    _measurements.clear();
    _nisRunningAvg.clear();
    _nextMeasId = 0;
  }

  // ══════════════════════════════════════════
  // INTERNAL: GP Prior Factor
  // ══════════════════════════════════════════

  double _addPriorFactor(int knotIdx, Float64List h, Float64List g, int dim) {
    final si = _knots[knotIdx];
    final sj = _knots[knotIdx + 1];
    final dt = (sj.timestampMs - si.timestampMs) / 1000.0;
    if (dt <= 0) return 0;

    double cost = 0;
    final iOff = knotIdx * 12;
    final jOff = (knotIdx + 1) * 12;

    for (int axis = 0; axis < 4; axis++) {
      final sI = si.axisState(axis);
      final sJ = sj.axisState(axis);
      final phi = _gp.transitionMatrix(dt);
      final qInv = _gp.processNoiseInverse(dt);

      // Residual: e = s_j - Φ · s_i
      final predicted = WnojPrior.mulMv3(phi, sI);
      final residual = Float64List(3);
      for (int r = 0; r < 3; r++) {
        residual[r] = sJ[r] - predicted[r];
      }

      // Cost: eᵀ · Q⁻¹ · e
      final qInvR = WnojPrior.mulMv3(qInv, residual);
      for (int r = 0; r < 3; r++) {
        cost += residual[r] * qInvR[r];
      }

      // Jacobians: ∂e/∂s_i = -Φ, ∂e/∂s_j = I
      // Accumulate into Hessian and gradient
      final axOff = axis * 3;
      for (int r = 0; r < 3; r++) {
        // Gradient contribution
        for (int c = 0; c < 3; c++) {
          // g_i += Φᵀ · Q⁻¹ · e (negative Jacobian)
          g[iOff + axOff + r] += phi[c * 3 + r] * qInvR[c];
          // g_j += -Q⁻¹ · e
          g[jOff + axOff + r] -= qInvR[r];
        }

        // Hessian contribution (simplified: diagonal blocks)
        for (int c = 0; c < 3; c++) {
          // H_ii += Φᵀ · Q⁻¹ · Φ
          double hii = 0;
          for (int k = 0; k < 3; k++) {
            hii += phi[k * 3 + r] * qInv[k * 3 + c]; // Simplified
          }
          h[(iOff + axOff + r) * dim + (iOff + axOff + c)] += hii;

          // H_jj += Q⁻¹
          h[(jOff + axOff + r) * dim + (jOff + axOff + c)] += qInv[r * 3 + c];
        }
      }
    }
    return cost * 0.5;
  }

  // ══════════════════════════════════════════
  // INTERNAL: Measurement Factor (interpolated)
  // ══════════════════════════════════════════

  double _addMeasurementFactor(AsyncMeasurement meas, Float64List h, Float64List g, int dim) {
    final kI = _knots[meas.knotIdxI];
    final kJ = _knots[meas.knotIdxJ];

    // Interpolate state at measurement time
    final interpState = queryStateAt(meas.timestampMs);

    // Compute residual based on measurement type
    final residual = _computeResidual(meas, interpState);
    if (residual == null) return 0;

    // Compute weighted cost with Barron loss
    double cost = 0;
    for (int r = 0; r < residual.length; r++) {
      final sigma2 = r < meas.noiseVariance.length ? meas.noiseVariance[r] : 1.0;
      final normalizedR = residual[r] / math.sqrt(sigma2);
      cost += meas.loss.cost(normalizedR);

      // Check for outlier (NIS test)
      final nis = normalizedR * normalizedR;
      meas.chiSquare = nis;
      meas.isOutlier = nis > 6.635; // χ²(1, 0.99)

      // Track NIS for Barron α adaptation
      _nisRunningAvg[meas.type] = (_nisRunningAvg[meas.type] ?? nis) * 0.9 + nis * 0.1;

      // Accumulate into gradient (simplified: apply to bracketing knots)
      final w = meas.loss.weight(normalizedR);
      final weightedR = w * residual[r] / sigma2;

      // Distribute gradient to bracketing knots using interpolation weights
      final t = meas.tau1 / (meas.tau1 + meas.tau2);
      final iOff = meas.knotIdxI * 12;
      final jOff = meas.knotIdxJ * 12;

      // Position residuals map to position states (simplified Jacobian)
      if (r < 3) {
        final axOff = r * 3; // axis offset: x=0, y=3, z=6
        g[iOff + axOff] -= weightedR * (1.0 - t);
        g[jOff + axOff] -= weightedR * t;

        // Hessian diagonal (approximate)
        final hVal = w / sigma2;
        h[(iOff + axOff) * dim + (iOff + axOff)] += hVal * (1.0 - t) * (1.0 - t);
        h[(jOff + axOff) * dim + (jOff + axOff)] += hVal * t * t;
      }
    }
    return cost;
  }

  Float64List? _computeResidual(AsyncMeasurement meas, KnotState state) {
    switch (meas.type) {
      case FactorType.gnssAbsolute:
        return Float64List.fromList([
          meas.values[0] - state.x,
          meas.values[1] - state.y,
          if (meas.values.length > 2) meas.values[2] - state.z,
        ]);
      case FactorType.pdrOdometry:
        return Float64List.fromList([
          meas.values[0] - state.vx,
          meas.values[1] - state.vy,
          meas.values[2] - state.vz,
        ]);
      case FactorType.bleRssiRange:
      case FactorType.uwbTofRange:
      case FactorType.btChannelSounding:
      case FactorType.wifiRttRange:
      case FactorType.peerRelativeRange:
        final dist = math.sqrt(state.x * state.x + state.y * state.y + state.z * state.z);
        return Float64List.fromList([meas.values[0] - dist]);
      case FactorType.barometerAltitude:
        return Float64List.fromList([meas.values[0] - state.z]);
      case FactorType.magnetometerHeading:
        var r = meas.values[0] - state.heading;
        while (r > math.pi) r -= 2 * math.pi;
        while (r < -math.pi) r += 2 * math.pi;
        return Float64List.fromList([r]);
      case FactorType.zuptVelocity:
        return Float64List.fromList([state.vx, state.vy, state.vz]);
      default:
        return null;
    }
  }

  // ══════════════════════════════════════════
  // INTERNAL: Linear solver (dense Cholesky)
  // ══════════════════════════════════════════

  Float64List? _solveCholesky(Float64List h, Float64List g, int n) {
    // Add Levenberg-Marquardt damping
    for (int i = 0; i < n; i++) {
      h[i * n + i] += 1e-6;
    }

    // Dense Cholesky decomposition (L · Lᵀ = H)
    final l = Float64List(n * n);
    for (int j = 0; j < n; j++) {
      double sum = 0;
      for (int k = 0; k < j; k++) {
        sum += l[j * n + k] * l[j * n + k];
      }
      final diag = h[j * n + j] - sum;
      if (diag <= 0) return null;
      l[j * n + j] = math.sqrt(diag);

      for (int i = j + 1; i < n; i++) {
        double s = 0;
        for (int k = 0; k < j; k++) {
          s += l[i * n + k] * l[j * n + k];
        }
        l[i * n + j] = (h[i * n + j] - s) / l[j * n + j];
      }
    }

    // Forward solve: L · y = g
    final y = Float64List(n);
    for (int i = 0; i < n; i++) {
      double s = 0;
      for (int k = 0; k < i; k++) {
        s += l[i * n + k] * y[k];
      }
      y[i] = (g[i] - s) / l[i * n + i];
    }

    // Back solve: Lᵀ · δ = y
    final delta = Float64List(n);
    for (int i = n - 1; i >= 0; i--) {
      double s = 0;
      for (int k = i + 1; k < n; k++) {
        s += l[k * n + i] * delta[k];
      }
      delta[i] = (y[i] - s) / l[i * n + i];
    }
    return delta;
  }

  // ══════════════════════════════════════════
  // INTERNAL: Utilities
  // ══════════════════════════════════════════

  void _assignBracketingKnots(AsyncMeasurement meas) {
    for (int k = 0; k < _knots.length - 1; k++) {
      if (_knots[k].timestampMs <= meas.timestampMs &&
          _knots[k + 1].timestampMs >= meas.timestampMs) {
        meas.knotIdxI = k;
        meas.knotIdxJ = k + 1;
        meas.tau1 = (meas.timestampMs - _knots[k].timestampMs) / 1000.0;
        meas.tau2 = (_knots[k + 1].timestampMs - meas.timestampMs) / 1000.0;
        return;
      }
    }
  }

  void _pruneWindow() {
    final cutoff = _knots.last.timestampMs - kWindowDurationMs;
    while (_knots.length > 2 && _knots.first.timestampMs < cutoff) {
      _knots.removeAt(0);
      // Re-index measurements
      _measurements.removeWhere((m) => m.knotIdxI < 0);
      for (final m in _measurements) {
        m.knotIdxI--;
        m.knotIdxJ--;
      }
      _measurements.removeWhere((m) => m.knotIdxI < 0);
    }
  }

  void _adaptBarronAlphas() {
    for (final meas in _measurements) {
      final avg = _nisRunningAvg[meas.type] ?? 1.0;
      meas.loss.adaptAlpha(nisRunningAvg: avg);
    }
  }

  double _lossTypeToAlpha(RobustLossType type) {
    switch (type) {
      case RobustLossType.none: return 2.0;
      case RobustLossType.huber: return 1.5;
      case RobustLossType.cauchy: return 0.0;
      case RobustLossType.gemanMcClure: return -2.0;
      case RobustLossType.tukey: return -4.0;
      case RobustLossType.barron: return 1.0;
    }
  }

  CTFGOResult _emptyResult() => CTFGOResult(
    converged: true, iterations: 0, finalCost: 0, outlierCount: 0,
    computeTime: Duration.zero,
    latestKnot: _knots.isNotEmpty ? _knots.last.clone() : KnotState(timestampMs: 0),
    outlierFactorIds: [], avgBarronAlpha: 1.0, knotCount: _knots.length,
  );
}
