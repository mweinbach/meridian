import Foundation

/// What makes a closed surface a solid: the volume it encloses is held, and
/// the whole shape is drawn back toward the rest shape, turned and moved to
/// fit where the particles are now. A surface with only edges would fold
/// flat; with these it squashes, bulges and recovers.
extension DeformableSolver {
    mutating func holdShape(h: Double, steps: Int) {
        holdVolume(h: h)
        matchShape(h: h, steps: steps)
    }

    /// Fraction of a soft body's wobble lost each second, and the shares of
    /// its weight that resist its rolling and its sliding over what it touches.
    static let wobbleLoss = 4.0, rollResistance = 0.05, grip = 0.1

    /// A soft body loses its wobble: what its particles move apart from one
    /// rigid motion fades, so a jelly rings a few times and then stands
    /// still. In the air that motion is the body's own, so falling and
    /// tumbling are untouched. Against a collider it is the motion of the
    /// particles that touch, so the body lands instead of bouncing like a
    /// ball, yet still rolls about what it touches, slowing as a soft thing
    /// does. What it loses against a dynamic body, that body gains. A steady
    /// pull against rolling and sliding then stops the slow creep that a
    /// soft contact solved in steps would otherwise keep up for ever.
    mutating func calmWobble(_ frame: inout DeformableFrame) {
        let n = rig.count
        var center = D3.zero, drift = D3.zero, total = 0.0, mass = 0.0, middle = D3.zero
        var slot = DeformableSolver.untouched
        for i in 0..<n {
            var m = 1 / rig.inverseMass[i]
            mass += m
            middle += x[i] * m
            if touched[i] != DeformableSolver.untouched {
                slot = slot == DeformableSolver.untouched || slot == touched[i] ? touched[i] : DeformableSolver.world
                m *= 1000
            }
            center += x[i] * m
            drift += v[i] * m
            total += m
        }
        center /= total
        drift /= total
        // Angular momentum L and inertia I about the centre; I ω = L.
        var spin = D3.zero, a = D3.zero, b = D3.zero, c = D3.zero
        for i in 0..<n {
            let m = (touched[i] != DeformableSolver.untouched ? 1000 : 1) / rig.inverseMass[i]
            let r = x[i] - center, rr = (r * r).sum()
            spin += r.crossed(with: v[i] - drift) * m
            a += D3(rr - r.x * r.x, -r.x * r.y, -r.x * r.z) * m
            b += D3(-r.y * r.x, rr - r.y * r.y, -r.y * r.z) * m
            c += D3(-r.z * r.x, -r.z * r.y, rr - r.z * r.z) * m
        }
        let bc = b.crossed(with: c), det = (a * bc).sum()
        var turn = D3.zero
        if abs(det) > 1e-18 {
            turn = D3((spin * bc).sum(), (a * spin.crossed(with: c)).sum(), (a * b.crossed(with: spin)).sum()) / det
        }
        var fade = 1 - exp(-(settings.wobbleDamping ?? Self.wobbleLoss) * Game.timeStep)
        // Two masses closing on each other share the loss by their weight.
        let taker = slot >= 0 ? frame.masses[Int(slot)].body : nil
        if let taker { fade *= 1 / (1 + mass * taker.inverseMass) }
        var lost = D3.zero
        for i in 0..<n where weight[i] > 0 {
            let change = (drift + turn.crossed(with: x[i] - center) - v[i]) * fade
            v[i] += change
            lost += change / rig.inverseMass[i]
        }
        if let taker { frame.masses[Int(slot)].kick -= lost * taker.inverseMass }
        guard slot != DeformableSolver.untouched, contacts > 0 else { return }
        let pull = frame.gravity.norm * Game.timeStep
        let slip = drift - under / Double(contacts), speed = slip.norm
        if speed > 0 {
            // An impulse against the slip, shared with a dynamic body under it.
            let grip = settings.slideGrip ?? Self.grip
            let inverse = 1 / mass + (taker?.inverseMass ?? 0)
            let impulse = slip * (min(speed / inverse, grip * pull * mass) / speed)
            for i in 0..<n where weight[i] > 0 { v[i] -= impulse / mass }
            if let taker { frame.masses[Int(slot)].kick += impulse * taker.inverseMass }
        }
        let arm = middle / mass - center, lever = arm.norm, rate = turn.norm
        guard lever > 1e-6, rate > 0 else { return }
        let roll = settings.rollResistance ?? Self.rollResistance
        let stop = turn * (min(rate, roll * pull / lever) / rate)
        for i in 0..<n where weight[i] > 0 { v[i] -= stop.crossed(with: x[i] - center) }
        if let taker { frame.masses[Int(slot)].kick += stop.crossed(with: arm) * (mass * taker.inverseMass) }
    }

    /// One constraint over every triangle: C = V − pressure · V₀. The
    /// gradient at a corner is a sixth of the cross product of the other two.
    private mutating func holdVolume(h: Double) {
        let t = rig.triangles, n = rig.count
        guard let first = t.first else { return }
        if scratch.count == n { for i in 0..<n { scratch[i] = .zero } }
        else { scratch = [D3](repeating: .zero, count: n) }
        // Measured from a corner of the body, so that a body far from the
        // origin keeps its digits.
        let origin = x[Int(first)]
        var sixfold = 0.0
        for k in stride(from: 0, to: t.count, by: 3) {
            let a = Int(t[k]), b = Int(t[k + 1]), c = Int(t[k + 2])
            let pa = x[a] - origin, pb = x[b] - origin, pc = x[c] - origin
            let bc = pb.crossed(with: pc)
            sixfold += (pa * bc).sum()
            scratch[a] += bc
            scratch[b] += pc.crossed(with: pa)
            scratch[c] += pa.crossed(with: pb)
        }
        let baseVolume = plasticRestVolume ?? rig.volume
        let error = sixfold / 6 - baseVolume * (settings.pressure ?? 1)
        var give = (settings.volumeCompliance ?? 0) / (h * h)
        for i in 0..<n where weight[i] > 0 { give += weight[i] * (scratch[i] * scratch[i]).sum() / 36 }
        guard give > 1e-18 else { return }
        let step = -error / (give * 6)
        for i in 0..<n where weight[i] > 0 { x[i] += scratch[i] * (weight[i] * step) }
    }

    /// Fit the rest shape to the particles by the best rotation about their
    /// centre of mass, and move each a fraction of the way to its place in
    /// it. `stiffness` is the fraction closed over a whole tick. When
    /// `shapeCompliance` (m/N) is set, each particle uses an XPBD spring share
    /// weighted by its mass fraction so restoring stiffness `1 / alpha` is
    /// independent of total mass and substep size `h`.
    private mutating func matchShape(h: Double, steps: Int) {
        if settings.shapeCompliance == nil && settings.resolvedStiffness <= 0 { return }
        let n = rig.count
        var center = D3.zero, total = 0.0
        for i in 0..<n {
            let mass = 1 / rig.inverseMass[i]
            center += x[i] * mass
            total += mass
        }
        center /= total
        let fraction: Double
        if let alpha = settings.shapeCompliance {
            let h2 = h * h
            fraction = alpha <= 0 ? 1 : h2 / (h2 + alpha * total)
        } else {
            let stiffness = settings.resolvedStiffness
            fraction = stiffness >= 1 ? 1 : 1 - pow(1 - stiffness, 1 / Double(steps))
        }
        // A = Σ m (x − c) qᵀ, kept as its three columns.
        let rest = plasticRest ?? rig.rest, restCenter = plasticRestCenter ?? rig.center
        var cx = D3.zero, cy = D3.zero, cz = D3.zero
        for i in 0..<n {
            let q = rest[i] - restCenter, p = (x[i] - center) / rig.inverseMass[i]
            cx += p * q.x
            cy += p * q.y
            cz += p * q.z
        }
        let turn = Self.rotation(cx, cy, cz)
        for i in 0..<n where weight[i] > 0 {
            let q = rest[i] - restCenter
            let goal = center + turn.0 * q.x + turn.1 * q.y + turn.2 * q.z
            x[i] += (goal - x[i]) * fraction
        }
    }

    /// The rotation nearest a 3×3 matrix given by columns, as columns. From
    /// the eigenvectors of AᵀA, so a body squashed flat or turned inside out
    /// still gets a proper rotation and not a mirror.
    static func rotation(_ cx: D3, _ cy: D3, _ cz: D3) -> (D3, D3, D3) {
        let columns = [cx, cy, cz]
        var s = [Double](repeating: 0, count: 9), v: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        for i in 0..<3 { for j in 0..<3 { s[i * 3 + j] = (columns[i] * columns[j]).sum() } }
        // Cyclic Jacobi: a fixed number of sweeps, so the same bits each time.
        for _ in 0..<8 {
            for (p, q) in [(0, 1), (0, 2), (1, 2)] {
                let off = s[p * 3 + q]
                guard abs(off) > 1e-300 else { continue }
                let theta = (s[q * 3 + q] - s[p * 3 + p]) / (2 * off)
                let t = (theta >= 0 ? 1.0 : -1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
                let c = 1 / (t * t + 1).squareRoot(), sine = t * c
                for k in 0..<3 {
                    let a = s[k * 3 + p], b = s[k * 3 + q]
                    s[k * 3 + p] = c * a - sine * b
                    s[k * 3 + q] = sine * a + c * b
                }
                for k in 0..<3 {
                    let a = s[p * 3 + k], b = s[q * 3 + k]
                    s[p * 3 + k] = c * a - sine * b
                    s[q * 3 + k] = sine * a + c * b
                }
                for k in 0..<3 {
                    let a = v[k * 3 + p], b = v[k * 3 + q]
                    v[k * 3 + p] = c * a - sine * b
                    v[k * 3 + q] = sine * a + c * b
                }
            }
        }
        // The two widest directions fix the rotation; the third follows.
        var order = [0, 1, 2]
        order.sort { s[$0 * 4] > s[$1 * 4] || (s[$0 * 4] == s[$1 * 4] && $0 < $1) }
        func axis(_ k: Int) -> D3 { D3(v[k], v[3 + k], v[6 + k]) }
        func image(_ a: D3) -> D3 { cx * a.x + cy * a.y + cz * a.z }
        let v1 = axis(order[0]), v2 = axis(order[1]), v3 = v1.crossed(with: v2)
        var u1 = image(v1)
        let wide = u1.norm
        guard wide > 1e-12 else { return (D3(1, 0, 0), D3(0, 1, 0), D3(0, 0, 1)) }
        u1 /= wide
        var u2 = image(v2)
        u2 -= u1 * (u1 * u2).sum()
        if u2.norm < wide * 1e-9 {
            // Collapsed to a line: any direction across it will do.
            u2 = u1.crossed(with: abs(u1.x) < 0.9 ? D3(1, 0, 0) : D3(0, 1, 0))
        }
        u2 /= u2.norm
        let u3 = u1.crossed(with: u2)
        // R = U Vᵀ, column by column.
        func column(_ k: Int) -> D3 { u1 * v1[k] + u2 * v2[k] + u3 * v3[k] }
        return (column(0), column(1), column(2))
    }
}
