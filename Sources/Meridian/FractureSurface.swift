import Foundation

/// Immutable batches survive camera movement, rigid motion and material edits.
/// The cache stores geometry only, never world transforms or texture objects.
final class FractureCache {
    private struct Entry {
        let wall: Fracture?
        let fragment: FractureFragment?
        let scale: V3
        let uv: UVMapping?
        let mesh: FractureMesh
        let cost: Int
        var used: UInt64
    }

    private var entries: [String: Entry] = [:]
    private var vertices = 0
    private var clock: UInt64 = 0

    func remove(_ id: String) {
        if let entry = entries.removeValue(forKey: id) { vertices -= entry.cost }
    }

    func geometry(for entity: Entity) -> FractureMesh {
        let scale = entity.fragment?.wallScale ?? entity.scale
        clock &+= 1
        if let entry = entries[entity.id], entry.wall == entity.fracture, entry.fragment == entity.fragment,
           entry.scale == scale, entry.uv == entity.uv {
            entries[entity.id]?.used = clock
            return entry.mesh
        }
        remove(entity.id)
        let batch = FractureMesh(wall: entity.fracture, fragment: entity.fragment, scale: scale, uv: entity.uv)
        let cost = (batch.face?.vertices.count ?? 0) + (batch.core?.vertices.count ?? 0)
            + (batch.joint?.vertices.count ?? 0)
        while vertices + cost > 1_000_000 || entries.count >= 2048 {
            guard let oldest = entries.min(by: { $0.value.used < $1.value.used }) else { break }
            remove(oldest.key)
        }
        vertices += cost
        entries[entity.id] = Entry(wall: entity.fracture, fragment: entity.fragment, scale: scale,
                                   uv: entity.uv, mesh: batch, cost: cost, used: clock)
        return batch
    }
}

extension Game {
    /// Project the masonry fissure pattern into a box beam's two broad
    /// faces. The ID fixes the branches. Only irreversible wear grows them.
    /// Shaped Voronoi pieces already expose their authored cut-face materials.
    func crackedMembers() -> [String: [String]] {
        var members = [String: [String]]()
        for name in mechanisms.bondNames.sorted() {
            guard let link = mechanisms.joints[name], let wear = link.bondDamage,
                  wear.failed || wear.damage > 0.001 else { continue }
            for id in link.endpoints where entities[id]?.mesh == "cube" {
                members[id, default: []].append(name)
            }
        }
        return members
    }

    func appendBondCracks(_ names: [String], on entity: Entity, eye: D3, to output: inout [Draw]) {
        let scale = entity.visualScale
        let axis = scale.x < scale.y && scale.x < scale.z ? 0 : scale.y < scale.z ? 1 : 2
        let u = (axis + 1) % 3, v = (axis + 2) % 3
        let span = min(scale[u], scale[v]) * 0.66
        var marks = MeshBuilder(vertices: 180, triangles: 90)
        for name in names {
            guard let link = mechanisms.joints[name], let history = link.bondDamage else { continue }
            let severity = history.failed ? 1 : Float(history.damage)
            let anchor = link.a == entity.id ? link.frameA.position : link.frameB.position
            var centre = V3(anchor)
            for i in [u, v] {
                let bound = (scale[i] - span) * 0.5
                centre[i] = max(-bound, min(bound, centre[i]))
            }
            var across = V3.zero, rise = V3.zero
            across[u] = span / scale[u]
            rise[v] = span / scale[v]
            let salt = name.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xffff }
            for sign: Float in [-1, 1] {
                var origin = centre / scale
                origin[axis] = sign * (0.5 + min(0.003, 0.0005 / scale[axis]))
                let up = rise * sign
                marks.cracks(salt, stress: min(1, severity * 2), origin: origin - (across + up) * 0.5,
                              right: across, up: up)
            }
        }
        guard !marks.indices.isEmpty else { return }
        var beam = entity
        beam.uv = nil
        let mortar = Material(color: entity.color * 0.08, roughness: 1, albedo: MasonryFinish.maps.albedo)
        output.append(draw(beam, mesh: marks.build(), material: mortar, part: 1, eye: eye))
    }

    func fractureDraws(for entity: Entity, material: Material, eye: D3) -> [Draw] {
        let geometry = fractureCache.geometry(for: entity)
        guard let face = geometry.face else { return [] }
        var surface = material
        if surface.albedo == nil {
            surface.albedo = MasonryFinish.maps.albedo
            if surface.normalMap == nil { surface.normalMap = MasonryFinish.maps.normal }
        }
        // Projection was applied in the full wall's chart. The ordinary draw
        // helper now only needs to bake pitch/roll for tumbling debris.
        var instance = entity
        instance.uv = nil
        var result: [Draw] = []
        result.reserveCapacity(3)
        result.append(draw(instance, mesh: face, material: surface, part: 0, eye: eye))
        if let core = geometry.core {
            let broken = Material(color: material.color * V3(0.79, 0.73, 0.66) + V3(repeating: 0.08),
                                  roughness: 0.96, albedo: MasonryFinish.maps.albedo,
                                  normalMap: MasonryFinish.maps.normal)
            result.append(draw(instance, mesh: core, material: broken, part: 1, eye: eye))
        }
        if let joint = geometry.joint {
            let mortar = Material(color: material.color * 0.11, roughness: 1, albedo: MasonryFinish.maps.albedo)
            result.append(draw(instance, mesh: joint, material: mortar, part: 2, eye: eye))
        }
        return result
    }
}

/// Tileable mineral grain with correlated pigment, pores and relief. Authored
/// maps always win on the outer skin; exposed aggregate has its own UV chart.
private enum MasonryFinish {
    static let maps: (albedo: Texture2D, normal: Texture2D) = {
        let size = 128
        func index(_ x: Int, _ y: Int) -> Int { (y & (size - 1)) * size + (x & (size - 1)) }
        func noise(_ x: Int, _ y: Int, _ period: Int) -> Float {
            let i = x - x % period, j = y - y % period
            let tx = Float(x - i) / Float(period), ty = Float(y - j) / Float(period)
            let a = masonryNoise(index(i, j)), b = masonryNoise(index(i + period, j))
            let c = masonryNoise(index(i, j + period)), d = masonryNoise(index(i + period, j + period))
            let top = a + (b - a) * tx, bottom = c + (d - c) * tx
            return top + (bottom - top) * ty
        }
        var height = [Float](repeating: 0, count: size * size)
        var colors = [V4](repeating: .zero, count: height.count)
        for y in 0..<size {
            for x in 0..<size {
                let i = index(x, y)
                let grain = masonryNoise(i), chip = noise(x, y, 4), bed = noise(x, y, 16)
                let pit = grain < 0.06 ? Float(0.3) : 0
                let tone = 0.52 + grain * 0.23 + chip * 0.22 + bed * 0.17 - pit
                colors[i] = V4(tone, tone * (0.96 + bed * 0.06), tone * (0.91 + chip * 0.09), 1)
                height[i] = grain * 0.15 + chip * 0.37 + bed * 0.48 - pit
            }
        }
        var normals = [V4](repeating: .zero, count: height.count)
        for y in 0..<size {
            for x in 0..<size {
                let dx = height[index(x - 1, y)] - height[index(x + 1, y)]
                let dy = height[index(x, y - 1)] - height[index(x, y + 1)]
                let n = normalized(V3(dx, dy, 0.58)) * 0.5 + V3(repeating: 0.5)
                normals[index(x, y)] = V4(n, 1)
            }
        }
        return (try! Texture2D(width: size, height: size, pixels: colors),
                try! Texture2D(width: size, height: size, pixels: normals))
    }()
}
