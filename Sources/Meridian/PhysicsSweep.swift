import Foundation

/// Time of impact for every shape but boxes and spheres, by conservative
/// advancement: step forward by the gap over the closing speed along the
/// line of closest approach, which can never overshoot a convex shape in
/// translation. Turning is bounded separately, by the length of the slice.
struct ShapeSweep {
    private var solver = ConvexSolver()
    private let scale: PairScale
    /// A moves this far relative to B over the slice.
    private let travel: D3
    /// How far each turns over the slice, as a rotation vector.
    private let turnA, turnB: D3
    /// With `claimed`: a ridge or a peak no triangle claims stops the sweep.
    private let claims: Bool

    /// A pair that already touches is the solver's, unless the touching
    /// points themselves are closing. The centres alone mislead: a spinning
    /// body's centre may approach while the point in contact swings away,
    /// and a sweep that stopped for it would stop the whole world with it.
    private struct Touch {
        /// Turning of the body at the origin and of the other, whose centre is at `center`.
        let first, second, center: D3
        let slack: Double

        func closes(_ travel: D3, along normal: D3, at p: D3, _ q: D3) -> Bool {
            let moved = travel + first.crossed(with: p) - second.crossed(with: q - center)
            return -(moved * normal).sum() >= slack
        }
    }

    init(_ a: RigidBody, _ b: RigidBody, duration: Double, claims: Bool = true) {
        self.claims = claims
        scale = PairScale(a, b)
        travel = (a.motion.linear - b.motion.linear) * duration
        turnA = a.motion.angular * duration
        turnB = b.motion.angular * duration
    }

    /// Fraction of the slice that passes before A and B touch, or 1.
    mutating func fraction(_ a: RigidBody, _ b: RigidBody) -> Double {
        let length = (travel * travel).sum()
        // Too slow to pass through anything: the next solve sees the overlap.
        if length < scale.feature * scale.feature * 0.25 { return 1 }
        let delta = a.position - b.position
        var t = 1.0
        if let surface = b.mesh {
            guard a.mesh == nil else { return 1 }
            t = mesh(surface, of: b, at: -delta, against: a, travel,
                     Touch(first: turnA, second: turnB, center: -delta, slack: scale.feature * 1e-4))
        } else if let surface = a.mesh {
            t = mesh(surface, of: a, at: delta, against: b, -travel,
                     Touch(first: turnB, second: turnA, center: delta, slack: scale.feature * 1e-4))
        } else {
            let touch = Touch(first: turnA, second: turnB, center: -delta, slack: scale.feature * 1e-4)
            for i in 0..<a.partCount {
                for j in 0..<b.partCount {
                    guard let x = ConvexProxy(a, at: .zero, part: i), let y = ConvexProxy(b, at: -delta, part: j) else { continue }
                    t = min(t, advance(x, y, travel, touch, limit: t))
                }
            }
        }
        // Land a hair inside the surface, so that rounding cannot leave the
        // pair on either side of touching from one solve to the next.
        return t >= 1 ? 1 : min(1, t + min(1e-5, scale.feature * 1e-4 / length.squareRoot()))
    }

    private mutating func advance(_ a: ConvexProxy, _ b: ConvexProxy, _ travel: D3, _ touch: Touch, limit: Double) -> Double {
        var x = a, t = 0.0
        let radius = a.radius + b.radius
        for _ in 0..<32 {
            x.origin = a.origin + travel * t
            switch solver.separation(x, b, scale: scale.size) {
            case .overlapping(let simplex):
                guard t == 0 else { return t }
                // Already through one another. Only an approach is solved at once.
                guard let p = solver.penetration(x, b, from: simplex, scale: scale.size) else { return 1 }
                return touch.closes(travel, along: p.normal, at: p.onA - p.normal * a.radius, p.onB + p.normal * b.radius) ? 0 : 1
            case .apart(let distance, let normal, let onA, let onB):
                let gap = distance - radius, closing = -(travel * normal).sum()
                if closing <= 0 { return 1 }
                if gap <= scale.skin * 0.5 {
                    guard t == 0 else { return t }
                    return touch.closes(travel, along: normal, at: onA - normal * a.radius, onB + normal * b.radius) ? 0 : 1
                }
                t += gap / closing
                if t >= limit { return 1 }
            }
        }
        return t
    }

    /// `travel` is the body's motion relative to the mesh.
    private mutating func mesh(_ surface: TriangleMesh, of m: RigidBody, at offset: D3, against c: RigidBody, _ travel: D3,
                               _ touch: Touch) -> Double {
        var t = 1.0
        var candidates = [Int32]()
        let path = m.basis.inverse(travel)
        for part in 0..<c.partCount {
            guard let proxy = ConvexProxy(c, at: .zero, part: part) else { continue }
            let bounds = c.partBounds(part)
            let center = m.basis.inverse(c.basis.rotate(bounds.center) - offset)
            var reach = D3(repeating: scale.skin)
            for i in 0..<3 {
                for j in 0..<3 { reach[i] += abs((m.basis[i] * c.basis[j]).sum()) * bounds.half[j] }
            }
            candidates.removeAll(keepingCapacity: true)
            surface.tree.overlapping(pointwiseMin(center, center + path) - reach, pointwiseMax(center, center + path) + reach) {
                candidates.append(Int32($0))
            }
            for index in candidates {
                guard let face = MeshFace(Int(index), of: surface, basis: m.basis, offset: offset) else { continue }
                t = min(t, advance(proxy, face, index: Int(index), travel, touch, limit: t,
                                   claiming: claims ? surface : nil, basis: m.basis))
            }
        }
        return t
    }

    private mutating func advance(_ a: ConvexProxy, _ face: MeshFace, index: Int, _ travel: D3, _ touch: Touch,
                                  limit: Double, claiming surface: TriangleMesh?, basis: Basis) -> Double {
        // A face is met from its own side, moving against its normal.
        let descent = -(travel * face.normal).sum()
        guard descent > 0 else { return 1 }
        let b = ConvexProxy(triangle: face.v.0, face.v.1, face.v.2, index: index)
        var x = a, t = 0.0
        for _ in 0..<32 {
            x.origin = a.origin + travel * t
            switch solver.separation(x, b, scale: scale.size) {
            case .overlapping:
                guard t == 0 else { return t }
                let deepest = x.support(-face.normal) - face.normal * a.radius
                return touch.closes(travel, along: face.normal, at: deepest, deepest) ? 0 : 1
            case .apart(let distance, let axis, let onA, let onB):
                if face.strikes(onB, along: axis, claiming: surface, basis: basis) {
                    let gap = distance - a.radius, closing = -(travel * axis).sum()
                    if closing <= 0 { return 1 }
                    if gap <= scale.skin * 0.5 {
                        guard t == 0 else { return t }
                        return touch.closes(travel, along: axis, at: onA - axis * a.radius, onB) ? 0 : 1
                    }
                    t += gap / closing
                } else {
                    // Nearest at an edge nothing can strike. The triangle
                    // cannot be met before its plane is; and at the plane
                    // beside it, the contact is a neighbour's.
                    let gap = ((x.support(-face.normal) - face.v.0) * face.normal).sum() - a.radius
                    if gap <= scale.skin * 0.5 { return 1 }
                    t += gap / descent
                }
                if t >= limit { return 1 }
            }
        }
        return t
    }
}
