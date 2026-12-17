#if os(macOS)
import Foundation
import Meridian

enum SnapTarget: String, CaseIterable, Identifiable, Hashable {
    case grid = "Grid", vertex = "Vertex", edge = "Edge midpoint", face = "Face", bounds = "Object bounds"
    case terrain = "Terrain"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .grid: "grid"
        case .vertex: "circle.circle"
        case .edge: "line.diagonal"
        case .face: "square.on.square.dashed"
        case .bounds: "cube.transparent"
        case .terrain: "mountain.2"
        }
    }
}

struct SnapSettings: Equatable {
    /// Increment snapping for move, rotate and scale. Shift inverts it during a drag.
    var increments = false
    var move = 0.25
    var rotateDegrees = 15.0
    var scale = 0.1
    var grid = 1.0
    /// Element snapping for move. Empty disables it.
    var targets = Set<SnapTarget>()
    var alignToNormal = false
    /// Screen distance, in points, within which a vertex, edge or bounds point attracts.
    var radius: Float = 14
}

struct SnapHit: Equatable {
    let kind: SnapTarget
    let point: D3
    var normal: D3?
}

/// World-space geometry of the objects that stay still during a move, gathered once per drag.
/// Each query projects candidates through `ViewRays`, so the maths is independent of AppKit.
struct SnapScene {
    struct Shape {
        let id: String
        let points: [D3]
        let triangles: [UInt32]
        let low, high: D3
        var center: D3 { (low + high) / 2 }
        var radius: Double { ((high - low) * (high - low)).sum().squareRoot() / 2 }
    }

    /// Bound the per-query work on dense imported meshes.
    static let vertexBudget = 60_000
    var shapes: [Shape]
    var terrain: ((V2) -> D3?)?

    init(shapes: [Shape], terrain: ((V2) -> D3?)? = nil) {
        self.shapes = shapes
        self.terrain = terrain
    }

    /// Every visible object except `excluding` and its descendants.
    init(game: Game, excluding moving: Set<String>, pickable: (String) -> Bool) {
        var shapes = [Shape]()
        for (id, entity) in game.entities where pickable(id) && !Self.moves(id, moving, game.entities) {
            guard let pose = Pose.world(id, in: game.entities) else { continue }
            let meshes = game.mesh(entity.mesh).map { [$0] } ?? game.model(entity.mesh)?.parts.map(\.mesh) ?? []
            guard !meshes.isEmpty else { continue }
            var points = [D3](), triangles = [UInt32]()
            for mesh in meshes {
                let base = UInt32(points.count)
                let world = mesh.vertices.map { pose.position + pose.rotation(D3($0.position) * pose.scale) }
                points.append(contentsOf: world)
                triangles.append(contentsOf: mesh.indices.map { $0 + base })
            }
            guard let first = points.first else { continue }
            let low = points.reduce(first) { pointwiseMin($0, $1) }, high = points.reduce(first) { pointwiseMax($0, $1) }
            shapes.append(Shape(id: id, points: points, triangles: triangles, low: low, high: high))
        }
        self.shapes = shapes.sorted { $0.id < $1.id }
    }

    private static func moves(_ id: String, _ moving: Set<String>, _ entities: [String: Entity]) -> Bool {
        var key: String? = id, depth = 0
        while let current = key, depth < 64 {
            if moving.contains(current) { return true }
            key = entities[current]?.parent
            depth += 1
        }
        return false
    }

    /// The best snap under `cursor` for the enabled targets, or nil.
    /// Point targets win inside the radius; surfaces and the grid are fallbacks.
    func query(_ cursor: V2, view: ViewRays, settings: SnapSettings, plane: (point: D3, normal: D3)) -> SnapHit? {
        let targets = settings.targets
        let near = shapes.filter { shape in
            guard let c = view.project(shape.center) else { return false }
            let d = c - cursor
            let reach = Float(shape.radius) * 0.5 * view.size.y / tanf(view.camera.fovY * 0.5)
                / max(0.1, dot(V3(shape.center - view.camera.position), view.camera.forward))
            return (d.x * d.x + d.y * d.y).squareRoot() <= reach + settings.radius
        }
        var best: (hit: SnapHit, distance: Float)?
        func consider(_ point: D3, _ kind: SnapTarget) {
            guard let p = view.project(point) else { return }
            let d = ((p - cursor).x * (p - cursor).x + (p - cursor).y * (p - cursor).y).squareRoot()
            if d <= settings.radius, d < best?.distance ?? .infinity { best = (SnapHit(kind: kind, point: point), d) }
        }
        var budget = Self.vertexBudget
        for shape in near where budget > 0 {
            if targets.contains(.vertex) {
                for p in shape.points.prefix(budget) { consider(p, .vertex) }
                budget -= shape.points.count
            }
            if targets.contains(.edge) {
                var i = 0
                while i + 2 < shape.triangles.count && budget > 0 {
                    for (a, b) in [(0, 1), (1, 2), (2, 0)] {
                        consider((shape.points[Int(shape.triangles[i + a])] + shape.points[Int(shape.triangles[i + b])]) / 2, .edge)
                    }
                    i += 3
                    budget -= 3
                }
            }
            if targets.contains(.bounds) {
                for corner in Self.boundsPoints(low: shape.low, high: shape.high) { consider(corner, .bounds) }
            }
        }
        if let best { return best.hit }
        if targets.contains(.face), let hit = raycast(view.ray(cursor), from: view.camera.position, among: near) {
            return SnapHit(kind: .face, point: hit.point, normal: hit.normal)
        }
        if targets.contains(.terrain), let point = terrain?(cursor / view.size) {
            return SnapHit(kind: .terrain, point: point, normal: D3(0, 1, 0))
        }
        if targets.contains(.grid) {
            let d = view.ray(cursor), denominator = (d * plane.normal).sum()
            guard abs(denominator) > 1e-4 else { return nil }
            let t = ((plane.point - view.camera.position) * plane.normal).sum() / denominator
            guard t > 0 else { return nil }
            return SnapHit(kind: .grid, point: Self.grid(view.camera.position + d * t, step: settings.grid))
        }
        return nil
    }

    static func grid(_ point: D3, step: Double) -> D3 {
        D3(Increment.round(point.x, step: step), Increment.round(point.y, step: step), Increment.round(point.z, step: step))
    }

    /// Corners, face centers and the center of an axis-aligned box.
    static func boundsPoints(low: D3, high: D3) -> [D3] {
        let mid = (low + high) / 2
        var result = [mid]
        for x in [low.x, high.x] { for y in [low.y, high.y] { for z in [low.z, high.z] { result.append(D3(x, y, z)) } } }
        for axis in 0..<3 {
            for end in [low[axis], high[axis]] { var p = mid; p[axis] = end; result.append(p) }
        }
        return result
    }

    /// Nearest double-sided triangle hit along a ray (Möller–Trumbore).
    func raycast(_ direction: D3, from origin: D3, among candidates: [Shape]? = nil) -> (point: D3, normal: D3)? {
        var nearest: (t: Double, normal: D3)?
        for shape in candidates ?? shapes {
            var i = 0
            while i + 2 < shape.triangles.count {
                let a = shape.points[Int(shape.triangles[i])], b = shape.points[Int(shape.triangles[i + 1])]
                let c = shape.points[Int(shape.triangles[i + 2])]
                i += 3
                let e1 = b - a, e2 = c - a
                let p = crossD(direction, e2), det = (e1 * p).sum()
                guard abs(det) > 1e-12 else { continue }
                let s = origin - a, u = (s * p).sum() / det
                guard u >= 0, u <= 1 else { continue }
                let q = crossD(s, e1), v = (direction * q).sum() / det
                guard v >= 0, u + v <= 1 else { continue }
                let t = (e2 * q).sum() / det
                guard t > 1e-6, t < nearest?.t ?? .infinity else { continue }
                var n = crossD(e1, e2)
                n /= max(1e-12, (n * n).sum().squareRoot())
                if (n * direction).sum() > 0 { n = -n }
                nearest = (t, n)
            }
        }
        return nearest.map { (origin + direction * $0.t, $0.normal) }
    }
}

func crossD(_ a: D3, _ b: D3) -> D3 { D3(a.y*b.z - a.z*b.y, a.z*b.x - a.x*b.z, a.x*b.y - a.y*b.x) }

extension Pose {
    /// Turn the pose so its local +Y follows `normal`, keeping its heading as far as possible.
    func aligned(to normal: D3) -> Pose {
        var copy = self
        copy.rotation = Mat3.aligning(rotation.y, to: normal / max(1e-12, (normal * normal).sum().squareRoot())) * rotation
        return copy
    }
}
#endif
