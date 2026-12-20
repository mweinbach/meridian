import Foundation

/// Collection-based light linking for `AreaLight` and `PointLight`.
///
/// Each active linked light (one with `includeCollections != nil` or
/// `excludeCollections != nil`) receives one deterministic bit in `0..<32`.
/// Unlinked lights receive bit `0` and illuminate every draw. Each `Draw`
/// carries a `lightMask: UInt32` (default `.max`); bit `k` is cleared when
/// linked light `k` does not illuminate that draw's owning entity.
///
/// Shadows are unaffected (shadow linking is separate): unlinked geometry still
/// occludes linked lights.
public enum LightLinking {
    /// Maximum number of simultaneously linked lights supported per scene.
    public static let maximumLinkedLights = 32

    /// Whether a light restricts illumination via `includeCollections` or `excludeCollections`.
    @inline(__always)
    public static func isLinked(include: [String]?, exclude: [String]?) -> Bool {
        include != nil || exclude != nil
    }

    /// First validation error message for `includeCollections` and `excludeCollections`,
    /// or `nil` when valid.
    public static func fault(include: [String]?, exclude: [String]?) -> String? {
        var included = Set<String>()
        if let include {
            for name in include {
                guard SceneCollection.validName(name) else {
                    return "includeCollections contains an empty, untrimmed, or overlong collection name \"\(name)\""
                }
                guard included.insert(name).inserted else {
                    return "includeCollections contains duplicate collection \"\(name)\""
                }
            }
        }
        var excluded = Set<String>()
        if let exclude {
            for name in exclude {
                guard SceneCollection.validName(name) else {
                    return "excludeCollections contains an empty, untrimmed, or overlong collection name \"\(name)\""
                }
                guard excluded.insert(name).inserted else {
                    return "excludeCollections contains duplicate collection \"\(name)\""
                }
                if included.contains(name) {
                    return "collection \"\(name)\" cannot appear in both includeCollections and excludeCollections"
                }
            }
        }
        return nil
    }

    /// Assign bits `0..<32` to linked active lights and update `draws[i].lightMask`.
    /// Returns empty arrays when no active light specifies light linking (zero overhead).
    @discardableResult
    public static func resolve(
        draws: inout [Draw],
        lights: [PointLight],
        areaLights: [SceneAreaLight],
        collections: [SceneCollection]?
    ) -> (pointBits: [UInt32], areaBits: [UInt32]) {
        let hasPointLink = lights.contains { isLinked(include: $0.includeCollections, exclude: $0.excludeCollections) }
        let hasAreaLink = areaLights.contains { isLinked(include: $0.light.includeCollections, exclude: $0.light.excludeCollections) }
        guard hasPointLink || hasAreaLink else { return ([], []) }

        var pointBits = [UInt32](repeating: 0, count: lights.count)
        var areaBits = [UInt32](repeating: 0, count: areaLights.count)
        var specs = [(bit: UInt32, include: [String]?, exclude: [String]?)]()
        var nextBit: UInt32 = 0

        for i in lights.indices {
            let l = lights[i]
            guard isLinked(include: l.includeCollections, exclude: l.excludeCollections),
                  nextBit < UInt32(maximumLinkedLights) else { continue }
            let bit: UInt32 = 1 << nextBit
            nextBit += 1
            pointBits[i] = bit
            specs.append((bit, l.includeCollections, l.excludeCollections))
        }
        for i in areaLights.indices {
            let l = areaLights[i].light
            guard isLinked(include: l.includeCollections, exclude: l.excludeCollections),
                  nextBit < UInt32(maximumLinkedLights) else { continue }
            let bit: UInt32 = 1 << nextBit
            nextBit += 1
            areaBits[i] = bit
            specs.append((bit, l.includeCollections, l.excludeCollections))
        }
        guard !specs.isEmpty else { return ([], []) }

        // Map each collection name to the set of hashed entity IDs it effectively contains
        // (direct members plus all members of nested descendant collections).
        var collectionObjects = [String: Set<UInt32>]()
        if let collections {
            for collection in collections {
                let effective = SceneCollection.effectiveEntities(of: collection.name, in: collections)
                var ids = Set<UInt32>()
                ids.reserveCapacity(effective.count)
                for entityID in effective {
                    ids.insert(ObjectMatte.id(entityID))
                }
                collectionObjects[collection.name] = ids
            }
        }

        // Precompute a per-entity clear mask (bits for linked lights that exclude it)
        // and the base clear mask for entities in no collection (and non-entity draws).
        var baseClear: UInt32 = 0
        var entityIncludeMask = [UInt32: UInt32]()
        var entityExcludeMask = [UInt32: UInt32]()
        for spec in specs {
            if let inc = spec.include {
                // Excluded by default unless the entity belongs to at least one included collection.
                baseClear |= spec.bit
                for name in inc {
                    if let members = collectionObjects[name] {
                        for obj in members { entityIncludeMask[obj, default: 0] |= spec.bit }
                    }
                }
            }
            if let exc = spec.exclude {
                for name in exc {
                    if let members = collectionObjects[name] {
                        for obj in members { entityExcludeMask[obj, default: 0] |= spec.bit }
                    }
                }
            }
        }

        let defaultMask = ~baseClear
        for i in draws.indices {
            let obj = draws[i].object
            guard obj != 0 else {
                draws[i].lightMask = defaultMask
                continue
            }
            let inc = entityIncludeMask[obj] ?? 0
            let exc = entityExcludeMask[obj] ?? 0
            draws[i].lightMask = (defaultMask | inc) & ~exc
        }
        return (pointBits, areaBits)
    }
}

extension Game {
    /// Count active linked lights across `environment` and `entities` and throw
    /// if the total exceeds `LightLinking.maximumLinkedLights` (32).
    public func validateLightLinks(
        replacing entityID: String? = nil,
        entity replacement: Entity? = nil,
        replacingEnvironment envOverride: SceneEnvironment? = nil,
        in entitiesOverride: [String: Entity]? = nil
    ) throws {
        let env = envOverride ?? environment
        let map = entitiesOverride ?? entities
        var count = 0
        for light in env.lights {
            if light.intensity > 0 && LightLinking.isLinked(include: light.includeCollections, exclude: light.excludeCollections) {
                count += 1
            }
        }
        for (id, raw) in map {
            let item = (entityID == id) ? replacement : raw
            guard let item else { continue }
            if let area = item.areaLight, area.isEnabled, area.intensity > 0,
               LightLinking.isLinked(include: area.includeCollections, exclude: area.excludeCollections) {
                count += 1
            }
            if item.hidden != true, let pt = item.light, pt.intensity > 0,
               LightLinking.isLinked(include: pt.includeCollections, exclude: pt.excludeCollections) {
                count += 1
            }
        }
        if let entityID, let replacement, map[entityID] == nil {
            if let area = replacement.areaLight, area.isEnabled, area.intensity > 0,
               LightLinking.isLinked(include: area.includeCollections, exclude: area.excludeCollections) {
                count += 1
            }
            if replacement.hidden != true, let pt = replacement.light, pt.intensity > 0,
               LightLinking.isLinked(include: pt.includeCollections, exclude: pt.excludeCollections) {
                count += 1
            }
        }
        guard count <= LightLinking.maximumLinkedLights else {
            throw SceneError.invalidSnapshot(
                reason: "The scene has \(count) simultaneously linked lights; at most \(LightLinking.maximumLinkedLights) are supported"
            )
        }
    }
}

extension RenderScene {
    /// Return a copy of this scene with collection-based light linking resolved
    /// across its `allDraws`, `lights`, and `areaLights`.
    public func applyingLightLinking(collections: [SceneCollection]?) -> RenderScene {
        var drawsCopy = allDraws
        let resolved = LightLinking.resolve(draws: &drawsCopy, lights: lights, areaLights: areaLights, collections: collections)
        var copy = RenderScene(
            camera: camera, draws: drawsCopy, sunDirection: sunDirection, sunColor: sunColor,
            fogDensity: fogDensity, time: time, lights: lights, waterLevel: waterLevel,
            weather: weather, cloudOffset: cloudOffset
        )
        copy.geometryError = geometryError
        copy.residentTextures = residentTextures
        copy.textureBudgetMiB = textureBudgetMiB
        copy.imageLighting = imageLighting
        copy.emitterBudget = emitterBudget
        copy.shadowRadius = shadowRadius
        copy.shadowCenter = shadowCenter
        copy.effects = effects
        copy.cloudCover = cloudCover
        copy.flash = flash
        copy.ocean = ocean
        copy.terrainWaterRate = terrainWaterRate
        copy.shoreline = shoreline
        copy.basinFilm = basinFilm
        copy.skin = skin
        copy.volumes = volumes
        copy.shelters = shelters
        copy.areaLights = areaLights
        copy.pointLightLinkBits = resolved.pointBits
        copy.areaLightLinkBits = resolved.areaBits
        return copy
    }
}
