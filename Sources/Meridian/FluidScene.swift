import Foundation

public extension Entity {
    var liquidColor: V3 { color == V3(repeating: 1) ? V3(0.067, 0.31, 0.34) : color }
    var liquidRoughness: Float { roughness == 0.7 ? 0.085 : roughness }
}

public struct LiquidReport: Encodable, Sendable {
    public let tick, particles: Int
    public let budget: LiquidBudget
    public let particleLimit: Int
    public let backend: LiquidBackend
    public let performance: LiquidPerformance?
    public let foamParcels, sprayTracers: Int
    /// Largest reconstruction already requested for this tick, if any.
    public let surfaceVertices, surfaceTriangles: Int?
    public let center: D3
    public let peakSpeed, meanSpeed, volume: Float
    public let lower, upper: V3
    /// SI units in world axes. The tank centre is the reference for both
    /// angular momentum and gravitational potential energy.
    public let gravity, momentum, angularMomentum: D3
    public let density, mass, kineticEnergy, potentialEnergy: Double
    /// Physical Pa·s and m²/s, and heat in joules from the last step.
    public let dynamicViscosity, kinematicViscosity, viscousHeat: Double?
    /// Independent numerical smoothing, expressed as a fraction per tick.
    public let viscosity: Float
}

extension Game {
    func effectiveLiquidSettings(_ settings: LiquidSettings) -> LiquidSettings {
        var value = settings
        if value.gravityOverride == nil { value.gravity = V3(0, -Float(physics.gravity), 0) }
        if value.density == nil { value.density = Float(physics.waterDensity) }
        if value.surfaceTension == nil { value.surfaceTension = physics.surfaceTension.map(Float.init) }
        if value.dynamicViscosity == nil { value.dynamicViscosity = physics.dynamicViscosity }
        return value
    }

    public func liquidState(_ id: String) -> LiquidState? {
        guard let settings = entities[id]?.liquid else { return nil }
        return liquidStates[id] ?? LiquidState(settings: settings)
    }

    public func liquidReport(_ id: String) -> LiquidReport? {
        guard let tank = worldEntity(id), let recipe = tank.liquid, let state = liquidState(id),
              let first = state.positions.first else { return nil }
        let settings = effectiveLiquidSettings(recipe)
        let frame = Basis(tank), parcel = settings.particleMass
        var center = D3.zero, minP = first, maxP = first
        var momentum = D3.zero, moment = D3.zero, speedSquared = 0.0
        var sum: Float = 0, peak: Float = 0
        for i in state.positions.indices {
            let p = state.positions[i], speed = length(state.velocities[i])
            let velocity = D3(state.velocities[i])
            center += D3(p)
            momentum += velocity
            moment += D3(p).crossed(with: velocity)
            speedSquared += velocity.projected(on: velocity)
            for k in 0..<3 { minP[k] = min(minP[k], p[k]); maxP[k] = max(maxP[k], p[k]) }
            sum += speed
            peak = max(peak, speed)
        }
        let count = state.positions.count
        let position = tank.position + frame.rotate(center / Double(count))
        let shell = liquidMeshes[id]?.values.max { $0.indices.count < $1.indices.count }
        return LiquidReport(tick: tick, particles: count, budget: settings.budget, particleLimit: settings.budget.particles,
                            backend: settings.backend, performance: state.performance,
                            foamParcels: state.spray?.foamParcels ?? 0, sprayTracers: state.spray?.drops.count ?? 0,
                            surfaceVertices: shell?.vertices.count, surfaceTriangles: shell.map { $0.indices.count / 3 },
                            center: position, peakSpeed: peak, meanSpeed: sum / Float(count),
                            volume: Float(count) * powf(settings.spacing, 3), lower: minP, upper: maxP,
                            gravity: frame.rotate(D3(settings.gravity)), momentum: frame.rotate(momentum) * parcel,
                            angularMomentum: frame.rotate(moment) * parcel, density: settings.massDensity,
                            mass: Double(count) * parcel, kineticEnergy: 0.5 * parcel * speedSquared,
                            potentialEnergy: -parcel * center.projected(on: D3(settings.gravity)),
                            dynamicViscosity: settings.dynamicViscosity, kinematicViscosity: settings.kinematicViscosity,
                            viscousHeat: state.viscousHeat, viscosity: settings.viscosity)
    }

    public func stirLiquid(_ id: String, at point: D3, velocity: V3, radius: Float) throws {
        guard let tank = worldEntity(id) else { throw SceneError.invalidEntity(id, reason: "does not exist") }
        guard let settings = tank.liquid else { throw SceneError.invalidEntity(id, reason: "has no liquid to stir") }
        guard point.inWorld else { throw SceneError.invalidEntity(id, reason: "stir point must lie within 1e13 m of the origin") }
        guard (0.0001...1e6).contains(radius) else { throw SceneError.invalidEntity(id, reason: "stir radius is \(radius) m; use 0.0001...1e6 m") }
        guard length(velocity) <= 100 else { throw SceneError.invalidEntity(id, reason: "stir velocity must be at most 100 m/s") }
        let basis = Basis(tank)
        let delta = V3(basis.inverse(D3(velocity))), center = V3(basis.inverse(point - tank.position))
        liquidStates[id, default: LiquidState(settings: settings)].addVelocity(delta, at: center, radius: radius)
        liquidMeshes[id] = nil
    }

    func resetLiquid(_ id: String) {
        liquidIDs = nil
        liquidStates[id] = nil
        liquidMeshes[id] = nil
    }

    func advanceLiquids(overlapCloth: Bool, coupleBodies: Bool = false, slideVelocities: [String: D3] = [:])
        -> (id: String, task: SceneGeometryTask<LiquidState>)? {
        if liquidIDs == nil { liquidIDs = orderedIDs.filter { entities[$0]?.liquid != nil } }
        guard let liquidIDs, !liquidIDs.isEmpty else { return nil }
        var pending: (id: String, task: SceneGeometryTask<LiquidState>)?
        liquidMeshes.removeAll(keepingCapacity: true)
        for id in liquidIDs {
            guard let tank = worldEntity(id), let recipe = tank.liquid else { continue }
            let authored = effectiveLiquidSettings(recipe)
            let settings = simulationQuality.map { $0.liquid(authored) } ?? authored
            var obstacles: [LiquidObstacle] = []
            var bodies: [LiquidBody] = []
            if settings.collisions {
                let frame = Basis(tank)
                var owners = [String: Int]()
                // Evaluate colliders in stable order including fast moving
                // bodies that can cross the whole domain within this tick.
                for key in colliders {
                    guard let solid = worldEntity(key), solid.body?.kind != .trigger else { continue }
                    let motion = solid.parent == nil ? nil : Physics.inheritedMotion(solid, in: entities)
                    let shape = colliderShape(of: solid)
                    // Never seal an opening with a fallback box if an asset
                    // is unavailable while the scene is being edited.
                    if solid.body?.shape?.needsMesh == true, shape == nil { continue }
                    var obstacle = LiquidObstacle(solid, relativeTo: tank, inherited: motion, shape: shape)
                    if !slideVelocities.isEmpty {
                        // A slide drives its entire hierarchy. Its prescribed
                        // translation is independent of child scale and yaw.
                        var root = solid
                        while let id = root.parent, let parent = entities[id] { root = parent }
                        if let sweep = slideVelocities[root.id] { obstacle.velocity += V3(frame.inverse(sweep)) }
                    }
                    if obstacle.intersects(halfSize: settings.size * 0.5, dt: Float(Game.timeStep)) {
                        let material = physicalMaterial(of: solid)
                        // Normal-incidence boundary pressure, relative to
                        // an impermeable rigid wall. Open pores and internal
                        // damping absorb energy before it can radiate.
                        obstacle.coupling = material.liquidTransfer(density: settings.massDensity).splash
                        // The struck shape supplies its own material. All
                        // rigidly attached shapes share one inertia solve
                        // and a single writeback to their dynamic root.
                        if coupleBodies, settings.twoWay, let owner = Physics.dynamicOwner(solid, in: entities),
                           let body = entities[owner] {
                            if owners[owner] == nil {
                                owners[owner] = bodies.count
                                bodies.append(LiquidBody(body, frame: frame, tankCenter: tank.position,
                                                         shape: owner == key ? shape : colliderShape(of: body)))
                            }
                            obstacle.bodyIndex = owners[owner]
                        }
                        obstacles.append(obstacle)
                    }
                }
            }
            // Dispatch at most one established tank per tick. A tiny
            // domain is cheaper to integrate in place than to dispatch.
            if bodies.isEmpty, overlapCloth, pending == nil, let state = liquidStates[id], state.positions.count >= 128 {
                pending = (id, SceneGeometryTask { [obstacles] in
                    var next = state
                    next.step(settings: settings, obstacles: obstacles)
                    return next
                })
            } else {
                liquidStates[id, default: LiquidState(settings: authored)].step(
                    settings: settings, obstacles: obstacles, bodies: &bodies, velocityIterations: physics.velocityIterations)
                // Commit in collider order before gathering the next tank.
                // A single body may intersect several adjacent domains.
                for response in bodies where response.changed {
                    let body = response.body
                    let angular = body.motion.angular == .zero && body.material.angularVelocity == nil
                        ? nil : V3(body.motion.angular)
                    setMotion(body.id, velocity: body.motion.linear, angular: angular)
                }
            }
        }
        return pending
    }

    func selectedLiquidQuality(for entity: Entity, eye: D3, fovY: Float,
                               override: LiquidSurface.Quality?) -> LiquidSurface.Quality {
        guard let settings = entity.liquid else { return .live }
        return override ?? .automatic(spacing: settings.spacing, distance: length(V3(entity.position - eye)), fovY: fovY)
    }

    public func liquidMesh(_ id: String, quality: LiquidSurface.Quality = .live) -> Mesh? {
        if let cached = liquidMeshes[id]?[quality] { return cached }
        guard let settings = entities[id]?.liquid, let state = liquidState(id) else { return nil }
        let mesh = LiquidSurface.mesh(state: state, settings: effectiveLiquidSettings(settings),
                                      quality: quality, mapping: entities[id]?.liquidMapping)
        liquidMeshes[id, default: [:]][quality] = mesh
        return mesh
    }
}
