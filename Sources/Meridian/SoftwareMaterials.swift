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

    /// Up to four taps along the major axis, matching Metal's max_anisotropy(4) sampler.
    func aniso4(_ map: Texture2D) -> V3 {
        let size = V2(Float(map.levels[0].width), Float(map.levels[0].height))
        let x = dx * size, y = dy * size
        let a = (x * x).sum(), b = (y * y).sum()
        let major = max(a, b), minor = min(a, b)
        if major > max(9, 9 * minor) {
            let axis = a > b ? dx : dy
            let lod = 0.5 * log2f(max(1, max(minor, major * 0.0625)))
            let value = (map.sample(uv - axis * 0.375, lod: lod)
                + map.sample(uv - axis * 0.125, lod: lod)
                + map.sample(uv + axis * 0.125, lod: lod)
                + map.sample(uv + axis * 0.375, lod: lod)) * 0.25
            return V3(value.x, value.y, value.z)
        }
        return detail(map)
    }
}

struct SoftwareSurface {
    var base, normal: V3
    let geometric: V3
    var roughness: Float
    var seaFoam: Float = 0
    let metallic: Float
    var occlusion: Float
    var character: CharacterLighting
    var principled: PrincipledParams?
    /// World-space mesh tangent when anisotropic GGX is active; zero otherwise.
    var tangent: V3 = .zero

    init(_ material: Material, _ n: V3, _ uv: SoftwareUV, facing: Float = 1, skin: V4 = .zero, factors: V4? = nil) {
        let sample = material.shader?.liveSample(uv: uv.uv, facing: facing, roughness: material.roughness, metallic: material.metallic)
        base = sample.map { material.color * $0.tint } ?? material.color
        normal = n
        geometric = n
        let orm = factors ?? material.orm.map { uv.sample($0) } ?? V4(repeating: 1)
        character = CharacterLighting(kind: material.kind, mask: saturate(orm.w))
        occlusion = saturate(orm.x)
        roughness = max(0.05, saturate((sample?.roughness ?? material.roughness) * orm.y))
        let metal = saturate((sample?.metallic ?? material.metallic) * orm.z)
        principled = PrincipledParams(material, ormRoughness: orm.y, uv: uv)
        if material.kind == .skin, skin.w > 0, character.mask > 0 {
            character.film = SkinFilm(skin, potential: orm.z, roughness: roughness, up: n.y)
            metallic = metal * (1 - character.mask)
        } else {
            metallic = metal
        }
    }

    /// The tile UVs have an integer 256-repeat wrap. The large-scale sample,
    /// broad bedding and both vertical projections share that phase across every
    /// seam and stay triplanar so steep cliffs never stretch into stripes.
    mutating func terrain(_ material: Material, _ uv: SoftwareUV, height: Float, heightGradient: V2) {
        let n = geometric
        let n2 = n * n
        let n4 = n2 * n2
        let w = n4 / max(1e-6, n4.x + n4.y + n4.z)
        let slope = 1 - n.y
        let x = V2(uv.uv.y, height * 0.125)
        let z = V2(uv.uv.x, height * 0.125)
        let xPlane = SoftwareUV(uv: x, dx: V2(uv.dx.y, heightGradient.x), dy: V2(uv.dy.y, heightGradient.y))
        let zPlane = SoftwareUV(uv: z, dx: V2(uv.dx.x, heightGradient.x), dy: V2(uv.dy.x, heightGradient.y))
        let wx = w.x > 0
            ? V2(softwareNoise(x * 0.0625, mask: 15), softwareNoise(x * 0.0625 + V2(5, 9), mask: 15)) - V2(repeating: 0.5)
            : .zero
        let wz = w.z > 0
            ? V2(softwareNoise(z * 0.0625, mask: 15), softwareNoise(z * 0.0625 + V2(7, 3), mask: 15)) - V2(repeating: 0.5)
            : .zero
        let bedY = SoftwareUV(
            uv: V2(uv.uv.x + uv.uv.y, uv.uv.y - uv.uv.x) / 128,
            dx: V2(uv.dx.x + uv.dx.y, uv.dx.y - uv.dx.x) / 64,
            dy: V2(uv.dy.x + uv.dy.y, uv.dy.y - uv.dy.x) / 64
        )
        let bedX = SoftwareUV(uv: x * 0.03125 + wx * 0.22 + V2(0.31, 0.67), dx: xPlane.dx * 0.0625, dy: xPlane.dy * 0.0625)
        let bedZ = SoftwareUV(
            uv: V2(z.x, -z.y) * 0.03125 + wz * 0.22 + V2(0.73, 0.23),
            dx: V2(zPlane.dx.x, -zPlane.dx.y) * 0.0625,
            dy: V2(zPlane.dy.x, -zPlane.dy.y) * 0.0625
        )
        let dry = softwareSmooth(0.08, 1.5, height)
        if let map = material.albedo {
            let topColor = w.y > 0 ? uv.detail(map) * w.y : V3.zero
            var sides = V3.zero
            if w.x > 0 { sides += xPlane.detail(map) * w.x }
            if w.z > 0 { sides += zPlane.detail(map) * w.z }
            var macroRaw = V3.zero
            if w.y > 0 {
                macroRaw += SoftwareUV(uv: uv.uv * 0.125, dx: uv.dx * 0.125, dy: uv.dy * 0.125).rgb(map) * w.y
            }
            if w.x > 0 {
                macroRaw += SoftwareUV(uv: x * 0.125 + wx * 0.14 + V2(0.19, 0.37),
                                       dx: xPlane.dx * 0.125, dy: xPlane.dy * 0.125).rgb(map) * w.x
            }
            if w.z > 0 {
                macroRaw += SoftwareUV(uv: V2(z.x, -z.y) * 0.125 + wz * 0.14 + V2(0.53, 0.11),
                                       dx: V2(zPlane.dx.x, -zPlane.dx.y) * 0.125,
                                       dy: V2(zPlane.dy.x, -zPlane.dy.y) * 0.125).rgb(map) * w.z
            }
            let neutral = V3(0.42, 0.40, 0.36)
            let macro = macroRaw / neutral
            let grainRaw = w.y > 0 ? SoftwareUV(uv: uv.uv * 4, dx: uv.dx * 4, dy: uv.dy * 4).rgb(map) / neutral : V3(repeating: 1)
            let grain = mix(V3(repeating: 1), grainRaw, w.y)
            var layers = V3.zero
            if w.y > 0 { layers += bedY.rgb(map) * w.y }
            if w.x > 0 { layers += bedX.rgb(map) * w.x }
            if w.z > 0 { layers += bedZ.rgb(map) * w.z }
            let deposit = saturate(0.5 + (layers.x - 0.42) * 3.6 + (macro.y - 1) * 0.44)
            base *= (topColor + sides) * TerrainMaterials.biomeTint(height: height, slope: slope, deposit: deposit)
            let mod = pointwiseMin(V3(repeating: 1.65), pointwiseMax(V3(repeating: 0.50),
                V3(repeating: 0.15) + macro * 0.40 + grain * 0.20 + V3(repeating: 0.6 * layers.y)))
            base *= mod
            occlusion *= 0.68 + 0.32 * softwareSmooth(0.22, 0.44, layers.y)
            roughness *= (0.36 + 0.64 * dry) * min(1.1, max(0.7, 0.8 + 0.2 * grain.y))
        } else {
            base *= TerrainMaterials.biomeTint(height: height, slope: slope, deposit: 1)
            roughness *= 0.36 + 0.64 * dry
        }
        if let map = material.normalMap {
            var bump = V3.zero
            var relief = V3.zero
            if w.y > 0 {
                let m = uv.detail(map) * 2 - V3(repeating: 1)
                let fine = SoftwareUV(uv: uv.uv * 4, dx: uv.dx * 4, dy: uv.dy * 4).detail(map) * 2 - V3(repeating: 1)
                bump += V3(m.x + fine.x * 0.45, 0, m.y + fine.y * 0.45) * w.y
                let sy = bedY.rgb(map) * 2 - V3(repeating: 1)
                relief += V3(sy.x - sy.y, 0, sy.x + sy.y) * (0.707 * w.y)
            }
            if w.x > 0 {
                let m = xPlane.detail(map) * 2 - V3(repeating: 1)
                bump += V3(0, m.y, m.x) * w.x
                let sx = bedX.rgb(map) * 2 - V3(repeating: 1)
                relief += V3(0, sx.y, sx.x) * w.x
            }
            if w.z > 0 {
                let m = zPlane.detail(map) * 2 - V3(repeating: 1)
                bump += V3(m.x, m.y, 0) * w.z
                let sz = bedZ.rgb(map) * 2 - V3(repeating: 1)
                relief += V3(sz.x, -sz.y, 0) * w.z
            }
            bump += relief * (0.08 + 0.35 * softwareSmooth(0.03, 0.32, slope))
            normal = normalized(n + (bump - n * dot(n, bump)) * (0.72 + 0.58 * dry))
        }
    }

    /// Rain droplets on skin and fabric and world-space puddles with expanding
    /// capillary ripples on upward-facing hard surfaces, matching Metal's `waterFilm`.
    mutating func applyWaterFilm(
        _ lighting: SoftwareLighting, kind: SurfaceKind, wetness wet: Float,
        at position: V3, uv coords: SoftwareUV,
        dXZ: () -> (dx: V2, dy: V2),
        mappedNormal: (V3, V3) -> V3
    ) {
        guard wet > 0.001 else { return }
        @inline(__always) func cellAndFract(_ value: Float) -> (UInt32, Float) {
            guard value.isFinite else { return (0, 0) }
            let floored = value.rounded(.down)
            let clamped = max(-2_147_483_648, min(2_147_483_520, floored))
            return (UInt32(truncatingIfNeeded: Int64(clamped)), min(value - floored, Float(1).nextDown))
        }
        let n = geometric
        if kind == .skin || kind == .fabric {
            let scale: Float = kind == .skin ? 89 : 34
            let (cx, fx) = cellAndFract(coords.uv.x * scale)
            let (cy, fy) = cellAndFract(coords.uv.y * scale)
            let a = softwareHash(cx, cy), b = softwareHash(cx &+ 113, cy &+ 62)
            let center = V2(0.19, 0.19) + V2(a, b) * 0.61
            let xy = (V2(fx, fy) - center) * V2(1, 0.68 + 0.24 * a)
            let radius = 0.047 + 0.096 * softwareHash(cx &+ 39, cy &+ 69)
            let size = max(abs(coords.dx.x) + abs(coords.dy.x), abs(coords.dx.y) + abs(coords.dy.y)) * scale
            let dist = hypotf(xy.x, xy.y)
            let low = radius - 0.22 * size, high = radius + 0.65 * size
            let edge: Float = high > low ? softwareSmooth(low, high, dist) : (dist < low ? 0 : 1)
            let active = softwareHash(cx &+ 19, cy &- 12)
            let caught: Float = (kind == .skin ? 0.083 : 0.18) + 0.43 * saturate(n.y + 0.21)
            let bead = (1 - edge) * (active < caught * wet ? wet : 0) * (1 - softwareSmooth(0.14, 0.41, size))
            guard bead > 0 else { return }
            let lens = mappedNormal(n, V3(xy.x / radius, xy.y / radius, 0.82))
            normal = normalized(mix(normal, lens, bead))
            roughness += ((kind == .skin ? 0.217 : 0.165) - roughness) * bead
        } else if n.y > 0.78 && (kind == .standard || kind == .terrain) {
            let p = V2(position.x, position.z) + lighting.originXZ
            let pool = 0.56 * softwareNoise(p * 0.67) + 0.3 * softwareNoise(p * 2.1) + 0.14 * softwareNoise(p * 7.0)
            let cover = softwareSmooth(0.63, 0.77, pool + wet * 0.31) * wet * softwareSmooth(0.78, 0.995, n.y)
            guard cover > 0 else { return }
            var ripple = V2.zero
            if lighting.rain > 0 {
                let (cx, fx) = cellAndFract(p.x * 4.3)
                let (cy, fy) = cellAndFract(p.y * 4.3)
                let a = softwareHash(cx, cy), b = softwareHash(cx &+ 113, cy &+ 62)
                let xy = V2(fx, fy) - V2(repeating: 0.35) - V2(a, b) * 0.3
                let dist = hypotf(xy.x, xy.y)
                let age = cellAndFract(lighting.time * (1.04 + a) + b).1
                let ring = dist - age * 0.43
                let (dx, dy) = dXZ()
                let fw = V2(abs(dx.x) + abs(dy.x), abs(dx.y) + abs(dy.y)) * 4.3
                let fade = 1 - softwareSmooth(0.015, 0.14, hypotf(fw.x, fw.y))
                let wave = sinf(105 * ring) * expf(-880 * ring * ring) * (1 - age) * lighting.rain * fade
                ripple = xy * (wave * 0.135 / max(0.001, dist))
            }
            normal = normalized(mix(normal, V3(ripple.x, 1, ripple.y), cover * 0.93))
            roughness += (0.069 - roughness) * cover
        }
        roughness = max(0.05, min(1, roughness))
    }
}
