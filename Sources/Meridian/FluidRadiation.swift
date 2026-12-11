import Foundation

/// The last completed 60 Hz particle step. Energy and volume are integrals
/// over the tick, in J and m³. The centroid is local to the tank. Metered
/// discharge counts only complete parcels that actually left an inlet.
public struct LiquidDissipation: Codable, Equatable, Sendable {
    public let energy, boundaryEnergy, dischargedVolume, involvedVolume: Double
    public let center: V3
    public let exposure, coupling: Double
    /// Equivalent volume at the energy-weighted impact velocity. Multiple
    /// weak, slow contacts cannot mask a smaller high-speed impact.
    public internal(set) var effectiveVolume: Double?
    /// Strongest named scene boundaries, excluding confinement by the tank itself.
    public internal(set) var receivers: [LiquidBoundaryWork]?

    /// Split the reduced work, including its second moment, before applying
    /// any listener gain. Splitting after compression would hide quiet faces
    /// near a pump and spend the same loss again at the tank centroid.
    func regions(_ emit: (String?, V3, Double, Double, Double, Double) -> Void) {
        let active = effectiveVolume ?? involvedVolume
        guard let receivers else {
            emit(nil, center, energy, active, exposure, coupling)
            return
        }
        var joules = energy, volume = involvedVolume, moment = D3(center) * energy
        var free = energy * exposure, transfer = energy * coupling, square = energy * energy / active
        for hit in receivers {
            emit(hit.collider, hit.fluidCenter, hit.energy, hit.effectiveVolume, hit.exposure, hit.coupling)
            joules -= hit.energy
            volume -= hit.volume
            moment -= D3(hit.fluidCenter) * hit.energy
            free -= hit.energy * hit.exposure
            transfer -= hit.energy * hit.coupling
            square -= hit.energy * hit.energy / hit.effectiveVolume
        }
        guard joules > 1e-6 * energy, volume > 0 else { return }
        let remainder = square > 0 ? min(volume, joules * joules / square) : volume
        emit(nil, V3(moment / joules), joules, remainder,
             min(1, max(0, free / joules)), min(1, max(0, transfer / joules)))
    }

    func valid(for settings: LiquidSettings) -> Bool {
        if let receivers {
            guard (1...LiquidBoundaryWork.limit).contains(receivers.count),
                  Set(receivers.map(\.collider)).count == receivers.count,
                  receivers.allSatisfy({ $0.valid(for: settings) }),
                  receivers.reduce(0, { $0 + $1.energy }) <= boundaryEnergy * 1.00000001,
                  receivers.reduce(0, { $0 + $1.volume }) <= involvedVolume * 1.00000001 else { return false }
        }
        return energy.isFinite && energy >= 0 && (0...energy).contains(boundaryEnergy) &&
        dischargedVolume.isFinite && dischargedVolume >= 0 && involvedVolume.isFinite && involvedVolume >= 0 &&
        (energy == 0 || involvedVolume > 0) && (0...1).contains(exposure) && (0...1).contains(coupling) &&
        effectiveVolume.map { $0.isFinite && $0 > 0 } != false &&
        (0..<3).allSatisfy { abs(center[$0]) <= settings.size[$0] * 0.5 }
    }
}

/// The same moments describe a tank's loss in joules and a channel's
/// dissipation rate in watts. No particle, scene or mesh touches the mixer.
struct FlowWork: Sendable {
    var energy = 0.0, volume = 0.0
    private var moment = D3.zero
    private var interface = 0.0, transfer = 0.0
    private var specificWork = 0.0

    mutating func add(_ amount: Double, volume: Double, at point: V3, exposure: Double, coupling: Double = 1) {
        guard amount > 0 else { return }
        energy += amount
        self.volume += volume
        specificWork += amount * amount / volume
        moment += D3(point) * amount
        interface += exposure * amount
        transfer += coupling * amount
    }

    mutating func include(_ other: FlowWork, scale: Double = 1) {
        guard other.energy > 0 && scale > 0 else { return }
        energy += other.energy * scale
        volume += other.volume * scale
        specificWork += other.specificWork * scale
        moment += other.moment * scale
        interface += other.interface * scale
        transfer += other.transfer * scale
    }

    var center: V3 { energy > 0 ? V3(moment / energy) : .zero }
    var exposure: Double { energy > 0 ? min(1, interface / energy) : 0 }
    var coupling: Double { energy > 0 ? min(1, transfer / energy) : 0 }
    var effectiveVolume: Double? { specificWork > 0 ? energy * energy / specificWork : nil }
}

/// Mechanically driven source terms at the current world tick. Power is a
/// measure of available hydraulic work, not acoustic watts at the listener.
/// The rate is the equivalent participating volume per second.
public struct FluidRadiation: Encodable, Equatable, Sendable {
    public let point: D3
    public let power, volumeRate, speed, head, density, gravity, surfaceTension: Double
    public let pressure, airFraction, radius, coupling: Double
    public let dynamicViscosity: Double?
    /// A source straddling a free surface can radiate to either side.
    /// The default coupling is its transmission into air.
    public let submergedCoupling: Double?

    public init?(point: D3, power: Double, volumeRate: Double, head: Double,
                 density: Double, gravity: Double, surfaceTension: Double,
                 lengthScale: Double, exposure: Double, coupling: Double = 1, entrained: Double? = nil,
                 airPressure: Double = WorldPhysics.standardPressure, dynamicViscosity: Double? = nil,
                 submergedCoupling: Double? = nil) {
        guard entrained.map({ (0...1).contains($0) }) != false, point.inWorld, power.isFinite, power > 0, volumeRate.isFinite, volumeRate > 0,
              head.isFinite, head >= 0, (1...20_000).contains(density), (0...100).contains(gravity),
              (0...1).contains(surfaceTension), (0...1000).contains(dynamicViscosity ?? 0),
              lengthScale.isFinite, lengthScale > 0,
              (0...1).contains(exposure), (0...1).contains(coupling),
              (0...1).contains(submergedCoupling ?? coupling) else { return nil }
        let speed2 = 2 * power / (density * volumeRate)
        let pressure = airPressure + density * gravity * head
        guard speed2 > 0, speed2.isFinite, pressure.isFinite, airPressure > 0 else { return nil }
        self.point = point
        self.power = power
        self.volumeRate = volumeRate
        self.speed = sqrt(speed2)
        self.head = head
        self.density = density
        self.gravity = gravity
        self.surfaceTension = surfaceTension
        self.dynamicViscosity = dynamicViscosity
        self.pressure = pressure
        self.coupling = coupling
        self.submergedCoupling = submergedCoupling
        // Local inertial head competes with hydrostatic and capillary
        // restoring forces. Only the exposed part can trap fresh air.
        let shearHead = (dynamicViscosity ?? 0) * speed / (density * lengthScale)
        let restoring = gravity * head + 2 * surfaceTension / (density * lengthScale) + shearHead
        airFraction = entrained ?? (exposure * speed2 / (speed2 + 2 * restoring))
        // Hinze scaling with an eddy turnover estimate ε ≈ v³ / L.
        // The solver does not resolve individual submillimetre interfaces.
        let turnover = speed * speed2 / lengthScale
        let breakup = 0.5 * pow(surfaceTension / density, 0.6) * pow(max(1e-12, turnover), -0.4)
        radius = max(0.00032, min(0.008, lengthScale * 0.5, breakup))
    }
}

extension Game {
    /// Query the same physical source used by the 48 kHz renderer.
    /// No advancing, no seeding a dry sensor and no camera dependence.
    public func fluidRadiation(_ id: String) -> FluidRadiation? {
        let resolved = dragWork[id] == nil ? nil : oceanTransfers(involving: id).spent[id]
        return fluidRadiation(id, excludingOceanWork: resolved)
    }

    /// For a resolved moving hull this is the remaining submerged source,
    /// not the original drag budget plus another copy of the surface work.
    package func fluidRadiation(_ id: String, excludingOceanWork resolved: Double?) -> FluidRadiation? {
        guard let tank = entities[id] else { return nil }
        if let loss = dragWork[id] {
            return loss.radiation(physics, material: physicalMaterial(of: tank), excluding: resolved)
        }
        let basis = Basis(tank)
        if let recipe = tank.liquid, let state = liquidStates[id], let work = state.dissipation,
           work.energy > 0 {
            return state.radiation(tank: tank, settings: effectiveLiquidSettings(recipe), physics: physics,
                                   center: work.center, energy: work.energy, volume: work.effectiveVolume ?? work.involvedVolume,
                                   exposure: work.exposure, coupling: work.coupling)
        }
        guard let grid = tank.basin, let state = basinStates[id] else { return nil }
        return state.radiation(grid: grid, physics: physics, origin: tank.position, frame: basis)
    }
}

extension LiquidState {
    func radiation(tank: Entity, settings: LiquidSettings, physics: WorldPhysics,
                   center: V3, energy: Double, volume: Double, exposure: Double, coupling: Double) -> FluidRadiation? {
        // Air gaps break a hydrostatic column. A centroid in empty space
        // receives one parcel's half-depth, never an unrelated remote jet.
        let depth = contact(at: center, settings: settings)?.depth ?? (0.5 * settings.spacing)
        return FluidRadiation(point: tank.position + Basis(tank).rotate(D3(center)),
                              power: energy / Game.timeStep, volumeRate: volume / Game.timeStep,
                              head: Double(depth), density: settings.massDensity, gravity: Double(length(settings.gravity)),
                              surfaceTension: Double(settings.surfaceTension ?? Float(Ocean.surfaceTension)),
                              lengthScale: Double(settings.spacing), exposure: exposure, coupling: coupling,
                              airPressure: physics.airPressure, dynamicViscosity: settings.dynamicViscosity)
    }
}

/// Per-cell production shared by acoustics and transported foam. Mechanical
/// power is in watts, before the global accepted-step energy ceiling.
struct BasinExcitation: Sendable {
    typealias Sample = (power: Float, airFraction: Float, speedSquared: Float, head: Float)
    struct Region: Sendable {
        var work = FlowWork()
        var headMoment = 0.0
        var diameterMoment = 0.0

        mutating func add(_ q: Sample, point: V3, density: Double) {
            let power = Double(q.power)
            work.add(power, volume: 2 * power / (density * Double(q.speedSquared)),
                     at: point, exposure: Double(q.airFraction))
            headMoment += Double(q.head) * power
        }

        mutating func add(_ landing: BasinSpray.Landing, air: Double) {
            let power = landing.energy / Game.timeStep
            work.add(power, volume: landing.volume / Game.timeStep, at: landing.point, exposure: air)
            headMoment += Double(landing.head) * power
            diameterMoment += landing.diameter * power
        }

        func radiation(fraction: Double, physics: WorldPhysics, origin: D3, frame: Basis,
                       spacing: Double) -> FluidRadiation? {
            guard work.energy > 0 else { return nil }
            return FluidRadiation(point: origin + frame.rotate(D3(work.center)), power: work.energy * fraction,
                                  volumeRate: work.volume * fraction, head: headMoment / work.energy,
                                  density: physics.waterDensity, gravity: physics.gravity,
                                  surfaceTension: physics.interfaceTension, lengthScale: spacing,
                                  exposure: work.exposure, coupling: work.coupling, entrained: work.exposure,
                                  airPressure: physics.airPressure, dynamicViscosity: physics.dynamicViscosity)
        }
    }
    private let dx, g, rho, drag, capillary, viscous: Float
    private let nx, nz: Int
    private let density: Double
    private let friction: Float
    private(set) var aggregate = Region()
    var work: FlowWork { aggregate.work }
    private(set) var landingEnergy = 0.0
    private var returned = Region()
    private var returnedByTile = [Int:Region]()
    // Bound each emitting region in both metres and cells. A moving
    // hydraulic front can occupy several sides of the same nearby pier.
    static let maximumCachedRegions = 256
    let side, across, along: Int
    private(set) var regions = [Region]()

    init(settings grid: BasinSettings, physics: WorldPhysics) {
        dx = grid.cellSize
        nx = grid.columns
        nz = grid.rows
        side = max(1, min(64, Int(8 / grid.cellSize)))
        across = (nx + side - 1) / side
        along = (nz + side - 1) / side
        g = Float(physics.gravity)
        rho = Float(physics.waterDensity)
        density = physics.waterDensity
        friction = grid.friction
        drag = g * grid.friction * grid.friction * dx * dx
        capillary = Float(physics.interfaceTension) / (rho * dx)
        viscous = Float(physics.kinematicViscosity) / dx
    }

    @inline(__always)
    func sample(_ i: Int, cells: [V3], bed: [Float]) -> Sample {
        let q = cells[i]
        guard q.x > BasinState.dryDepth else { return (0, 0, 0, 0) }
        let speed2 = (q.y * q.y + q.z * q.z) / (q.x * q.x)
        guard speed2 > capillary else { return (0, 0, speed2, 0) }
        let level = q.x + bed[i]
        func face(_ j: Int, signed: Float, axis: Int) -> Float {
            let velocity = abs(signed)
            guard velocity > 0 else { return 0 }
            let next = cells[j]
            let other = j != i && next.x > BasinState.dryDepth ? (signed > 0 ? 1 : -1) * next[axis] / next.x : 0
            let closing = max(0, velocity - other)
            // Only a real down-step in the bed can release waterfall
            // power. A smooth gradient accelerates the flow reversibly.
            let drop = max(0, min(bed[i] - bed[j], level - next.x - bed[j]))
            return dx * q.x * velocity * (0.5 * closing * closing + g * drop)
        }
        let x = i % nx, ux = q.y / q.x, uz = q.z / q.x
        let ex = face(ux > 0 ? (x + 1 < nx ? i + 1 : i) : (x > 0 ? i - 1 : i), signed: ux, axis: 1)
        let ez = face(uz > 0 ? (i + nx < nx * nz ? i + nx : i) : (i >= nx ? i - nx : i), signed: uz, axis: 2)
        let bedWork = drag > 0 ? drag * speed2 * speed2.squareRoot() / cbrtf(q.x) : 0
        let active = ex + ez
        let total = active + bedWork
        let head = min(q.x, dx) * 0.5
        guard total > 0 else { return (0, 0, speed2, head) }
        let shear = viscous > 0 ? 2 * viscous * speed2.squareRoot() : 0
        let air = (active / total) * (speed2 / (speed2 + 2 * g * head + 4 * capillary + shear))
        return (rho * total, air, speed2, head)
    }

    func matches(_ grid: BasinSettings, _ physics: WorldPhysics) -> Bool {
        density == physics.waterDensity && g == Float(physics.gravity) && friction == grid.friction &&
        viscous == Float(physics.kinematicViscosity) / dx &&
        capillary == Float(physics.interfaceTension) / (rho * dx)
    }

    /// Landing losses belong to the cells struck. Reserving their joules
    /// before reducing the channel prevents an unrelated bore elsewhere
    /// in the basin from using any of a falling parcel's impact energy.
    mutating func receive(_ landings: [BasinSpray.Landing]?, physics: WorldPhysics) {
        guard let landings else { return }
        for hit in landings {
            landingEnergy += hit.energy
            let air = hit.airFraction(physics)
            returned.add(hit, air: air)
            if across * along > 1 {
                let tile = (hit.cell / nx / side) * across + (hit.cell % nx) / side
                returnedByTile[tile, default: Region()].add(hit, air: air)
            }
        }
    }

    func radiation(_ region: Region, tile: Int?, fraction: Double, physics: WorldPhysics,
                   origin: D3, frame: Basis) -> FluidRadiation? {
        var mixture = tile.map { returnedByTile[$0] ?? Region() } ?? returned
        guard mixture.work.energy > 0 else {
            return region.radiation(fraction: fraction, physics: physics, origin: origin,
                                    frame: frame, spacing: Double(dx))
        }
        mixture.work.include(region.work, scale: fraction)
        mixture.headMoment += region.headMoment * fraction
        let length = (mixture.diameterMoment + Double(dx) * region.work.energy * fraction) / mixture.work.energy
        return mixture.radiation(fraction: 1, physics: physics, origin: origin, frame: frame, spacing: length)
    }

    /// The foam and pressure budgets use the identical cells in identical
    /// order. Retain only the integral and first moments after this pass.
    @discardableResult
    mutating func accumulate(_ i: Int, grid: BasinSettings, cells: [V3], bed: [Float]) -> Sample {
        let q = sample(i, cells: cells, bed: bed)
        guard q.power > 0 else { return q }
        let x = i % nx, z = i / nx, p = grid.center(column: x, row: z)
        let point = V3(p.x, cells[i].x + bed[i], p.y)
        aggregate.add(q, point: point, density: density)
        let count = across * along
        if count > 1 && count <= Self.maximumCachedRegions {
            if regions.isEmpty { regions = Array(repeating: Region(), count: count) }
            regions[(z / side) * across + x / side].add(q, point: point, density: density)
        }
        return q
    }

    /// A very coarse or extensive grid may cover many kilometres. Reuse
    /// its global power budget but avoid allocating one cache per cell.
    /// Reconstruct just the requested tile from the accepted state.
    func region(x: Int, z: Int, grid: BasinSettings, cells: [V3], bed: [Float]) -> Region {
        if !regions.isEmpty { return regions[z * across + x] }
        guard work.energy > 0 else { return Region() }
        var result = Region()
        for row in (z*side)..<min(nz, (z+1)*side) {
            for column in (x*side)..<min(nx, (x+1)*side) {
                let i = row * nx + column
                let q = sample(i, cells: cells, bed: bed)
                guard q.power > 0 else { continue }
                let p = grid.center(column: column, row: row)
                result.add(q, point: V3(p.x, cells[i].x + bed[i], p.y), density: density)
            }
        }
        return result
    }
}

extension BasinState {
    /// Aggregate the air and power moments of the same pressure fronts as
    /// the surface. Cap local work by energy lost by the entire closed grid.
    private func admitted(_ grid: BasinSettings, _ physics: WorldPhysics) -> (BasinExcitation, Double)? {
        guard substeps > 0 || landings != nil, let loss = dissipatedEnergy, loss > 0 else { return nil }
        let budget: BasinExcitation
        if let excitation, excitation.matches(grid, physics) {
            budget = excitation
        } else {
            var model = BasinExcitation(settings: grid, physics: physics)
            model.receive(landings, physics: physics)
            if loss > model.landingEnergy {
                for i in cells.indices { model.accumulate(i, grid: grid, cells: cells, bed: bed) }
            }
            budget = model
        }
        guard budget.work.energy > 0 || budget.landingEnergy > 0 else { return nil }
        let flowLoss = max(0, loss - budget.landingEnergy)
        return (budget, budget.work.energy > 0 ? min(1, flowLoss / (Game.timeStep * budget.work.energy)) : 0)
    }

    func radiation(grid: BasinSettings, physics: WorldPhysics, origin: D3, frame: Basis) -> FluidRadiation? {
        guard let (budget, fraction) = admitted(grid, physics) else { return nil }
        return budget.radiation(budget.aggregate, tile: nil, fraction: fraction, physics: physics,
                                origin: origin, frame: frame)
    }

    /// Every region receives the same fraction of its hydraulic work,
    /// including when only one end of a long basin is within earshot.
    func localRadiation(grid: BasinSettings, physics: WorldPhysics, origin: D3, frame: Basis,
                        listener: V2, reach: Float, visit: (Int?, FluidRadiation) -> Void) {
        guard let (budget, fraction) = admitted(grid, physics) else { return }
        func offer(_ tile: Int?, _ region: BasinExcitation.Region) {
            if let flow = budget.radiation(region, tile: tile, fraction: fraction, physics: physics,
                                           origin: origin, frame: frame) { visit(tile, flow) }
        }
        if budget.across == 1 && budget.along == 1 {
            offer(nil, budget.aggregate)
            return
        }
        let local = listener + 0.5 * grid.size
        let span = Float(budget.side) * grid.cellSize
        func range(_ p: Float, _ count: Int) -> Range<Int> {
            let lo = floorf((p - reach) / span), hi = floorf((p + reach) / span) + 1
            return Int(max(0,min(Float(count),lo)))..<Int(max(0,min(Float(count),hi)))
        }
        for z in range(local.y, budget.along) {
            for x in range(local.x, budget.across) {
                let region = budget.region(x: x, z: z, grid: grid, cells: cells, bed: bed)
                offer(z * budget.across + x, region)
            }
        }
    }
}
