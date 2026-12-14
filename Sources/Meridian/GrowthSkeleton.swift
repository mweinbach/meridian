import Foundation

/// A seeded stream of numbers for growing: the same seed gives the same
/// stream on every machine.
struct GrowthRandom {
    private var state: UInt64

    init(_ seed: UInt32, salt: UInt64 = 0) { state = UInt64(seed) &* 0x9e37_79b9_7f4a_7c15 ^ salt &+ 0x632b_e59b_d9b4_e019 }

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }

    /// 0..<1.
    mutating func unit() -> Float { Float(next() >> 40) * 0x1p-24 }
    /// -1..<1.
    mutating func signed() -> Float { unit() * 2 - 1 }
    /// A direction, uniform over the sphere.
    mutating func direction() -> V3 {
        let z = signed(), a = unit() * 2 * .pi, r = (1 - z * z).squareRoot()
        return V3(r * cosf(a), z, r * sinf(a))
    }
}

/// One grown branch: its axis as points from base to tip, the radius at
/// each, and a normal at each that turns no more than the axis does, so
/// angles round the branch are measured the same way all along it.
struct GrowthBranch: Sendable {
    /// 0 for a trunk, 1 and on for branch levels, -1 for a root.
    var level: Int
    var parent: Int
    var points: [V3]
    var radii: [Float]
    /// Distance along the axis from the base to each point.
    var along: [Float]
    var normals: [V3]

    var length: Float { along.last ?? 0 }

    init(level: Int, parent: Int, points: [V3], radii: [Float]) {
        self.level = level
        self.parent = parent
        self.points = points
        self.radii = radii
        along = [0]
        for i in 1..<points.count { along.append(along[i - 1] + span(points[i] - points[i - 1])) }
        normals = GrowthBranch.frames(points)
    }

    /// Rotation-minimising normals by double reflection.
    static func frames(_ p: [V3]) -> [V3] {
        func tangent(_ i: Int) -> V3 { normalized(p[min(i + 1, p.count - 1)] - p[max(i - 1, 0)]) }
        let t0 = tangent(0)
        var n = abs(t0.y) < 0.9 ? normalized(cross(t0, V3(0, 1, 0))) : normalized(cross(t0, V3(1, 0, 0)))
        var result = [n]
        for i in 1..<p.count {
            let v1 = p[i] - p[i - 1], c1 = dot(v1, v1)
            guard c1 > 0 else { result.append(n); continue }
            let rl = n - v1 * (2 / c1 * dot(v1, n)), tl = tangent(i - 1) - v1 * (2 / c1 * dot(v1, tangent(i - 1)))
            let v2 = tangent(i) - tl, c2 = dot(v2, v2)
            n = c2 > 0 ? rl - v2 * (2 / c2 * dot(v2, rl)) : rl
            n = normalized(n - tangent(i) * dot(n, tangent(i)))
            result.append(n)
        }
        return result
    }

    /// The axis at a fraction of the length: point, direction, normal and radius.
    func at(_ fraction: Float) -> (point: V3, tangent: V3, normal: V3, radius: Float) {
        let s = max(0, min(1, fraction)) * length
        var i = 1
        while i < points.count - 1 && along[i] < s { i += 1 }
        let span = along[i] - along[i - 1], t = span > 0 ? (s - along[i - 1]) / span : 0
        let tangent = normalized(points[i] - points[i - 1])
        var normal = normals[i - 1] * (1 - t) + normals[i] * t
        normal = normalized(normal - tangent * dot(normal, tangent))
        return (points[i - 1] * (1 - t) + points[i] * t, tangent, normal, radii[i - 1] * (1 - t) + radii[i] * t)
    }
}

@inline(__always) private func span(_ v: V3) -> Float { dot(v, v).squareRoot() }

/// A shape that branches are cut back to.
struct GrowthShape: Sendable {
    enum Kind: String, CaseIterable { case ellipsoid, cone, dome, box }
    var kind: Kind
    var center, half: V3

    func contains(_ p: V3) -> Bool {
        let q = (p - center) / half
        switch kind {
        case .ellipsoid: return dot(q, q) <= 1
        case .box: return abs(q).max() <= 1
        case .cone, .dome:
            guard Swift.abs(q.y) <= 1 else { return false }
            let width = kind == .cone ? (1 - q.y) * 0.5 : (1 + q.y) * 0.5
            return q.x * q.x + q.z * q.z <= width * width
        }
    }
}

/// How one branch grows: the settings of its trunk or level, resolved.
struct GrowthHabit: Sendable {
    var segments: Int
    var randomness, gravity, phototropism, taper: Float
    var flare: Float = 0
}

extension GrowthBranch {
    /// Grow a branch step by step from its base. Each step turns a little at
    /// random, bends up toward the light and down under its own weight more
    /// toward its tip, and stops where it would leave the envelope. Nil when
    /// not even one step fits.
    static func grow(level: Int, parent: Int, base: V3, direction: V3, length: Float, radius: Float, habit: GrowthHabit,
                     envelope: GrowthShape?, random: inout GrowthRandom) -> GrowthBranch? {
        let n = habit.segments, step = length / Float(n), up = V3(0, 1, 0)
        var d = normalized(direction), p = base, points = [base]
        for i in 1...n {
            let f = Float(i) / Float(n)
            let wander = random.direction() * (habit.randomness * 0.5 / Float(n).squareRoot())
            d = normalized(d + wander + up * ((habit.phototropism - habit.gravity * (0.5 + f)) / Float(n)))
            let next = p + d * step
            if let envelope, !envelope.contains(next) { break }
            p = next
            points.append(p)
        }
        guard points.count >= 2 else { return nil }
        // A flared foot widens smoothly over about one and a half radii, so
        // the first step is cut finer to carry the curve.
        if habit.flare > 0 {
            let a = points[0], b = points[1]
            points.replaceSubrange(0...1, with: [0, 0.1, 0.25, 0.5, 1].map { a + (b - a) * $0 })
        }
        // Corners cut twice, so the capsules meet at shallow angles and the wood shows no ring at each step.
        for _ in 0..<2 where points.count > 2 {
            var smooth = [points[0]]
            for i in 0..<points.count - 1 {
                let a = points[i], b = points[i + 1]
                if i > 0 { smooth.append(a * 0.75 + b * 0.25) }
                if i < points.count - 2 { smooth.append(a * 0.25 + b * 0.75) }
            }
            smooth.append(points[points.count - 1])
            points = smooth
        }
        // A branch cut short by the envelope keeps the taper it had reached.
        var travelled: Float = 0
        let radii = (0..<points.count).map { i -> Float in
            if i > 0 { travelled += span(points[i] - points[i - 1]) }
            let r = radius * (1 - (1 - habit.taper) * min(1, travelled / length))
            return r * (1 + habit.flare * expf(-travelled / (1.5 * radius)))
        }
        return GrowthBranch(level: level, parent: parent, points: points, radii: radii)
    }
}
