import Foundation

/// Where one dab sits and how it faces. Positions are relative to the
/// symmetry's pivot, in the frame of the stroke's own copy.
struct SculptFrame: Sendable {
    var center: V3
    var radius, strength: Float
    /// Unit direction the area under the brush faces.
    var normal: V3
    var index = 0
    /// Offset from the previous dab. For brushes that follow the first sample, from that sample to the last.
    var travel = V3.zero
    /// A point of the plane through the area under the brush.
    var plane = V3.zero
    /// Unit direction of travel along the surface; zero while the brush has not moved.
    var along = V3.zero
    /// The surface point the dab was placed on.
    var seed: Sculpt.Hit?
    /// `twist`: radians turned so far.
    var angle = 0.0
    /// Axes of an alpha stamp across the brush, seen from outside.
    var right = V3.zero, up = V3.zero
    /// Pen tilt in `-1...1` (canonical tangent frame) and barrel rotation in radians.
    var tilt = V2.zero
    var rotation: Float = 0

    init(center: V3, radius: Float, strength: Float, normal: V3) {
        self.center = center
        self.radius = radius
        self.strength = strength
        self.normal = normal
    }
}

extension SculptBrush {
    /// How far from a dab's center the brush can touch, in radii.
    var reach: Float {
        switch self {
        case .elastic: 3
        case .clayStrips: 1.75
        case .cloth: 1.5
        default: 1
        }
    }
}

extension BrushSymmetry.Copy {
    /// Takes a direction of this copy back to the stroke's own frame.
    @inline(__always) func inverse(_ v: V3) -> V3 { V3(dot(x, v), dot(y, v), dot(z, v)) }
}

extension SculptView {
    /// Whether every face around a vertex is in `group`, so that moving it changes no other group.
    func belongs(_ v: Int, to group: Int32, _ groups: SculptPages<Int32>) -> Bool {
        var ok = true
        forEachNeighbor(v) { _, f in if f >= 0 && groups[Int(f)] != group { ok = false } }
        return ok
    }

    /// Whether every face around a vertex is in a group that `open` marks true.
    func belongs(_ v: Int, among open: [Bool], _ groups: SculptPages<Int32>) -> Bool {
        var ok = true
        forEachNeighbor(v) { _, f in
            if f >= 0 {
                let group = Int(groups[Int(f)])
                if group >= open.count || !open[group] { ok = false }
            }
        }
        return ok
    }
}

/// What one dab of a brush does to one vertex. Everything is worked out in
/// the frame of the stroke's own copy; symmetry carries the result across.
struct SculptKernel: Sendable {
    let brush: SculptBrush
    let frame: SculptFrame
    /// Share of a full pass that one dab gives to a vertex at full weight.
    let pace: Float
    private let radius: Float
    /// Signed distance a full pass moves the surface.
    private let height: Float
    /// Share of the way to its goal that one dab takes a vertex at full weight.
    private let rate: Float
    /// A point of the plane the plane brushes work against, relative to the center.
    private let level: V3
    private let sign, gather, volume: Float
    /// `clayStrips`: the square tip's axes.
    private let tipAlong, tipAcross: V3
    /// The way clay goes up: the plane's normal without its lean along the stroke. Clay rides the ramp it is
    /// building, which tips its plane back, and moved straight off that plane every dab would carry the clay
    /// a little further along the stroke.
    private let rise: V3

    init(_ stroke: SculptStroke, _ frame: SculptFrame, share: Float) {
        brush = stroke.brush
        self.frame = frame
        radius = frame.radius
        sign = stroke.invert ? -1 : 1
        let depth = stroke.depth ?? stroke.brush.depth
        height = depth * frame.radius * frame.strength * sign
        pace = stroke.brush == .layer ? min(1, 4 * share) : share
        let amount = stroke.brush == .pinch ? 0.6 * frame.strength : frame.strength
        rate = amount >= 1 ? 1 : Float(1 - SculptMath.pow(Double(1 - amount), Double(share)))
        var lift: Float = 0
        switch stroke.brush {
        case .clay, .clayStrips: lift = depth * frame.radius * sign
        case .flatten, .fill, .scrape: lift = -depth * frame.radius
        default: break
        }
        level = frame.plane - frame.center + frame.normal * lift
        gather = stroke.pinch ?? (stroke.brush == .crease ? 0.5 : 0)
        volume = stroke.volume ?? 1
        var along = frame.along
        if along == .zero {
            let axis: V3 = abs(frame.normal.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0)
            along = normalized(axis - frame.normal * dot(axis, frame.normal))
        }
        if frame.rotation != 0 {
            along = normalized(SculptMath.turn(along, about: frame.normal, by: Double(frame.rotation)))
        }
        tipAlong = along
        tipAcross = cross(frame.normal, along)
        let heading = normalized(frame.travel), upright = normalized(frame.normal - heading * dot(frame.normal, heading))
        rise = upright == .zero ? frame.normal : upright
    }

    /// Width of the brush's profile across its middle, in radii: what a
    /// line of dabs one radius apart leaves under its center.
    static func width(_ stroke: SculptStroke) -> Float {
        let steps = 256
        var sum: Float = 0
        for i in 0..<steps {
            let d = (Float(i) + 0.5) / Float(steps)
            let hardness = stroke.brush == .clayStrips ? max(stroke.stroke.hardness, 0.3) : stroke.stroke.hardness
            sum += shaped(stroke.brush, stroke.stroke.profile.weight(at: d, hardness: hardness))
        }
        return max(2 * sum / Float(steps), 0.05)
    }

    @inline(__always) private static func shaped(_ brush: SculptBrush, _ w: Float) -> Float {
        brush == .drawSharp || brush == .crease ? w * w : w
    }

    /// 0...1, rising smoothly.
    @inline(__always) static func ramp(_ x: Float) -> Float {
        let t = saturate(x)
        return t * t * (3 - 2 * t)
    }

    /// Rounded to a grid fine enough to lose nothing visible and coarse enough that sums are exact.
    @inline(__always) static func snapped(_ x: Double) -> Double { (x * 0x1p40).rounded() * 0x1p-40 }

    /// How much of the dab reaches a point, from its place relative to the center.
    @inline(__always) func weight(_ q: V3, _ falloff: BrushProfile, _ hardness: Float) -> Float {
        switch brush {
        case .clayStrips:
            // A square tip: a broad flat middle with a short edge across the stroke, softer along it.
            let along = abs(dot(q, tipAlong)) / radius, across = abs(dot(q, tipAcross)) / radius
            guard along < 1, across < 1, abs(dot(q, frame.normal)) < radius else { return 0 }
            return falloff.weight(at: along, hardness: max(hardness, 0.3)) * falloff.weight(at: across, hardness: max(hardness, 0.7))
        case .elastic:
            let d = dot(q, q).squareRoot() / radius
            return d < 3 ? Self.ramp((3 - d) / 1.5) : 0
        default:
            let d2 = dot(q, q)
            guard d2 < radius * radius else { return 0 }
            return Self.shaped(brush, falloff.weight(at: d2.squareRoot() / radius, hardness: hardness))
        }
    }

    /// What one long straight pass leaves beside its path, against what it leaves on it: 129 values from the
    /// path out to the rim. A dab's weight falls off with distance from the dab; what a line of dabs adds up to
    /// falls off with distance from the line, a little faster.
    static func profile(_ stroke: SculptStroke, share: Float) -> [Float] {
        let steps = 128, falloff = stroke.stroke.profile, hardness = stroke.stroke.hardness
        func chord(_ d: Float) -> Float {
            let half = max(0, 1 - d * d).squareRoot()
            var sum: Float = 0
            for i in 0..<steps {
                let s = half * (Float(i) + 0.5) / Float(steps)
                sum += shaped(stroke.brush, falloff.weight(at: (d * d + s * s).squareRoot(), hardness: hardness))
            }
            return sum * half / Float(steps)
        }
        let middle = chord(0)
        guard middle > 0 else { return [Float](repeating: 1, count: steps + 1) }
        // `layer` works four times as fast and stops at 1, which gives it its flat top.
        let quick: Float = stroke.brush == .layer ? min(1 / share, 4) : 1
        return (0...steps).map { $0 == 0 ? 1 : min(1, quick * chord(Float($0) / Float(steps)) / middle) }
    }

    /// The most one pass may give a point: what a long straight pass leaves at its distance from the line the
    /// brush has just travelled. Measured from dabs alone, a vertex between two of them would be allowed less
    /// than one under a dab, and the stroke would leave a ripple as fine as its spacing.
    @inline(__always) func ceiling(_ q: V3, _ falloff: BrushProfile, _ hardness: Float, _ profile: [Float]) -> Float {
        let back = dot(frame.travel, frame.travel)
        guard back > 0, brush != .clayStrips, brush != .elastic else { return brush == .layer ? 1 : weight(q, falloff, hardness) }
        let d = q + frame.travel * saturate(-dot(q, frame.travel) / back), d2 = dot(d, d)
        guard d2 < radius * radius else { return 0 }
        let t = d2.squareRoot() / radius * Float(profile.count - 1), i = min(Int(t), profile.count - 2)
        return profile[i] + (profile[i + 1] - profile[i]) * (t - Float(i))
    }

    /// The part of `p` that lies across the stroke: its offset from the line
    /// the stroke draws, or from the brush's axis while it has not moved.
    @inline(__always) private func across(_ p: V3) -> V3 {
        var t = p - frame.normal * dot(p, frame.normal)
        if frame.along != .zero { t -= frame.along * dot(t, frame.along) }
        return t
    }

    /// Height of a point above the working plane.
    @inline(__always) private func above(_ p: V3) -> Float { dot(p - level, frame.normal) }

    /// The move for a vertex. `q` is where it was when the weights were
    /// measured and `p` where it is now, both relative to the dab's center;
    /// `n` is its normal. `mask` and `restore` answer with a share in `x`.
    @inline(__always) func offset(_ q: V3, at p: V3, normal n: V3, weight w: Float) -> V3 {
        switch brush {
        case .draw, .drawSharp:
            return frame.normal * (height * w * pace)
        case .layer, .inflate:
            return n * (height * w * pace)
        case .blob:
            // Outward from a point under the surface, which rounds the top.
            let out = normalized(q + frame.normal * (0.75 * radius))
            return out * (height * w * pace) - across(p) * (gather * frame.strength * pace * w)
        case .crease:
            return frame.normal * (-height * w * pace) - across(p) * (gather * frame.strength * pace * w.squareRoot())
        case .clay, .clayStrips:
            let gap = -above(p)
            return rise * ((sign > 0 ? max(0, gap) : min(0, gap)) * w * rate)
        case .flatten:
            let h = above(p)
            if sign < 0 { return frame.normal * (min(max(h, -0.25 * radius), 0.25 * radius) * w * rate) }
            return frame.normal * (-h * w * rate)
        case .fill, .scrape:
            let h = above(p), raises = (brush == .fill) == (sign > 0)
            return frame.normal * (-(raises ? min(0, h) : max(0, h)) * w * rate)
        case .pinch:
            return across(p) * (-sign * w * rate)
        case .grab:
            return frame.travel * (w * frame.strength)
        case .thumb, .nudge:
            return (frame.travel - frame.normal * dot(frame.travel, frame.normal)) * (w * frame.strength)
        case .snakeHook:
            var move = frame.travel * (w * frame.strength)
            if gather > 0, frame.travel != .zero {
                let axis = normalized(frame.travel)
                move -= (p - axis * dot(p, axis)) * (gather * w * pace)
            }
            return move
        case .elastic:
            return elastic(q) * w
        case .twist:
            return SculptMath.turn(q, about: frame.normal, by: frame.angle * Double(w)) - q
        case .mask:
            return V3(sign * frame.strength * w * pace, 0, 0)
        case .restore:
            return V3(w * rate, 0, 0)
        case .smooth, .group, .simplify, .cloth:
            return .zero
        }
    }

    /// Displacement of an elastic solid pulled at the brush's center: a
    /// regularised Kelvinlet at three scales, which dies away quickly, sized
    /// so that the center goes exactly as far as the pull.
    private func elastic(_ q: V3) -> V3 {
        let r = D3(q), pull = D3(frame.travel) * Double(frame.strength), r2 = (r * r).sum()
        let a = 1.0, b = a / (4 * (1 - 0.5 * Double(volume)))
        let e1 = Double(radius), e2 = 1.5 * e1, e3 = 2.25 * e1
        let w2 = -(e3 * e3 - e1 * e1) / (e3 * e3 - e2 * e2), w3 = (e2 * e2 - e1 * e1) / (e3 * e3 - e2 * e2)
        func terms(_ e: Double) -> (Double, Double) {
            let re = (r2 + e * e).squareRoot(), cube = re * re * re
            return ((a - b) / re + a * e * e / (2 * cube), b / cube)
        }
        let (a1, b1) = terms(e1), (a2, b2) = terms(e2), (a3, b3) = terms(e3)
        let still = (1.5 * a - b) * (1 / e1 + w2 / e2 + w3 / e3)
        let same = a1 + w2 * a2 + w3 * a3, toward = b1 + w2 * b2 + w3 * b3
        return V3((pull * same + r * (toward * (r * pull).sum())) / still)
    }
}

/// A texture laid under the brush.
struct SculptStamp: Sendable {
    let texture: Texture2D
    let settings: SculptAlpha
    /// Level of the texture whose texels are about as large as the surface's edges.
    private let lod: Float
    private let inset: Float

    init(_ texture: Texture2D, _ settings: SculptAlpha, radius: Float, edge: Float) {
        self.texture = texture
        self.settings = settings
        let width = Float(max(1, texture.levels[0].width)), texel = (settings.tile ?? 2 * radius) / width
        lod = edge > texel ? Float(SculptMath.log(Double(edge / texel)) / 0.693147180559945309417232) : 0
        inset = 0.5 / width
    }

    /// Choose which way the stamp is turned for a dab.
    func aim(_ frame: inout SculptFrame, heading: V3) {
        let n = frame.normal
        let basis = BrushSample.tangentFrame(normal: n)
        let tiltDir = frame.tilt == .zero ? .zero : (basis.right * frame.tilt.x + basis.up * frame.tilt.y)
        var up = V3.zero
        if settings.rotation == .travel {
            up = heading - n * dot(heading, n)
            if dot(up, up) < 1e-12, dot(tiltDir, tiltDir) >= 1e-12 { up = tiltDir }
        } else if settings.rotation == .tilt {
            up = tiltDir
        }
        if dot(up, up) < 1e-12 { up = basis.up }
        up = normalized(up)
        var angle = Double(settings.angle)
        if settings.rotation == .random {
            var x = settings.seed &+ UInt64(frame.index) &* 0x9E37_79B9_7F4A_7C15
            x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
            x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
            x ^= x >> 31
            angle += Double(x >> 11) * 0x1p-53 * 2 * .pi
        } else if frame.rotation != 0 {
            angle += Double(frame.rotation)
        }
        if angle != 0 { up = normalized(SculptMath.turn(up, about: n, by: angle)) }
        frame.up = up
        frame.right = cross(up, n)
    }

    private func gray(_ uv: V2) -> Float {
        let c = texture.sample(uv, lod: lod)
        return (c.x + c.y + c.z) / 3 * c.w
    }

    /// What the texture makes of the brush at a point: 1 leaves it as it is,
    /// 0 stops it, and below `middle` it turns around.
    func value(_ q: V3, normal: V3, _ frame: SculptFrame, place: V3) -> Float {
        var value: Float
        if let tile = settings.tile {
            let p = place / tile, w = normal * normal
            value = gray(V2(p.z, -p.y)) * w.x + gray(V2(p.x, p.z)) * w.y + gray(V2(p.x, -p.y)) * w.z
        } else {
            let u = dot(q, frame.right) / frame.radius * 0.5 + 0.5, v = 0.5 - dot(q, frame.up) / frame.radius * 0.5
            guard u >= 0, u <= 1, v >= 0, v <= 1 else { return 0 }
            value = gray(V2(min(max(u, inset), 1 - inset), min(max(v, inset), 1 - inset)))
        }
        return (value - settings.middle) / (1 - settings.middle)
    }
}
