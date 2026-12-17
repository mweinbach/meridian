import Foundation

/// The substep a slice is part of and how long the slice itself lasts, in seconds.
struct SliceSpan {
    let substep, elapsed: Double
}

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

    /// The same step over a part of a substep: the oscillator the whole
    /// substep resolves, taken `fraction` of the way. A slice that is cut
    /// short because something is about to be struck then gets the share
    /// of the spring's push that belongs to the time it lasts, and a slice
    /// of no length gets none. Taking the slice for the step instead made a
    /// spring past what a substep resolves stiffer the shorter the slice
    /// was, which is to say at the moment its body met something: it turns
    /// four tenths of its error into speed however short the step, so
    /// sixteen slices of a hundredth of a substep each pushed sixteen times.
    static func oscillator(stride: Double, damping: Double, fraction: Double) -> (keep: Double, kick: Double) {
        guard fraction < 1 else { return oscillator(stride: stride, damping: damping) }
        let half = 0.5 * damping, most = 0.5
        var stride = stride
        if stride > half * half {
            let critical = decay(half), bound = 1 - decay(most)
            if (1 - critical) * (1 - critical) < bound {
                let keep = critical * critical
                let turn = max(cos(min((stride - half * half).squareRoot(), Double.pi)), (1 + keep - bound) / (2 * critical))
                let part = decay(half * fraction), sine = sin(0.5 * fraction * acos(min(1, max(-1, turn))))
                // 1 + keep − 2·decay·cos, written so that a short slice does not cancel.
                return (part * part, (1 - part) * (1 - part) + 4 * part * sine * sine)
            }
            stride = half * half
        }
        if half > most { stride = min(stride, most * (damping - most)) }
        let spread = (half * half - stride).squareRoot()
        let slow = decay((half - spread) * fraction), fast = decay((half + spread) * fraction)
        return (slow * fast, (1 - slow) * (1 - fast))
    }

    /// exp(−s) for s ≥ 0 as a fourth-order rational: positive, falling, and
    /// the same arithmetic on every platform.
    private static func decay(_ s: Double) -> Double {
        1 / (1 + s * (1 + s * (0.5 + s * (1.0 / 6 + s / 24))))
    }

    /// Make this row a spring and damper acting on `error`. `span` is the
    /// substep and how much of it this slice lasts, which must be more than
    /// nothing; without it the row's step is taken for both.
    /// How many times the impulse that would bring a spring's own two
    /// bodies to the speed it asks for the row may build up to in a slice.
    static let patience = 8.0
    mutating func soften(stiffness: Double, damping: Double, error: Double, dt: Double, span: SliceSpan? = nil,
                         closing: Double = 0) {
        var step = dt
        let keep, kick: Double
        if let span {
            step = span.elapsed
            (keep, kick) = JointRow.oscillator(stride: span.substep * span.substep * stiffness * reduced,
                                               damping: span.substep * damping * reduced, fraction: span.elapsed / span.substep)
        } else {
            (keep, kick) = JointRow.oscillator(stride: dt * dt * stiffness * reduced, damping: dt * damping * reduced)
        }
        let lost = max(1 - keep, 1e-12)
        softness = reduced * keep / lost
        bias = kick * error / (step * lost)
        leads = false
        sprung = true
        if span != nil {
            bound(JointRow.patience * (kick * abs(error) / step + lost * abs(closing)) / reduced)
        }
    }

    mutating func spring(_ spring: Joint.Spring, error: Double, dt: Double, span: SliceSpan? = nil,
                         closing: Double = 0) -> Bool {
        let (stiffness, damping) = spring.coefficients(response: reduced)
        guard stiffness > 0 || damping > 0, span?.elapsed != 0 else { return false }
        soften(stiffness: stiffness, damping: damping, error: error, dt: dt, span: span, closing: closing)
        if let most = spring.maxForce { bound(min(upper, most * dt)) }
        // A spring that may exert nothing pushes nothing: the slack drive of a limp limb.
        if upper <= 0 { sprung = false }
        if !spring.active { slack = true }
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
