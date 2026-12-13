import Foundation

extension JointRow {
    /// What a spring and damper do to one coordinate over a step, as the
    /// share of its speed that is kept and the share of its error that is
    /// turned into speed. The engine moves a body and then solves, so the
    /// step is x += h·v, v = keep·v − kick·x / h. Those two numbers are
    /// chosen so that the step has the eigenvalues of the true oscillator:
    /// its frequency and its decay are then exact at any step, where a
    /// backward-Euler spring loses energy and an explicit one gains it.
    ///
    /// Any stiffness is stable. Past what the step resolves, the spring is
    /// the stiffest one it can resolve: no row turns more than about four
    /// tenths of its error into speed, so several rows on one body, which
    /// add, stay short of the overshoot at which they would ring.
    static func oscillator(stride: Double, damping: Double) -> (keep: Double, kick: Double) {
        let half = 0.5 * damping, most = 0.5
        var stride = stride
        if stride > half * half {
            let critical = decay(half), bound = 1 - decay(most)
            if (1 - critical) * (1 - critical) < bound {
                let keep = critical * critical
                let turn = max(cos(min((stride - half * half).squareRoot(), Double.pi)), (1 + keep - bound) / (2 * critical))
                return (keep, 1 + keep - 2 * critical * turn)
            }
            stride = half * half
        }
        if half > most { stride = min(stride, most * (damping - most)) }
        let spread = (half * half - stride).squareRoot()
        let slow = decay(half - spread), fast = decay(half + spread)
        return (slow * fast, (1 - slow) * (1 - fast))
    }

    /// exp(−s) for s ≥ 0 as a fourth-order rational: positive, falling, and
    /// the same arithmetic on every platform.
    private static func decay(_ s: Double) -> Double {
        1 / (1 + s * (1 + s * (0.5 + s * (1.0 / 6 + s / 24))))
    }

    /// Make this row a spring and damper acting on `error`.
    mutating func soften(stiffness: Double, damping: Double, error: Double, dt: Double) {
        let (keep, kick) = JointRow.oscillator(stride: dt * dt * stiffness * reduced, damping: dt * damping * reduced)
        let lost = max(1 - keep, 1e-12)
        softness = reduced * keep / lost
        bias = kick * error / (dt * lost)
        leads = false
    }

    mutating func spring(_ spring: Joint.Spring, error: Double, dt: Double) -> Bool {
        let (stiffness, damping) = spring.coefficients(response: reduced)
        guard stiffness > 0 || damping > 0 else { return false }
        soften(stiffness: stiffness, damping: damping, error: error, dt: dt)
        if let most = spring.maxForce { bound(most * dt) }
        return true
    }
}

/// Eigenvalues and unit eigenvectors of a symmetric 3×3 matrix by cyclic
/// Jacobi rotations: additions, products and square roots only, so the
/// result is the same on every platform.
func principalAxes(_ m: (D3, D3, D3)) -> (values: D3, axes: (D3, D3, D3)) {
    var a = [m.0, m.1, m.2], v = [D3(1, 0, 0), D3(0, 1, 0), D3(0, 0, 1)]
    let scale = max(abs(a[0][0]), abs(a[1][1]), abs(a[2][2]), 1e-300)
    for _ in 0..<8 {
        var changed = false
        for (p, q) in [(0, 1), (0, 2), (1, 2)] where abs(a[p][q]) > 1e-15 * scale {
            let theta = (a[q][q] - a[p][p]) / (2 * a[p][q])
            let t = (theta < 0 ? -1 : 1) / (abs(theta) + (theta * theta + 1).squareRoot())
            let c = 1 / (t * t + 1).squareRoot(), s = t * c
            for k in 0..<3 {
                let x = a[k][p], y = a[k][q]
                a[k][p] = c * x - s * y
                a[k][q] = s * x + c * y
            }
            for k in 0..<3 {
                let x = a[p][k], y = a[q][k]
                a[p][k] = c * x - s * y
                a[q][k] = s * x + c * y
            }
            for k in 0..<3 {
                let x = v[k][p], y = v[k][q]
                v[k][p] = c * x - s * y
                v[k][q] = s * x + c * y
            }
            changed = true
        }
        if !changed { break }
    }
    return (D3(a[0][0], a[1][1], a[2][2]),
            (D3(v[0][0], v[1][0], v[2][0]), D3(v[0][1], v[1][1], v[2][1]), D3(v[0][2], v[1][2], v[2][2])))
}
