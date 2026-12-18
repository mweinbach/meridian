import Foundation

/// How a Bézier point's handles are found. The names follow the animation
/// curves' `HandleMode`: `auto` follows the neighbouring points, `vector`
/// points each handle a third of the way to its neighbour (a corner),
/// `aligned` keeps both handles on one line with the out handle leading,
/// and `free` keeps both as authored.
public enum SplineHandle: String, Codable, Sendable, CaseIterable {
    case auto, vector, aligned, free
}

/// One point of a spline. Handles are offsets from the point in meters and
/// only matter on Bézier splines with `aligned` or `free` handles. `radius`
/// scales a bevel at this point, `tilt` turns it about the curve in radians,
/// and `weight` pulls a NURBS curve toward the point.
///
/// A point with nothing but a position is written `[x, y, z]` (or `[x, y]`
/// in the XY plane). A point that gives `in` or `out` without a `handle`
/// has free handles.
public struct SplinePoint: Codable, Sendable, Equatable {
    public var position: V3
    public var handleIn, handleOut: V3?
    public var handle: SplineHandle?
    public var radius: Float?
    public var tilt: Float?
    public var weight: Float?

    public init(_ position: V3, in handleIn: V3? = nil, out handleOut: V3? = nil, handle: SplineHandle? = nil,
                radius: Float? = nil, tilt: Float? = nil, weight: Float? = nil) {
        self.position = position
        self.handleIn = handleIn
        self.handleOut = handleOut
        self.handle = handle
        self.radius = radius
        self.tilt = tilt
        self.weight = weight
    }

    /// The handle kind in effect: free when handles were given without one, otherwise auto.
    public var kind: SplineHandle { handle ?? (handleIn != nil || handleOut != nil ? .free : .auto) }

    private enum Key: String, CodingKey, CaseIterable { case position, `in`, out, handle, radius, tilt, weight }

    public init(from decoder: Decoder) throws {
        if let list = try? decoder.singleValueContainer().decode([Float].self) {
            guard list.count == 2 || list.count == 3 else { throw ModelingError("A spline point is [x, y] or [x, y, z]") }
            self.init(V3(list[0], list[1], list.count == 3 ? list[2] : 0))
            return
        }
        let c = try decoder.container(keyedBy: Key.self)
        func vector(_ key: Key) throws -> V3? {
            guard let list = try c.decodeIfPresent([Float].self, forKey: key) else { return nil }
            guard list.count == 2 || list.count == 3 else { throw ModelingError("Spline point \(key.rawValue) is [x, y] or [x, y, z]") }
            return V3(list[0], list[1], list.count == 3 ? list[2] : 0)
        }
        guard let position = try vector(.position) else { throw ModelingError("A spline point needs a position") }
        self.init(position, in: try vector(.in), out: try vector(.out),
                  handle: try c.decodeIfPresent(SplineHandle.self, forKey: .handle),
                  radius: try c.decodeIfPresent(Float.self, forKey: .radius),
                  tilt: try c.decodeIfPresent(Float.self, forKey: .tilt),
                  weight: try c.decodeIfPresent(Float.self, forKey: .weight))
    }

    public func encode(to encoder: Encoder) throws {
        if handleIn == nil, handleOut == nil, handle == nil, radius == nil, tilt == nil, weight == nil {
            var c = encoder.singleValueContainer()
            try c.encode([position.x, position.y, position.z])
            return
        }
        var c = encoder.container(keyedBy: Key.self)
        try c.encode([position.x, position.y, position.z], forKey: .position)
        if let handleIn { try c.encode([handleIn.x, handleIn.y, handleIn.z], forKey: .in) }
        if let handleOut { try c.encode([handleOut.x, handleOut.y, handleOut.z], forKey: .out) }
        try c.encodeIfPresent(handle, forKey: .handle)
        try c.encodeIfPresent(radius, forKey: .radius)
        try c.encodeIfPresent(tilt, forKey: .tilt)
        try c.encodeIfPresent(weight, forKey: .weight)
    }
}

/// An editable curve: a run of points joined as cubic Bézier spans, as a
/// NURBS curve of the given order, or as straight lines. Lengths are meters.
/// Splines are values: every edit returns a new, checked spline.
public struct Spline: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case bezier, nurbs, poly }
    /// How a NURBS curve's knots are spaced. Clamped curves start and end on their end points.
    public enum Knots: String, Codable, Sendable, CaseIterable { case clamped, uniform }

    public static let maximumPoints = 16384
    public static let coordinateLimit: Float = 1_000_000

    public var kind: Kind?
    public var points: [SplinePoint]
    public var closed: Bool?
    /// NURBS order (degree plus one), 2...6. Default 4, cubic.
    public var order: Int?
    public var knots: Knots?

    public init(_ kind: Kind = .bezier, points: [SplinePoint], closed: Bool = false, order: Int? = nil, knots: Knots? = nil) {
        self.kind = kind == .bezier ? nil : kind
        self.points = points
        self.closed = closed ? true : nil
        self.order = order
        self.knots = knots
    }

    public var type: Kind { kind ?? .bezier }
    public var isClosed: Bool { closed ?? false }
    public var degree: Int { (order ?? 4) - 1 }

    /// The first reason this spline cannot be evaluated, phrased for an author; nil when it is fine.
    public var problem: String? {
        let minimum = isClosed ? 3 : 2
        guard (minimum...Self.maximumPoints).contains(points.count) else {
            return "needs \(minimum)...\(Self.maximumPoints) points\(isClosed ? " when closed" : "")"
        }
        if type != .nurbs, order != nil || knots != nil { return "order and knots belong to NURBS splines" }
        if type == .nurbs {
            guard (2...6).contains(order ?? 4) else { return "NURBS order must be 2...6" }
            guard (order ?? 4) <= points.count else { return "NURBS order \(order ?? 4) needs at least that many points" }
        }
        let limit = Self.coordinateLimit
        func finite(_ v: V3?, bound: Float) -> Bool {
            guard let v else { return true }
            return (0..<3).allSatisfy { v[$0].isFinite && abs(v[$0]) <= bound }
        }
        for (i, p) in points.enumerated() {
            guard finite(p.position, bound: limit) else { return "point \(i) must be finite and within ±\(Int(limit)) meters" }
            guard finite(p.handleIn, bound: limit), finite(p.handleOut, bound: limit) else {
                return "point \(i) handles must be finite and within ±\(Int(limit)) meters"
            }
            if let r = p.radius, !(r.isFinite && (0...1_000_000).contains(r)) { return "point \(i) radius must be 0...1000000" }
            if let t = p.tilt, !(t.isFinite && abs(t) <= 1000) { return "point \(i) tilt must be within ±1000 radians" }
            if let w = p.weight, !(w.isFinite && (0.0001...10000).contains(w)) { return "point \(i) weight must be 0.0001...10000" }
            if type != .bezier, p.handle != nil || p.handleIn != nil || p.handleOut != nil {
                return "point \(i) has handles, which only Bézier splines use"
            }
            if type != .nurbs, p.weight != nil { return "point \(i) has a weight, which only NURBS splines use" }
        }
        if type != .nurbs, let i = points.indices.dropLast().first(where: { points[$0].position == points[$0 + 1].position }) {
            return "points \(i) and \(i + 1) are at the same place"
        }
        if isClosed, type != .nurbs, points[0].position == points[points.count - 1].position {
            return "a closed spline should not repeat its first point at the end"
        }
        return nil
    }

    public func validate(_ label: String = "Spline") throws {
        if let problem { throw ModelingError("\(label) \(problem)") }
    }

    public static func validate(_ splines: [Spline], label: String = "Spline") throws {
        guard splines.count <= 4096 else { throw ModelingError("Expected at most 4096 splines") }
        guard splines.reduce(0, { $0 + $1.points.count }) <= 262_144 else { throw ModelingError("Expected at most 262144 spline points in all") }
        for (i, spline) in splines.enumerated() { try spline.validate("\(label) \(i)") }
    }
}

// MARK: Bézier handles

extension Spline {
    /// The neighbour of point `i` in direction `step`, wrapping on a closed spline.
    func neighbour(_ i: Int, _ step: Int) -> Int? {
        let j = i + step
        if points.indices.contains(j) { return j }
        return isClosed ? (j + points.count) % points.count : nil
    }

    /// A point's effective handles after applying its kind, as offsets from the point.
    /// Poly and NURBS splines report vector handles.
    public func handles(at i: Int) -> (in: V3, out: V3) {
        let p = points[i].position
        let before = neighbour(i, -1).map { points[$0].position }, after = neighbour(i, 1).map { points[$0].position }
        func vector() -> (V3, V3) {
            ((before.map { ($0 - p) / 3 }) ?? .zero, (after.map { ($0 - p) / 3 }) ?? .zero)
        }
        func automatic() -> (V3, V3) {
            switch (before, after) {
            case let (b?, a?):
                // Catmull-Rom direction; each handle is its own span over 2.5614, which rounds four points
                // into a circle within 0.03% (handles of 0.5523 r), as Blender's auto handles do.
                let lb = length(p - b), la = length(a - p)
                let direction = normalized(normalized(a - p) * lb + normalized(p - b) * la)
                return (-direction * (lb / 2.5614), direction * (la / 2.5614))
            case let (b?, nil):
                // An end leans toward the curve's last turn, like a parabola through the end span.
                let c = neighbour(i, -2).map { points[$0].position }
                let toward = c.map { normalized(normalized(p - b) * 2 - normalized(b - $0)) } ?? normalized(p - b)
                return (-toward * (length(p - b) / 3), .zero)
            case let (nil, a?):
                let c = neighbour(i, 2).map { points[$0].position }
                let toward = c.map { normalized(normalized(a - p) * 2 - normalized($0 - a)) } ?? normalized(a - p)
                return (.zero, toward * (length(a - p) / 3))
            default: return (.zero, .zero)
            }
        }
        guard type == .bezier else { return vector() }
        let point = points[i]
        switch point.kind {
        case .vector: return vector()
        case .auto: return automatic()
        case .free:
            let fallback = automatic()
            return (point.handleIn ?? fallback.0, point.handleOut ?? fallback.1)
        case .aligned:
            let fallback = automatic()
            let incoming = point.handleIn ?? fallback.0, outgoing = point.handleOut ?? fallback.1
            let lengthIn = length(incoming), lengthOut = length(outgoing)
            if lengthOut > 0 { return (-outgoing * (lengthIn / lengthOut), outgoing) }
            return (incoming, outgoing)
        }
    }

    /// Whether the curve turns sharply at point `i`: its handles do not leave along one line.
    public func isCorner(_ i: Int) -> Bool {
        guard isClosed || (i > 0 && i < points.count - 1) else { return false }
        if type == .poly || (type == .nurbs && degree == 1) { return true }
        if type == .nurbs { return false }
        let (a, b) = handles(at: i)
        let la = length(a), lb = length(b)
        guard la > 0, lb > 0 else { return true }
        return dot(a, b) / (la * lb) > -0.9999
    }
}
