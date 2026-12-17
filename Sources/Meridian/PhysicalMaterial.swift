import Foundation

/// Bulk mechanics, independent of the renderer's microfacet roughness.
/// Density is kg/m³, Young's modulus Pa and RMS relief metres. The
/// remaining coefficients are dimensionless. Porosity is the open fraction.
public struct PhysicalMaterial: Codable, Equatable, Sendable {
    public var density, youngModulus, poissonRatio, lossFactor: Double
    public var friction, restitution, roughness, porosity: Double
    /// Resistance to rolling and to spinning in place, for a ball, a capsule
    /// or a cylinder: the moment that opposes the turn, over the load on
    /// the contact times the radius the body rolls on. A ball rolling on a
    /// level floor loses speed as if dragged by `rolling` times its weight,
    /// and stands still on a slope whose tangent is less. Absent, both
    /// follow from relief, stiffness, loss and friction and from the load,
    /// and are small for a hard smooth pair: see `RollingPatch`. Of two
    /// materials that meet, the larger decides.
    public var rolling, spin: Double?

    public init(density: Double, youngModulus: Double, poissonRatio: Double = 0.3, lossFactor: Double = 0.035,
                friction: Double = 0.6, restitution: Double = 0.15, roughness: Double = 0.0001,
                porosity: Double = 0, rolling: Double? = nil, spin: Double? = nil) {
        self.density = density
        self.youngModulus = youngModulus
        self.poissonRatio = poissonRatio
        self.lossFactor = lossFactor
        self.friction = friction
        self.restitution = restitution
        self.roughness = roughness
        self.porosity = porosity
        self.rolling = rolling
        self.spin = spin
    }

    public var isValid: Bool {
        (0.01...50_000).contains(density) && (100...2e12).contains(youngModulus) &&
        (-0.99...0.5).contains(poissonRatio) && (0...1).contains(lossFactor) &&
        (0...1).contains(friction) && (0...1).contains(restitution) &&
        (0...0.1).contains(roughness) && (0...1).contains(porosity) &&
        (0...1).contains(rolling ?? 0) && (0...1).contains(spin ?? 0)
    }

    /// Longitudinal speed in the slender-rod approximation, m/s.
    public var waveSpeed: Double { sqrt(youngModulus / density) }
    public var impedance: Double { density * waveSpeed }

    /// Normal pressure loading uses the bulk longitudinal impedance.
    /// Express its reciprocal so the incompressible limit (ν = 0.5) is
    /// finite. Flexural modes still use the slender-member speed above.
    func liquidTransfer(density fluidDensity: Double) -> (splash: Double, flexure: Double) {
        let nu = poissonRatio
        let inverse = sqrt((1 + nu) * (1 - 2 * nu) / ((1 - nu) * density * youngModulus))
        let t = 1 / (1 + AcousticMedium(liquidDensity: fluidDensity).impedance * inverse)
        let available = (1 - porosity) * (1 - lossFactor) * t
        return (available * t, available * (1 - t))
    }

    /// Representative starting points, not measured values for every alloy,
    /// cut of wood or soil. Loose surfaces use effective bulk stiffness.
    public static func preset(_ surface: FootstepSurface) -> Self {
        switch surface {
        case .stone:
            Self(density: 2660, youngModulus: 52e9, poissonRatio: 0.24, lossFactor: 0.028,
                 friction: 0.74, restitution: 0.31, roughness: 0.00045, porosity: 0.018)
        case .wood:
            Self(density: 680, youngModulus: 10e9, poissonRatio: 0.32, lossFactor: 0.055,
                 friction: 0.54, restitution: 0.39, roughness: 0.00021, porosity: 0.36)
        case .metal:
            Self(density: 7850, youngModulus: 200e9, poissonRatio: 0.29, lossFactor: 0.003,
                 friction: 0.42, restitution: 0.57, roughness: 0.000012, porosity: 0)
        case .rubber:
            Self(density: 1120, youngModulus: 8e6, poissonRatio: 0.485, lossFactor: 0.19,
                 friction: 0.91, restitution: 0.61, roughness: 0.00014, porosity: 0.025)
        case .gravel:
            Self(density: 1770, youngModulus: 160e6, poissonRatio: 0.28, lossFactor: 0.24,
                 friction: 0.71, restitution: 0.13, roughness: 0.006, porosity: 0.33)
        case .grass:
            Self(density: 940, youngModulus: 3e6, poissonRatio: 0.29, lossFactor: 0.47,
                 friction: 0.59, restitution: 0.07, roughness: 0.0035, porosity: 0.51)
        case .sand:
            Self(density: 1620, youngModulus: 45e6, poissonRatio: 0.27, lossFactor: 0.38,
                 friction: 0.65, restitution: 0.04, roughness: 0.00065, porosity: 0.39)
        case .snow:
            Self(density: 250, youngModulus: 6e6, poissonRatio: 0.21, lossFactor: 0.42,
                 friction: 0.28, restitution: 0.04, roughness: 0.0018, porosity: 0.68)
        case .water:
            // For a free liquid use the volumetric acoustic modulus.
            Self(density: 1000, youngModulus: 2.19e9, poissonRatio: 0, lossFactor: 0.16,
                 friction: 0, restitution: 0, roughness: 0, porosity: 0)
        }
    }
}

/// The same pair is used for contact mechanics and mechanical radiation.
/// Wetness is coverage, not depth. Open pores drain some of the film.
public struct ContactMaterial: Equatable, Sendable, Encodable {
    public let effectiveModulus, impedance, transmission, lossFactor, friction, restitution, roughness: Double
    /// The larger of the two materials' own coefficients, where either has one.
    public let rolling, spin: Double?

    public init(_ a: PhysicalMaterial, _ b: PhysicalMaterial, wetness: Double = 0) {
        let ca = (1 - a.poissonRatio * a.poissonRatio) / a.youngModulus
        let cb = (1 - b.poissonRatio * b.poissonRatio) / b.youngModulus
        effectiveModulus = 1 / (ca + cb)
        let za = a.impedance, zb = b.impedance
        impedance = za * zb / (za + zb)
        transmission = 4 * impedance / (za + zb)
        roughness = hypot(a.roughness, b.roughness)
        let film = min(1, max(0, wetness)) * (1 - a.porosity) * (1 - b.porosity)
        // Mixed lubrication limit. The dry part of the patch carries
        // Coulomb shear. The flooded part still transmits normal force.
        friction = sqrt(a.friction * b.friction) * (1 - film)
        restitution = min(a.restitution, b.restitution) * sqrt(1 - film)
        let dryLoss = (ca * a.lossFactor + cb * b.lossFactor) / (ca + cb)
        lossFactor = dryLoss + (1 - dryLoss) * film
        rolling = [a.rolling, b.rolling].compactMap { $0 }.max()
        spin = [a.spin, b.spin].compactMap { $0 }.max()
    }
}

extension Game {
    static func validMaterialName(_ name: String) -> Bool {
        FootstepSurface(rawValue: name) == nil && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && name.count <= 160
    }

    static func material(_ key: String, library: [String: PhysicalMaterial]) -> PhysicalMaterial? {
        library[key] ?? FootstepSurface(rawValue: key).map(PhysicalMaterial.preset)
    }

    public func physicalMaterial(named key: String) -> PhysicalMaterial? {
        Self.material(key, library: physicalMaterials)
    }

    public func physicalMaterialName(of entity: Entity) -> String? {
        let look = appearance(of: entity)
        return look.physicalMaterial ?? look.texture.flatMap { assets.files[$0]?.physicalMaterial }
    }

    public var footwearMaterial: PhysicalMaterial {
        footwear.flatMap(physicalMaterial(named:)) ?? .preset(.rubber)
    }

    public func setFootwear(_ key: String?) throws {
        if let key, physicalMaterial(named: key) == nil { throw SceneError.missingAsset(key) }
        footwear = key
    }

    public func physicalMaterial(of entity: Entity) -> PhysicalMaterial {
        if let key = physicalMaterialName(of: entity), let matter = physicalMaterial(named: key) { return matter }
        var substance = PhysicalMaterial.preset(surfaceMaterial(of: entity))
        if let body = entity.body {
            substance.friction = Double(body.friction)
            substance.restitution = Double(body.restitution)
        }
        return substance
    }

    public func physicalMaterial(of id: String, at point: D3) -> PhysicalMaterial {
        if let entity = entities[id] { return physicalMaterial(of: entity) }
        return .preset(terrain?.footing(at: point) ?? .stone)
    }

    /// Resolve derived mass once when dimensions or material properties
    /// change. Every consumer, including joints and buoyancy, sees this mass.
    func resolvingMaterial(on source: Entity, library: [String: PhysicalMaterial],
                           files: [String: SceneAsset]? = nil, looks: [String: VisualMaterial]? = nil) throws -> Entity {
        let look = VisualMaterial.resolve(source, library: looks ?? assets.materials)
        let inherited = look.texture.flatMap { (files ?? assets.files)[$0]?.physicalMaterial }
        guard let key = look.physicalMaterial ?? inherited else {
            if source.body?.solidFraction != nil {
                throw SceneError.invalidEntity(source.id, reason: "solidFraction needs a physicalMaterial for its density; bind one, or give mass instead")
            }
            return source
        }
        guard let matter = Self.material(key, library: library) else { throw SceneError.missingAsset(key) }
        guard var body = source.body else { return source }
        body.friction = Float(matter.friction)
        body.restitution = Float(matter.restitution)
        if let fraction = body.solidFraction {
            let volume = body.materialVolume(scale: source.scale, wallThickness: source.wallThickness)
            body.mass = Float(matter.density * volume * Double(fraction))
        }
        if let reason = body.fault {
            let derived = body.solidFraction != nil && !(0.001...1e6).contains(body.mass)
            throw SceneError.invalidEntity(source.id, reason: derived
                ? "physical material \(key) gives a mass of \(body.mass) kg at this size and solidFraction; it must be 0.001...1e6 kg"
                : reason)
        }
        var result = source
        result.body = body
        return result
    }
}
