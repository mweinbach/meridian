import Foundation

/// A named, shareable surface look. Entities reference it by
/// `Entity.visualMaterial`; their inline appearance fields then act as
/// per-entity overrides, combined by `VisualMaterial.resolve`:
/// color multiplies (white is neutral), emission adds (its map and strength
/// override when set), metallic overrides
/// when nonzero, roughness when it differs from 0.7 (either also when listed
/// in `Entity.materialOverrides`), and every optional map,
/// shading model, alpha cutoff, UV mapping or physical binding overrides
/// when set. Model parts apply the same rules on top of their own materials.
public struct VisualMaterial: Codable, Sendable, Equatable {
    public var shaderGraph: ShaderGraph?
    public var color = V3(repeating: 1)
    public var emission = V3.zero
    public var metallic: Float = 0
    public var roughness: Float = 0.7
    /// Texture keys: sRGB color, linear tangent normal, linear ORM and linear height in metres.
    public var texture, normalMap, orm, height: String?
    /// Colour texture whose texels scale `emission`. A map with no emission
    /// colour glows at its own values, as if the colour were white.
    public var emissionMap: String?
    /// Multiplies the emitted radiance of the colour and the map. Absent means 1.
    public var emissionStrength: Float?
    public var shading: ShadingModel?
    public var alphaCutoff: Float?
    public var uv: UVMapping?
    /// Optional scene or built-in physical material for contact mechanics.
    public var physicalMaterial: String?

    // MARK: - Principled PBR layers (all optional; nil preserves legacy standard shading)

    /// Scales dielectric F0 in `0...2` (default `1`). At default IOR 1.5, `1` gives F0 = 0.04,
    /// `0` removes dielectric reflection (F90 = 0), and values up to `2` boost F0 up to `1`
    /// while keeping F90 clamped at `1`. Matches glTF `KHR_materials_specular` `specularFactor`
    /// over `0...1`.
    public var specular: Float?
    /// Linear RGB `0...1` tint multiplying dielectric F0 (default white).
    public var specularTint: V3?
    /// Dielectric index of refraction in `1...3` (default `1.5`), setting base
    /// `F0 = ((ior - 1) / (ior + 1))^2` and Snell's law refraction for transmission.
    public var ior: Float?
    /// IOR 1.5 dielectric clearcoat lobe weight in `0...1` (default `0`).
    public var clearcoat: Float?
    /// Clearcoat GGX roughness in `0...1` (default `0.03`).
    public var clearcoatRoughness: Float?
    /// Charlie microfiber sheen weight in `0...1` (default `0`).
    public var sheen: Float?
    /// Sheen roughness in `0...1` (default `0.5`).
    public var sheenRoughness: Float?
    /// Linear RGB `0...1` sheen tint (default white).
    public var sheenTint: V3?
    /// Dielectric transmission weight in `0...1` (default `0`).
    public var transmission: Float?
    /// Linear RGB `0...1` Beer-Lambert volume transmittance at `attenuationDistance` (default white).
    public var attenuationColor: V3?
    /// Distance in metres (`0.0001...1e6`) at which volume transmittance equals `attenuationColor`.
    /// `nil` disables volume absorption.
    public var attenuationDistance: Float?
    /// When `true`, skips refraction bending and Beer-Lambert volume absorption (default `false`).
    public var thinWalled: Bool?
    /// Subsurface scattering weight in `0...1` (default `0`).
    public var subsurface: Float?
    /// Per-channel relative mean free path in metres (`0.0001...10`, default `[1.0, 0.2, 0.1]`).
    public var subsurfaceRadius: V3?
    /// Global multiplier on `subsurfaceRadius` in metres (`0...10`, default `0.02`).
    public var subsurfaceScale: Float?
    /// Smooth geometric opacity in `0...1` (default `1`), distinct from `alphaCutoff`.
    public var opacity: Float?
    /// Anisotropic GGX microfacet strength in `0...1` (default `0`, isotropic).
    public var anisotropy: Float?
    /// Anisotropic tangent frame rotation in `0...1` turns (`0...2*pi` radians, matching Blender; default `0`).
    public var anisotropyRotation: Float?
    /// Enables Turquin analytic multiple-scattering GGX energy compensation when `true`.
    /// `nil` or `false` keeps legacy single-scattering renders bit-identical.
    public var energyCompensation: Bool?
    /// Optional single-channel (`r`) texture keys multiplying clearcoat, sheen, transmission, and opacity.
    public var clearcoatMap, sheenMap, transmissionMap, opacityMap: String?

    public static let specularRange: ClosedRange<Float> = 0...2
    public static let iorRange: ClosedRange<Float> = 1...3
    public static let attenuationDistanceRange: ClosedRange<Float> = 0.0001...1e6
    public static let subsurfaceRadiusRange: ClosedRange<Float> = 0.0001...10
    public static let subsurfaceScaleRange: ClosedRange<Float> = 0...10
    public static let defaultSubsurfaceRadius = V3(1.0, 0.2, 0.1)

    public init(color: V3 = V3(repeating: 1), emission: V3 = .zero, metallic: Float = 0, roughness: Float = 0.7,
                texture: String? = nil, normalMap: String? = nil, orm: String? = nil, height: String? = nil,
                shading: ShadingModel? = nil, alphaCutoff: Float? = nil, uv: UVMapping? = nil,
                physicalMaterial: String? = nil, emissionMap: String? = nil, emissionStrength: Float? = nil,
                specular: Float? = nil, specularTint: V3? = nil, ior: Float? = nil,
                clearcoat: Float? = nil, clearcoatRoughness: Float? = nil,
                sheen: Float? = nil, sheenRoughness: Float? = nil, sheenTint: V3? = nil,
                transmission: Float? = nil, attenuationColor: V3? = nil, attenuationDistance: Float? = nil,
                thinWalled: Bool? = nil, subsurface: Float? = nil, subsurfaceRadius: V3? = nil,
                subsurfaceScale: Float? = nil, opacity: Float? = nil,
                anisotropy: Float? = nil, anisotropyRotation: Float? = nil, energyCompensation: Bool? = nil,
                clearcoatMap: String? = nil, sheenMap: String? = nil,
                transmissionMap: String? = nil, opacityMap: String? = nil) {
        self.emissionMap = emissionMap
        self.emissionStrength = emissionStrength
        self.color = color
        self.emission = emission
        self.metallic = metallic
        self.roughness = roughness
        self.texture = texture
        self.normalMap = normalMap
        self.orm = orm
        self.height = height
        self.shading = shading
        self.alphaCutoff = alphaCutoff
        self.uv = uv
        self.physicalMaterial = physicalMaterial
        self.specular = specular
        self.specularTint = specularTint
        self.ior = ior
        self.clearcoat = clearcoat
        self.clearcoatRoughness = clearcoatRoughness
        self.sheen = sheen
        self.sheenRoughness = sheenRoughness
        self.sheenTint = sheenTint
        self.transmission = transmission
        self.attenuationColor = attenuationColor
        self.attenuationDistance = attenuationDistance
        self.thinWalled = thinWalled
        self.subsurface = subsurface
        self.subsurfaceRadius = subsurfaceRadius
        self.subsurfaceScale = subsurfaceScale
        self.opacity = opacity
        self.anisotropy = anisotropy
        self.anisotropyRotation = anisotropyRotation
        self.energyCompensation = energyCompensation
        self.clearcoatMap = clearcoatMap
        self.sheenMap = sheenMap
        self.transmissionMap = transmissionMap
        self.opacityMap = opacityMap
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        shaderGraph = try c.decodeIfPresent(ShaderGraph.self, forKey: .shaderGraph)
        color = try c.decodeIfPresent(V3.self, forKey: .color) ?? color
        emission = try c.decodeIfPresent(V3.self, forKey: .emission) ?? emission
        metallic = try c.decodeIfPresent(Float.self, forKey: .metallic) ?? metallic
        roughness = try c.decodeIfPresent(Float.self, forKey: .roughness) ?? roughness
        texture = try c.decodeIfPresent(String.self, forKey: .texture)
        normalMap = try c.decodeIfPresent(String.self, forKey: .normalMap)
        orm = try c.decodeIfPresent(String.self, forKey: .orm)
        height = try c.decodeIfPresent(String.self, forKey: .height)
        emissionMap = try c.decodeIfPresent(String.self, forKey: .emissionMap)
        emissionStrength = try c.decodeIfPresent(Float.self, forKey: .emissionStrength)
        shading = try c.decodeIfPresent(ShadingModel.self, forKey: .shading)
        alphaCutoff = try c.decodeIfPresent(Float.self, forKey: .alphaCutoff)
        uv = try c.decodeIfPresent(UVMapping.self, forKey: .uv)
        physicalMaterial = try c.decodeIfPresent(String.self, forKey: .physicalMaterial)
        specular = try c.decodeIfPresent(Float.self, forKey: .specular)
        specularTint = try c.decodeIfPresent(V3.self, forKey: .specularTint)
        ior = try c.decodeIfPresent(Float.self, forKey: .ior)
        clearcoat = try c.decodeIfPresent(Float.self, forKey: .clearcoat)
        clearcoatRoughness = try c.decodeIfPresent(Float.self, forKey: .clearcoatRoughness)
        sheen = try c.decodeIfPresent(Float.self, forKey: .sheen)
        sheenRoughness = try c.decodeIfPresent(Float.self, forKey: .sheenRoughness)
        sheenTint = try c.decodeIfPresent(V3.self, forKey: .sheenTint)
        transmission = try c.decodeIfPresent(Float.self, forKey: .transmission)
        attenuationColor = try c.decodeIfPresent(V3.self, forKey: .attenuationColor)
        attenuationDistance = try c.decodeIfPresent(Float.self, forKey: .attenuationDistance)
        thinWalled = try c.decodeIfPresent(Bool.self, forKey: .thinWalled)
        subsurface = try c.decodeIfPresent(Float.self, forKey: .subsurface)
        subsurfaceRadius = try c.decodeIfPresent(V3.self, forKey: .subsurfaceRadius)
        subsurfaceScale = try c.decodeIfPresent(Float.self, forKey: .subsurfaceScale)
        opacity = try c.decodeIfPresent(Float.self, forKey: .opacity)
        anisotropy = try c.decodeIfPresent(Float.self, forKey: .anisotropy)
        anisotropyRotation = try c.decodeIfPresent(Float.self, forKey: .anisotropyRotation)
        energyCompensation = try c.decodeIfPresent(Bool.self, forKey: .energyCompensation)
        clearcoatMap = try c.decodeIfPresent(String.self, forKey: .clearcoatMap)
        sheenMap = try c.decodeIfPresent(String.self, forKey: .sheenMap)
        transmissionMap = try c.decodeIfPresent(String.self, forKey: .transmissionMap)
        opacityMap = try c.decodeIfPresent(String.self, forKey: .opacityMap)
    }

    /// Plain-language reason the material is invalid, or `nil` when valid.
    public var validationError: String? {
        guard color.validRadiance else { return "color must be linear RGB with each channel in 0...65504" }
        guard emission.validRadiance else { return "emission must be linear RGB with each channel in 0...65504" }
        guard (0...1).contains(metallic) else { return "metallic must be in 0...1" }
        guard (0...1).contains(roughness) else { return "roughness must be in 0...1" }
        if let alphaCutoff, !(0...1).contains(alphaCutoff) { return "alphaCutoff must be in 0...1" }
        guard uv?.isValid != false else { return "uv must be a valid UV transform" }
        guard Self.validStrength(emissionStrength) else { return "emissionStrength must be in 0...65504" }
        for key in [texture, normalMap, orm, height, emissionMap, physicalMaterial,
                    clearcoatMap, sheenMap, transmissionMap, opacityMap] where key.map(Self.validKey) == false {
            return "asset keys must be non-empty and at most 160 characters"
        }
        if let specular, !Self.specularRange.contains(specular) { return "specular must be in 0...2" }
        if let specularTint, !Self.validUnitColor(specularTint) { return "specularTint must be linear RGB in 0...1" }
        if let ior, !Self.iorRange.contains(ior) { return "ior must be in 1...3" }
        if let clearcoat, !(0...1).contains(clearcoat) { return "clearcoat must be in 0...1" }
        if let clearcoatRoughness, !(0...1).contains(clearcoatRoughness) { return "clearcoatRoughness must be in 0...1" }
        if let sheen, !(0...1).contains(sheen) { return "sheen must be in 0...1" }
        if let sheenRoughness, !(0...1).contains(sheenRoughness) { return "sheenRoughness must be in 0...1" }
        if let sheenTint, !Self.validUnitColor(sheenTint) { return "sheenTint must be linear RGB in 0...1" }
        if let transmission, !(0...1).contains(transmission) { return "transmission must be in 0...1" }
        if let attenuationColor, !Self.validUnitColor(attenuationColor) { return "attenuationColor must be linear RGB in 0...1" }
        if let attenuationDistance, !Self.attenuationDistanceRange.contains(attenuationDistance) {
            return "attenuationDistance must be in 0.0001...1000000"
        }
        if let subsurface, !(0...1).contains(subsurface) { return "subsurface must be in 0...1" }
        if let r = subsurfaceRadius,
           !(Self.subsurfaceRadiusRange.contains(r.x) && Self.subsurfaceRadiusRange.contains(r.y)
             && Self.subsurfaceRadiusRange.contains(r.z)) {
            return "subsurfaceRadius must be in 0.0001...10 per channel"
        }
        if let subsurfaceScale, !Self.subsurfaceScaleRange.contains(subsurfaceScale) {
            return "subsurfaceScale must be in 0...10"
        }
        if let opacity, !(0...1).contains(opacity) { return "opacity must be in 0...1" }
        if let anisotropy, !(0...1).contains(anisotropy) { return "anisotropy must be in 0...1" }
        if let anisotropyRotation, !(0...1).contains(anisotropyRotation) { return "anisotropyRotation must be in 0...1" }
        return nil
    }

    public var isValid: Bool { validationError == nil }

    static func validUnitColor(_ value: V3) -> Bool {
        (0...1).contains(value.x) && (0...1).contains(value.y) && (0...1).contains(value.z)
    }

    /// Texture keys with the asset kind each slot requires.
    public var maps: [(key: String, kind: String)] {
        [(texture, "texture"), (normalMap, "normal"), (orm, "orm"), (height, "height"),
         (emissionMap, "texture"), (clearcoatMap, "texture"), (sheenMap, "texture"),
         (transmissionMap, "texture"), (opacityMap, "texture")].compactMap { key, kind in
            key.map { ($0, kind) }
        } + (shaderGraph?.textureKeys.map { ($0, shaderGraph?.normalKeys.contains($0) == true ? "normal" : "texture") } ?? [])
    }

    /// Strength is a finite, non-negative multiplier small enough that the
    /// product with a colour stays a valid radiance.
    static func validStrength(_ strength: Float?) -> Bool { strength.map { (0...65504).contains($0) } != false }

    static func validKey(_ key: String) -> Bool {
        !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && key.count <= 160
    }

    public static func validName(_ name: String) -> Bool { validKey(name) && presets[name] == nil }

    /// Starting points for common finishes. Custom library names cannot shadow them.
    public static let presets: [String: VisualMaterial] = [
        "matte": VisualMaterial(color: V3(repeating: 0.8), roughness: 0.92),
        "plastic": VisualMaterial(color: V3(repeating: 0.8), roughness: 0.38),
        "rubber": VisualMaterial(color: V3(repeating: 0.05), roughness: 0.86, physicalMaterial: "rubber"),
        "steel": VisualMaterial(color: V3(0.56, 0.57, 0.58), metallic: 1, roughness: 0.32, physicalMaterial: "metal"),
        "gold": VisualMaterial(color: V3(1, 0.766, 0.336), metallic: 1, roughness: 0.24, physicalMaterial: "metal"),
        "glass": VisualMaterial(color: V3(0.95, 0.97, 0.98), roughness: 0.04, shading: .glass),
        "stone": VisualMaterial(color: V3(0.5, 0.49, 0.46), roughness: 0.9, physicalMaterial: "stone"),
        "wood": VisualMaterial(color: V3(0.45, 0.3, 0.18), roughness: 0.72, physicalMaterial: "wood"),
        "skin": VisualMaterial(color: V3(0.8, 0.6, 0.5), roughness: 0.55, shading: .skin),
        "lamp": VisualMaterial(color: V3(repeating: 1), emission: V3(8, 7.2, 6), roughness: 0.5),
        "carPaint": VisualMaterial(color: V3(0.55, 0.018, 0.02), metallic: 0.72, roughness: 0.34,
                                   clearcoat: 1, clearcoatRoughness: 0.03),
        "ceramic": VisualMaterial(color: V3(0.86, 0.84, 0.80), roughness: 0.14, ior: 1.54,
                                  clearcoat: 0.75, clearcoatRoughness: 0.04),
        "clearGlass": VisualMaterial(color: V3(0.98, 0.99, 0.99), roughness: 0.01, ior: 1.52,
                                     transmission: 1),
        "frostedGlass": VisualMaterial(color: V3(0.95, 0.97, 0.98), roughness: 0.28, ior: 1.52,
                                       transmission: 0.98),
        "velvet": VisualMaterial(color: V3(0.14, 0.02, 0.22), roughness: 0.88, specular: 0.25,
                                 sheen: 1, sheenRoughness: 0.32, sheenTint: V3(0.85, 0.55, 0.98)),
        "wax": VisualMaterial(color: V3(0.88, 0.76, 0.52), roughness: 0.38, ior: 1.44,
                              subsurface: 0.85, subsurfaceRadius: V3(1.0, 0.38, 0.12), subsurfaceScale: 0.08),
        "jade": VisualMaterial(color: V3(0.16, 0.48, 0.28), roughness: 0.26, ior: 1.61,
                               clearcoat: 0.25, clearcoatRoughness: 0.08,
                               subsurface: 0.75, subsurfaceRadius: V3(0.18, 0.9, 0.32), subsurfaceScale: 0.06)
    ]

    public static func named(_ key: String, library: [String: VisualMaterial]) -> VisualMaterial? {
        library[key] ?? presets[key]
    }

    /// The single appearance resolution used by every renderer, exporter,
    /// bundler and validator. An unknown or absent reference leaves the
    /// entity unchanged, so scenes without a library behave as before.
    public static func resolve(_ entity: Entity, library: [String: VisualMaterial]) -> Entity {
        guard let key = entity.visualMaterial, let m = named(key, library: library) else { return entity }
        var e = entity
        e.color = m.color * entity.color
        e.emission = m.emission + entity.emission
        if !entity.overridesMetallic { e.metallic = m.metallic }
        if !entity.overridesRoughness { e.roughness = m.roughness }
        e.texture = entity.texture ?? m.texture
        e.normalMap = entity.normalMap ?? m.normalMap
        e.orm = entity.orm ?? m.orm
        e.emissionMap = entity.emissionMap ?? m.emissionMap
        e.emissionStrength = entity.emissionStrength ?? m.emissionStrength
        e.shading = entity.shading ?? m.shading
        e.alphaCutoff = entity.alphaCutoff ?? m.alphaCutoff
        e.uv = entity.uv ?? m.uv
        e.physicalMaterial = entity.physicalMaterial ?? m.physicalMaterial
        return e
    }

    /// Resolve an entity's bound material's principled BSDF layers onto a `Material`.
    /// Non-nil fields on the bound `VisualMaterial` override the material; `nil` fields
    /// leave the existing value intact (so a model part's imported glTF layers survive).
    public static func applyLayers(of entity: Entity, library: [String: VisualMaterial],
                                   textures: [String: Texture2D] = [:], to material: inout Material) {
        guard let key = entity.visualMaterial, let m = named(key, library: library) else { return }
        material.applyLayers(from: m, textures: textures)
        if let shader = m.shader(textures: textures, entity: entity) {
            shader.resolve(into: &material, emissionStrength: entity.emissionStrength ?? m.emissionStrength ?? 1)
        } else { material.shader = nil }
    }

    /// Copy the optional principled BSDF layer fields from `other`.
    public mutating func copyLayers(from other: VisualMaterial) {
        shaderGraph = other.shaderGraph
        specular = other.specular
        specularTint = other.specularTint
        ior = other.ior
        clearcoat = other.clearcoat
        clearcoatRoughness = other.clearcoatRoughness
        sheen = other.sheen
        sheenRoughness = other.sheenRoughness
        sheenTint = other.sheenTint
        transmission = other.transmission
        attenuationColor = other.attenuationColor
        attenuationDistance = other.attenuationDistance
        thinWalled = other.thinWalled
        subsurface = other.subsurface
        subsurfaceRadius = other.subsurfaceRadius
        subsurfaceScale = other.subsurfaceScale
        opacity = other.opacity
        anisotropy = other.anisotropy
        anisotropyRotation = other.anisotropyRotation
        energyCompensation = other.energyCompensation
        clearcoatMap = other.clearcoatMap
        sheenMap = other.sheenMap
        transmissionMap = other.transmissionMap
        opacityMap = other.opacityMap
    }

    /// Copy the optional principled BSDF layer fields from a render `Material`.
    mutating func copyLayers(from other: Material) {
        specular = other.specular
        specularTint = other.specularTint
        ior = other.ior
        clearcoat = other.clearcoat
        clearcoatRoughness = other.clearcoatRoughness
        sheen = other.sheen
        sheenRoughness = other.sheenRoughness
        sheenTint = other.sheenTint
        transmission = other.transmission
        attenuationColor = other.attenuationColor
        attenuationDistance = other.attenuationDistance
        thinWalled = other.thinWalled
        subsurface = other.subsurface
        subsurfaceRadius = other.subsurfaceRadius
        subsurfaceScale = other.subsurfaceScale
        opacity = other.opacity
        anisotropy = other.anisotropy
        anisotropyRotation = other.anisotropyRotation
        energyCompensation = other.energyCompensation
    }

    /// Capture an entity's inline look. `neutral` clears those fields so the
    /// entity follows the material afterwards.
    public static func capture(_ entity: Entity) -> (material: VisualMaterial, neutral: Entity) {
        let m = VisualMaterial(color: entity.color, emission: entity.emission, metallic: entity.metallic,
                               roughness: entity.roughness, texture: entity.texture, normalMap: entity.normalMap,
                               orm: entity.orm, shading: entity.shading, alphaCutoff: entity.alphaCutoff, uv: entity.uv,
                               emissionMap: entity.emissionMap, emissionStrength: entity.emissionStrength)
        var e = entity
        e.color = V3(repeating: 1)
        e.emission = .zero
        e.metallic = 0
        e.roughness = 0.7
        e.texture = nil
        e.normalMap = nil
        e.orm = nil
        e.emissionMap = nil
        e.emissionStrength = nil
        e.shading = nil
        e.alphaCutoff = nil
        e.uv = nil
        e.materialOverrides = nil
        return (m, e)
    }
}

extension Entity {
    var overridesRoughness: Bool { roughness != 0.7 || materialOverrides?.contains("roughness") == true }
    var overridesMetallic: Bool { metallic != 0 || materialOverrides?.contains("metallic") == true }
}

extension Assets {
    func appearance(_ entity: Entity) -> Entity { VisualMaterial.resolve(entity, library: materials) }

    func validate(_ material: VisualMaterial, named name: String, physical: [String: PhysicalMaterial]) throws {
        guard material.isValid else { throw SceneError.invalidAsset(name) }
        for (key, kind) in material.maps where textures[key] == nil || (files[key] != nil && files[key]?.kind != kind) {
            throw SceneError.missingAsset(key)
        }
        if let key = material.physicalMaterial, Game.material(key, library: physical) == nil {
            throw SceneError.missingAsset(key)
        }
    }
}
