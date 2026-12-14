import Foundation

/// Turns dense samples into the fewest keys that stay within a tolerance at
/// every sample. Bézier keys take their handles from the sampled slope, with
/// broken tangents where the slope jumps (an impact, a square wave's edge).
enum KeyFitting {
    /// Fit every channel of a property. Rotation is reduced on the sphere
    /// with linear keys at shared ticks; toggles become constant keys.
    static func fit(_ rows: [[Double]], ticks: [Double], kind: PropertyKind, _ fit: KeyFit) throws -> (curves: [Curve], error: [Double]) {
        let channels = rows.first?.count ?? 0
        let columns = (0..<channels).map { c in rows.map { $0[c] } }
        let tolerance = max(0, fit.resolvedTolerance)
        switch kind {
        case .rotation:
            let q = KeyReduction.walked(rows.map { TrackRotation(yaw: $0[0], pitch: $0[1], roll: $0[2]) })
            let keep = fit.resolvedMode == .tick ? Array(rows.indices) : KeyReduction.rotations(q, tolerance: tolerance)
            guard keep.count <= Curve.maximumKeys else { throw tooMany(keep.count) }
            let curves = (0..<3).map { c in
                Curve(keys: keep.map { CurveKey(tick: ticks[$0], value: rows[$0][c], interpolation: .linear) })
            }
            let error = rows.indices.map { TrackRotation.sample(curves, at: ticks[$0]).angle(to: q[$0]) }.max() ?? 0
            return (curves, [error, error, error])
        case .toggle:
            var keys: [CurveKey] = []
            for (i, v) in columns[0].enumerated() {
                let bit: Double = v >= 0.5 ? 1 : 0
                if keys.last?.value != bit { keys.append(CurveKey(tick: ticks[i], value: bit, interpolation: .constant)) }
            }
            return ([Curve(keys: keys)], [0])
        default:
            var curves: [Curve] = [], errors: [Double] = []
            for values in columns {
                let curve = try scalar(values, ticks: ticks, mode: fit.resolvedMode, tolerance: tolerance)
                curves.append(curve)
                errors.append(values.indices.map { abs(curve.value(at: ticks[$0]) - values[$0]) }.max() ?? 0)
            }
            return (curves, errors)
        }
    }

    static func tooMany(_ count: Int) -> TrackError {
        TrackError("Fitting needs \(count) keys, over \(Curve.maximumKeys); raise the tolerance or the step")
    }

    static func scalar(_ v: [Double], ticks: [Double], mode: KeyFit.Mode, tolerance: Double) throws -> Curve {
        guard v.count > 1 else { return Curve(keys: v.indices.map { CurveKey(tick: ticks[$0], value: v[$0]) }) }
        switch mode {
        case .tick:
            guard v.count <= Curve.maximumKeys else { throw tooMany(v.count) }
            return Curve(keys: v.indices.map { CurveKey(tick: ticks[$0], value: v[$0], interpolation: .linear) })
        case .linear:
            let keep = KeyReduction.indices(count: v.count, tolerance: tolerance) { a, b, i in
                let u = (ticks[i] - ticks[a]) / (ticks[b] - ticks[a])
                return abs(v[a] + (v[b] - v[a]) * u - v[i])
            }
            guard keep.count <= Curve.maximumKeys else { throw tooMany(keep.count) }
            return Curve(keys: keep.map { CurveKey(tick: ticks[$0], value: v[$0], interpolation: .linear) })
        case .bezier:
            let slopes = v.indices.map { tangents(v, ticks, $0, tolerance: tolerance) }
            func key(_ i: Int, previous: Int?, next: Int?) -> CurveKey {
                var k = CurveKey(tick: ticks[i], value: v[i], interpolation: .bezier, handleMode: .free)
                if let p = previous {
                    let len = (ticks[i] - ticks[p]) / 3
                    k.inHandle = CurveHandle(ticks: -len, value: -slopes[i].in * len)
                }
                if let n = next {
                    let len = (ticks[n] - ticks[i]) / 3
                    k.outHandle = CurveHandle(ticks: len, value: slopes[i].out * len)
                }
                return k
            }
            let keep = KeyReduction.indices(count: v.count, tolerance: tolerance) { a, b, i in
                let segment = Curve(keys: [key(a, previous: nil, next: b), key(b, previous: a, next: nil)])
                return abs(segment.value(at: ticks[i]) - v[i])
            }
            guard keep.count <= Curve.maximumKeys else { throw tooMany(keep.count) }
            return Curve(keys: keep.indices.map { n in
                key(keep[n], previous: n > 0 ? keep[n - 1] : nil, next: n + 1 < keep.count ? keep[n + 1] : nil)
            })
        }
    }

    /// In and out slopes per tick at a sample. Where the one-sided slopes
    /// disagree by more than the tolerance allows, the tangent breaks.
    static func tangents(_ v: [Double], _ t: [Double], _ i: Int, tolerance: Double) -> (in: Double, out: Double) {
        let n = v.count
        let back = i > 0 ? (v[i] - v[i - 1]) / (t[i] - t[i - 1]) : nil
        let fore = i + 1 < n ? (v[i + 1] - v[i]) / (t[i + 1] - t[i]) : nil
        switch (back, fore) {
        case let (b?, f?):
            let h = min(t[i] - t[i - 1], t[i + 1] - t[i])
            if abs(f - b) * h > 4 * max(tolerance, 1e-12) && i > 1 && i + 2 < n {
                // A corner: keep each side's own slope, from two samples on that side.
                let b2 = (3 * v[i] - 4 * v[i - 1] + v[i - 2]) / (t[i] - t[i - 2])
                let f2 = (-3 * v[i] + 4 * v[i + 1] - v[i + 2]) / (t[i + 2] - t[i])
                if abs(f2 - b2) * h > 4 * max(tolerance, 1e-12) { return (b, f) }
            }
            let c = (v[i + 1] - v[i - 1]) / (t[i + 1] - t[i - 1])
            return (c, c)
        case let (b?, nil): return (b, b)
        case let (nil, f?): return (f, f)
        default: return (0, 0)
        }
    }
}
