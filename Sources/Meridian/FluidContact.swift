import Foundation

/// Immersion of a *point*, as distinct from the total water-column depth.
/// Pressure is relative to air. Particle depth is reconstructed along the
/// local up axis, so the same query works in a sideways gravity field.
public struct FluidContact: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case ocean, basin, liquid }
    public let kind: Kind
    public let entity: String?
    public let depth: Float
    public let velocity: V3
    public let density, gravity: Double
    public let surfaceTension: Double
    public let dynamicViscosity: Double?
    public let pressure: Double

    init(kind: Kind, entity: String?, depth: Float, velocity: V3, density: Double, gravity: Double,
         surfaceTension: Double = WorldPhysics.standardTension, dynamicViscosity: Double? = nil, pressure: Double? = nil) {
        self.kind = kind
        self.entity = entity
        self.depth = depth
        self.velocity = velocity
        self.density = density
        self.gravity = gravity
        self.surfaceTension = surfaceTension
        self.dynamicViscosity = dynamicViscosity
        self.pressure = pressure ?? density * gravity * Double(depth)
    }
}

extension Game {
    /// The highest reachable bed under this point. The small allowance
    /// accommodates foot IK and resolution tolerances, not a second floor.
    func basinBelow(_ p: D3, clearance: Double = 0.002) -> (id: String, reading: BasinReading)? {
        var result: (id: String, reading: BasinReading)?
        for id in orderedBasins {
            guard let s = basinSample(id, at: SIMD2(p.x, p.z)), s.bed <= p.y + clearance,
                  result == nil || result!.reading.bed < s.bed else { continue }
            result = (id, s)
        }
        return result
    }

    public func fluidContact(at point: D3) -> FluidContact? {
        guard point.inWorld else { return nil }
        if liquidIDs == nil { liquidIDs = orderedIDs.filter { entities[$0]?.liquid != nil } }
        for id in liquidIDs ?? [] {
            guard let tank = entities[id], let recipe = tank.liquid else { continue }
            let frame = Basis(tank), p = V3(frame.inverse(point - tank.position))
            guard (pointwiseMax(p, -p) - recipe.size * 0.5).max() <= 0.002 else { continue }
            let settings = effectiveLiquidSettings(recipe)
            if let hit = liquidState(id)?.contact(at: p, settings: settings) {
                return FluidContact(kind: .liquid, entity: id, depth: hit.depth,
                                    velocity: V3(frame.rotate(D3(hit.velocity))),
                                    density: settings.massDensity, gravity: Double(length(settings.gravity)),
                                    surfaceTension: settings.surfaceTension.map(Double.init) ?? physics.interfaceTension,
                                    dynamicViscosity: settings.dynamicViscosity)
            }
        }
        if let (id, s) = basinBelow(point), s.depth > BasinState.dryDepth, point.y < s.elevation {
            return FluidContact(kind: .basin, entity: id, depth: min(s.depth, Float(s.elevation - point.y)),
                                velocity: V3(s.velocity.x, 0, s.velocity.y),
                                density: physics.waterDensity, gravity: physics.gravity, surfaceTension: physics.interfaceTension,
                                dynamicViscosity: physics.dynamicViscosity)
        }
        guard let level = waterLevel else { return nil }
        let time = Double(tick) * Self.timeStep
        var elevation = level, velocity = V3.zero
        if let ocean = liveOcean {
            if let field=ocean.field3D,field.covers(SIMD2(point.x,point.z)) {
                return field.contact(at:point,physics:physics)
            }
            guard point.y <= level + Double(ocean.reach(at: SIMD2(point.x, point.z), radius: 0, seconds: time)) else { return nil }
            let s = ocean.sample(x: point.x, z: point.z, seconds: time, beds: breakerBeds)
            elevation = s.elevation
            velocity = s.velocity
        }
        guard point.y < elevation, point.y + 0.002 >= (groundHeight(x: point.x, z: point.z) ?? -.infinity) else { return nil }
        return FluidContact(kind: .ocean, entity: nil, depth: Float(elevation - point.y),
                            velocity: velocity, density: physics.waterDensity, gravity: physics.gravity,
                            surfaceTension: physics.interfaceTension, dynamicViscosity: physics.dynamicViscosity)
    }

    /// A world-space impulse (N·s) distributed by the participating mass.
    /// The unbounded far field has no cells. A volumetric ocean accepts
    /// three-axis impulses at actual wet positions.
    @discardableResult
    public func applyFluidImpulse(at point: D3, momentum: D3, radius: Float) -> Bool {
        guard radius > 0, radius <= 1e6, momentum.inWorld, momentum != .zero,
              let water = fluidContact(at: point) else { return false }
        if water.kind == .ocean { return injectOceanMomentum(point,momentum:momentum,radius:radius) }
        guard let id=water.entity,let tank=entities[id] else {return false}
        let frame = Basis(tank), local = frame.inverse(momentum)
        if let settings = tank.basin, let state = basinState(id) {
            let center = tank.basinPoint(SIMD2(point.x, point.z))
            let footprint = state.wetFootprint(center, radius: max(radius, settings.cellSize * 1.5), settings: settings)
            var mass = 0.0, radial = SIMD2<Double>.zero
            var samples = [(Int, Double, SIMD2<Double>)]()
            for (i, w) in footprint {
                let d = SIMD2<Double>(settings.center(column: i % settings.columns, row: i / settings.columns) - center)
                let direction = d / max(1e-6, (d * d).sum().squareRoot())
                let weight = Double(w * state.cells[i].x)
                mass += weight
                radial += direction * weight
                samples.append((i, weight, direction))
            }
            guard mass > 0 else { return false }
            radial /= mass
            var change: [Int: SIMD2<Double>] = [:]
            let horizontal = SIMD2(local.x, local.z)
            for (i, weight, n) in samples {
                change[i] = (horizontal - local.y * (n - radial)) * (weight / mass)
            }
            let dx = Double(settings.cellSize)
            basinStates[id, default: state].applyReaction(change, massPerDepth: dx * dx * water.density)
            basinMeshes[id] = nil
            return true
        }
        guard let recipe = tank.liquid, let state = liquidState(id) else { return false }
        let settings = effectiveLiquidSettings(recipe)
        let p = V3(frame.inverse(point - tank.position)), size = max(radius, 1.5 * recipe.spacing)
        var total = 0.0
        for q in state.positions {
            let d = (p - q) / size
            let w = max(0, 1 - dot(d, d))
            total += Double(w * w)
        }
        guard total > 0 else { return false }
        let delta = local / (settings.particleMass * total)
        liquidStates[id, default: state].addVelocity(V3(delta * min(1, 99.999 / max(delta.norm, 1e-9))),
                                                     at: p, radius: size)
        liquidMeshes[id] = nil
        return true
    }

}

extension LiquidState {
    func contact(at point: V3, settings: LiquidSettings) -> (depth: Float, velocity: V3)? {
        var probe = LiquidPointProbe(at: point, settings: settings)
        for i in positions.indices { probe.include(positions[i], velocity: velocities[i]) }
        return probe.contact()
    }
}

/// Gameplay probes visit the whole tank. A textile reuses a spatial index
/// and needs only the connected column through its local thickness.
struct LiquidPointProbe {
    let point, up: V3
    let spacing: Float
    private var head = [Float]()
    private var weight: Float = 0
    private var momentum = V3.zero

    init(at point: V3, settings: LiquidSettings) {
        self.point = point
        let g = length(settings.gravity)
        up = g > 0 ? -settings.gravity / g : V3(0, 1, 0)
        spacing = settings.spacing
    }

    mutating func include(_ position: V3, velocity: V3) {
        let d = (position - point) / spacing
        let r2 = dot(d, d)
        if r2 < 2.25 {
            let w = (2.25 - r2) * (2.25 - r2)
            momentum += velocity * w
            weight += w
        }
        let along = dot(up, d)
        if along >= -0.5 && r2 - along * along < 0.81 { head.append(along) }
    }

    func contact() -> (depth: Float, velocity: V3)? {
        guard weight > 0, let first = head.min(), first <= 0.75 else { return nil }
        // Never count a disconnected stream crossing over the pool as head.
        var high = first
        for h in head.sorted() {
            if h > high + 1.5 { break }
            high = h
        }
        return ((high + 0.5) * spacing, momentum / weight)
    }
}
