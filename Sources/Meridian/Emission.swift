import Foundation

extension Entity {
    /// The radiance factor a draw of this entity emits: the part's own
    /// emission plus the entity's, white when there is only a map, times the
    /// strength. Without a map or a strength this is the plain sum, so scenes
    /// saved before maps existed emit exactly what they did.
    func emitted(_ part: V3, mapped: Bool) -> V3 {
        var value = part == .zero ? emission : part + emission
        if value == .zero && mapped { value = V3(repeating: 1) }
        if let emissionStrength { value *= emissionStrength }
        return value
    }
}

extension Entity {
    /// Whether the real-time renderers light the scene from this entity's
    /// glow: as `emissionLight` says, and when it says nothing, unless the
    /// entity has a `light` of its own, which is then taken to stand in for it.
    public var lightsFromEmission: Bool { emissionLight ?? (light == nil) }
}

extension Material {
    /// Emitted radiance at a texture coordinate: the factor times the map.
    @inline(__always)
    public func emitted(at uv: V2, lod: Float = 0) -> V3 {
        guard let emissionMap, emission != .zero else { return emission }
        let texel = emissionMap.sample(uv, lod: lod)
        return emission * V3(max(0, texel.x), max(0, texel.y), max(0, texel.z))
    }

    /// One colour for the whole surface: the factor times the map's mean.
    /// Used where light is gathered per draw and not per texel.
    public var meanEmission: V3 {
        guard let emissionMap, emission != .zero, let last = emissionMap.levels.last else { return emission }
        let texel = last[0]
        return emission * V3(max(0, texel.x), max(0, texel.y), max(0, texel.z))
    }
}

extension Texture2D {
    /// This map scaled so its brightest channel is one, and the scale taken
    /// out. Interchange images hold zero to one, so a brighter map's range
    /// travels in the strength written beside it.
    func unitRange() -> (map: Texture2D, peak: Float) {
        guard let level = levels.first, case .linear(let pixels) = level.storage else { return (self, 1) }
        let peak = pixels.reduce(Float(1)) { max($0, $1.x, $1.y, $1.z) }
        guard peak > 1 else { return (self, 1) }
        let dimmed = pixels.map { V4($0.x / peak, $0.y / peak, $0.z / peak, $0.w) }
        return (Texture2D(singleLevel: .init(validatedWidth: level.width, height: level.height, pixels: dimmed)), peak)
    }
}

/// What the real-time renderers made of a scene's emitting surfaces.
public struct EmitterReport: Codable, Sendable, Equatable {
    /// Shapes the emitting surfaces were fitted with.
    public var found = 0
    /// Lights the frame evaluates, merged ones included.
    public var kept = 0
    /// Shapes folded into merged lights because the scene had more than its budget.
    public var merged = 0
    /// Emitting draws whose light other geometry occludes.
    public var shadowed = 0
}

extension SceneEnvironment {
    /// The most lights one frame makes from emitting surfaces.
    public static let emitterLimit = 32
}

extension RenderScene {
    /// The lights a rasterised frame of this scene takes from its emitting surfaces.
    public var emitterReport: EmitterReport { EmitterLights(self).report }
}
