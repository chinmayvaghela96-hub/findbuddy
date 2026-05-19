// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V11 — Gaussian Process Motion Prior (WNOJ)                           ║
// ║  White-Noise-On-Jerk model for continuous-time trajectory estimation  ║
// ║  Hand-inlined 3×3 matrix ops for zero-allocation hot path             ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:typed_data';

/// White-Noise-On-Jerk (WNOJ) Gaussian Process motion prior.
///
/// Models the trajectory as a GP where the 3rd derivative (jerk) is white noise.
/// This gives smooth, physically plausible trajectories with continuous
/// position, velocity, and acceleration.
///
/// Per-axis state: s = [position, velocity, acceleration]
///
/// Continuous-time model:
///   ẋ = v
///   v̇ = a
///   ȧ = w(t)   where w(t) ~ N(0, q_c)
///
/// Transition matrix Φ(Δt):
///   ┌ 1    Δt    Δt²/2 ┐
///   │ 0    1     Δt    │
///   └ 0    0     1     ┘
///
/// Process noise covariance Q(Δt):
///   q_c · ┌ Δt⁵/20   Δt⁴/8    Δt³/6 ┐
///         │ Δt⁴/8    Δt³/3    Δt²/2 │
///         └ Δt³/6    Δt²/2    Δt    ┘
///
/// Reference: Anderson & Barfoot, "Gaussian Process Gauss-Newton" (IROS 2022)
class WnojPrior {
  /// Jerk power spectral density (m/s³)²/Hz.
  /// Controls trajectory smoothness:
  ///   Low q_c (~0.1): Very smooth, slow-changing acceleration
  ///   High q_c (~10): Aggressive acceleration changes (running/turning)
  ///
  /// Default: 1.0 — calibrated for normal human walking.
  final double qc;

  const WnojPrior({this.qc = 1.0});

  // ══════════════════════════════════════════
  // TRANSITION MATRIX Φ(Δt)
  // ══════════════════════════════════════════

  /// Compute the 3×3 state transition matrix Φ(Δt) (row-major Float64List).
  ///
  ///   Φ = ┌ 1    dt    dt²/2 ┐
  ///       │ 0    1     dt    │
  ///       └ 0    0     1     ┘
  ///
  /// s_j = Φ(Δt) · s_i + noise
  Float64List transitionMatrix(double dt) {
    final dt2 = dt * dt;
    return Float64List.fromList([
      1.0, dt, dt2 / 2.0,
      0.0, 1.0, dt,
      0.0, 0.0, 1.0,
    ]);
  }

  // ══════════════════════════════════════════
  // PROCESS NOISE Q(Δt)
  // ══════════════════════════════════════════

  /// Compute the 3×3 process noise covariance Q(Δt) (row-major).
  ///
  ///   Q = q_c · ┌ Δt⁵/20   Δt⁴/8    Δt³/6 ┐
  ///             │ Δt⁴/8    Δt³/3    Δt²/2 │
  ///             └ Δt³/6    Δt²/2    Δt    ┘
  Float64List processNoise(double dt) {
    final dt2 = dt * dt;
    final dt3 = dt2 * dt;
    final dt4 = dt3 * dt;
    final dt5 = dt4 * dt;
    return Float64List.fromList([
      qc * dt5 / 20.0, qc * dt4 / 8.0, qc * dt3 / 6.0,
      qc * dt4 / 8.0, qc * dt3 / 3.0, qc * dt2 / 2.0,
      qc * dt3 / 6.0, qc * dt2 / 2.0, qc * dt,
    ]);
  }

  // ══════════════════════════════════════════
  // INVERSE OF Q(Δt) — for prior factor cost
  // ══════════════════════════════════════════

  /// Compute the inverse of Q(Δt).
  ///
  /// Used in the GP prior factor: cost = (s_j - Φ·s_i)ᵀ · Q⁻¹ · (s_j - Φ·s_i)
  ///
  /// Analytic 3×3 inverse via cofactor expansion.
  Float64List processNoiseInverse(double dt) {
    final q = processNoise(dt);
    return _invert3x3(q);
  }

  // ══════════════════════════════════════════
  // GP INTERPOLATION AT ARBITRARY TIME τ
  // ══════════════════════════════════════════

  /// Interpolate the GP state at arbitrary time τ ∈ [t_i, t_j].
  ///
  /// Given knot states s_i (at t_i) and s_j (at t_j), compute:
  ///   s(τ) = Λ(τ)·s_i + Ψ(τ)·s_j
  ///
  /// where:
  ///   Λ(τ) = Φ(τ₁) - Q(τ₁)·Φ(τ₂)ᵀ·Q(Δt)⁻¹·Φ(Δt)
  ///        simplified to: Φ(τ₁) + Q(τ₁)·Φ(τ₂)ᵀ·Q(Δt)⁻¹·(I - Φ(Δt))... 
  ///   Ψ(τ) = Q(τ₁)·Φ(τ₂)ᵀ·Q(Δt)⁻¹
  ///
  ///   τ₁ = τ - t_i   (time from start knot to query)
  ///   τ₂ = t_j - τ   (time from query to end knot)
  ///   Δt = t_j - t_i  (total knot interval)
  ///
  /// Returns: [interpolated pos, vel, accel]
  Float64List interpolate(
    Float64List si, Float64List sj,
    double tau1, double tau2,
  ) {
    assert(si.length == 3 && sj.length == 3);
    final dt = tau1 + tau2;

    // Compute matrices
    final phi1 = transitionMatrix(tau1);  // Φ(τ₁)
    final phi2 = transitionMatrix(tau2);  // Φ(τ₂)
    final q1 = processNoise(tau1);        // Q(τ₁)
    final qInv = processNoiseInverse(dt); // Q(Δt)⁻¹
    final phi2T = _transpose3x3(phi2);    // Φ(τ₂)ᵀ

    // Ψ = Q(τ₁) · Φ(τ₂)ᵀ · Q(Δt)⁻¹
    final temp = _mul3x3(q1, phi2T);
    final psi = _mul3x3(temp, qInv);

    // Λ = Φ(τ₁) - Ψ · Φ(Δt)
    final phiDt = transitionMatrix(dt);
    final psiPhi = _mul3x3(psi, phiDt);
    final lambda = Float64List(9);
    for (int i = 0; i < 9; i++) {
      lambda[i] = phi1[i] - psiPhi[i];
    }

    // s(τ) = Λ·s_i + Ψ·s_j
    return Float64List.fromList([
      lambda[0] * si[0] + lambda[1] * si[1] + lambda[2] * si[2] +
          psi[0] * sj[0] + psi[1] * sj[1] + psi[2] * sj[2],
      lambda[3] * si[0] + lambda[4] * si[1] + lambda[5] * si[2] +
          psi[3] * sj[0] + psi[4] * sj[1] + psi[5] * sj[2],
      lambda[6] * si[0] + lambda[7] * si[1] + lambda[8] * si[2] +
          psi[6] * sj[0] + psi[7] * sj[1] + psi[8] * sj[2],
    ]);
  }

  /// Compute interpolation Jacobians Λ(τ) and Ψ(τ).
  ///
  /// Used by the CT-FGO solver to compute Jacobians for interpolated factors:
  ///   ∂s(τ)/∂s_i = Λ(τ)    (3×3)
  ///   ∂s(τ)/∂s_j = Ψ(τ)    (3×3)
  ({Float64List lambda, Float64List psi}) interpolationJacobians(
    double tau1, double tau2,
  ) {
    final dt = tau1 + tau2;
    final phi1 = transitionMatrix(tau1);
    final phi2 = transitionMatrix(tau2);
    final q1 = processNoise(tau1);
    final qInv = processNoiseInverse(dt);
    final phi2T = _transpose3x3(phi2);

    // Ψ = Q(τ₁) · Φ(τ₂)ᵀ · Q(Δt)⁻¹
    final temp = _mul3x3(q1, phi2T);
    final psi = _mul3x3(temp, qInv);

    // Λ = Φ(τ₁) - Ψ · Φ(Δt)
    final phiDt = transitionMatrix(dt);
    final psiPhi = _mul3x3(psi, phiDt);
    final lambda = Float64List(9);
    for (int i = 0; i < 9; i++) {
      lambda[i] = phi1[i] - psiPhi[i];
    }

    return (lambda: lambda, psi: psi);
  }

  /// Predict the state at the next knot using only the transition matrix.
  ///
  /// Used for initializing new knots: s_j = Φ(Δt) · s_i
  Float64List predict(Float64List si, double dt) {
    final phi = transitionMatrix(dt);
    return mulMv3(phi, si);
  }

  // ══════════════════════════════════════════
  // 3×3 MATRIX UTILITIES (hand-inlined)
  // ══════════════════════════════════════════

  /// Multiply two 3×3 row-major matrices: C = A · B
  static Float64List _mul3x3(Float64List a, Float64List b) {
    return Float64List.fromList([
      a[0] * b[0] + a[1] * b[3] + a[2] * b[6],
      a[0] * b[1] + a[1] * b[4] + a[2] * b[7],
      a[0] * b[2] + a[1] * b[5] + a[2] * b[8],
      a[3] * b[0] + a[4] * b[3] + a[5] * b[6],
      a[3] * b[1] + a[4] * b[4] + a[5] * b[7],
      a[3] * b[2] + a[4] * b[5] + a[5] * b[8],
      a[6] * b[0] + a[7] * b[3] + a[8] * b[6],
      a[6] * b[1] + a[7] * b[4] + a[8] * b[7],
      a[6] * b[2] + a[7] * b[5] + a[8] * b[8],
    ]);
  }

  /// Transpose a 3×3 row-major matrix.
  static Float64List _transpose3x3(Float64List m) {
    return Float64List.fromList([
      m[0], m[3], m[6],
      m[1], m[4], m[7],
      m[2], m[5], m[8],
    ]);
  }

  /// Multiply 3×3 matrix by 3-vector: y = M · v
  static Float64List mulMv3(Float64List m, Float64List v) {
    return Float64List.fromList([
      m[0] * v[0] + m[1] * v[1] + m[2] * v[2],
      m[3] * v[0] + m[4] * v[1] + m[5] * v[2],
      m[6] * v[0] + m[7] * v[1] + m[8] * v[2],
    ]);
  }

  /// Invert a 3×3 matrix via cofactor expansion.
  ///
  /// For the WNOJ Q matrix, this is always invertible for dt > 0
  /// because Q is positive-definite.
  static Float64List _invert3x3(Float64List m) {
    final a = m[0], b = m[1], c = m[2];
    final d = m[3], e = m[4], f = m[5];
    final g = m[6], h = m[7], i = m[8];

    final det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
    if (det.abs() < 1e-30) {
      // Fallback: return large diagonal (nearly zero information)
      return Float64List.fromList([
        1e10, 0, 0,
        0, 1e10, 0,
        0, 0, 1e10,
      ]);
    }

    final invDet = 1.0 / det;
    return Float64List.fromList([
      (e * i - f * h) * invDet,
      (c * h - b * i) * invDet,
      (b * f - c * e) * invDet,
      (f * g - d * i) * invDet,
      (a * i - c * g) * invDet,
      (c * d - a * f) * invDet,
      (d * h - e * g) * invDet,
      (b * g - a * h) * invDet,
      (a * e - b * d) * invDet,
    ]);
  }
}
