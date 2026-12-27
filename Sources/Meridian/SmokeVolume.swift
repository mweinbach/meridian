import Foundation

/// Simulation behavior for a `SmokeVolume`.
public enum SmokeVolumeKind: String, Codable, CaseIterable, Sendable {
    /// Passive smoke Advection/buoyancy/dissolve without combustion.
    case smoke
    /// Fuel-burning fire producing heat (no soot added to density during combustion).
    case fire
    /// Fuel-burning fire producing both heat and soot density.
    case fireAndSmoke
}

/// Maximum number of point-light samples generated from a hot domain.
public enum SmokeFireLighting: String, Codable, CaseIterable, Sendable {
    case off, live, offline
}

/// Emitter volume shape for a `SmokeEmitter`.
public enum SmokeEmitterShape: String, Codable, CaseIterable, Sendable {
    case sphere
    case box
    case cylinder
}

/// A 3D Eulerian smoke/fire domain or static heterogeneous fog box attached to an `Entity`
/// via `Entity.smokeVolume`. The entity's world transform and `scale` define the oriented
/// bounding box `[-0.5, 0.5]^3 * scale`. Optional fields are omitted from saved JSON when `nil`.
public struct SmokeVolume: Codable, Equatable, Sendable {
    public static let axisRange: ClosedRange<Int> = 8...256
    public static let maximumCells = 4_194_304
    /// Two full-size domains, including any smaller grids sharing the scene.
    public static let maximumSceneCells = 2 * maximumCells
    /// Work of one full-size pressure projection at the default 32 iterations.
    public static let maximumPressureUpdates = maximumCells * 32
    static let legacyMaximumCells = 1_048_576
    static let legacyMaximumAxis = 128
    public static let maximumActiveVolumes = 8
    public static let buoyancyRange: ClosedRange<Float> = -50...50
    public static let smokeWeightRange: ClosedRange<Float> = -50...50
    public static let vorticityRange: ClosedRange<Float> = 0...20
    public static let decayRange: ClosedRange<Float> = 0...20
    public static let burnRateRange: ClosedRange<Float> = 0...20
    public static let heatReleaseRange: ClosedRange<Float> = 0...20
    public static let sootYieldRange: ClosedRange<Float> = 0...10
    public static let diffusionRange: ClosedRange<Float> = 0...5
    public static let pressureIterationsRange: ClosedRange<Int> = 8...120
    public static let densityScaleRange: ClosedRange<Float> = 0.01...100
    public static let anisotropyRange: ClosedRange<Float> = -0.9...0.9
    public static let emissionStrengthRange: ClosedRange<Float> = 0...500
    public static let temperatureKelvinRange: ClosedRange<Float> = 100...20_000
    public static let stepSizeRange: ClosedRange<Float> = 0.25...4.0
    public static let ambientDensityRange: ClosedRange<Float> = 0...10
    public static let noiseAmountRange: ClosedRange<Float> = 0...1
    public static let noiseScaleRange: ClosedRange<Float> = 0.05...64
    public static let dragStrengthRange: ClosedRange<Float> = 0...100

    /// Grid resolution `[nx, ny, nz]`. See axisRange, maximumCells and maximumPressureUpdates.
    public var resolution: [Int]
    public var kind: SmokeVolumeKind
    /// Upward buoyancy acceleration per unit temperature in domain-local `+Y` (`-50...50`).
    public var buoyancy: Float
    /// Downward weight acceleration per unit smoke density (`-50...50`).
    public var smokeWeight: Float
    /// Vorticity confinement strength (`0...20`).
    public var vorticity: Float
    /// Exponential density decay per second (`0...20`; `0` never dissolves).
    public var dissolve: Float
    /// Exponential temperature decay per second toward ambient `0` (`0...20`).
    public var cooling: Float
    /// Fuel consumption rate per second (`0...20`).
    public var burnRate: Float
    /// Temperature added per unit burned fuel (`0...20`).
    public var heatRelease: Float
    /// Smoke density added per unit burned fuel when `kind == .fireAndSmoke` (`0...10`).
    public var sootYield: Float
    /// Explicit/implicit velocity viscosity (`0...5`).
    public var viscosity: Float
    /// Scalar density diffusion (`0...5`).
    public var diffusion: Float
    /// Red-Black Gauss-Seidel pressure solver iterations per tick (`8...120`).
    public var pressureIterations: Int
    /// Open zero-pressure outflow bounds (`true`) vs closed solid walls (`false`).
    public var openBounds: Bool
    /// When `openBounds` is `true`, optionally keep the `-Y` floor closed. Default `false`.
    public var closedFloor: Bool?

    // MARK: Shading / Look

    /// Linear RGB smoke scattering albedo (`0...1` per channel).
    public var color: V3
    /// Extinction multiplier in 1/m (`0.01...100`).
    public var densityScale: Float
    /// Henyey-Greenstein phase asymmetry `g` (`-0.9...0.9`).
    public var anisotropy: Float
    /// Blackbody fire emission brightness multiplier (`0...500`).
    public var emissionStrength: Float
    /// Optional linear RGB tint multiplying blackbody fire emission (`0...10`, default white).
    public var blackbodyTint: V3?
    /// Optional `[minK, maxK]` Kelvin mapping for normalized temperature `0...1` (default `[800, 3200]`).
    public var temperatureRange: [Float]?
    /// Optional raymarch step size in voxels (`0.25...4.0`, default `0.75`).
    public var stepSize: Float?
    /// Optional uniform/noisy static local fog density added everywhere inside the box (`0...10`, default `0`).
    public var ambientDensity: Float?
    /// Optional 3D fBM breakup fraction for `ambientDensity` (`0...1`, default `0`).
    public var noiseAmount: Float?
    /// Optional spatial frequency of `ambientDensity` noise in cycles per domain (`0.05...64`, default `3.0`).
    public var noiseScale: Float?
    /// Optional aerodynamic drag strength pushing dynamic rigid bodies and deformables
    /// toward local smoke velocity (`0...100`, default `nil` / `0`).
    public var dragStrength: Float?
    /// Omitted in old scenes. Emission is visible without spending point lights.
    public var fireLighting: SmokeFireLighting?
    /// Whether this domain simulates and renders (default `true`).
    public var enabled: Bool?

    public init(
        resolution: [Int] = [32, 32, 32],
        kind: SmokeVolumeKind = .smoke,
        buoyancy: Float = 2.5,
        smokeWeight: Float = 0.15,
        vorticity: Float = 1.5,
        dissolve: Float = 0.25,
        cooling: Float = 1.8,
        burnRate: Float = 4.0,
        heatRelease: Float = 2.5,
        sootYield: Float = 1.2,
        viscosity: Float = 0.0,
        diffusion: Float = 0.0,
        pressureIterations: Int = 32,
        openBounds: Bool = true,
        closedFloor: Bool? = nil,
        color: V3 = V3(0.75, 0.75, 0.78),
        densityScale: Float = 4.0,
        anisotropy: Float = 0.35,
        emissionStrength: Float = 12.0,
        blackbodyTint: V3? = nil,
        temperatureRange: [Float]? = nil,
        stepSize: Float? = nil,
        ambientDensity: Float? = nil,
        noiseAmount: Float? = nil,
        noiseScale: Float? = nil,
        enabled: Bool? = nil,
        dragStrength: Float? = nil,
        fireLighting: SmokeFireLighting? = nil
    ) {
        self.resolution = resolution
        self.kind = kind
        self.buoyancy = buoyancy
        self.smokeWeight = smokeWeight
        self.vorticity = vorticity
        self.dissolve = dissolve
        self.cooling = cooling
        self.burnRate = burnRate
        self.heatRelease = heatRelease
        self.sootYield = sootYield
        self.viscosity = viscosity
        self.diffusion = diffusion
        self.pressureIterations = pressureIterations
        self.openBounds = openBounds
        self.closedFloor = closedFloor
        self.color = color
        self.densityScale = densityScale
        self.anisotropy = anisotropy
        self.emissionStrength = emissionStrength
        self.blackbodyTint = blackbodyTint
        self.temperatureRange = temperatureRange
        self.stepSize = stepSize
        self.ambientDensity = ambientDensity
        self.noiseAmount = noiseAmount
        self.noiseScale = noiseScale
        self.enabled = enabled
        self.dragStrength = dragStrength
        self.fireLighting = fireLighting
    }

    private enum CodingKeys: String, CodingKey {
        case resolution, kind, buoyancy, smokeWeight, vorticity, dissolve, cooling
        case burnRate, heatRelease, sootYield, viscosity, diffusion
        case pressureIterations, openBounds, closedFloor
        case color, densityScale, anisotropy, emissionStrength
        case blackbodyTint, temperatureRange, stepSize
        case ambientDensity, noiseAmount, noiseScale, enabled, dragStrength, fireLighting
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            resolution: try c.decodeIfPresent([Int].self, forKey: .resolution) ?? [32, 32, 32],
            kind: try c.decodeIfPresent(SmokeVolumeKind.self, forKey: .kind) ?? .smoke,
            buoyancy: try c.decodeIfPresent(Float.self, forKey: .buoyancy) ?? 2.5,
            smokeWeight: try c.decodeIfPresent(Float.self, forKey: .smokeWeight) ?? 0.15,
            vorticity: try c.decodeIfPresent(Float.self, forKey: .vorticity) ?? 1.5,
            dissolve: try c.decodeIfPresent(Float.self, forKey: .dissolve) ?? 0.25,
            cooling: try c.decodeIfPresent(Float.self, forKey: .cooling) ?? 1.8,
            burnRate: try c.decodeIfPresent(Float.self, forKey: .burnRate) ?? 4.0,
            heatRelease: try c.decodeIfPresent(Float.self, forKey: .heatRelease) ?? 2.5,
            sootYield: try c.decodeIfPresent(Float.self, forKey: .sootYield) ?? 1.2,
            viscosity: try c.decodeIfPresent(Float.self, forKey: .viscosity) ?? 0.0,
            diffusion: try c.decodeIfPresent(Float.self, forKey: .diffusion) ?? 0.0,
            pressureIterations: try c.decodeIfPresent(Int.self, forKey: .pressureIterations) ?? 32,
            openBounds: try c.decodeIfPresent(Bool.self, forKey: .openBounds) ?? true,
            closedFloor: try c.decodeIfPresent(Bool.self, forKey: .closedFloor),
            color: try c.decodeIfPresent(V3.self, forKey: .color) ?? V3(0.75, 0.75, 0.78),
            densityScale: try c.decodeIfPresent(Float.self, forKey: .densityScale) ?? 4.0,
            anisotropy: try c.decodeIfPresent(Float.self, forKey: .anisotropy) ?? 0.35,
            emissionStrength: try c.decodeIfPresent(Float.self, forKey: .emissionStrength) ?? 12.0,
            blackbodyTint: try c.decodeIfPresent(V3.self, forKey: .blackbodyTint),
            temperatureRange: try c.decodeIfPresent([Float].self, forKey: .temperatureRange),
            stepSize: try c.decodeIfPresent(Float.self, forKey: .stepSize),
            ambientDensity: try c.decodeIfPresent(Float.self, forKey: .ambientDensity),
            noiseAmount: try c.decodeIfPresent(Float.self, forKey: .noiseAmount),
            noiseScale: try c.decodeIfPresent(Float.self, forKey: .noiseScale),
            enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled),
            dragStrength: try c.decodeIfPresent(Float.self, forKey: .dragStrength),
            fireLighting: try c.decodeIfPresent(SmokeFireLighting.self, forKey: .fireLighting)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(resolution, forKey: .resolution)
        try c.encode(kind, forKey: .kind)
        try c.encode(buoyancy, forKey: .buoyancy)
        try c.encode(smokeWeight, forKey: .smokeWeight)
        try c.encode(vorticity, forKey: .vorticity)
        try c.encode(dissolve, forKey: .dissolve)
        try c.encode(cooling, forKey: .cooling)
        try c.encode(burnRate, forKey: .burnRate)
        try c.encode(heatRelease, forKey: .heatRelease)
        try c.encode(sootYield, forKey: .sootYield)
        try c.encode(viscosity, forKey: .viscosity)
        try c.encode(diffusion, forKey: .diffusion)
        try c.encode(pressureIterations, forKey: .pressureIterations)
        try c.encode(openBounds, forKey: .openBounds)
        try c.encodeIfPresent(closedFloor, forKey: .closedFloor)
        try c.encode(color, forKey: .color)
        try c.encode(densityScale, forKey: .densityScale)
        try c.encode(anisotropy, forKey: .anisotropy)
        try c.encode(emissionStrength, forKey: .emissionStrength)
        try c.encodeIfPresent(blackbodyTint, forKey: .blackbodyTint)
        try c.encodeIfPresent(temperatureRange, forKey: .temperatureRange)
        try c.encodeIfPresent(stepSize, forKey: .stepSize)
        try c.encodeIfPresent(ambientDensity, forKey: .ambientDensity)
        try c.encodeIfPresent(noiseAmount, forKey: .noiseAmount)
        try c.encodeIfPresent(noiseScale, forKey: .noiseScale)
        try c.encodeIfPresent(enabled, forKey: .enabled)
        try c.encodeIfPresent(dragStrength, forKey: .dragStrength)
        try c.encodeIfPresent(fireLighting, forKey: .fireLighting)
    }

    public var isEnabled: Bool { enabled != false }
    public var hasClosedFloor: Bool { closedFloor == true || !openBounds }
    public var resolvedBlackbodyTint: V3 { blackbodyTint ?? V3(repeating: 1) }
    public var resolvedMinKelvin: Float { temperatureRange?.first ?? 800 }
    public var resolvedMaxKelvin: Float { (temperatureRange?.count ?? 0) >= 2 ? temperatureRange![1] : 3200 }
    public var resolvedStepSize: Float { stepSize ?? 0.75 }
    public var resolvedAmbientDensity: Float { ambientDensity ?? 0 }
    public var resolvedNoiseAmount: Float { noiseAmount ?? 0 }
    public var resolvedNoiseScale: Float { noiseScale ?? 3.0 }
    public var resolvedDragStrength: Float { dragStrength ?? 0 }
    public var nx: Int { resolution.count == 3 ? resolution[0] : 0 }
    public var ny: Int { resolution.count == 3 ? resolution[1] : 0 }
    public var nz: Int { resolution.count == 3 ? resolution[2] : 0 }
    public var cellCount: Int {
        guard Self.validAxes(nx, ny, nz) else { return 0 }
        return nx * ny * nz
    }

    static func validAxes(_ x: Int, _ y: Int, _ z: Int) -> Bool {
        axisRange.contains(x) && axisRange.contains(y) && axisRange.contains(z)
    }

    static func validGrid(_ x: Int, _ y: Int, _ z: Int) -> Bool {
        validAxes(x, y, z) && x * y * z <= maximumCells
    }

    /// Dense solver array payload, excluding packed render snapshots and cache I/O.
    public var solverBytes: Int {
        let cells = cellCount
        guard cells > 0 else { return 0 }
        let faces = 3 * cells + nx * ny + nx * nz + ny * nz
        return (7 * cells + 2 * faces) * MemoryLayout<Float>.stride + cells
    }

    public var maximumPressureIterations: Int {
        min(Self.pressureIterationsRange.upperBound, Self.maximumPressureUpdates / max(1, cellCount))
    }

    public var isHighResolution: Bool {
        Self.isHighResolution(nx, ny, nz)
    }

    static func isHighResolution(_ x: Int, _ y: Int, _ z: Int) -> Bool {
        max(x, y, z) > legacyMaximumAxis || (validAxes(x, y, z) && x * y * z > legacyMaximumCells)
    }

    public var fault: String? {
        guard resolution.count == 3 else {
            return "smokeVolume resolution must have 3 integers [nx, ny, nz]"
        }
        let (x, y, z) = (resolution[0], resolution[1], resolution[2])
        guard Self.validAxes(x, y, z) else {
            return "smokeVolume resolution \(resolution) has an axis outside \(Self.axisRange)"
        }
        let total = Int64(x) * Int64(y) * Int64(z)
        guard total <= Int64(Self.maximumCells) else {
            return "smokeVolume resolution \(resolution) has \(total) cells; maximum is \(Self.maximumCells)"
        }
        guard buoyancy.isFinite && Self.buoyancyRange.contains(buoyancy) else {
            return "smokeVolume buoyancy is \(buoyancy); expected -50...50"
        }
        guard smokeWeight.isFinite && Self.smokeWeightRange.contains(smokeWeight) else {
            return "smokeVolume smokeWeight is \(smokeWeight); expected -50...50"
        }
        guard vorticity.isFinite && Self.vorticityRange.contains(vorticity) else {
            return "smokeVolume vorticity is \(vorticity); expected 0...20"
        }
        guard dissolve.isFinite && Self.decayRange.contains(dissolve) else {
            return "smokeVolume dissolve is \(dissolve); expected 0...20"
        }
        guard cooling.isFinite && Self.decayRange.contains(cooling) else {
            return "smokeVolume cooling is \(cooling); expected 0...20"
        }
        guard burnRate.isFinite && Self.burnRateRange.contains(burnRate) else {
            return "smokeVolume burnRate is \(burnRate); expected 0...20"
        }
        guard heatRelease.isFinite && Self.heatReleaseRange.contains(heatRelease) else {
            return "smokeVolume heatRelease is \(heatRelease); expected 0...20"
        }
        guard sootYield.isFinite && Self.sootYieldRange.contains(sootYield) else {
            return "smokeVolume sootYield is \(sootYield); expected 0...10"
        }
        guard viscosity.isFinite && Self.diffusionRange.contains(viscosity) else {
            return "smokeVolume viscosity is \(viscosity); expected 0...5"
        }
        guard diffusion.isFinite && Self.diffusionRange.contains(diffusion) else {
            return "smokeVolume diffusion is \(diffusion); expected 0...5"
        }
        guard Self.pressureIterationsRange.contains(pressureIterations) else {
            return "smokeVolume pressureIterations is \(pressureIterations); expected 8...120"
        }
        guard pressureIterations <= maximumPressureIterations else {
            return "smokeVolume resolution \(resolution) allows at most \(maximumPressureIterations) pressureIterations per tick"
        }
        for i in 0..<3 {
            guard color[i].isFinite && (0...1).contains(color[i]) else {
                return "smokeVolume color components must be in 0...1"
            }
        }
        guard densityScale.isFinite && Self.densityScaleRange.contains(densityScale) else {
            return "smokeVolume densityScale is \(densityScale); expected 0.01...100"
        }
        guard anisotropy.isFinite && Self.anisotropyRange.contains(anisotropy) else {
            return "smokeVolume anisotropy is \(anisotropy); expected -0.9...0.9"
        }
        guard emissionStrength.isFinite && Self.emissionStrengthRange.contains(emissionStrength) else {
            return "smokeVolume emissionStrength is \(emissionStrength); expected 0...500"
        }
        if let tint = blackbodyTint {
            for i in 0..<3 {
                guard tint[i].isFinite && (0...10).contains(tint[i]) else {
                    return "smokeVolume blackbodyTint components must be in 0...10"
                }
            }
        }
        if let range = temperatureRange {
            guard range.count == 2,
                  range[0].isFinite && Self.temperatureKelvinRange.contains(range[0]),
                  range[1].isFinite && Self.temperatureKelvinRange.contains(range[1]),
                  range[1] > range[0] else {
                return "smokeVolume temperatureRange must be [minK, maxK] in 100...20000 with maxK > minK"
            }
        }
        if let stepSize {
            guard stepSize.isFinite && Self.stepSizeRange.contains(stepSize) else {
                return "smokeVolume stepSize is \(stepSize); expected 0.25...4.0"
            }
        }
        if let ambientDensity {
            guard ambientDensity.isFinite && Self.ambientDensityRange.contains(ambientDensity) else {
                return "smokeVolume ambientDensity is \(ambientDensity); expected 0...10"
            }
        }
        if let noiseAmount {
            guard noiseAmount.isFinite && Self.noiseAmountRange.contains(noiseAmount) else {
                return "smokeVolume noiseAmount is \(noiseAmount); expected 0...1"
            }
        }
        if let noiseScale {
            guard noiseScale.isFinite && Self.noiseScaleRange.contains(noiseScale) else {
                return "smokeVolume noiseScale is \(noiseScale); expected 0.05...64"
            }
        }
        if let dragStrength {
            guard dragStrength.isFinite && Self.dragStrengthRange.contains(dragStrength) else {
                return "smokeVolume dragStrength is \(dragStrength); expected 0...100"
            }
        }
        return nil
    }

    /// Run after individual validation, before an edit or restore can allocate live grids.
    /// Existing scenes containing only old-style resolutions retain their original behavior.
    struct SceneBudget {
        private var cells = 0
        private var extended = false

        mutating func include(_ volume: SmokeVolume, for id: String) throws {
            cells += volume.cellCount
            extended = extended || volume.isHighResolution
            if extended && cells > SmokeVolume.maximumSceneCells {
                throw SceneError.invalidEntity(id, reason: "high-resolution smoke scenes allow \(SmokeVolume.maximumSceneCells) cells across all smokeVolume domains; reduce resolution or remove a domain")
            }
        }
    }

    public func validate(for entityID: String) throws {
        if let reason = fault {
            throw SceneError.invalidEntity(entityID, reason: reason)
        }
    }
}

/// Source injecting density, temperature, fuel, and velocity into overlapping `SmokeVolume` domains.
public struct SmokeEmitter: Codable, Equatable, Sendable {
    public static let densityRange: ClosedRange<Float> = 0...50
    public static let temperatureRange: ClosedRange<Float> = 0...20
    public static let fuelRange: ClosedRange<Float> = 0...20
    public static let speedLimit: Float = 100
    public static let noiseRange: ClosedRange<Float> = 0...1
    public static let rateRange: ClosedRange<Float> = 0...60

    public var shape: SmokeEmitterShape
    public var density: Float
    public var temperature: Float
    public var fuel: Float
    /// Initial injection velocity in m/s (rotated by the emitter's orientation).
    public var velocity: V3
    /// Deterministic 3D value-noise breakup fraction (`0...1`, default `0.25`).
    public var noise: Float?
    /// Injection/blend rate per second (`0...60`, default `10`).
    public var rate: Float
    /// Whether this emitter injects (default `true`).
    public var enabled: Bool?

    public init(
        shape: SmokeEmitterShape = .sphere,
        density: Float = 1.5,
        temperature: Float = 2.0,
        fuel: Float = 0.0,
        velocity: V3 = V3(0, 1.5, 0),
        noise: Float? = nil,
        rate: Float = 10.0,
        enabled: Bool? = nil
    ) {
        self.shape = shape
        self.density = density
        self.temperature = temperature
        self.fuel = fuel
        self.velocity = velocity
        self.noise = noise
        self.rate = rate
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case shape, density, temperature, fuel, velocity, noise, rate, enabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            shape: try c.decodeIfPresent(SmokeEmitterShape.self, forKey: .shape) ?? .sphere,
            density: try c.decodeIfPresent(Float.self, forKey: .density) ?? 1.5,
            temperature: try c.decodeIfPresent(Float.self, forKey: .temperature) ?? 2.0,
            fuel: try c.decodeIfPresent(Float.self, forKey: .fuel) ?? 0.0,
            velocity: try c.decodeIfPresent(V3.self, forKey: .velocity) ?? V3(0, 1.5, 0),
            noise: try c.decodeIfPresent(Float.self, forKey: .noise),
            rate: try c.decodeIfPresent(Float.self, forKey: .rate) ?? 10.0,
            enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shape, forKey: .shape)
        try c.encode(density, forKey: .density)
        try c.encode(temperature, forKey: .temperature)
        try c.encode(fuel, forKey: .fuel)
        try c.encode(velocity, forKey: .velocity)
        try c.encodeIfPresent(noise, forKey: .noise)
        try c.encode(rate, forKey: .rate)
        try c.encodeIfPresent(enabled, forKey: .enabled)
    }

    public var isEnabled: Bool { enabled != false }
    public var resolvedNoise: Float { noise ?? 0.25 }

    public var fault: String? {
        guard density.isFinite && Self.densityRange.contains(density) else {
            return "smokeEmitter density is \(density); expected 0...50"
        }
        guard temperature.isFinite && Self.temperatureRange.contains(temperature) else {
            return "smokeEmitter temperature is \(temperature); expected 0...20"
        }
        guard fuel.isFinite && Self.fuelRange.contains(fuel) else {
            return "smokeEmitter fuel is \(fuel); expected 0...20"
        }
        for i in 0..<3 {
            guard velocity[i].isFinite else {
                return "smokeEmitter velocity must be finite"
            }
        }
        let speedSq = dot(velocity, velocity)
        guard speedSq.isFinite && speedSq <= Self.speedLimit * Self.speedLimit else {
            return "smokeEmitter velocity magnitude must be at most \(Self.speedLimit) m/s"
        }
        if let noise {
            guard noise.isFinite && Self.noiseRange.contains(noise) else {
                return "smokeEmitter noise is \(noise); expected 0...1"
            }
        }
        guard rate.isFinite && Self.rateRange.contains(rate) else {
            return "smokeEmitter rate is \(rate); expected 0...60"
        }
        return nil
    }

    public func validate(for entityID: String) throws {
        if let reason = fault {
            throw SceneError.invalidEntity(entityID, reason: reason)
        }
    }
}

/// Summary statistics for a `SmokeVolume` domain.
public struct SmokeVolumeReport: Codable, Equatable, Sendable {
    public let name: String
    public let resolution: [Int]
    /// Available for high-resolution domains even before their first allocation.
    public let estimatedSolverBytes: Int?
    public let maximumPressureIterations: Int?
    public let totalDensity: Double
    public let totalMass: Double
    public let totalFuel: Double
    public let maxDensity: Float
    public let maxTemperature: Float
    public let maxSpeed: Float
    public let activeCellCount: Int
    public let solidCellCount: Int
    public let stepTick: Int
    public let preProjectionRMSDivergence: Float
    public let postProjectionRMSDivergence: Float
    /// Transient topology of the last scalar advection. Rebuilt after playback.
    public let scalarWork: SmokeBrickReport?

    public init(
        name: String, resolution: [Int], totalDensity: Double, totalMass: Double, totalFuel: Double,
        maxDensity: Float, maxTemperature: Float, maxSpeed: Float, activeCellCount: Int,
        solidCellCount: Int, stepTick: Int, preProjectionRMSDivergence: Float,
        postProjectionRMSDivergence: Float, scalarWork: SmokeBrickReport? = nil
    ) {
        self.name = name
        self.resolution = resolution
        let domain = SmokeVolume(resolution: resolution)
        self.estimatedSolverBytes = domain.isHighResolution ? domain.solverBytes : nil
        self.maximumPressureIterations = domain.isHighResolution ? domain.maximumPressureIterations : nil
        self.totalDensity = totalDensity
        self.totalMass = totalMass
        self.totalFuel = totalFuel
        self.maxDensity = maxDensity
        self.maxTemperature = maxTemperature
        self.maxSpeed = maxSpeed
        self.activeCellCount = activeCellCount
        self.solidCellCount = solidCellCount
        self.stepTick = stepTick
        self.preProjectionRMSDivergence = preProjectionRMSDivergence
        self.postProjectionRMSDivergence = postProjectionRMSDivergence
        self.scalarWork = scalarWork
    }
}

/// Trilinear sample of a `SmokeVolume` at a world-space point.
public struct SmokeVolumeSample: Codable, Equatable, Sendable {
    public let point: D3
    public let density: Float
    public let temperature: Float
    public let fuel: Float
    public let velocity: V3

    public init(point: D3, density: Float, temperature: Float, fuel: Float, velocity: V3) {
        self.point = point
        self.density = density
        self.temperature = temperature
        self.fuel = fuel
        self.velocity = velocity
    }
}

/// Portable row-major 4x4 affine matrix used by `RenderVolume`.
public struct VolumeMatrix: Equatable, Sendable, BitwiseCopyable {
    public var r0, r1, r2, r3: V4

    public init(r0: V4, r1: V4, r2: V4, r3: V4) {
        self.r0 = r0; self.r1 = r1; self.r2 = r2; self.r3 = r3
    }

    public static let identity = VolumeMatrix(
        r0: V4(1, 0, 0, 0), r1: V4(0, 1, 0, 0), r2: V4(0, 0, 1, 0), r3: V4(0, 0, 0, 1)
    )

    @inline(__always)
    public func transformPoint(_ p: V3) -> V3 {
        let x = r0.x * p.x + r0.y * p.y + r0.z * p.z + r0.w
        let y = r1.x * p.x + r1.y * p.y + r1.z * p.z + r1.w
        let z = r2.x * p.x + r2.y * p.y + r2.z * p.z + r2.w
        return V3(x, y, z)
    }

    @inline(__always)
    public func transformVector(_ v: V3) -> V3 {
        let x = r0.x * v.x + r0.y * v.y + r0.z * v.z
        let y = r1.x * v.x + r1.y * v.y + r1.z * v.z
        let z = r2.x * v.x + r2.y * v.y + r2.z * v.z
        return V3(x, y, z)
    }
}

/// Portable IEEE-754 binary16 (half-float) packing/unpacking so CPU and Metal
/// `.rg16Float` 3D textures share identical voxel quantization on every target.
enum VolumeHalf {
    /// Convert a finite non-negative (or signed) Float32 to IEEE-754 binary16 bits.
    @inline(__always)
    static func pack(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exp = Int((bits >> 23) & 0xFF) - 127
        let frac = bits & 0x7FFFFF
        if exp == 128 {
            return sign | (frac == 0 ? 0x7C00 : 0x7E00)
        }
        if exp > 15 {
            // Clamp to finite max half (65504) to prevent Inf in shaders.
            return sign | 0x7BFF
        }
        if exp < -14 {
            if exp < -24 { return sign }
            let shift = UInt32(-14 - exp)
            let mant = (frac | 0x800000) >> (shift + 13)
            return sign | UInt16(mant)
        }
        let hExp = UInt16(exp + 15) << 10
        let hFrac = UInt16(frac >> 13)
        return sign | hExp | hFrac
    }

    static func unpackSlow(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let exp = Int((bits >> 10) & 0x1F)
        let frac = UInt32(bits & 0x03FF)
        if exp == 0 {
            if frac == 0 { return Float(bitPattern: sign) }
            var m = frac
            var e = -14
            while (m & 0x0400) == 0 {
                m <<= 1
                e -= 1
            }
            m &= 0x03FF
            return Float(bitPattern: sign | UInt32(e + 127) << 23 | (m << 13))
        }
        if exp == 31 {
            return Float(bitPattern: sign | 0x7F800000 | (frac << 13))
        }
        return Float(bitPattern: sign | UInt32(exp - 15 + 127) << 23 | (frac << 13))
    }

    static let lut: [Float] = {
        var table = [Float](repeating: 0, count: 65536)
        for i in 0..<65536 {
            table[i] = unpackSlow(UInt16(i))
        }
        return table
    }()

    @inline(__always)
    static func unpack(_ bits: UInt16) -> Float {
        lut[Int(bits)]
    }
}

/// Immutable packed RG16F voxel payload `(density, temperature)` shared across `RenderVolume` copies.
final class RenderVolumeStorage: Sendable {
    let data: [UInt16]
    let gridNX, gridNY, gridNZ: Int
    let bricks: SmokeBricks?

    init(gridNX: Int, gridNY: Int, gridNZ: Int, data: [UInt16], bricks: SmokeBricks? = nil) {
        self.bricks = bricks
        self.gridNX = gridNX
        self.gridNY = gridNY
        self.gridNZ = gridNZ
        self.data = data
    }

    static let empty = RenderVolumeStorage(gridNX: 1, gridNY: 1, gridNZ: 1, data: [0, 0])
}

/// Compact camera-relative render snapshot of one `SmokeVolume` for CPU and Metal renderers.
public struct RenderVolume: Sendable, Equatable {
    public let id: String
    /// Maps camera-relative world position to normalized box UVW `[0, 1]^3`.
    public var worldToLocal: VolumeMatrix
    /// Maps normalized box UVW `[0, 1]^3` to camera-relative world position.
    public var localToWorld: VolumeMatrix
    /// Nominal domain resolution (used for raymarch voxel step size).
    public let nx, ny, nz: Int
    /// Bound CPU and GPU ray work alike while retaining the original cap on legacy grids.
    let marchStepLimit: Int
    /// Actual packed texture dimensions (1x1x1 when only static ambient fog is present).
    public var textureNX: Int { storage.gridNX }
    public var textureNY: Int { storage.gridNY }
    public var textureNZ: Int { storage.gridNZ }
    /// Interleaved IEEE-754 RG16F `(density, temperature)` of length `2 * textureNX * textureNY * textureNZ`.
    public var packedRG16F: [UInt16] { storage.data }
    public let color: V3
    public let densityScale: Float
    public let anisotropy: Float
    public let emissionStrength: Float
    public let blackbodyTint: V3
    public let minKelvin: Float
    public let maxKelvin: Float
    public let stepSize: Float
    public let ambientDensity: Float
    public let noiseAmount: Float
    public let noiseScale: Float
    public let revision: UInt64
    let storage: RenderVolumeStorage

    init(
        id: String,
        worldToLocal: VolumeMatrix,
        localToWorld: VolumeMatrix,
        nx: Int, ny: Int, nz: Int,
        color: V3, densityScale: Float, anisotropy: Float,
        emissionStrength: Float, blackbodyTint: V3,
        minKelvin: Float, maxKelvin: Float, stepSize: Float,
        ambientDensity: Float, noiseAmount: Float, noiseScale: Float,
        revision: UInt64, storage: RenderVolumeStorage
    ) {
        self.id = id
        self.worldToLocal = worldToLocal
        self.localToWorld = localToWorld
        self.nx = nx; self.ny = ny; self.nz = nz
        self.marchStepLimit = SmokeVolume.isHighResolution(nx, ny, nz) ? 512 : 256
        self.color = color
        self.densityScale = densityScale
        self.anisotropy = anisotropy
        self.emissionStrength = emissionStrength
        self.blackbodyTint = blackbodyTint
        self.minKelvin = minKelvin
        self.maxKelvin = maxKelvin
        self.stepSize = stepSize
        self.ambientDensity = ambientDensity
        self.noiseAmount = noiseAmount
        self.noiseScale = noiseScale
        self.revision = revision
        self.storage = storage
    }

    /// Shift transforms by `displacement` when constructing a mirrored planar reflection scene.
    func shifted(by displacement: V3) -> RenderVolume {
        // New camera-relative p' = p + displacement => p = p' - displacement.
        let r0 = worldToLocal.r0
        let r1 = worldToLocal.r1
        let r2 = worldToLocal.r2
        let w0 = r0.w - (r0.x * displacement.x + r0.y * displacement.y + r0.z * displacement.z)
        let w1 = r1.w - (r1.x * displacement.x + r1.y * displacement.y + r1.z * displacement.z)
        let w2 = r2.w - (r2.x * displacement.x + r2.y * displacement.y + r2.z * displacement.z)
        var copy = self
        copy.worldToLocal = VolumeMatrix(
            r0: V4(r0.x, r0.y, r0.z, w0),
            r1: V4(r1.x, r1.y, r1.z, w1),
            r2: V4(r2.x, r2.y, r2.z, w2),
            r3: worldToLocal.r3
        )
        let l0 = localToWorld.r0
        let l1 = localToWorld.r1
        let l2 = localToWorld.r2
        copy.localToWorld = VolumeMatrix(
            r0: V4(l0.x, l0.y, l0.z, l0.w + displacement.x),
            r1: V4(l1.x, l1.y, l1.z, l1.w + displacement.y),
            r2: V4(l2.x, l2.y, l2.z, l2.w + displacement.z),
            r3: localToWorld.r3
        )
        return copy
    }

    public static func == (lhs: RenderVolume, rhs: RenderVolume) -> Bool {
        lhs.id == rhs.id
            && lhs.revision == rhs.revision
            && lhs.nx == rhs.nx && lhs.ny == rhs.ny && lhs.nz == rhs.nz
            && lhs.worldToLocal == rhs.worldToLocal
            && lhs.localToWorld == rhs.localToWorld
            && lhs.color == rhs.color
            && lhs.densityScale == rhs.densityScale
            && lhs.anisotropy == rhs.anisotropy
            && lhs.emissionStrength == rhs.emissionStrength
            && lhs.blackbodyTint == rhs.blackbodyTint
            && lhs.minKelvin == rhs.minKelvin
            && lhs.maxKelvin == rhs.maxKelvin
            && lhs.stepSize == rhs.stepSize
            && lhs.ambientDensity == rhs.ambientDensity
            && lhs.noiseAmount == rhs.noiseAmount
            && lhs.noiseScale == rhs.noiseScale
            && (lhs.storage === rhs.storage || lhs.storage.data == rhs.storage.data)
    }
}
