import Foundation

/// Owned by the game thread for a single tick. A distant tank can keep
/// solving in parallel until the usual join after cloth and garments.
final class FabricWaterCache {
    private let pending: (id: String, task: SceneGeometryTask<LiquidState>)?
    private var indices = [String: FabricTank]()

    init(pending: (id: String, task: SceneGeometryTask<LiquidState>)? = nil) {
        self.pending = pending
    }

    func tank(_ entity: Entity, settings: LiquidSettings, in game: Game) -> FabricTank {
        if let index = indices[entity.id] { return index }
        let state: LiquidState
        if let pending, pending.id == entity.id { state = pending.task.finish() }
        else { state = game.liquidStates[entity.id] ?? LiquidState(settings: settings) }
        let index = FabricTank(entity: entity, settings: game.effectiveLiquidSettings(settings), state: state)
        indices[entity.id] = index
        return index
    }
}

/// Water exposure is evaluated once per fixed tick, in world metres.
/// The reusable wave coefficients can travel with a sheet to a worker.
struct FabricWater: Sendable {
    let origin: D3
    let field: WaveField?
    let tanks: [FabricTank]
    let basins: [FabricBasin]
    let density: Float
    let porosity: Float?

    struct Sample {
        let fraction: Float
        let current: V3
        let density: Float
        var pressureGravity: V3?
    }

    func sample(_ offset: V3, thickness: Float) -> Sample {
        // Match gameplay probe precedence. A point in two volumes gets a
        // single pressure field and a single current, never double drag.
        for tank in tanks {
            if let hit = tank.sample((origin - tank.origin) + D3(offset), thickness: thickness) { return hit }
        }
        var highest = -Double.infinity
        var column: Sample?
        for basin in basins {
            let p = origin - basin.origin + D3(offset)
            guard let cell = basin.sample(p) else { continue }
            let bed = Double(cell.bed), aboveBed = p.y - bed
            guard aboveBed >= -0.002, basin.origin.y + bed > highest else { continue }
            highest = basin.origin.y + bed
            column = nil
            guard cell.depth > BasinState.dryDepth else { continue }
            let top = Double(cell.elevation) - p.y, half = 0.5 * Double(thickness)
            let wet = min(half, top) - max(-half, -aboveBed)
            guard wet > 0 else { continue }
            let flow = basin.frame.rotate(D3(Double(cell.velocity.x), 0, Double(cell.velocity.y)))
            column = Sample(fraction: saturate(Float(wet) / thickness), current: V3(flow), density: density)
        }
        if let column { return column }
        guard let field else { return Sample(fraction: 0, current: .zero, density: density) }
        // Fade the ocean's orbital velocity with depth using the dominant
        // wavenumber. Basin velocity is already averaged over the column.
        let wave = field.sample(V2(offset.x, offset.z))
        let depth = Float(wave.elevation - origin.y) - offset.y
        let fraction = saturate(0.5 + depth / thickness)
        let decay = expf(-2 * .pi * max(0, depth) / field.sea.wavelength)
        return Sample(fraction: fraction, current: wave.velocity * decay, density: density)
    }
}

extension Game {
    func fabricWater(for entity: Entity, radius: Float, cache: FabricWaterCache) -> FabricWater? {
        let origin = entity.position
        var tanks = [FabricTank](), basins = [FabricBasin]()
        if liquidIDs == nil { liquidIDs = orderedIDs.filter { entities[$0]?.liquid != nil } }
        for id in liquidIDs ?? [] {
            guard let tank = entities[id], let settings = tank.liquid else { continue }
            let p = V3(Basis(tank).inverse(origin - tank.position))
            guard (pointwiseMax(p, -p) - settings.size * 0.5).max() <= radius + 0.002 else { continue }
            tanks.append(cache.tank(tank, settings: settings, in: self))
        }
        for id in orderedBasins {
            guard let basin = entities[id], let grid = basin.basin else { continue }
            let frame = Basis(basin), p = frame.inverse(origin - basin.position)
            guard abs(p.x) <= Double(0.5 * grid.size.x + radius), abs(p.z) <= Double(0.5 * grid.size.y + radius),
                  let state = basinState(id) else { continue }
            basins.append(FabricBasin(origin: basin.position, frame: frame, settings: grid, state: state))
        }
        var field: WaveField?
        if let ocean = environment.ocean {
            let center = SIMD2(origin.x, origin.z), seconds = Double(tick) * Self.timeStep
            let reach = ocean.reach(at: center, radius: radius, seconds: seconds)
            if origin.y - ocean.level <= Double(radius + reach) {
                field = WaveField(ocean, anchor: center, seconds: seconds, beds: breakerBeds)
            }
        }
        guard field != nil || !tanks.isEmpty || !basins.isEmpty else { return nil }
        let pores = physicalMaterialName(of: entity).flatMap(physicalMaterial(named:)).map { Float($0.porosity) }
        return FabricWater(origin: origin, field: field, tanks: tanks, basins: basins,
                           density: Float(physics.waterDensity), porosity: pores)
    }

    /// Rain already affects the scene's lighting. Apply only the additional
    /// moisture from direct immersion to each instance's material factors.
    func applyFabricMoisture(to material: inout Material, on entity: Entity, part: Int? = nil) {
        guard material.kind == .fabric else { return }
        let soak: FabricSoak?
        if let part {
            guard entity.garment?.parts.contains(part) == true else { return }
            soak = garments.motion[entity.id]?.soak
        } else {
            soak = clothMotion[entity.id]?.soak
        }
        guard let soak else { return }
        let wet = max(soak.immersed, soak.retained)
        material.color *= 1 - 0.26 * wet
        material.roughness *= 1 - 0.36 * wet
    }
}

/// Current fraction of the textile in water and the excess saturation it
/// retains over a comparable sheet exposed only to the weather.
struct FabricSoak: Codable, Sendable {
    let immersed, retained: Float

    func valid(saturation: Float) -> Bool {
        (0...1).contains(immersed) && (0...saturation).contains(retained)
    }
}

extension FabricSettings {
    func saturation(after previous: Float?, weather: Weather?, immersed: Float,
                    porosity: Float?, soak: inout FabricSoak?) -> Float {
        let wet = saturation(after: previous, weather: weather)
        guard immersed > 0 || soak != nil else { return wet }
        let baseline = saturation(after: previous.map { max(0, $0 - (soak?.retained ?? 0)) }, weather: weather)
        // Direct contact fills the submerged part of the sheet more quickly
        // than rain. Only weather and ventilation drain it after withdrawal.
        let uptake = absorbency > 0 ? -expm1f(-Float(Game.timeStep) / (0.1 + 0.25 * absorbency)) : 0
        let accessible = immersed * (porosity ?? 1)
        let total = wet + max(0, accessible - wet) * uptake
        let excess = max(0, total - baseline)
        soak = immersed > 0 || excess > 0.00001 ? FabricSoak(immersed: immersed, retained: excess) : nil
        return total
    }
}

/// Dividing displaced mass and drag force by wet mass cancels the area
/// associated with a vertex. The open weave displaces only its fibres and
/// bound water, so even a thick wool sheet can sink.
struct FabricWaterLoad {
    let buoyancy, drag: Float

    init(material: FabricSettings, massPerArea: Float, waterDensity: Float, porosity: Float? = nil) {
        let dryFraction = material.arealDensity / massPerArea
        buoyancy = dryFraction * (waterDensity / material.fiberDensity) + (1 - dryFraction)
        drag = 0.5 * waterDensity * material.drag / massPerArea * (1 - (porosity ?? 0))
    }

    /// Integrate quadratic drag on normal and tangential velocity separately.
    /// Express it in displacement over dt so even a very light sheet cannot
    /// overshoot the current in a single solve.
    func damp(_ travel: V3, normal: V3, current: V3, fraction: Float, dt: Float) -> V3 {
        let relative = current * dt - travel
        let pressure = normal * dot(relative, normal), tangent = relative - pressure
        let k = drag * fraction
        let a = k * length(pressure), b = 0.035 * k * length(tangent)
        return travel + pressure * (a / (1 + a)) + tangent * (b / (1 + b))
    }
}
