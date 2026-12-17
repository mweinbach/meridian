import Foundation

/// Time of impact for a pair in which something turns far enough within the
/// slice to carry a point through the thinnest thing in the pair. It is
/// conservative advancement over the true motion: both colliders are posed
/// again at every step, and the step is the gap over the fastest any point
/// can close it, which is the closing speed of the centres plus, for each
/// collider, its rate of turning across the line of approach times its reach.
/// That can never step past a contact, wherever on the shape it happens.
struct TurningSweep {
    private var solver = ConvexSolver()
    private let scale: PairScale
    private let a, b: SweptCollider
    private let duration: Double
    /// The centres the two turn about close by this much over the slice.
    private let travel: D3
    /// What a contact at rest is allowed to close by, and how close counts
    /// as near enough to judge by the points themselves.
    private let slack, near: Double
    /// Boxes and balls are found touching only once they overlap.
    private let overlaps: Bool
    /// The shortest a slice is cut for a pair that only rests, as a fraction of this one.
    private let least: Double
    /// The solver has already had a slice of no length in which to stop
    /// this pair closing where it touches.
    private let answered: Bool
    /// With `claimed`: a ridge or a peak no triangle claims is struck.
    private let claims: Bool
    /// A fraction no greater than this is a slice cut to nothing.
    static let instant = 1e-5

    /// How far turning alone can carry a point of either collider in the slice.
    private static func swing(_ a: RigidBody, _ b: RigidBody, duration: Double) -> Double {
        (a.motion.angular.norm * a.sweptReach + b.motion.angular.norm * b.sweptReach) * duration
    }

    /// The fraction of the slice before `a` and `b` touch, when turning has
    /// to be followed to find it, and nil when it does not: then the pair
    /// is swept as it always was, to the last bit. Turning matters once it
    /// could carry a point half way through the thinnest half-width of the
    /// pair, the distance below which straight travel is not swept either.
    /// The carriers are the bodies that own `a` and `b`, for colliders that
    /// have one; `substep` is the length of the substep the slice is part of.
    ///
    /// A pair that touches and closes where it touches cuts the slice to
    /// nothing, so that the solver stops the approach before either moves.
    /// That is worth doing once. Two limbs flung into one another at
    /// 20 rad/s overlap where the solver's patch and the deepest point of
    /// the overlap are not the same point, and what the rows leave at the
    /// one still closes at the other: the pair cut every slice of the tick
    /// to nothing, and the next tick's, and a heap of eight figures hung in
    /// the air for twenty-five ticks. `answered` says the pair has had its
    /// slice in this substep. It is then the solver's, as a pair that
    /// touches without closing is, and the slice is only kept short.
    static func fraction(_ a: RigidBody, _ b: RigidBody, carriers: (RigidBody?, RigidBody?), duration: Double,
                         substep: Double, answered: Bool = false, shortest: Double = 8, claims: Bool = true) -> Double? {
        guard a.motion.angular != .zero || b.motion.angular != .zero,
              swing(a, b, duration: duration) >= 0.5 * PairScale(a, b).feature else { return nil }
        var sweep = TurningSweep(SweptCollider(a, carrier: carriers.0), SweptCollider(b, carrier: carriers.1),
                                 duration: duration, substep: substep, answered: answered, shortest: shortest,
                                 claims: claims)
        return sweep.fraction()
    }

    private init(_ a: SweptCollider, _ b: SweptCollider, duration: Double, substep: Double, answered: Bool,
                 shortest: Double, claims: Bool) {
        self.claims = claims
        least = min(1, substep / (shortest * duration))
        self.answered = answered
        self.a = a
        self.b = b
        self.duration = duration
        scale = PairScale(a.body, b.body)
        travel = (a.linear - b.linear) * duration
        slack = scale.feature * 1e-4
        near = max(scale.margin, scale.feature * 0.01)
        overlaps = a.body.shape == nil && b.body.shape == nil
    }

    /// Fraction of the slice that passes before the two touch, or 1.
    private mutating func fraction() -> Double {
        var t = 1.0
        if let surface = b.body.mesh {
            guard a.body.mesh == nil else { return 1 }
            t = mesh(surface, of: b, against: a)
        } else if let surface = a.body.mesh {
            t = mesh(surface, of: a, against: b)
        } else {
            for i in 0..<a.body.partCount {
                for j in 0..<b.body.partCount { t = min(t, advance(i, j, limit: t)) }
            }
        }
        if t >= 1 { return 1 }
        // A hair further, so that rounding cannot leave the pair on either
        // side of touching: by the fastest any point moves, a ten-thousandth
        // of the thinnest half-width.
        let most = travel.norm + Self.swing(a.body, b.body, duration: duration)
        return min(1, t + min(Self.instant, slack / most))
    }

    private func pose(_ collider: SweptCollider, _ t: Double) -> RigidBody {
        t == 0 ? collider.body : collider.posed(after: t * duration)
    }

    /// How far two points close along `normal` over the whole slice, from
    /// the velocities the bodies have at them. Points are relative to
    /// `origin`. At the start of the slice the speed this substep's loads
    /// gave is left out: a body at rest on another closes on it by its
    /// weight alone, and that is the solver's to hold up.
    private func closing(_ one: RigidBody, _ two: RigidBody, along normal: D3, at p: D3, _ q: D3, origin: D3,
                         start: Bool) -> Double {
        let r = p - (one.position - origin), s = q - (two.position - origin)
        var approach = one.motion.velocity(at: r) - two.motion.velocity(at: s)
        if start { approach -= one.external.velocity(at: r) - two.external.velocity(at: s) }
        return -(approach * normal).sum() * duration
    }

    /// A pair that touches without closing where it touches is the
    /// solver's there. What else of a turning body swings in towards the
    /// same shape is not looked for: a plank falling flat about the end it
    /// rests on, a blade folding onto the post it leans against. So the
    /// slice is kept short enough that nothing can come further than the
    /// thinnest half-width before the pair is looked at again, down to an
    /// eighth of a substep. `most` is the fastest any point can close.
    private func resting(_ most: Double) -> Double {
        most <= scale.feature ? 1 : max(scale.feature / most, least)
    }

    /// One step from a gap. Far apart it is the conservative one. Within
    /// reach of the contact margin the nearest points themselves decide:
    /// if they close, step to where they meet, a hair inside, but never more
    /// than eight conservative steps, which bounds what any other point can
    /// overlap by to a twelfth of the thinnest half-width. Nil when the
    /// nearest points do not close and the pair began the slice this near:
    /// it is then the solver's.
    private func step(_ gap: Double, bound: Double, actual: Double, started: Bool) -> Double? {
        guard gap <= near else { return gap / bound }
        guard actual > 0 else { return started ? gap / bound : nil }
        return min((max(gap, 0) + slack) / actual, 8 * max(gap, slack) / bound)
    }

    private mutating func advance(_ i: Int, _ j: Int, limit: Double) -> Double {
        let origin = a.body.position
        func most(_ axis: D3) -> Double {
            -(travel * axis).sum() + (a.sweep(along: axis) + b.sweep(along: axis)) * duration
        }
        var t = 0.0
        for _ in 0..<48 {
            let one = pose(a, t), two = pose(b, t)
            guard let x = ConvexProxy(one, at: one.position - origin, part: i),
                  let y = ConvexProxy(two, at: two.position - origin, part: j) else { return 1 }
            switch solver.separation(x, y, scale: scale.size) {
            case .overlapping(let simplex):
                guard t == 0 else { return t }
                // Already through one another. Only an approach is solved at once.
                guard let p = solver.penetration(x, y, from: simplex, scale: scale.size) else { return 1 }
                let approach = closing(one, two, along: p.normal, at: p.onA - p.normal * x.radius,
                                       p.onB + p.normal * y.radius, origin: origin, start: true)
                return approach >= slack && !answered ? 0 : resting(most(p.normal))
            case .apart(let distance, let normal, let onA, let onB):
                let gap = distance - x.radius - y.radius, bound = most(normal)
                // Nothing on either shape moves towards the other along this line.
                if bound <= 0 { return 1 }
                let actual = gap > near ? 0 : closing(one, two, along: normal, at: onA - normal * x.radius,
                                                      onB + normal * y.radius, origin: origin, start: t == 0)
                if gap <= scale.skin * 0.5 {
                    // Touching. Begun so, it is the solver's unless the points close.
                    if t == 0, actual < slack || answered { return resting(bound) }
                    if !overlaps || actual <= 0 || gap <= 0 { return t }
                }
                guard let step = step(gap, bound: bound, actual: actual, started: t > 0) else { return resting(bound) }
                t += step
                if t >= limit { return 1 }
            }
        }
        return t
    }

    /// Against the triangles the turning body can reach. Everything is
    /// relative to the body's centre, as a face decides its side by it.
    private mutating func mesh(_ surface: TriangleMesh, of m: SweptCollider, against c: SweptCollider) -> Double {
        let ground = m.body, body = c.body
        let pivot = c.carrier?.position ?? body.position
        let center = ground.basis.inverse(pivot - ground.position)
        let path = ground.basis.inverse((c.linear - m.linear) * duration)
        // A turning mesh brings its far triangles round to the body.
        let turned = min(2, m.angular.norm * duration) * (pivot - ground.position).norm
        let size = body.radius > 0 && body.shape == nil ? body.radius : body.turningReach
        let reach = D3(repeating: size + (c.carrier == nil ? 0 : body.orbitRadius) + turned + scale.skin)
        var candidates = [Int32]()
        surface.tree.overlapping(pointwiseMin(center, center + path) - reach, pointwiseMax(center, center + path) + reach) {
            candidates.append(Int32($0))
        }
        var t = 1.0
        for part in 0..<body.partCount {
            for index in candidates { t = min(t, advance(part, c, face: Int(index), of: surface, m, limit: t)) }
        }
        return t
    }

    private mutating func advance(_ part: Int, _ c: SweptCollider, face index: Int, of surface: TriangleMesh,
                                  _ m: SweptCollider, limit: Double) -> Double {
        // The body's motion relative to the mesh.
        let travel = (c.linear - m.linear) * duration
        var t = 0.0
        for _ in 0..<48 {
            let body = pose(c, t), ground = pose(m, t)
            let offset = ground.position - body.position
            guard let x = ConvexProxy(body, at: .zero, part: part),
                  let face = MeshFace(index, of: surface, basis: ground.basis, offset: offset) else { return 1 }
            // How fast the mesh's turning can carry this triangle.
            let far = max((face.v.0 - offset).norm, (face.v.1 - offset).norm, (face.v.2 - offset).norm)
            func most(_ axis: D3) -> Double {
                -(travel * axis).sum() + (c.sweep(along: axis) + m.angular.crossed(with: axis).norm * far) * duration
            }
            // A face is met from its own side, moving against its normal.
            let descent = most(face.normal)
            guard descent > 0 else { return 1 }
            let y = ConvexProxy(triangle: face.v.0, face.v.1, face.v.2, index: index)
            switch solver.separation(x, y, scale: scale.size) {
            case .overlapping:
                guard t == 0 else { return t }
                let deepest = x.support(-face.normal) - face.normal * x.radius
                return !answered && closing(body, ground, along: face.normal, at: deepest, deepest, origin: body.position,
                                            start: true) >= slack ? 0 : resting(descent)
            case .apart(let distance, let axis, let onA, let onB):
                // The distance to the triangle bounds the time to any part
                // of it. The straight sweep steps by the body's lowest point
                // instead, which a body turning down onto a flat run about
                // an end that already rests there has no use for.
                let gap = distance - x.radius, bound = most(axis)
                if bound <= 0 { return 1 }
                let actual = gap > near ? 0 : closing(body, ground, along: axis, at: onA - axis * x.radius, onB,
                                                      origin: body.position, start: t == 0)
                if gap <= scale.skin * 0.5 {
                    // At an edge nothing can strike, the contact is a neighbour's.
                    if !face.strikes(onB, along: axis, claiming: claims ? surface : nil, basis: ground.basis) { return 1 }
                    return t == 0 && (actual < slack || answered) ? resting(bound) : t
                }
                guard let step = step(gap, bound: bound, actual: actual, started: t > 0) else { return resting(bound) }
                t += step
                if t >= limit { return 1 }
            }
        }
        return t
    }
}
