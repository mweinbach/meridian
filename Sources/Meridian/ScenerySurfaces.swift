import Foundation

/// Seamless, linear material maps. All three channels of a surface are generated
/// together so highlights break up along the same grain as its colour and relief.
enum ScenerySurfaces {
    private struct Texel {
        let color: V3
        let relief: Float
        let orm: V3

        init(_ color: V3, _ relief: Float, _ occlusion: Float, _ roughness: Float, _ metal: Float = 0) {
            self.color = color
            self.relief = relief
            orm = V3(occlusion, roughness, metal)
        }
    }

    private static func maps(strength: Float, metallic: Float = 0, _ shade: (Float, Float, Float) -> Texel) -> Material {
        let size = 256, mask = size - 1
        var color = [V4](), detail = [Float](), orm = [V4]()
        color.reserveCapacity(size * size)
        detail.reserveCapacity(size * size)
        orm.reserveCapacity(size * size)
        var grain = SceneryRandom(13)
        for y in 0..<size {
            for x in 0..<size {
                let s = shade(Float(x) / Float(size), Float(y) / Float(size), grain.signed())
                color.append(V4(s.color, 1))
                detail.append(s.relief)
                orm.append(V4(s.orm, 1))
            }
        }
        var normals = [V4]()
        normals.reserveCapacity(size * size)
        for y in 0..<size {
            for x in 0..<size {
                let dx = detail[y * size + ((x - 1) & mask)] - detail[y * size + ((x + 1) & mask)]
                let dy = detail[((y - 1) & mask) * size + x] - detail[((y + 1) & mask) * size + x]
                let n = normalized(V3(dx * strength, dy * strength, 1))
                normals.append(V4(n * 0.5 + V3(repeating: 0.5), 1))
            }
        }
        func texture(_ pixels: [V4]) -> Texture2D {
            try! Texture2D(width: size, height: size, pixels: pixels)
        }
        return Material(metallic: metallic, roughness: 1, albedo: texture(color),
                        normalMap: texture(normals), orm: texture(orm))
    }

    private static func hash(_ x: Int, _ y: Int) -> Float {
        var h = UInt32(x) &* 0x9e3779b9 &+ UInt32(y) &* 0x52dce729 &+ 0xc4ceb9fe
        h = (h ^ (h >> 16)) &* 0x7feb352d
        h = (h ^ (h >> 15)) &* 0x846ca68b
        return Float(h >> 8) * 0x1p-23 - 1
    }

    // Both periods are powers of two. The bit masks also wrap negative warped UVs.
    private static func noise(_ u: Float, _ v: Float, _ w: Int, _ h: Int) -> Float {
        let px = u * Float(w), py = v * Float(h)
        let i = Int(floorf(px)), j = Int(floorf(py))
        let x = px - Float(i), y = py - Float(j)
        let s = x * x * (3 - 2 * x), t = y * y * (3 - 2 * y)
        let a = i & (w - 1), b = (i + 1) & (w - 1)
        let c = j & (h - 1), d = (j + 1) & (h - 1)
        let top = hash(a, c) * (1 - s) + hash(b, c) * s
        let bottom = hash(a, d) * (1 - s) + hash(b, d) * s
        return top * (1 - t) + bottom * t
    }

    static let granite = maps(strength: 2.2) { u, v, grain in
        let seam = noise(u, v, 4, 4)
        let x = u + 0.07 * seam, y = v + 0.035 * noise(u, v, 8, 8)
        let folds = noise(x, y + x, 8, 16)
        let shards = noise(x, y, 32, 32)
        let grit = noise(u, v, 128, 128)
        let vein = saturate(1 - 10 * abs(folds + 0.13 * shards))
        let split = saturate(1 - 28 * abs(seam + 0.1 * shards - 0.27))
        // Dendritic lichen colonies rimmed with dry, pale growth. Feldspar
        // chips break up the dark mineral bands without changing the UV seam.
        let weather = seam + 0.26 * shards + 0.14 * grit
        let lichen = saturate((-weather - 0.39) * 7)
        let edge = saturate(1 - 19 * abs(weather + 0.49))
        let mineral = mix(V3(0.067, 0.089, 0.114), V3(0.34, 0.267, 0.185), 0.46 + 0.46 * folds)
        let stain = mix(mineral, V3(0.117, 0.145, 0.046), lichen) + V3(0.146, 0.112, 0.06) * edge
        let chip = saturate(8 * (grain + 0.57 * grit - 1.05))
        let light = 1 + 0.35 * shards + 0.24 * grit + 0.18 * grain + 0.64 * vein + 0.69 * chip
        let relief = 0.34 * folds + 0.16 * shards + 0.047 * grit + 0.045 * grain + 0.06 * lichen
        return Texel(stain * (light * (1 - split * 0.67)), relief - 0.18 * split,
                     0.92 - 0.51 * split, 0.77 + 0.12 * lichen - 0.15 * vein - 0.14 * chip)
    }

    static let bark = maps(strength: 2.7) { u, v, grain in
        let bend = noise(u, v, 8, 4)
        let x = u + bend * 0.025 + noise(u, v, 32, 16) * 0.006
        let plate = noise(x, v, 32, 4)
        let fibre = noise(x, v, 128, 16)
        let split = saturate(1.3 - 5 * abs(plate + 0.12 * fibre))
        let flake = noise(x, v + 0.04 * plate, 16, 32)
        let moss = saturate(5 * (bend - 0.28 * flake - 0.22 * fibre - 0.41))
        let wood = mix(V3(0.069, 0.039, 0.024), V3(0.25, 0.168, 0.111), 0.49 + 0.38 * plate)
        let color = mix(wood, V3(0.117, 0.142, 0.054), moss)
        let value = (0.95 + 0.32 * fibre + 0.2 * grain + 0.22 * flake) * (1 - 0.7 * split)
        let relief = 0.18 * plate - 0.21 * split + 0.09 * fibre + 0.04 * grain + 0.07 * flake
        return Texel(color * value, relief, 0.9 - 0.46 * split, 0.87 + 0.09 * fibre)
    }

    static let ashlar = maps(strength: 2.1) { u, v, grain in
        let wear = noise(u, v, 32, 32), sand = noise(u, v, 128, 128)
        let y = v * 8 + wear * 0.025
        let row = Int(floorf(y)) & 7
        let x = u * 4 + Float(row & 1) * 0.5 + 0.18 * hash(row, 17) + sand * 0.008
        let block = hash(Int(floorf(x)) & 3, row)
        let dx = (0.5 - abs(x - floorf(x) - 0.5)) * 2
        let dy = 0.5 - abs(y - floorf(y) - 0.5)
        let mortar = saturate(1.38 - min(dx, dy) * 21 + 0.5 * wear)
        let runoff = noise(u, v, 16, 4) * 0.42 + noise(u, v, 4, 4) * 0.54
        let damp = saturate(1.9 * (runoff + 0.14 * wear - 0.22))
        let stone = mix(V3(0.44, 0.372, 0.263), V3(0.104, 0.138, 0.101), damp)
        let chisel = 0.09 * wear + 0.09 * sand + 0.08 * grain
        let tint = stone * ((1 + block * 0.24 + chisel) * (1 - 0.56 * mortar))
        return Texel(tint, 0.51 * chisel - 0.22 * mortar + 0.04 * block,
                     0.95 - 0.45 * mortar, 0.71 + 0.16 * damp)
    }

    static let bronze = maps(strength: 1.3, metallic: 1) { u, v, grain in
        let cloud = noise(u, v, 4, 4), drip = noise(u, v, 16, 8)
        let pitting = noise(u, v, 64, 64)
        let patina = saturate((cloud + drip * 0.42 + pitting * 0.18 + grain * 0.13 - 0.14) * 5)
        let metal = mix(V3(0.49, 0.226, 0.071), V3(0.065, 0.201, 0.159), patina)
        let pocks = pitting * 0.073 + grain * 0.042
        return Texel(metal * (0.95 + drip * 0.2 + pocks), pocks + patina * 0.07,
                     0.95 + 0.05 * grain, 0.33 + 0.42 * patina + pocks, 0.92 - 0.77 * patina)
    }
}
