import Foundation

extension Texture2D {
    func softwareLOD(_ dx: V2, _ dy: V2) -> Float {
        let size = V2(Float(levels[0].width), Float(levels[0].height))
        let x = dx * size, y = dy * size
        let squared = max((x * x).sum(), (y * y).sum())
        return squared > 1 ? 0.5 * log2f(squared) : 0
    }
}

/// Perspective-correct UV and local derivatives in texture repeats per pixel.
struct SoftwareUV {
    let uv, dx, dy: V2

    func sample(_ map: Texture2D) -> V4 {
        map.sample(uv, lod: map.softwareLOD(dx, dy))
    }

    func rgb(_ map: Texture2D) -> V3 {
        let p = sample(map)
        return V3(p.x, p.y, p.z)
    }

    /// Two taps along the major axis preserve grain at grazing view angles.
    func detail(_ map: Texture2D) -> V3 {
        let size = V2(Float(map.levels[0].width), Float(map.levels[0].height))
        let x = dx * size, y = dy * size
        let a = (x * x).sum(), b = (y * y).sum()
        let major = max(a, b), minor = min(a, b)
        let value: V4
        if major > max(4, 4 * minor) {
            let offset = (a > b ? dx : dy) * 0.25
            let lod = 0.5 * log2f(major) - 1
            value = (map.sample(uv - offset, lod: lod) + map.sample(uv + offset, lod: lod)) * 0.5
        } else {
            value = map.sample(uv, lod: major > 1 ? 0.5 * log2f(major) : 0)
        }
        return V3(value.x, value.y, value.z)
    }
}

struct SoftwareSurface {
    var base, normal: V3
    let geometric: V3
    var roughness: Float
    var seaFoam: Float = 0
    let metallic, occlusion: Float
    var character: CharacterLighting

    init(_ material: Material, _ n: V3, _ uv: SoftwareUV, skin: V4 = .zero, factors: V4? = nil) {
        base = material.color
        normal = n
        geometric = n
        let orm = factors ?? material.orm.map { uv.sample($0) } ?? V4(repeating: 1)
        character = CharacterLighting(kind: material.kind, mask: saturate(orm.w))
        occlusion = saturate(orm.x)
        roughness = max(0.05, saturate(material.roughness * orm.y))
        if material.kind == .skin, skin.w > 0, character.mask > 0 {
            character.film = SkinFilm(skin, potential: orm.z, roughness: roughness, up: n.y)
            metallic = saturate(material.metallic * orm.z) * (1 - character.mask)
        } else {
            metallic = saturate(material.metallic * orm.z)
        }
    }

    /// The tile UVs have an integer 256-repeat wrap. The large-scale sample
    /// and both vertical projections share that phase across every seam.
    mutating func terrain(_ material: Material, _ uv: SoftwareUV, height: Float, heightGradient: V2) {
        let n = geometric
        let slope = 1 - n.y
        let cliff = softwareSmooth(0.20, 0.58, slope)
        let lateral = n.x * n.x + n.z * n.z
        let wx = lateral > 0 ? cliff * n.x * n.x / lateral : 0
        let wz = cliff - wx
        let xPlane = SoftwareUV(uv: V2(uv.uv.y, height / 8), dx: V2(uv.dx.y, heightGradient.x),
                                dy: V2(uv.dy.y, heightGradient.y))
        let zPlane = SoftwareUV(uv: V2(uv.uv.x, height / 8), dx: V2(uv.dx.x, heightGradient.x),
                                dy: V2(uv.dy.x, heightGradient.y))
        base *= TerrainMaterials.biomeTint(height: height, slope: slope)
        if let map = material.albedo {
            var detail = cliff < 1 ? uv.detail(map) * (1 - cliff) : V3.zero
            if wx > 0 { detail += xPlane.detail(map) * wx }
            if wz > 0 { detail += zPlane.detail(map) * wz }
            let wide = SoftwareUV(uv: uv.uv * 0.125 + V2(0.37, 0.61), dx: uv.dx * 0.125, dy: uv.dy * 0.125)
            let macro = wide.rgb(map)
            let brightness = dot(macro, V3(0.25, 0.6, 0.15))
            base *= detail * (0.62 + 0.94 * brightness)
        }
        if let map = material.normalMap {
            // Blend surface gradients rather than normals so a neutral normal
            // map leaves the geometric normal unchanged, even on a cliff.
            var gradient = V3.zero
            if cliff < 1 {
                let m = uv.detail(map) * 2 - V3(repeating: 1)
                gradient += V3(m.x, 0, m.y) * (1 - cliff)
            }
            if wx > 0 {
                let m = xPlane.detail(map) * 2 - V3(repeating: 1)
                gradient += V3(0, m.y, m.x) * wx
            }
            if wz > 0 {
                let m = zPlane.detail(map) * 2 - V3(repeating: 1)
                gradient += V3(m.x, m.y, 0) * wz
            }
            normal = normalized(n + gradient - n * dot(gradient, n))
        }
    }
}
