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

    public init(color: V3 = V3(repeating: 1), emission: V3 = .zero, metallic: Float = 0, roughness: Float = 0.7,
                texture: String? = nil, normalMap: String? = nil, orm: String? = nil, height: String? = nil,
                shading: ShadingModel? = nil, alphaCutoff: Float? = nil, uv: UVMapping? = nil,
                physicalMaterial: String? = nil, emissionMap: String? = nil, emissionStrength: Float? = nil) {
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
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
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
    }

    public var isValid: Bool {
        color.validRadiance && emission.validRadiance && (0...1).contains(metallic) && (0...1).contains(roughness)
            && (0...1).contains(alphaCutoff ?? 0) && uv?.isValid != false
            && Self.validStrength(emissionStrength)
            && [texture, normalMap, orm, height, emissionMap, physicalMaterial].allSatisfy { $0.map(Self.validKey) != false }
    }

    /// Texture keys with the asset kind each slot requires.
    public var maps: [(key: String, kind: String)] {
        [(texture, "texture"), (normalMap, "normal"), (orm, "orm"), (height, "height"),
         (emissionMap, "texture")].compactMap { key, kind in
            key.map { ($0, kind) }
        }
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
        "lamp": VisualMaterial(color: V3(repeating: 1), emission: V3(8, 7.2, 6), roughness: 0.5)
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
        if entity.metallic == 0 && entity.materialOverrides?.contains("metallic") != true { e.metallic = m.metallic }
        if entity.roughness == 0.7 && entity.materialOverrides?.contains("roughness") != true { e.roughness = m.roughness }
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
