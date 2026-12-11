import Foundation

/// Physical parameters for a woven sheet. A preset supplies a complete
/// material. Only the values that differ from the preset are saved as overrides.
public struct FabricSettings: Codable, Equatable, Sendable {
    public enum Preset: String, Codable, CaseIterable, Sendable {
        case cotton, canvas, wool, silk, nylon
    }

    public let preset: Preset
    public var substeps: Int
    public var selfCollision: Bool
    /// Dry mass per square metre in kg.
    public var arealDensity: Float
    /// Density in kg/m³ of the fibres themselves, excluding open pores.
    public var fiberDensity: Float
    /// In-plane compliance in m/N. The warp runs down the sheet (V),
    /// the weft runs across it (U). Zero makes the constraint rigid.
    public var warpCompliance, weftCompliance, shearCompliance: Float
    /// Bending compliance in m/N for a 10 cm square sample. The solver
    /// rescales it to the actual length and width of each strip.
    public var bendCompliance: Float
    /// Signed rest turns, in radians, over equal bands across the hanging
    /// sheet. Positive values turn toward its front normal. The seam stays
    /// flat. Omitting this profile gives the original flat rest state.
    public var foldProfile: [Float]?
    /// The same signed rest turns measured along the drop, from the pinned
    /// seam to the free end. Independent of the crosswise fold profile.
    public var dropProfile: [Float]?
    /// Two-sided pressure coefficient and maximum kg of water per kg of cloth.
    public var drag, absorbency: Float
    /// Coulomb friction coefficient and full contact thickness in metres.
    public var friction, thickness: Float

    public init(preset: Preset = .cotton, substeps: Int = 2, selfCollision: Bool = false,
                arealDensity: Float? = nil, fiberDensity: Float? = nil,
                warpCompliance: Float? = nil, weftCompliance: Float? = nil,
                shearCompliance: Float? = nil, bendCompliance: Float? = nil, drag: Float? = nil,
                absorbency: Float? = nil, friction: Float? = nil, thickness: Float? = nil,
                foldProfile: [Float]? = nil, dropProfile: [Float]? = nil) {
        self.preset = preset
        self.substeps = substeps
        self.selfCollision = selfCollision
        // Representative game materials, not measurements of a particular textile.
        let base: (mass: Float, fiber: Float, warp: Float, weft: Float, shear: Float, bend: Float,
                   drag: Float, water: Float, friction: Float, thickness: Float)
        switch preset {
        case .cotton: base = (0.185, 1540, 0.00035, 0.00065, 0.0080, 10,   1.12, 0.90, 0.54, 0.00060)
        case .canvas: base = (0.420, 1500, 0.00008, 0.00016, 0.0018, 0.65, 1.32, 0.68, 0.65, 0.00140)
        case .wool:   base = (0.320, 1310, 0.00120, 0.00240, 0.0160, 7,    1.05, 1.30, 0.80, 0.00280)
        case .silk:   base = (0.052, 1340, 0.00055, 0.00095, 0.0110, 85,   1.08, 0.45, 0.17, 0.00018)
        case .nylon:  base = (0.078, 1140, 0.00025, 0.00045, 0.0060, 28,   1.21, 0.07, 0.29, 0.00025)
        }
        self.arealDensity = arealDensity ?? base.mass
        self.fiberDensity = fiberDensity ?? base.fiber
        self.warpCompliance = warpCompliance ?? base.warp
        self.weftCompliance = weftCompliance ?? base.weft
        self.shearCompliance = shearCompliance ?? base.shear
        self.bendCompliance = bendCompliance ?? base.bend
        self.foldProfile = foldProfile
        self.dropProfile = dropProfile
        self.drag = drag ?? base.drag
        self.absorbency = absorbency ?? base.water
        self.friction = friction ?? base.friction
        self.thickness = thickness ?? base.thickness
    }

    private enum CodingKeys: String, CodingKey {
        case preset, substeps, selfCollision, arealDensity, fiberDensity, warpCompliance, weftCompliance
        case shearCompliance, bendCompliance, drag, absorbency, friction, thickness, foldProfile, dropProfile
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(preset: c.decodeIfPresent(Preset.self, forKey: .preset) ?? .cotton,
                      substeps: c.decodeIfPresent(Int.self, forKey: .substeps) ?? 2,
                      selfCollision: c.decodeIfPresent(Bool.self, forKey: .selfCollision) ?? false,
                      arealDensity: c.decodeIfPresent(Float.self, forKey: .arealDensity),
                      fiberDensity: c.decodeIfPresent(Float.self, forKey: .fiberDensity),
                      warpCompliance: c.decodeIfPresent(Float.self, forKey: .warpCompliance),
                      weftCompliance: c.decodeIfPresent(Float.self, forKey: .weftCompliance),
                      shearCompliance: c.decodeIfPresent(Float.self, forKey: .shearCompliance),
                      bendCompliance: c.decodeIfPresent(Float.self, forKey: .bendCompliance),
                      drag: c.decodeIfPresent(Float.self, forKey: .drag),
                      absorbency: c.decodeIfPresent(Float.self, forKey: .absorbency),
                      friction: c.decodeIfPresent(Float.self, forKey: .friction),
                      thickness: c.decodeIfPresent(Float.self, forKey: .thickness),
                      foldProfile: c.decodeIfPresent([Float].self, forKey: .foldProfile),
                      dropProfile: c.decodeIfPresent([Float].self, forKey: .dropProfile))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let base = Self(preset: preset)
        try c.encode(preset, forKey: .preset)
        if substeps != base.substeps { try c.encode(substeps, forKey: .substeps) }
        if selfCollision { try c.encode(true, forKey: .selfCollision) }
        if arealDensity != base.arealDensity { try c.encode(arealDensity, forKey: .arealDensity) }
        if fiberDensity != base.fiberDensity { try c.encode(fiberDensity, forKey: .fiberDensity) }
        if warpCompliance != base.warpCompliance { try c.encode(warpCompliance, forKey: .warpCompliance) }
        if weftCompliance != base.weftCompliance { try c.encode(weftCompliance, forKey: .weftCompliance) }
        if shearCompliance != base.shearCompliance { try c.encode(shearCompliance, forKey: .shearCompliance) }
        if bendCompliance != base.bendCompliance { try c.encode(bendCompliance, forKey: .bendCompliance) }
        if drag != base.drag { try c.encode(drag, forKey: .drag) }
        if absorbency != base.absorbency { try c.encode(absorbency, forKey: .absorbency) }
        if friction != base.friction { try c.encode(friction, forKey: .friction) }
        if thickness != base.thickness { try c.encode(thickness, forKey: .thickness) }
        try c.encodeIfPresent(foldProfile, forKey: .foldProfile)
        try c.encodeIfPresent(dropProfile, forKey: .dropProfile)
    }

    public var isValid: Bool {
        (1...4).contains(substeps) && (0.01...5).contains(arealDensity) && (100...20_000).contains(fiberDensity) &&
        (0...1).contains(warpCompliance) && (0...1).contains(weftCompliance) &&
        (0...1).contains(shearCompliance) && (0...1000).contains(bendCompliance) &&
        (0...3).contains(drag) && (0...3).contains(absorbency) &&
        (0...2).contains(friction) && (0.0001...0.05).contains(thickness) &&
        [foldProfile, dropProfile].allSatisfy { profile in
            guard let profile else { return true }
            return (1...4).contains(profile.count) && profile.allSatisfy { abs($0) <= .pi }
        }
    }

    public func arealDensity(at saturation: Float) -> Float {
        arealDensity * (1 + absorbency * saturate(saturation))
    }

    /// The wet surface channel sets the starting condition and slows drying.
    /// Rain adds mass over time, even when no scene weather system is enabled.
    func saturation(after previous: Float?, weather: Weather?) -> Float {
        guard absorbency > 0 else { return 0 }
        let wet = weather?.wetness ?? 0, rain = weather?.rain ?? 0
        let s = previous ?? wet
        let uptake = rain * (1 - s) / (1.5 + 4 * absorbency)
        let ventilation = 1 + 0.05 * length(weather?.wind ?? .zero)
        let drying = (1 - rain) * (s - wet) * ventilation / (35 + 85 * absorbency)
        return saturate(s + Float(Game.timeStep) * (uptake - drying))
    }
}
