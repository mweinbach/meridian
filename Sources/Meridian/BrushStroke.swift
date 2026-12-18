import Foundation

/// How a brush fades from its center to its rim. `sharp` is a spike, `root`
/// and `sphere` are domes, `constant` is a stamp with a hard edge.
public enum BrushFalloff: String, Codable, CaseIterable, Sendable {
    case smooth, sphere, root, sharp, linear, constant

    /// Weight at a distance given as a share of the radius: 1 at the center,
    /// 0 from the rim outward. Inside `hardness` the weight stays 1.
    public func weight(at distance: Float, hardness: Float = 0) -> Float {
        guard distance < 1 else { return 0 }
        let x = distance <= hardness ? 1 : 1 - (distance - hardness) / (1 - hardness)
        switch self {
        case .smooth: return x * x * (3 - 2 * x)
        case .sphere: return (x * (2 - x)).squareRoot()
        case .root: return x.squareRoot()
        case .sharp: return x * x
        case .linear: return x
        case .constant: return 1
        }
    }
}

/// How one brush fades, complete: a named falloff with a hardness, or a curve drawn for it.
public struct BrushProfile: Sendable {
    let falloff: BrushFalloff
    /// Empty for a named falloff.
    let curve: [Float]

    /// Weight at a distance given as a share of the radius: 0 from the rim
    /// outward. A drawn curve is read with straight lines between its values
    /// and does not use `hardness`.
    @inline(__always) public func weight(at distance: Float, hardness: Float = 0) -> Float {
        guard !curve.isEmpty else { return falloff.weight(at: distance, hardness: hardness) }
        guard distance < 1 else { return 0 }
        let x = max(0, distance) * Float(curve.count - 1), i = min(Int(x), curve.count - 2)
        return curve[i] + (curve[i + 1] - curve[i]) * (x - Float(i))
    }
}

/// One point of a stroke, in the object's own rest space.
public struct BrushSample: Codable, Sendable, Equatable {
    public var position: V3
    /// Outward surface normal there. Nil lets the tool read it from the surface.
    public var normal: V3?
    /// Pen pressure 0...1.
    public var pressure: Float
    /// Pen tilt in `-1...1` along each axis of the canonical surface tangent
    /// frame (`BrushSample.tangentFrame(normal:)`). Nil when absent or unused.
    public var tilt: V2?
    /// Pen barrel rotation in radians (`±1000`), counterclockwise seen against
    /// the surface normal. Nil when absent or unused.
    public var rotation: Float?

    public init(_ position: V3, normal: V3? = nil, pressure: Float = 1, tilt: V2? = nil, rotation: Float? = nil) {
        self.position = position
        self.normal = normal
        self.pressure = pressure
        self.tilt = tilt
        self.rotation = rotation
    }

    /// Canonical tangent axes on a surface facing `normal`, matching alpha stamps.
    public static func tangentFrame(normal: V3) -> (right: V3, up: V3) {
        let n = normalized(normal)
        let axis: V3 = abs(n.y) < 0.9 ? V3(0, 1, 0) : V3(0, 0, -1)
        let up = normalized(axis - n * dot(axis, n))
        return (cross(up, n), up)
    }

    static func isValidTilt(_ t: V2) -> Bool {
        t.x.isFinite && t.y.isFinite && (-1...1).contains(t.x) && (-1...1).contains(t.y)
    }

    static func isValidRotation(_ r: Float) -> Bool {
        r.isFinite && abs(r) <= 1000
    }

    static func lerpTilt(_ a: V2?, _ b: V2?, _ t: Float) -> V2? {
        guard a != nil || b != nil else { return nil }
        let start = a ?? .zero, end = b ?? .zero
        return start + (end - start) * t
    }

    static func lerpRotation(_ a: Float?, _ b: Float?, _ t: Float) -> Float? {
        guard a != nil || b != nil else { return nil }
        let start = Double(a ?? 0), end = Double(b ?? 0), twoPi = 2.0 * Double.pi
        var delta = (end - start).truncatingRemainder(dividingBy: twoPi)
        if delta > .pi { delta -= twoPi }
        if delta < -.pi { delta += twoPi }
        return Float(start + delta * Double(t))
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case position, normal, pressure, tilt, rotation }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "brush sample")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(V3.self, forKey: .position), normal: try c.decodeIfPresent(V3.self, forKey: .normal),
                  pressure: try c.decodeIfPresent(Float.self, forKey: .pressure) ?? 1,
                  tilt: try c.decodeIfPresent(V2.self, forKey: .tilt),
                  rotation: try c.decodeIfPresent(Float.self, forKey: .rotation))
    }
}

/// Repeats a stroke across planes through `pivot`, around an axis, or both.
public struct BrushSymmetry: Codable, Sendable, Equatable {
    /// One placed copy of the stroke. The first is always the stroke itself.
    public struct Copy: Sendable, Equatable {
        let x, y, z, pivot: V3
        /// Whether the copy is a mirror image, which turns handedness around.
        public let reflected: Bool

        public func direction(_ v: V3) -> V3 { x * v.x + y * v.y + z * v.z }
        public func point(_ p: V3) -> V3 { pivot + direction(p - pivot) }
    }

    /// Any of `x`, `y` and `z`: mirror across the plane with that normal.
    public var mirror: [String]
    /// Copies spaced evenly about `axis`, 1...64. 1 is none.
    public var radial: Int
    public var axis: String
    public var pivot: V3

    public static let none = BrushSymmetry()

    public init(mirror: [String] = [], radial: Int = 1, axis: String = "y", pivot: V3 = .zero) {
        self.mirror = mirror
        self.radial = radial
        self.axis = axis
        self.pivot = pivot
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case mirror, radial, axis, pivot }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "symmetry")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(mirror: try c.decodeIfPresent([String].self, forKey: .mirror) ?? [],
                  radial: try c.decodeIfPresent(Int.self, forKey: .radial) ?? 1,
                  axis: try c.decodeIfPresent(String.self, forKey: .axis) ?? "y",
                  pivot: try c.decodeIfPresent(V3.self, forKey: .pivot) ?? .zero)
    }

    public func validate() throws {
        let axes = ["x", "y", "z"]
        if let bad = mirror.first(where: { !axes.contains($0) }) {
            throw ModelingError("Unknown symmetry mirror axis \(bad). Use one of: x, y, z")
        }
        guard Set(mirror).count == mirror.count else {
            throw ModelingError("symmetry mirror takes x, y and z, each at most once")
        }
        guard axes.contains(axis) else {
            throw ModelingError("Unknown symmetry axis \(axis). Use one of: x, y, z")
        }
        guard (1...64).contains(radial) else {
            throw ModelingError("symmetry radial must be 1...64")
        }
        guard PolyBuilder.valid(pivot) else { throw ModelingError("symmetry pivot is out of range") }
    }

    /// Every placement, the stroke's own first: turns in order, and within
    /// each turn the mirror images in x, y, z bit order.
    public var copies: [Copy] {
        let planes = ["x", "y", "z"].enumerated().filter { mirror.contains($0.element) }.map(\.offset)
        let k = ["x": 0, "y": 1, "z": 2][axis] ?? 1
        var result: [Copy] = []
        for turn in 0..<max(1, radial) {
            let angle = 2 * Float.pi * Float(turn) / Float(max(1, radial))
            let c = turn == 0 ? 1 : cosf(angle), s = turn == 0 ? 0 : sinf(angle)
            func turned(_ v: V3) -> V3 {
                var out = v
                let a = (k + 1) % 3, b = (k + 2) % 3
                out[a] = c * v[a] - s * v[b]
                out[b] = s * v[a] + c * v[b]
                return out
            }
            for mask in 0..<(1 << planes.count) {
                var sign = V3(repeating: 1)
                for (bit, plane) in planes.enumerated() where mask & (1 << bit) != 0 { sign[plane] = -1 }
                result.append(Copy(x: turned(V3(sign.x, 0, 0)), y: turned(V3(0, sign.y, 0)), z: turned(V3(0, 0, sign.z)),
                                   pivot: pivot, reflected: mask.nonzeroBitCount % 2 == 1))
            }
        }
        return result
    }
}

/// The geometry of one brush stroke, shared by every tool that works a
/// surface with a brush. Distances are meters in the object's rest space.
/// A pointer drag in Studio and a path written by an agent are both one of
/// these, so either can be saved, replayed or sent to the other.
public struct BrushStroke: Codable, Sendable, Equatable {
    public static let maximumSamples = 65_536
    public static let maximumDabs = 65_536

    public var samples: [BrushSample]
    public var radius: Float
    /// 0...1. What full strength does is up to the tool.
    public var strength: Float
    public var falloff: BrushFalloff
    /// Share of the radius at full weight before the falloff starts, 0...0.99.
    public var hardness: Float
    /// Distance between dabs as a share of the radius, 0.02...100. Values above 2 leave gaps between dabs.
    public var spacing: Float
    /// How far pressure reaches into the radius and the strength: 0 ignores it, 1 scales fully.
    public var pressureRadius, pressureStrength: Float
    public var symmetry: BrushSymmetry
    /// A drawn falloff in place of `falloff` and `hardness`: the weight at
    /// even steps from the center (first) to the rim (last), 2...65 values
    /// of 0...1, read with straight lines between them.
    public var curve: [Float]?

    public static let curveValues = 2...65

    public init(samples: [BrushSample] = [], radius: Float, strength: Float = 0.5, falloff: BrushFalloff = .smooth,
                hardness: Float = 0, spacing: Float = 0.2, pressureRadius: Float = 0, pressureStrength: Float = 1,
                symmetry: BrushSymmetry = .none, curve: [Float]? = nil) {
        self.samples = samples
        self.radius = radius
        self.strength = strength
        self.falloff = falloff
        self.hardness = hardness
        self.spacing = spacing
        self.pressureRadius = pressureRadius
        self.pressureStrength = pressureStrength
        self.symmetry = symmetry
        self.curve = curve
    }

    /// How the brush fades: the drawn curve if there is one, else the named falloff.
    public var profile: BrushProfile { BrushProfile(falloff: falloff, curve: curve ?? []) }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case samples, radius, strength, falloff, hardness, spacing, pressureRadius, pressureStrength, symmetry, curve
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "stroke")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(samples: try c.decodeIfPresent([BrushSample].self, forKey: .samples) ?? [],
                  radius: try c.decode(Float.self, forKey: .radius),
                  strength: try c.decodeIfPresent(Float.self, forKey: .strength) ?? 0.5,
                  falloff: try StrictKeys.optionalChoice(BrushFalloff.self, in: c, forKey: .falloff, as: "falloff") ?? .smooth,
                  hardness: try c.decodeIfPresent(Float.self, forKey: .hardness) ?? 0,
                  spacing: try c.decodeIfPresent(Float.self, forKey: .spacing) ?? 0.2,
                  pressureRadius: try c.decodeIfPresent(Float.self, forKey: .pressureRadius) ?? 0,
                  pressureStrength: try c.decodeIfPresent(Float.self, forKey: .pressureStrength) ?? 1,
                  symmetry: try c.decodeIfPresent(BrushSymmetry.self, forKey: .symmetry) ?? .none,
                  curve: try c.decodeIfPresent([Float].self, forKey: .curve))
    }

    public func validate() throws {
        guard (1e-6...1e6).contains(radius) else { throw ModelingError("brush radius must be 0.000001...1000000 m") }
        guard (0...1).contains(strength) else { throw ModelingError("brush strength must be 0...1") }
        guard (0...0.99).contains(hardness) else { throw ModelingError("brush hardness must be 0...0.99") }
        guard (0.02...100).contains(spacing) else { throw ModelingError("brush spacing must be 0.02...100 radii") }
        guard (0...1).contains(pressureRadius), (0...1).contains(pressureStrength) else {
            throw ModelingError("pressureRadius and pressureStrength must be 0...1")
        }
        guard samples.count <= Self.maximumSamples else { throw ModelingError("A stroke takes at most \(Self.maximumSamples) samples") }
        for (i, sample) in samples.enumerated() {
            guard PolyBuilder.valid(sample.position), (0...1).contains(sample.pressure),
                  sample.normal.map({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) != false,
                  sample.tilt.map(BrushSample.isValidTilt) != false,
                  sample.rotation.map(BrushSample.isValidRotation) != false else {
                throw ModelingError("Stroke sample \(i) needs a finite position and normal, pressure 0...1, tilt in -1...1 and rotation within ±1000")
            }
        }
        try symmetry.validate()
        guard curve.map({ Self.curveValues.contains($0.count) && $0.allSatisfy { (0...1).contains($0) } }) != false else {
            throw ModelingError("brush curve takes 2...65 weights of 0...1, from the center to the rim")
        }
    }

    /// Every dab of the finished stroke, before symmetry.
    public func dabs() throws -> [BrushDab] {
        try validate()
        var sampler = BrushSampler(self)
        return samples.flatMap { sampler.add($0) }
    }
}

/// One application of a brush.
public struct BrushDab: Sendable, Equatable {
    public var position: V3
    public var normal: V3?
    public var radius, strength: Float
    /// Offset from the previous dab; zero on the first. Brushes that drag the surface follow it.
    public var travel: V3
    /// Counts from 0 over the whole stroke.
    public var index: Int
    public var tilt: V2? = nil
    public var rotation: Float? = nil

    /// The same dab placed by one copy of a symmetry.
    public func placed(_ copy: BrushSymmetry.Copy) -> BrushDab {
        BrushDab(position: copy.point(position), normal: normal.map(copy.direction), radius: radius, strength: strength,
                 travel: copy.direction(travel), index: index, tilt: tilt, rotation: rotation)
    }
}

/// Turns samples into evenly spaced dabs while a stroke is still being drawn.
/// Spacing follows the distance travelled, not how often the pointer reports,
/// and feeding samples one by one gives exactly the dabs of the whole stroke.
public struct BrushSampler: Sendable {
    private let stroke: BrushStroke
    private var previous: BrushSample?
    private var last: V3 = .zero
    /// Distance still to travel before the next dab.
    private var remaining: Float = 0
    public private(set) var count = 0
    /// Space dabs by straight distance from the last dab rather than by
    /// distance along the path, so a path that turns back on itself, as at
    /// the corners of a zigzag, does not pile dabs up there.
    public let evenCorners: Bool

    public init(_ stroke: BrushStroke, evenCorners: Bool = false) {
        self.stroke = stroke
        self.evenCorners = evenCorners
    }

    private func scale(_ pressure: Float, _ reach: Float) -> Float { 1 + (pressure - 1) * reach }

    private mutating func dab(_ sample: BrushSample) -> BrushDab {
        let radius = max(stroke.radius * scale(sample.pressure, stroke.pressureRadius), stroke.radius * 0.01)
        let result = BrushDab(position: sample.position, normal: sample.normal, radius: radius,
                              strength: stroke.strength * scale(sample.pressure, stroke.pressureStrength),
                              travel: count == 0 ? .zero : sample.position - last, index: count,
                              tilt: sample.tilt, rotation: sample.rotation)
        last = sample.position
        remaining = radius * stroke.spacing
        count += 1
        return result
    }

    /// Emit one dab directly at `sample` without spacing interpolation.
    /// Returns nil once `BrushStroke.maximumDabs` is reached.
    public mutating func single(_ sample: BrushSample) -> BrushDab? {
        previous = sample
        guard count < BrushStroke.maximumDabs else { return nil }
        return dab(sample)
    }

    /// The dabs one more sample adds. Stops adding at `BrushStroke.maximumDabs`.
    public mutating func add(_ sample: BrushSample) -> [BrushDab] {
        guard let from = previous else {
            previous = sample
            return [dab(sample)]
        }
        previous = sample
        if evenCorners { return chordDabs(from, sample) }
        let span = length(sample.position - from.position)
        var travelled: Float = 0, result: [BrushDab] = []
        while span > 0, travelled + remaining <= span, count < BrushStroke.maximumDabs {
            travelled += remaining
            let t = travelled / span
            let normal = from.normal.flatMap { a in sample.normal.map { normalized(mix(a, $0, t)) } }
            result.append(dab(BrushSample(mix(from.position, sample.position, t), normal: normal,
                                          pressure: from.pressure + (sample.pressure - from.pressure) * t,
                                          tilt: BrushSample.lerpTilt(from.tilt, sample.tilt, t),
                                          rotation: BrushSample.lerpRotation(from.rotation, sample.rotation, t))))
        }
        remaining -= span - travelled
        return result
    }

    /// Dabs where the segment leaves the circle of the spacing around the last dab.
    private mutating func chordDabs(_ from: BrushSample, _ sample: BrushSample) -> [BrushDab] {
        let d = sample.position - from.position, a = dot(d, d)
        var t: Float = 0, result: [BrushDab] = []
        guard a > 0 else { return result }
        while count < BrushStroke.maximumDabs, remaining > 0 {
            let f = from.position - last
            let b = dot(f, d), c = dot(f, f) - remaining * remaining, disc = b * b - a * c
            let exit = disc >= 0 ? (-b + disc.squareRoot()) / a : -Float.infinity
            let next: Float
            if c > 0, exit < t { next = t } else if exit > t { next = exit } else { break }
            guard next <= 1 else { break }
            t = next
            let normal = from.normal.flatMap { a in sample.normal.map { normalized(mix(a, $0, t)) } }
            result.append(dab(BrushSample(mix(from.position, sample.position, t), normal: normal,
                                          pressure: from.pressure + (sample.pressure - from.pressure) * t,
                                          tilt: BrushSample.lerpTilt(from.tilt, sample.tilt, t),
                                          rotation: BrushSample.lerpRotation(from.rotation, sample.rotation, t))))
        }
        return result
    }
}
