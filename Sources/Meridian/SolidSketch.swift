import Foundation

/// A single planar profile and one solid operation. Point coordinates and
/// snapping distances use unit. The generated polygons always use meters.
public struct SolidSketch: Codable, Sendable, Equatable {
    public enum Plane: String, Codable, Sendable, CaseIterable {
        case xy, xz, yz

        func place(_ p: V3) -> V3 {
            switch self {
            case .xy: p
            case .xz: V3(p.x, -p.z, p.y)
            case .yz: V3(p.z, p.x, p.y)
            }
        }
    }

    public enum Feature: String, Codable, Sendable, CaseIterable {
        case extrude, revolve, sweep
    }

    public struct Hole: Codable, Sendable, Equatable {
        public var center: Int
        public var radius: String

        public init(center: Int, radius: String) {
            self.center = center
            self.radius = radius
        }
    }

    public var plane: Plane
    public var unit: SketchUnit
    public var points: [V2]
    /// Default: all points in order except the center of a through-hole.
    public var path: [Int]?
    public var constraints: [SketchConstraint]
    public var feature: Feature
    /// Extrusion depth or sweep radius. Revolve takes an open (radius, height) contour.
    public var size: String?
    public var hole: Hole?
    public var segments: Int?

    public init(plane: Plane = .xy, unit: SketchUnit = .mm, points: [V2], path: [Int]? = nil,
                constraints: [SketchConstraint] = [], feature: Feature = .extrude, size: String? = nil,
                hole: Hole? = nil, segments: Int? = nil) {
        self.plane = plane
        self.unit = unit
        self.points = points
        self.path = path
        self.constraints = constraints
        self.feature = feature
        self.size = size
        self.hole = hole
        self.segments = segments
    }

    public var profileIndices: [Int] { path ?? points.indices.filter { $0 != hole?.center } }

    public static let bracket = SolidSketch(
        points: [V2(0, 0), V2(80, 0), V2(80, 20), V2(20, 20), V2(20, 60), V2(0, 60), V2(60, 10)],
        constraints: [
            .init(.fixed, [0]), .init(.horizontal, [0, 1]), .init(.vertical, [1, 2]),
            .init(.horizontal, [2, 3]), .init(.vertical, [3, 4]), .init(.horizontal, [4, 5]), .init(.vertical, [5, 0]),
            .init(.length, [0, 1], "80 mm"), .init(.length, [1, 2], "20 mm"),
            .init(.length, [4, 5], "20 mm"), .init(.length, [5, 0], "60 mm"), .init(.fixed, [6])
        ], size: "6 mm", hole: Hole(center: 6, radius: "5 mm"))

    public enum Snap: String, Codable, Sendable { case endpoint, midpoint, grid, none }

    /// Prefer the nearest piece of existing geometry, breaking ties in favor of
    /// an endpoint, then the grid. Snapping is a drafting aid, not a new lock.
    public func snap(_ point: V2, grid: Float, tolerance: Float, excluding: Int? = nil) throws -> (point: V2, target: Snap) {
        guard point.x.isFinite, point.y.isFinite, tolerance.isFinite, tolerance >= 0, grid.isFinite, grid > 0 else {
            throw ModelingError("Snap needs a finite position, positive grid spacing and nonnegative tolerance.")
        }
        let solved = try solve().points, ids = profileIndices
        guard ids.allSatisfy(solved.indices.contains), ids.count <= 64, excluding.map(solved.indices.contains) != false else {
            throw ModelingError("Invalid path or excluded snap point.")
        }
        var result = (point, Snap.none), best = tolerance
        func consider(_ p: V2, _ target: Snap) {
            let d = hypotf(p.x - point.x, p.y - point.y)
            if d < best || (d == best && result.1 == .none) { best = d; result = (p, target) }
        }
        for i in solved.indices where i != excluding { consider(solved[i], .endpoint) }
        for i in ids.indices where i > 0 || feature == .extrude {
            let a = ids[i == 0 ? ids.count - 1 : i - 1], b = ids[i]
            if a != excluding && b != excluding { consider((solved[a] + solved[b]) / 2, .midpoint) }
        }
        if result.1 == .none {
            let cell = point / grid
            consider(V2(cell.x.rounded(), cell.y.rounded()) * grid, .grid)
        }
        return result
    }

    func polygons() throws -> PolyMesh {
        let solved = try solve().points, ids = profileIndices, sides = segments ?? 64
        guard (12...256).contains(sides), (2...64).contains(ids.count), ids.allSatisfy(solved.indices.contains) else {
            throw ModelingError("Use 12…256 segments and a path of 2…64 valid point indices.")
        }
        var profile = ids.map { solved[$0] * Float(unit.meters) }
        guard hole == nil || feature == .extrude else { throw ModelingError("Through-holes require an extrusion.") }
        let result: PolyMesh
        switch feature {
        case .extrude:
            let depth = try featureSize()
            // Drafts may close by snapping the final point back to the first
            // or by making two separately dimensioned endpoints coincident.
            if profile.first == profile.last { profile.removeLast() }
            try ProjectedCorner.validate(profile.enumerated().map { i, p in
                ProjectedCorner(x: Double(p.x), y: Double(p.y), index: UInt32(i))
            })
            func loop(_ p: [V2]) -> Spline { Spline(.poly, points: p.map { SplinePoint(V3($0.x, $0.y, 0)) }, closed: true) }
            var loops = [loop(profile)]
            if let hole {
                guard solved.indices.contains(hole.center) else { throw ModelingError("Choose an existing point for the hole center.") }
                let center = solved[hole.center] * Float(unit.meters)
                let radius = Float(try unit.dimension(hole.radius) * unit.meters)
                guard radius > 0, PlanarLoop(profile.map { D2($0) }).winding(D2(center)) != 0 else {
                    throw ModelingError("A through-hole needs a positive radius and a center inside the profile.")
                }
                // Check the analytic circle, including the arcs between sampled vertices.
                for i in profile.indices {
                    let edge = profile[(i + 1) % profile.count] - profile[i], from = center - profile[i]
                    let t = min(1, max(0, (from * edge).sum() / (edge * edge).sum()))
                    let delta = from - edge * t
                    guard hypotf(delta.x, delta.y) > radius.nextUp else {
                        throw ModelingError("The through-hole touches or crosses profile edge \(i). Reduce its radius or move the center.")
                    }
                }
                let ring = (0..<sides).map { i -> V2 in
                    let a = Double(i) * 2 * Double.pi / Double(sides)
                    return center + V2(Float(cos(a)), Float(sin(a))) * radius
                }
                loops.append(loop(ring))
            }
            let curve = CurveShape(splines: loops, fill: CurveFill(rule: .evenOdd, depth: depth))
            result = try curve.polygons()
            // A tiny circle can fall below the planar fill's precision at a
            // distant origin. A closed disk would still pass an edge check.
            guard result.isClosed, result.eulerCharacteristic == (hole == nil ? 2 : 0) else {
                throw ModelingError("The extrusion lost part of its profile. Increase the smallest feature or draw closer to the origin.")
            }
        case .revolve:
            guard size == nil else { throw ModelingError("Revolve uses profile radii and takes no size.") }
            result = try PolyMesh(ShapeRecipe(kind: "lathe", segments: sides, profile: profile).primitive())
        case .sweep:
            let spine = profile.map { V3($0.x, $0.y, 0) }
            result = try PolyMesh(ShapeRecipe(kind: "sweep", radius: featureSize(), segments: sides, spine: spine).primitive())
        }
        if plane == .xy { return result }
        return try result.moving(result.positions.map(plane.place))
    }

    private func featureSize() throws -> Float {
        let value = try unit.dimension(size ?? "") * unit.meters
        guard (0.0001...1e6).contains(value) else {
            throw ModelingError("Use an extrusion depth or sweep radius of at least 0.1 mm and at most 1000000 m.")
        }
        return Float(value)
    }
}
