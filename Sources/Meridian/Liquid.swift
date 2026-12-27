import Foundation

/// A pump acting on existing water. By default the entire sphere is driven
/// towards the target velocity. A nozzle instead draws from behind its
/// outlet plane and discharges a metered stream through the centre.
public struct LiquidJet: Codable, Equatable, Sendable {
    public var center: V3
    public var radius: Float
    public var velocity: V3
    /// Circular outlet radius in metres. The intake radius is still `radius`.
    public var nozzleRadius: Float?
    /// Peak transverse speed as a fraction of the metered outlet's axial speed.
    public var turbulence: Float?

    public init(center: V3, radius: Float, velocity: V3, nozzleRadius: Float? = nil, turbulence: Float? = nil) {
        self.center = center
        self.radius = radius
        self.velocity = velocity
        self.nozzleRadius = nozzleRadius
        self.turbulence = turbulence
    }
}

/// Per-tank allocation limits. Playback and baking always use the same
/// authored particles so that a cache can resume in the interactive scene.
public enum LiquidBudget: String, Codable, CaseIterable, Sendable {
    case realTime, offline

    public var particles: Int { self == .realTime ? 8_192 : 98_304 }
    public var axis: Int { self == .realTime ? 128 : 256 }
    public var cells: Int { self == .realTime ? 131_072 : 1_048_576 }
}

/// Pressure backend, independent of the allocation and integration budgets.
public enum LiquidBackend: String, Codable, CaseIterable, Sendable {
    case cpu, metal
}

/// A closed simulation domain in local metres, centred on the entity.
/// Fill coordinates are fractions from the negative corner to the positive
/// corner. Velocities are in m/s and acceleration is in m/s², all local.
public struct LiquidSettings: Codable, Equatable, Sendable {
    public var size: V3
    public var spacing: Float
    // Leave the default out of legacy scene and simulation-cache keys.
    private var authoredBudget: LiquidBudget?
    public var budget: LiquidBudget {
        get { authoredBudget ?? .realTime }
        set { authoredBudget = newValue == .realTime ? nil : newValue }
    }
    private var authoredBackend: LiquidBackend?
    public var backend: LiquidBackend {
        get { authoredBackend ?? .cpu }
        set { authoredBackend = newValue == .cpu ? nil : newValue }
    }
    public var fillMin, fillMax: V3
    public var initialVelocity: V3
    /// An explicit vector is local to the tank. Clear the override to
    /// follow the world again. Standalone states fall back to Earth gravity.
    public var gravityOverride: V3?
    public var gravity: V3 {
        get { gravityOverride ?? V3(0, -Float(WorldPhysics.standardGravity), 0) }
        set { gravityOverride = newValue }
    }
    /// Mass per cubic metre. Nil uses the world's water density.
    public var density: Float?
    /// Surface tension in N/m. Explicit values drive both particle
    /// cohesion and the optical ripples. Nil keeps legacy particle motion.
    public var surfaceTension: Float?
    /// Extra numerical smoothing of velocity differences per 60 Hz tick.
    public var viscosity: Float
    /// Dynamic viscosity in Pa·s. Nil follows the world, zero explicitly
    /// disables physical diffusion. Numerical smoothing remains independent.
    public var dynamicViscosity: Double?
    /// Optical strength of air entrained by breaking flow, from 0 to 1.
    /// Omitted for clear liquid. This does not affect the pressure solve.
    public var aeration: Float?
    /// Strength of transported impact foam and secondary spray tracers.
    public var spray: Float?
    /// Locally refine the reconstructed free surface without reseeding.
    public var refineSurface: Bool?
    public var iterations, substeps: Int
    /// Controls scene collider contacts. The domain always confines the fluid.
    public var collisions: Bool
    /// Dynamic colliders receive the opposite impulse on contact.
    public var twoWay: Bool
    public var jet: LiquidJet?

    private enum CodingKeys: String, CodingKey {
        case size, spacing, fillMin, fillMax, initialVelocity, gravityOverride = "gravity", authoredBudget = "budget"
        case density, surfaceTension, viscosity, dynamicViscosity, aeration, iterations, substeps, collisions, twoWay, jet
        case authoredBackend = "backend", spray, refineSurface
    }

    public init(size: V3 = V3(2.4, 1.44, 1.2), spacing: Float = 0.12,
                fillMin: V3 = .zero, fillMax: V3 = V3(0.5, 0.7, 1),
                initialVelocity: V3 = .zero, gravity: V3? = nil,
                viscosity: Float = 0.04, iterations: Int = 3, substeps: Int = 2,
                collisions: Bool = true, jet: LiquidJet? = nil, aeration: Float? = nil,
                density: Float? = nil, twoWay: Bool = true, surfaceTension: Float? = nil,
                dynamicViscosity: Double? = nil, budget: LiquidBudget = .realTime,
                backend: LiquidBackend = .cpu, spray: Float? = nil, refineSurface: Bool? = nil) {
        self.size = size
        self.spacing = spacing
        self.fillMin = fillMin
        self.fillMax = fillMax
        self.initialVelocity = initialVelocity
        gravityOverride = gravity
        self.density = density
        self.surfaceTension = surfaceTension
        self.viscosity = viscosity
        self.dynamicViscosity = dynamicViscosity
        self.aeration = aeration
        self.iterations = iterations
        self.substeps = substeps
        self.collisions = collisions
        self.twoWay = twoWay
        self.jet = jet
        self.budget = budget
        self.backend = backend
        self.spray = spray
        self.refineSurface = refineSurface
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        size = try c.decodeIfPresent(V3.self, forKey: .size) ?? size
        spacing = try c.decodeIfPresent(Float.self, forKey: .spacing) ?? spacing
        budget = try c.decodeIfPresent(LiquidBudget.self, forKey: .authoredBudget) ?? .realTime
        backend = try c.decodeIfPresent(LiquidBackend.self, forKey: .authoredBackend) ?? .cpu
        spray = try c.decodeIfPresent(Float.self, forKey: .spray)
        refineSurface = try c.decodeIfPresent(Bool.self, forKey: .refineSurface)
        fillMin = try c.decodeIfPresent(V3.self, forKey: .fillMin) ?? fillMin
        fillMax = try c.decodeIfPresent(V3.self, forKey: .fillMax) ?? fillMax
        initialVelocity = try c.decodeIfPresent(V3.self, forKey: .initialVelocity) ?? initialVelocity
        gravityOverride = try c.decodeIfPresent(V3.self, forKey: .gravityOverride)
        density = try c.decodeIfPresent(Float.self, forKey: .density)
        surfaceTension = try c.decodeIfPresent(Float.self, forKey: .surfaceTension)
        viscosity = try c.decodeIfPresent(Float.self, forKey: .viscosity) ?? viscosity
        dynamicViscosity = try c.decodeIfPresent(Double.self, forKey: .dynamicViscosity)
        aeration = try c.decodeIfPresent(Float.self, forKey: .aeration)
        iterations = try c.decodeIfPresent(Int.self, forKey: .iterations) ?? iterations
        substeps = try c.decodeIfPresent(Int.self, forKey: .substeps) ?? substeps
        collisions = try c.decodeIfPresent(Bool.self, forKey: .collisions) ?? collisions
        twoWay = try c.decodeIfPresent(Bool.self, forKey: .twoWay) ?? twoWay
        jet = try c.decodeIfPresent(LiquidJet.self, forKey: .jet)
    }

    // Validate before conversion to Int, including for malformed scene files.
    fileprivate var lattice: SIMD3<Int> {
        guard (0.002...4).contains(spacing), D3(size).inWorld, size.min() >= spacing,
              D3(fillMin).inWorld, D3(fillMax).inWorld, fillMin.min() >= 0, fillMax.max() <= 1,
              (fillMax - fillMin).min() > 0 else { return .zero }
        let cells = size / spacing
        guard cells.max() <= Float(budget.axis), cells.x * cells.y * cells.z <= Float(budget.cells) else { return .zero }
        // Roundoff near integral dimensions must not silently drop a whole layer.
        let count = cells * (fillMax - fillMin) + 0.00001
        return SIMD3(Int(count.x), Int(count.y), Int(count.z))
    }

    public var particleCount: Int {
        let n = lattice
        return n.x * n.y * n.z
    }

    var massDensity: Double { density.map(Double.init) ?? WorldPhysics().waterDensity }
    var kinematicViscosity: Double? { dynamicViscosity.map { $0 / massDensity } }

    var particleMass: Double {
        let h = Double(spacing)
        return massDensity * h * h * h
    }

    /// Only changes to the initial particle lattice or launch velocity reseed.
    func matchesSeed(of other: Self) -> Bool {
        return size == other.size && spacing == other.spacing && fillMin == other.fillMin && fillMax == other.fillMax
            && initialVelocity == other.initialVelocity
    }

    /// A different outlet must not teleport a parcel from the old intake.
    /// Turbulence changes the next launch angle without changing the meter.
    func matchesNozzle(of other: Self) -> Bool {
        var pump = jet
        pump?.turbulence = other.jet?.turbulence
        return pump == other.jet
    }

    public var isValid: Bool {
        (1...8).contains(iterations) && (1...6).contains(substeps) && solverValid
    }

    /// Why `isValid` is false, in words, or nil. Only for error messages.
    var fault: String? {
        if isValid { return nil }
        guard (1...8).contains(iterations) else { return "liquid iterations is \(iterations); use 1...8" }
        guard (1...6).contains(substeps) else { return "liquid substeps is \(substeps); use 1...6" }
        guard particleCount > 0 else {
            return "liquid needs at least one filled layer on each axis; \(budget.rawValue) allows \(budget.axis) spacings per side and \(budget.cells) spacing cubes"
        }
        guard particleCount <= budget.particles else {
            return "liquid fills \(particleCount) particles; \(budget.rawValue) allows \(budget.particles). Raise spacing, narrow fillMin...fillMax or change budget"
        }
        guard length(initialVelocity) <= 100 else { return "liquid initialVelocity must be at most 100 m/s" }
        guard length(gravity) <= 100 else { return "liquid gravity must be at most 100 m/s²" }
        guard (1...20_000).contains(massDensity) else { return "liquid density must be 1...20000 kg/m³" }
        guard (0...1000).contains(dynamicViscosity ?? 0) else { return "liquid dynamicViscosity must be 0...1000 Pa·s" }
        guard (0...1).contains(viscosity) else { return "liquid viscosity must be 0...1" }
        guard (0...1).contains(aeration ?? 0) else { return "liquid aeration must be 0...1" }
        guard (0...1).contains(spray ?? 0) else { return "liquid spray must be 0...1" }
        guard (0...1).contains(surfaceTension ?? 0) else { return "liquid surfaceTension must be 0...1 N/m" }
        if let jet {
            let turbulence = jet.turbulence ?? 0
            guard (0...0.25).contains(turbulence) else { return "liquid jet turbulence must be 0...0.25" }
            guard turbulence == 0 || jet.nozzleRadius != nil else { return "liquid jet turbulence needs a nozzleRadius" }
            if let outlet = jet.nozzleRadius, !(outlet > 0 && outlet <= min(jet.radius, 0.6 * spacing)) {
                return "liquid jet nozzleRadius must be above 0 and at most \(min(jet.radius, 0.6 * spacing)) m, the smaller of radius and 0.6 × spacing"
            }
            guard (spacing * 0.5...size.max()).contains(jet.radius) else {
                return "liquid jet radius must be \(spacing * 0.5)...\(size.max()) m, from half the spacing to the largest size"
            }
            guard length(jet.velocity) <= 100 else { return "liquid jet velocity must be at most 100 m/s" }
            return "liquid jet center must lie inside the liquid's size"
        }
        return "liquid settings are out of range"
    }

    /// The solver's own limits. An offline SimulationQuality may multiply
    /// the authored counts past `isValid`'s ranges for a single run.
    var solverValid: Bool {
        guard (1...budget.particles).contains(particleCount), length(initialVelocity) <= 100,
              length(gravity) <= 100, (1...20_000).contains(massDensity),
              (0...1000).contains(dynamicViscosity ?? 0),
              (0...1).contains(viscosity), (0...1).contains(aeration ?? 0), (0...1).contains(spray ?? 0),
              (0...1).contains(surfaceTension ?? 0),
              (1...32).contains(iterations), (1...96).contains(substeps) else { return false }
        guard let jet else { return true }
        let turbulence = jet.turbulence ?? 0
        guard (0...0.25).contains(turbulence), turbulence == 0 || jet.nozzleRadius != nil else { return false }
        if let outlet = jet.nozzleRadius {
            guard outlet > 0, outlet <= min(jet.radius, 0.6 * spacing) else { return false }
        }
        return (spacing * 0.5...size.max()).contains(jet.radius) && length(jet.velocity) <= 100 &&
            (0..<3).allSatisfy { abs(jet.center[$0]) <= size[$0] * 0.5 }
    }
}

/// Particle index is stable. Persist the physical arrays, fractional flow,
/// parcel in the nozzle and the discharge count for turbulent outlets.
/// Neighbours and pressure are rebuilt each tick.
public struct LiquidState: Codable, Equatable, Sendable {
    public private(set) var positions: [V3] = []
    public private(set) var velocities: [V3] = []
    private var nozzlePhase: Float?
    private var inNozzle: Int?
    private var nozzleSequence: UInt32?
    /// A reduced physical diagnostic, sufficient to reproduce the source
    /// at a checkpoint even when a pressure impulse has already ended.
    public private(set) var dissipation: LiquidDissipation?
    /// Kinetic energy converted into heat by dynamic viscosity in the
    /// last completed tick, in joules. It cannot power spray or sound.
    public private(set) var viscousHeat: Double?
    public private(set) var spray: LiquidSpray?
    /// Work on this machine in the last completed tick. Checkpoints store
    /// the physical result and optical history, never device work or timing.
    public private(set) var performance: LiquidPerformance?

    private enum CodingKeys: String, CodingKey {
        case positions, velocities, nozzlePhase, inNozzle, nozzleSequence, dissipation, viscousHeat, spray
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.positions == rhs.positions && lhs.velocities == rhs.velocities &&
        lhs.nozzlePhase == rhs.nozzlePhase && lhs.inNozzle == rhs.inNozzle &&
        lhs.nozzleSequence == rhs.nozzleSequence && lhs.dissipation == rhs.dissipation &&
        lhs.viscousHeat == rhs.viscousHeat && lhs.spray == rhs.spray
    }

    public init(settings: LiquidSettings) {
        guard settings.isValid else { return }
        let n = settings.lattice, spacing = settings.spacing
        let low = settings.size * (settings.fillMin - 0.5)
        let space = settings.size * (settings.fillMax - settings.fillMin) - V3(n) * spacing
        let first = low + 0.5 * (V3(space.x, 0, space.z) + spacing)
        let limit = (settings.size - spacing) * 0.5
        positions.reserveCapacity(settings.particleCount)
        for y in 0..<n.y {
            for z in 0..<n.z {
                for x in 0..<n.x {
                    let p = first + V3(Float(x), Float(y), Float(z)) * spacing
                    positions.append(p.clamped(lowerBound: -limit, upperBound: limit))
                }
            }
        }
        velocities = Array(repeating: settings.initialVelocity, count: positions.count)
    }

    public func valid(for settings: LiquidSettings) -> Bool {
        guard settings.solverValid, positions.count == settings.particleCount,
              positions.count == velocities.count else { return false }
        if let nozzlePhase, !(0..<1).contains(nozzlePhase) { return false }
        if nozzleSequence != nil && nozzlePhase == nil { return false }
        if let dissipation, !dissipation.valid(for: settings) { return false }
        if let viscousHeat, !viscousHeat.isFinite || viscousHeat < 0 { return false }
        if let spray, !spray.valid(for: settings) { return false }
        if let inNozzle, nozzlePhase == nil || !positions.indices.contains(inNozzle) { return false }
        let limit = (settings.size - settings.spacing) * 0.5
        return positions.indices.allSatisfy { i in
            let p = positions[i]
            return abs(p.x) <= limit.x && abs(p.y) <= limit.y && abs(p.z) <= limit.z &&
                dot(velocities[i], velocities[i]) <= 10_001
        }
    }

    /// Add a local velocity change in m/s with a smooth falloff to zero.
    public mutating func addVelocity(_ delta: V3, at center: V3, radius: Float) {
        guard radius > 0, radius.isFinite, length(delta) <= 100, positions.count == velocities.count else { return }
        for i in positions.indices {
            let d = (positions[i] - center) / radius
            let weight = 1 - dot(d, d)
            if weight > 0 {
                let v = velocities[i] + delta * (weight * weight)
                velocities[i] = v * min(1, 100 / max(0.001, length(v)))
            }
        }
    }

    /// Disengage a metered outlet without changing any parcel's motion.
    /// Game.upsert calls this when a jet moves, starts, stops or changes rate.
    public mutating func resetNozzle() {
        nozzlePhase = nil
        inNozzle = nil
        nozzleSequence = nil
    }

    /// Advance one 60 Hz game tick. Supply extra local acceleration for
    /// forces such as the inertial reaction to an accelerating container.
    public mutating func step(settings: LiquidSettings, obstacles: [LiquidObstacle] = [],
                              acceleration: V3 = .zero) {
        var bodies: [LiquidBody] = []
        step(settings: settings, obstacles: obstacles, acceleration: acceleration, bodies: &bodies)
    }

    mutating func step(settings: LiquidSettings, obstacles: [LiquidObstacle],
                       acceleration: V3 = .zero, bodies: inout [LiquidBody], velocityIterations: Int = 1) {
        guard valid(for: settings), length(acceleration) <= 1_000 else { return }
        if settings.jet?.nozzleRadius == nil { resetNozzle() }
        var solver = LiquidSolver(settings, velocityIterations: velocityIterations)
        solver.spray = (settings.spray ?? 0) > 0 ? (spray ?? LiquidSpray()) : nil
        spray = nil
        solver.advance(positions: &positions, velocities: &velocities,
                       obstacles: settings.collisions ? obstacles : [], acceleration: acceleration,
                       nozzlePhase: &nozzlePhase, inNozzle: &inNozzle, nozzleSequence: &nozzleSequence, bodies: &bodies)
        dissipation = solver.dissipation
        viscousHeat = solver.viscousHeat > 0 ? solver.viscousHeat : nil
        spray = solver.spray
        performance = solver.performance
    }
}
