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
