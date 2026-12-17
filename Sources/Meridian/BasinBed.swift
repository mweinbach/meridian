import Foundation

extension Game {
    /// Only static surfaces can be baked into a one-height-per-cell bed.
    /// The user chooses the set explicitly so an overhead bridge or
    /// a decorative object does not silently dam the channel.
    public var basinBedSources: [String] {
        orderedIDs.filter { id in
            var node = entities[id]
            while let e = node {
                if e.hidden == true || e.isFluid || e.moves || e.body?.kind == .dynamic || e.body?.kind == .trigger ||
                    e.cloth != nil || e.garment != nil || e.hair != nil || e.animation != nil || e.clips != nil ||
                    e.joint != nil || e.retarget != nil || e.fracture != nil || e.fragment != nil ||
                    e.id == avatar?.entity || slides[e.id] != nil || routes[e.id] != nil {
                    return false
                }
                node = e.parent.flatMap { entities[$0] }
            }
            return true
        }
    }

    /// Rasterize the full source triangles in the basin's local XZ plane.
    /// Keep the highest hit for each column. Terrain is optional, and gaps
    /// fall back to a flat bed at local Y = 0. Manual patches apply last.
    public func bakeBasinBed(_ id: String, from sources: [String], terrain includeTerrain: Bool) throws {
        guard var tank = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist") }
        guard var settings = tank.basin else { throw SceneError.invalidEntity(id, reason: "has no basin whose bed could be baked") }
        guard includeTerrain || !sources.isEmpty else { throw SceneError.invalidEntity(id, reason: "baking a basin bed needs terrain, sources or both") }
        guard !includeTerrain || terrainEnabled else { throw SceneError.invalidEntity(id, reason: "the scene has no terrain to bake into the basin bed") }
        let allowed = Set(basinBedSources)
        let frame = Basis(tank)
        var bed = Array(repeating: -Float.infinity, count: settings.columns * settings.rows)
        if includeTerrain {
            for z in 0..<settings.rows {
                for x in 0..<settings.columns {
                    let p = settings.center(column: x, row: z)
                    let world = frame.rotate(D3(Double(p.x), 0, Double(p.y))) + tank.position
                    if let h = groundHeight(x: world.x, z: world.z) {
                        bed[z * settings.columns + x] = Float(h - tank.position.y)
                    }
                }
            }
        }
        for source in Set(sources).sorted() {
            guard allowed.contains(source), var e = worldEntity(source) else {
                throw SceneError.invalidEntity(source, reason: entities[source] == nil ? "does not exist, so it cannot shape a basin bed"
                    : "cannot shape a basin bed: a source must be a visible, still surface, not a fluid, a dynamic body, a trigger, an animated or deforming entity, or the avatar")
            }
            // Projection only needs positions. Avoid re-charting a dense
            // model or including its camera-dependent raster reductions.
            e.uv = nil
            for draw in draws(for: e, eye: tank.position) {
                try settings.rasterize(draw, basis: frame, into: &bed)
            }
        }
        for i in bed.indices where bed[i] == -.infinity { bed[i] = 0 }
        settings.bed = bed
        tank.basin = settings
        try upsert(tank)
    }
}

private extension BasinSettings {
    func rasterize(_ draw: Draw, basis: Basis, into heights: inout [Float]) throws {
        let axisX = V3(basis.x), axisZ = V3(basis.z)
        let center = V2(Float(columns - 1), Float(rows - 1)) * 0.5
        func project(_ p: V3) -> V3 {
            let q = draw.transform(p)
            let grid = V2(dot(q,axisX), dot(q,axisZ)) / cellSize + center
            return V3(grid.x, grid.y, q.y)
        }
        let mesh = draw.mesh
        let xMax = Float(columns - 1), zMax = Float(rows - 1)
        let n = mesh.indices.count
        for k in stride(from: 0, to: n, by: 3) {
            if k.isMultiple(of: 12288) { try Task.checkCancellation() }
            let a = project(mesh.vertices[Int(mesh.indices[k])].position)
            let b = project(mesh.vertices[Int(mesh.indices[k+1])].position)
            let c = project(mesh.vertices[Int(mesh.indices[k+2])].position)
            let lo = pointwiseMin(a, pointwiseMin(b,c)), hi = pointwiseMax(a, pointwiseMax(b,c))
            if hi.x < 0 || hi.y < 0 || lo.x > xMax || lo.y > zMax { continue }
            let u = b - a, v = c - a
            let area = u.x * v.y - u.y * v.x
            guard area.isFinite, abs(area) > 1e-12 else { continue }
            let x0 = Int(ceilf(max(0,lo.x))), x1 = Int(floorf(min(xMax,hi.x)))
            let z0 = Int(ceilf(max(0,lo.y))), z1 = Int(floorf(min(zMax,hi.y)))
            if x1 < x0 || z1 < z0 { continue }
            for z in z0...z1 {
                let dz = Float(z) - a.y
                for x in x0...x1 {
                    let dx = Float(x) - a.x
                    let s = (dx * v.y - dz * v.x) / area, t = (u.x * dz - u.y * dx) / area
                    guard s >= -1e-5, t >= -1e-5, s + t <= 1.00001 else { continue }
                    let i = z * columns + x
                    heights[i] = max(heights[i], a.z + s*u.z + t*v.z)
                }
            }
        }
    }
}
