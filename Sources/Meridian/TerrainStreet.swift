import Foundation

/// A bake into ordinary scene modules. The route stays independently editable.
public struct TerrainStreet: Sendable {
    public enum Side: String, Codable, CaseIterable, Sendable { case left, right, both }
    public var name: String
    public var route: Int
    public var side: Side
    public var spacing, setback: Double
    public var seed: Int
    /// Optional registered static mesh or model, with local +Z facing the street.
    public var source: String?

    public init(name: String, route: Int, side: Side = .both, spacing: Double = 12,
                setback: Double = 2, seed: Int = 1, source: String? = nil) {
        self.name = name
        self.route = route
        self.side = side
        self.spacing = spacing
        self.setback = setback
        self.seed = seed
        self.source = source
    }
}

extension Game {
    /// Sample at fixed stations in plan metres. Reject whole lots, never slide
    /// later stations or consume a different random sequence after a rejection.
    @discardableResult public func placeStreet(_ layout: TerrainStreet) throws -> [String] {
        guard let terrain else { throw WorldEditError.noTerrain }
        func fault(_ message: String) -> SceneError { .invalidEntity(layout.name, reason: message) }
        guard !layout.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (6...128).contains(layout.spacing), (0...64).contains(layout.setback),
              (0...Int(Int32.max)).contains(layout.seed) else {
            throw fault("use a street name, spacing 6...128 m, setback 0...64 m and seed 0...2147483647")
        }
        guard let route = terrain.grade(at: layout.route) else {
            throw fault("select a road or river in terrainEdits by its zero-based index")
        }
        let halfWidth = terrain.edits[layout.route].radius
        var asset: (String, D3, Double)?
        if let key = layout.source {
            var meshes = model(key)?.parts.map(\.mesh) ?? []
            if let mesh = mesh(key) { meshes.append(mesh) }
            guard let first = meshes.first else { throw SceneError.missingAsset(key) }
            var low = first.bounds.low, high = first.bounds.high
            for mesh in meshes.dropFirst() {
                low = pointwiseMin(low, mesh.bounds.low)
                high = pointwiseMax(high, mesh.bounds.high)
            }
            let size = high - low, span = Double(max(size.x, size.z))
            guard span > 0, size.y > 0 else { throw fault("the source needs a horizontal extent and height") }
            asset = (key, D3(V3((low.x + high.x) * 0.5, low.y, (low.z + high.z) * 0.5)), span)
        }
        let length = route.path.total
        let count = Int(length / layout.spacing)
        guard count <= 128 else { throw fault("increase spacing to sample at most 128 stations per bake") }
        var lots = [TerrainEdit](), buildings = [Entity](), roots = [String]()
        for station in 0..<count {
            let s = (Double(station) + 0.5) * layout.spacing
            let p = route.path.point(at: s)
            let tangent = route.path.point(at: s + 0.5) - route.path.point(at: s - 0.5)
            let norm = hypot(tangent.x, tangent.z)
            guard norm > 0.01 else { continue }
            let right = SIMD2(-tangent.z, tangent.x) / norm
            for sign in [-1.0, 1.0] {
                if (layout.side == .left && sign > 0) || (layout.side == .right && sign < 0) { continue }
                let slot = station * 2 + (sign < 0 ? 1 : 2)
                var rng = SceneryRandom(UInt32(layout.seed) &+ UInt32(slot) &* 0x9e3779b9)
                let width = min(layout.spacing * 0.68, 5.2 + Double(rng.unit()) * 1.7)
                let depth = min(width, 4.4 + Double(rng.unit()) * 1.5)
                let radius = hypot(width, depth) / 2 + 0.65
                let front = -sign * right
                let across = SIMD2(front.y, -front.x)
                let site = route.origin + SIMD2(p.x, p.z) - front * (halfWidth + radius + layout.setback)
                guard terrain.hasRoom(at: site, radius: radius),
                      !lots.contains(where: { $0.intersects(x: site.x, z: site.y, half: 0, padding: radius) }) else { continue }
                var low = Double.infinity, high = -Double.infinity
                for u in [-0.5, 0, 0.5] {
                    for v in [-0.5, 0, 0.5] {
                        let q = site + across * (width * u) + front * (depth * v)
                        let y = terrain.height(x: q.x, z: q.y)
                        low = min(low, y)
                        high = max(high, y)
                    }
                }
                guard low > (environment.ocean?.level ?? 0), high - low < 1.6 else { continue }
                let id = "\(layout.name) \(slot)"
                let yaw = Float(atan2(-front.x, front.y))
                let floor = high + 0.08
                guard abs(site.x) <= 1e13, abs(site.y) <= 1e13 else { continue }
                let pad = floor - low + 0.18
                let root = Entity(id: id, position: D3(site.x, floor - pad * 0.5, site.y),
                                  scale: V3(Float(width), Float(pad), Float(depth)), yaw: yaw,
                                  color: V3(0.24, 0.22, 0.19), solid: true, surface: .stone)
                roots.append(id)
                lots.append(TerrainEdit(center: site, radius: radius, mode: .exclude, value: 1, falloff: 0))
                buildings.append(root)
                if let (key, anchor, span) = asset {
                    let scale = min(width, depth) / span
                    let offset = D3(0, pad * 0.5, 0) - anchor * scale
                    buildings.append(Entity(id: id + " Model", mesh: key, position: offset / D3(root.scale),
                                            scale: V3(repeating: Float(scale)) / root.scale, parent: id,
                                            body: Body(kind: .kinematic, shape: .mesh)))
                } else {
                    buildings += Self.shop(on: root, rng: &rng)
                }
            }
        }
        guard !roots.isEmpty else { throw fault("no dry, open lots fit this route. Check setbacks, spacing, exclusions and slope") }
        guard !buildings.contains(where: { entities[$0.id] != nil }) else {
            throw fault("street IDs would replace existing entities. Use a different name")
        }
        guard TerrainEdit.count(in: terrainEdits) + lots.count <= TerrainEdit.maximumCount else { throw WorldEditError.historyFull }
        var inserted = [String]()
        do {
            for part in buildings {
                try upsert(part)
                inserted.append(part.id)
            }
            try replaceTerrainEdits(terrainEdits + lots)
        } catch {
            for id in inserted.reversed() { remove(id) }
            throw error
        }
        return roots
    }

    private static func shop(on root: Entity, rng: inout SceneryRandom) -> [Entity] {
        let walls = [V3(0.65, 0.33, 0.17), V3(0.73, 0.68, 0.52), V3(0.12, 0.31, 0.34), V3(0.34, 0.45, 0.40)]
        let wall = walls[Int(rng.unit() * Float(walls.count))]
        let trim = V3(0.79, 0.72, 0.56), slate = V3(0.058, 0.087, 0.12)
        let w = root.scale.x, d = root.scale.z, h: Float = rng.unit() < 0.45 ? 6.5 : 3.65
        var parts = [Entity]()
        func module(_ name: String, _ p: V3, _ size: V3, _ color: V3, solid: Bool = false,
                    pitch: Float? = nil, emission: V3 = .zero) {
            let local = (p + V3(0, root.scale.y / 2, 0)) / root.scale
            parts.append(Entity(id: root.id + " " + name, position: D3(local), scale: size / root.scale,
                                color: color, emission: emission, parent: root.id, solid: solid, pitch: pitch))
        }
        let face = d * 0.5
        module("Facade", V3(0, h / 2, 0), V3(w, h, d), wall, solid: true)
        module("Cornice", V3(0, h, 0), V3(w + 0.35, 0.25, d + 0.28), trim)
        module("Roof", V3(0, h + 0.25, 0), V3(w + 0.42, 0.31, d + 0.4), slate)
        module("Chimney", V3(w * 0.29, h + 0.65, -1), V3(0.54, 1.32, 0.62), wall)
        module("Door", V3(-w * 0.28, 1.17, face), V3(1.08, 2.34, 0.15), slate)
        module("Awning", V3(0, 2.72, face + 0.54), V3(w - 0.35, 0.12, 1.34), trim, pitch: 0.23)
        let light = V3(0.46, 0.23, 0.06) * (0.3 + rng.unit())
        module("Window", V3(w * 0.17, 1.55, face), V3(w * 0.42, 1.38, 0.12), slate, emission: light)
        module("Mullion", V3(w * 0.17, 1.55, face + 0.08), V3(0.09, 1.45, 0.1), trim)
        if h > 5 {
            for i in -1...1 {
                module("Upper \(i + 2)", V3(Float(i) * w * 0.3, 4.7, face),
                       V3(w * 0.16, 1.58, 0.12), slate, emission: light * 0.57)
            }
        }
        return parts
    }
}
