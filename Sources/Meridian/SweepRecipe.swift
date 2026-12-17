import Foundation

/// The cross-section a sweep carries: a closed outline in metres, drawn as it
/// is seen looking back along the path, with x to the side and y up. A recipe
/// may list the corners, or ask for a regular polygon or a rectangle:
/// `{"sides": 24, "radius": 0.1}`, `{"sides": 6, "radii": [0.2, 0.1], "angle": 0.5}`,
/// `{"size": [0.4, 0.2], "round": 0.03}`.
public struct SweepProfile: Codable, Sendable, Equatable {
    public var points: [V2]

    public init(_ points: [V2]) { self.points = points }

    private enum Key: String, CodingKey, CaseIterable { case sides, radius, radii, size, round, angle }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        if let listed = try? decoder.singleValueContainer().decode([V2].self) {
            points = listed
            return
        }
        guard let c = try? decoder.container(keyedBy: Key.self) else {
            throw ModelingError("A profile is a list of [x, y] corners, or {sides, radius}, or {size, round}")
        }
        for key in try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue).sorted() where Key(rawValue: key) == nil {
            throw ModelingError("Unknown profile field \"\(key)\". A profile takes: \(Key.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        func read<T: Decodable>(_ key: Key) throws -> T? {
            do { return try c.decodeIfPresent(T.self, forKey: key) } catch {
                throw ModelingError("\(key.rawValue) on a profile has the wrong type")
            }
        }
        let angle: Float = try read(.angle) ?? 0, round: Float = try read(.round) ?? 0
        guard angle.isFinite, round.isFinite, round >= 0 else { throw ModelingError("A profile needs a finite angle and a round of zero or more") }
        if let size: V2 = try read(.size) {
            guard try read(.sides) as Int? == nil, try read(.radius) as Float? == nil, try read(.radii) as V2? == nil else {
                throw ModelingError("Give a profile either size or sides, not both")
            }
            guard size.x > 0, size.y > 0, size.x.isFinite, size.y.isFinite, round < min(size.x, size.y) / 2 else {
                throw ModelingError("A rectangle profile needs a positive size and a round under half its short side")
            }
            points = SweepProfile.rectangle(size, round: round)
        } else {
            guard let sides: Int = try read(.sides), (3...1024).contains(sides), round == 0 else {
                throw ModelingError("A polygon profile needs sides within 3...1024 and no round")
            }
            let radius: Float = try read(.radius) ?? 0.5
            let radii: V2 = try read(.radii) ?? V2(repeating: radius)
            guard radii.x > 0, radii.y > 0, radii.x.isFinite, radii.y.isFinite else { throw ModelingError("A polygon profile needs positive radii") }
            points = (0..<sides).map { V2(cosf(2 * .pi * Float($0) / Float(sides)), sinf(2 * .pi * Float($0) / Float(sides))) * radii }
        }
        if angle != 0 {
            let c = cosf(angle), s = sinf(angle)
            points = points.map { V2($0.x * c - $0.y * s, $0.x * s + $0.y * c) }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(points)
    }

    /// A rectangle about the origin, each corner cut into six facets when rounded.
    static func rectangle(_ size: V2, round: Float) -> [V2] {
        let half = size / 2
        guard round > 0 else { return [V2(half.x, -half.y), V2(half.x, half.y), V2(-half.x, half.y), V2(-half.x, -half.y)] }
        var points: [V2] = []
        for corner in 0..<4 {
            let sign = V2(corner == 0 || corner == 3 ? 1 : -1, corner < 2 ? 1 : -1)
            let centre = (half - round) * sign, start = Float(corner) * .pi / 2
            for k in 0...6 {
                let a = start + Float(k) * .pi / 12
                points.append(centre + V2(cosf(a), sinf(a)) * round)
            }
        }
        return points
    }
}

/// A profile carried along a path in space, or a loft through several
/// profiles. Lengths are metres and angles radians. The same recipe always
/// gives the same mesh.
public struct SweepRecipe: Codable, Sendable, Equatable {
    public static let maximumRings = 8192
    public static let maximumProfilePoints = 1024

    /// One profile, or several with the same number of corners to blend between along the path.
    public var profiles: [SweepProfile]
    /// Where each profile sits along the path, 0 at its start to 1 at its end. Evenly spread when absent.
    public var at: [Float]?
    /// The path. Ending on its first point makes a closed loop without caps.
    public var spine: [V3]
    /// Extra rings laid on a curve through each span of the spine, 0...64. Default 0: straight spans.
    public var smooth: Int?
    /// Round every corner of the spine with a circular arc of this radius in
    /// metres, shrunk where the spans beside it are too short. Not with `smooth`.
    public var fillet: Float?
    /// Size of the profile at each spine point, or two values for the start and the end. Default 1.
    public var scales: [Float]?
    /// Turn of the profile about the path from start to end.
    public var twist: Float?
    /// The way the profile's y axis leans at the start. Default up, or back along -Z for a vertical path.
    public var up: V3?
    /// Close the two ends of an open path. Default true.
    public var caps: Bool?
    /// Corners sharper than this many degrees shade as hard edges. Default 40.
    public var sharpAngle: Float?

    public init(profiles: [SweepProfile], spine: [V3], at: [Float]? = nil, smooth: Int? = nil, scales: [Float]? = nil,
                twist: Float? = nil, up: V3? = nil, caps: Bool? = nil, sharpAngle: Float? = nil) {
        self.profiles = profiles
        self.spine = spine
        self.at = at
        self.smooth = smooth
        self.scales = scales
        self.twist = twist
        self.up = up
        self.caps = caps
        self.sharpAngle = sharpAngle
    }
}

/// A built sweep and what it is made of.
public struct SweepBuild: Sendable {
    public var mesh: Mesh
    /// Cross-sections along the path, after smoothing.
    public var rings: Int
    /// Corners in each cross-section.
    public var profilePoints: Int
    public var closed, capped: Bool
    /// Length of the path in metres.
    public var length: Float
}

extension SweepRecipe {
    /// The profiles as checked outlines wound anticlockwise, all with one corner count.
    func outlines() throws -> [[SIMD2<Double>]] {
        guard (1...64).contains(profiles.count) else { throw ModelingError("A sweep needs 1...64 profiles") }
        let count = profiles[0].points.count
        guard (3...SweepRecipe.maximumProfilePoints).contains(count) else {
            throw ModelingError("A profile needs 3...\(SweepRecipe.maximumProfilePoints) corners")
        }
        var outlines: [[SIMD2<Double>]] = [], turning = 0.0
        for (k, profile) in profiles.enumerated() {
            guard profile.points.count == count else {
                throw ModelingError("Profile \(k) has \(profile.points.count) corners and profile 0 has \(count). Profiles to blend need the same number, in the same order")
            }
            guard profile.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 1e4 && abs($0.y) <= 1e4 }) else {
                throw ModelingError("Profile \(k) has a corner that is not within ±10000 metres")
            }
            let points = profile.points.map { SIMD2<Double>(Double($0.x), Double($0.y)) }
            do {
                try ProjectedCorner.validate(points.enumerated().map { ProjectedCorner(x: $1.x, y: $1.y, index: UInt32($0)) })
            } catch {
                throw ModelingError("Profile \(k) is not a simple outline: \(error.description)")
            }
            var area = 0.0
            for i in 0..<count { let a = points[i], b = points[(i + 1) % count]; area += a.x * b.y - a.y * b.x }
            guard abs(area) > 1e-12, turning == 0 || (area > 0) == (turning > 0) else {
                throw ModelingError(abs(area) > 1e-12 ? "Profile \(k) winds the other way round from profile 0" : "Profile \(k) encloses no area")
            }
            turning = area
            // Keep corner 0 first so profiles stay matched corner for corner.
            outlines.append(area > 0 ? points : [points[0]] + points.dropFirst().reversed())
        }
        return outlines
    }

    /// Where each profile sits along the path.
    func stations() throws -> [Double] {
        let count = profiles.count
        guard let at else { return (0..<count).map { count == 1 ? 0 : Double($0) / Double(count - 1) } }
        guard at.count == count, at.allSatisfy({ (0...1).contains($0) }), zip(at, at.dropFirst()).allSatisfy({ $0 < $1 }) else {
            throw ModelingError("at needs one rising value within 0...1 for each profile")
        }
        return at.map(Double.init)
    }
}
