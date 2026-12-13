import Foundation

/// A read-only sample of the last simulated sheet, or its rest pose before
/// the first tick. Legacy sheets have no authored mass or water capacity.
public struct ClothReport: Encodable, Sendable {
    public let particles, pinned, substeps: Int
    /// Metres per second and maximum absolute fractional change in yarn length.
    public let peakSpeed, maxWarpStrain, maxWeftStrain: Float
    /// Undeformed area in square metres, including inherited scale.
    public let area: Float
    public let preset: FabricSettings.Preset?
    /// Retained fraction of capacity, dry mass and current total mass in kg.
    public let saturation, dryMass, wetMass: Float?
    /// Fraction of the rest area submerged at the last fixed tick.
    public let submergedFraction: Float?
}

/// A projected contact is one-way. The solver pushes the fabric out of a
/// rigid collider without feeding fictitious mass back into the body.
struct ClothObstacle {
    let center: V3
    let shape: CharacterObstacle
    var velocity = V3.zero
    var angular = V3.zero
    var friction: Float = 1

    func project(_ point: V3, padding: Float) -> V3 {
        let delta = point - center
        if shape.sphere > 0 {
            let radius = Float(shape.sphere) + padding
            let d = dot(delta, delta)
            if d >= radius * radius { return point }
            return center + (d > 1e-16 ? delta / d.squareRoot() : V3(0, 1, 0)) * radius
        }
        var p = V3(shape.basis.inverse(D3(delta)))
        let h = V3(shape.half) + padding
        let depth = h - V3(abs(p.x), abs(p.y), abs(p.z))
        guard depth.min() > 0 else { return point }
        let axis = depth.x <= min(depth.y, depth.z) ? 0 : (depth.y <= depth.z ? 1 : 2)
        p[axis] = copysignf(h[axis], p[axis])
        return center + V3(shape.basis.rotate(D3(p)))
    }
}

/// Sample all mutable world data on the game thread. Terrain queries
/// remain synchronous because the terrain stream owns its own caches.
struct ClothFrame: Sendable {
    let tick: Int
    let gravity: V3
    let weather: Weather?
    let water: FabricWater?
    let obstacles: [ClothObstacle]
    var airDensity = Float(WorldPhysics().airDensity)
}

extension Game {
    /// Fraction of the cloth's water capacity currently retained. Available
    /// once a sheet with physical fabric settings has simulated its first tick.
    public func clothSaturation(_ id: String) -> Float? { clothMotion[id]?.saturation }

    public func clothReport(_ id: String) -> ClothReport? {
        guard let entity = presentedEntity(id), let settings = entity.cloth,
              let recipe = shapes[entity.mesh] else { return nil }
        let motion = clothMotion[id], scale = motion?.scale ?? entity.scale
        let width = 2 * recipe.radius * scale.x, height = recipe.height * scale.z
        let area = width * height, n = recipe.segments, side = n + 1
        let dx = width / Float(n), dz = height / Float(n)
        let pinned: Int
        switch settings.pins {
        case .top, .left: pinned = side
        case .corners: pinned = 2
        case .border: pinned = 4 * n
        }
        let fabric = settings.fabric, steps = fabric?.substeps ?? 1
        var speed: Float = 0, warp: Float = 0, weft: Float = 0
        if let points = motion?.particles {
            for i in points.indices {
                let p = points[i].point
                speed = max(speed, length(p - points[i].prior))
                if i >= side { warp = max(warp, abs(length(p - points[i - side].point) / dz - 1)) }
                if i % side > 0 { weft = max(weft, abs(length(p - points[i - 1].point) / dx - 1)) }
            }
        }
        let water = fabric.map { material in
            material.absorbency > 0 ? (motion?.saturation ?? weather(at: entity.position)?.wetness ?? 0) : 0
        }
        return ClothReport(particles: side * side, pinned: pinned, substeps: steps,
                           peakSpeed: speed * Float(steps) / Float(Self.timeStep),
                           maxWarpStrain: warp, maxWeftStrain: weft, area: area, preset: fabric?.preset,
                           saturation: water, dryMass: fabric.map { area * $0.arealDensity },
                           wetMass: fabric.map { area * $0.arealDensity(at: water ?? 0) },
                           submergedFraction: fabric == nil ? nil : (motion?.soak?.immersed ?? 0))
    }

    func clothObstacles(center: D3, radius: Float, surfaceMotion: Bool = false) -> [ClothObstacle] {
        var shapes = [ClothObstacle]()
        let r = D3(repeating: Double(radius) * 3 + 0.02)
        collisionIndex.visit(self, low: center - r, high: center + r) { e in
            guard e.body?.kind != .trigger else { return }
            var obstacle = ClothObstacle(center: V3(e.position - center), shape: CharacterObstacle(e))
            if surfaceMotion {
                let motion = Physics.inheritedMotion(e, in: entities)
                obstacle.velocity = V3(motion.linear)
                obstacle.angular = V3(motion.angular)
                obstacle.friction = e.body?.friction ?? 1
            }
            shapes.append(obstacle)
        }
        shapes.sort { $0.shape.id < $1.shape.id }
        return shapes
    }

    func resetCloth(_ id: String) {
        clothIDs = nil
        clothMotion[id] = nil
        clothGrids[id] = nil
        clothMeshes[id] = nil
    }

    func rebindCloth(from old: Entity?, to entity: Entity) {
        // A presentation-only edit must leave velocity and retained water intact.
        if old?.mesh == entity.mesh, var prior = old?.cloth, let current = entity.cloth {
            prior.closedHem = current.closedHem
            if prior == current {
                clothMeshes[entity.id] = nil
                clothGrids[entity.id]?.hem = nil
                return
            }
        }
        resetCloth(entity.id)
    }

    private func prepareClothGrid(_ entity: Entity, settings: ClothSettings, recipe: ShapeRecipe, rest: Mesh) {
        if clothGrids[entity.id]?.scale != entity.scale || clothGrids[entity.id]?.rest !== rest {
            var settings = settings
            if let quality = simulationQuality, let fabric = settings.fabric {
                settings.fabric?.substeps = quality.fabricSteps(fabric.substeps)
            }
            clothGrids[entity.id] = ClothGrid(rest, recipe: recipe, scale: entity.scale, settings: settings)
            clothMeshes[entity.id] = nil
        }
    }

    func updateCloth(overlap: Bool = false, water cache: FabricWaterCache = FabricWaterCache()) {
        if clothIDs == nil { clothIDs = orderedIDs.filter { entities[$0]?.cloth != nil } }
        guard let clothIDs, !clothIDs.isEmpty else { return }
        clothMeshes.removeAll(keepingCapacity: true)
        let outside = currentEnvironment.weather
        var pending: (id: String, task: SceneGeometryTask<ClothMotion>)?
        for id in clothIDs {
            guard let entity = presentedEntity(id), let settings = entity.cloth, let recipe = shapes[entity.mesh],
                  let rest = mesh(entity.mesh) else { continue }
            prepareClothGrid(entity, settings: settings, recipe: recipe, rest: rest)
            let grid = clothGrids[id]!
            let radius = rest.radius * entity.scale.max()
            let obstacles = settings.collisions
                ? clothObstacles(center: entity.position, radius: radius, surfaceMotion: grid.fabric != nil) : []
            let gravity = V3(0, -Float(physics.gravity) * settings.gravity, 0)
            // A free corner can move a full sheet diagonal from its pin.
            let water = grid.fabric == nil ? nil : fabricWater(for: entity, radius: 3 * radius + 0.025, cache: cache)
            let frame = ClothFrame(tick: tick, gravity: gravity, weather: localWeather(outside, at: entity.position),
                                   water: water, obstacles: obstacles, airDensity: Float(physics.airDensity))
            let ground = settings.collisions ? terrain : nil
            if overlap, clothIDs.count > 1, pending == nil, ground == nil,
               grid.fabric != nil, let state = clothMotion[id], state.particles.count >= 128 {
                pending = (id, SceneGeometryTask {
                    var next = state
                    next.step(entity, settings: settings, grid: grid, frame: frame, ground: nil)
                    return next
                })
            } else {
                clothMotion[id, default: ClothMotion()].step(entity, settings: settings, grid: grid,
                                                             frame: frame, ground: ground)
            }
        }
        if let pending { clothMotion[pending.id] = pending.task.finish() }
    }

    func clothMesh(_ source: Entity, rest: Mesh) -> Mesh {
        let entity = appearance(of: source)
        guard let settings = entity.cloth, let recipe = shapes[entity.mesh] else { return rest }
        var hem: ClothHem?
        if settings.closedHem == true {
            prepareClothGrid(entity, settings: settings, recipe: recipe, rest: rest)
            var mask: Texture2D?
            if (entity.alphaCutoff ?? 0) > 0, entity.uv == nil || entity.uv == UVMapping(),
               let name = entity.texture {
                mask = texture(name)
            }
            let cached = clothGrids[entity.id]?.hem
            if cached == nil || cached?.mask !== mask {
                let thickness = settings.fabric?.thickness ?? FabricSettings().thickness
                clothGrids[entity.id]?.hem = ClothHem(rest, segments: recipe.segments, scale: entity.scale,
                                                     thickness: thickness, mask: mask)
                clothMeshes[entity.id] = nil
            }
            hem = clothGrids[entity.id]?.hem
        }
        if let mesh = clothMeshes[entity.id] { return mesh }
        guard let motion = clothMotion[entity.id] else { return hem?.rest ?? rest }
        let mesh = motion.mesh(rest, side: recipe.segments + 1, hem: hem)
        clothMeshes[entity.id] = mesh
        return mesh
    }
}
