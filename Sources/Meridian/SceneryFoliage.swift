import Foundation

/// One cutout atlas for boughs, distant crowns and the forest floor. Keeping
/// transparent texels leaf-coloured avoids dark outlines under mip filtering.
enum SceneryFoliage: CaseIterable {
    case spruce, fir, distantSpruce, distantFir, fern, grass, lupines, sedge, shrub

    // Pixel origin and extent, with a gutter inside each cell.
    var cell: (V2, V2) {
        switch self {
        case .spruce: (V2(0, 0), V2(512, 512))
        case .fir: (V2(512, 0), V2(512, 512))
        case .distantSpruce: (V2(0, 512), V2(256, 512))
        case .distantFir: (V2(256, 512), V2(256, 512))
        case .fern: (V2(512, 512), V2(256, 256))
        case .grass: (V2(768, 512), V2(128, 256))
        case .lupines: (V2(512, 768), V2(256, 256))
        case .sedge: (V2(896, 512), V2(128, 256))
        case .shrub: (V2(768, 768), V2(256, 256))
        }
    }

    static let material: Material = {
        var atlas = BotanicalPlate()
        for plant in allCases {
            atlas.setCell(plant)
            switch plant {
            case .spruce, .fir: atlas.bough(fir: plant == .fir)
            case .distantSpruce, .distantFir: atlas.crown(fir: plant == .distantFir)
            case .fern: atlas.fern()
            case .grass, .lupines, .sedge: atlas.meadow(plant)
            case .shrub: atlas.shrub()
            }
        }
        let texture = try! Texture2D(width: 1024, height: 1024, pixels: atlas.pixels)
        return Material(roughness: 0.81, albedo: texture, kind: .foliage, alphaCutoff: 0.36)
    }()

    /// Matte crown-card material sharing the foliage atlas. Unit roughness without
    /// an ORM map marks crossed canopy cards so their bent upward normals stay
    /// unflipped and free of grazing Fresnel glare when viewed nearly edge-on.
    static let crown = Material(roughness: 1, albedo: material.albedo, kind: .foliage, alphaCutoff: 0.36)
}

private struct BotanicalPlate {
    var pixels = [V4](repeating: V4(0.055, 0.106, 0.044, 0), count: 1024 * 1024)
    private var rng = SceneryRandom(0xF1249)
    private var origin = 0, width = 0, height = 0

    mutating func setCell(_ plant: SceneryFoliage) {
        let (start, extent) = plant.cell
        origin = Int(start.x) + Int(start.y) * 1024
        width = Int(extent.x); height = Int(extent.y)
    }

    // Draw a tapered stroke in cell-local pixels. Traverse along the major axis
    // so a subpixel needle never leaves a gap, even on a steep diagonal.
    private mutating func stroke(_ a: V2, _ b: V2, _ radius: Float, _ color: V3) {
        let delta = b - a
        let horizontal = abs(delta.x) > abs(delta.y)
        let count = max(1, Int(ceilf(max(abs(delta.x), abs(delta.y)))))
        let step = delta / Float(count)
        for i in 0...count {
            let p = a + step * Float(i)
            let r = Int(radius * (1 - 0.8 * Float(i) / Float(count)))
            let x = Int(p.x), y = Int(p.y)
            for offset in -r...r {
                let u = x + (horizontal ? 0 : offset), v = y + (horizontal ? offset : 0)
                if u >= 4 && u < width - 4 && v >= 4 && v < height - 4 {
                    pixels[origin + v * 1024 + u] = V4(color, 1)
                }
            }
        }
    }

    mutating func bough(fir: Bool) {
        let deep = fir ? V3(0.021, 0.053, 0.028) : V3(0.015, 0.044, 0.043)
        let pale = fir ? V3(0.215, 0.289, 0.064) : V3(0.112, 0.212, 0.146)
        let stem = V3(0.112, 0.07, 0.039)
        stroke(V2(256, 510), V2(256, 16), 7, stem)
        for i in 0..<38 {
            let t = Float(i) / 38
            let side: Float = i.isMultiple(of: 2) ? -1 : 1
            let root = V2(256, 478 - t * 426 + 11 * rng.signed())
            let spread = (166 + 36 * rng.signed()) * (1 - t * t)
            let reach = V2(side * spread, -(45 + (fir ? 88 : 43) * (1 - t)) * (1 + rng.signed() * 0.27))
            let end = root + reach
            stroke(root, end, 3.5, stem)
            let sun = 0.28 + t * 0.31 + 0.16 * rng.signed()
            let axis = normalized(V3(reach.x, reach.y, 0))
            let along = V2(axis.x, axis.y), across = V2(-axis.y, axis.x)
            for j in 0..<14 {
                let f = (Float(j) + rng.unit()) / 14
                let bud = root + reach * f
                let lateral: Float = j.isMultiple(of: 2) ? -1 : 1
                let twig = (along + across * (lateral * (0.9 - f * 0.4))) * ((42 + rng.signed() * 17) * (1 - 0.65 * t))
                let leaf = mix(deep, pale, sun * (0.45 + 0.82 * f) + 0.084 * rng.signed())
                stroke(bud, bud + twig, 2.6, leaf * 0.65)
                for k in 0..<22 {
                    let h = Float(k) / 22
                    let start = bud + twig * h
                    let curl: Float = k.isMultiple(of: 2) ? -1 : 1
                    let needle = twig * (0.12 + 0.17 * rng.unit()) + V2(-twig.y, twig.x) * (curl * 0.27)
                    stroke(start, start + needle, 1.3, leaf * (0.72 + h * 0.42 + rng.signed() * 0.32))
                }
            }
        }
    }

    // Distant cards are painted as a side elevation with individual hanging
    // branchlets. They retain a fine outline instead of a solid conical fill.
    mutating func crown(fir: Bool) {
        let deep = fir ? V3(0.021, 0.043, 0.018) : V3(0.012, 0.037, 0.036)
        let light = fir ? V3(0.173, 0.234, 0.056) : V3(0.099, 0.18, 0.13)
        stroke(V2(128, 510), V2(128, 7), 6.2, V3(0.069, 0.046, 0.031))
        // Paint from the low, shadowed skirt up to the leader. Keep the
        // branch tips ragged even when several whorls share a single mip texel.
        for i in 0..<18 {
            let f = Float(i) / 18
            let spread = (1 - f * (0.25 + 0.74 * f)) * (89 + 9 * rng.signed())
            let y = 374 - f * 365 + 5 * rng.signed()
            for k in 0..<6 {
                let side: Float = k.isMultiple(of: 2) ? -1 : 1
                let size = spread * (1 - 0.098 * Float(k) + 0.09 * rng.signed())
                let root = V2(128, y + 14 * rng.signed())
                let drop = size * ((fir ? 0.45 : 0.68) - f * 0.96 + 0.22 * rng.signed())
                let reach = V2(side * size, drop)
                let tint = mix(deep, light, 0.16 + f * 0.39 + 0.15 * rng.signed() + 0.048 * Float(k))
                stroke(root, root + reach, 7.5, tint * 0.62)
                for j in 0..<25 {
                    let t = Float(j) / 25
                    let start = root + reach * t
                    let length = 0.22 + size / 116
                    let twig = V2(side * (4 + 16 * rng.unit()), rng.signed() * 27 + (fir ? -3 : 6)) * length
                    let needles = tint * (0.52 + 0.54 * t + 0.55 * rng.unit())
                    stroke(start, start + twig, 4.9, needles)
                    stroke(start + twig, start + twig + V2(5 * side, -6 * rng.unit()), 2.4, needles * 1.21)
                }
            }
        }
    }

    mutating func fern() {
        for i in 0..<12 {
            let angle = (Float(i) + rng.unit()) * (2.8 / 12) - 1.4
            let length = 185 + 50 * rng.signed()
            let delta = V2(sinf(angle) * 115, -cosf(angle) * length)
            let leaf = mix(V3(0.04, 0.084, 0.014), V3(0.193, 0.316, 0.055), rng.unit())
            var last = V2(128, 252)
            for j in 1...25 {
                let t = Float(j) / 25
                let p = V2(128, 252) + delta * t + V2(0, t * t * abs(delta.x) * 0.36)
                stroke(last, p, 1.4, leaf)
                if j > 3 {
                    let side: Float = j.isMultiple(of: 2) ? -1 : 1
                    let spread = V2(-delta.y, delta.x) * (side * 0.145 * (1 - t * t))
                    stroke(p, p + spread + delta * 0.055, 3.6, leaf * (0.62 + 0.66 * t))
                }
                last = p
            }
        }
    }

    mutating func shrub() {
        for i in 0..<19 {
            let x = (Float(i) + rng.unit()) / 19 * 2 - 1
            let foot = V2(128 + rng.signed() * 32, 252)
            let crown = V2(128 + 91 * x, 62 + x * x * 70 + rng.signed() * 32)
            let stem = V3(0.083, 0.054, 0.021)
            stroke(foot, crown, 4.5, stem)
            for j in 0..<14 {
                let t = (Float(j) + rng.unit()) / 14
                let start = foot + (crown - foot) * (0.3 + 0.7 * t)
                let twig = V2(35 * rng.signed(), -8 - 29 * rng.unit())
                stroke(start, start + twig, 2.8, stem)
                let light = 0.13 + 0.52 * t + 0.26 * rng.signed()
                for _ in 0..<16 {
                    let p = start + twig * rng.unit()
                    let tip = p + V2(16 * rng.signed(), 3 - 17 * rng.unit())
                    let tint = mix(V3(0.023, 0.066, 0.017), V3(0.344, 0.368, 0.069), saturate(light + rng.signed() * 0.26))
                    stroke(p, tip, 5.2, tint)
                    stroke(p, tip, 1.4, tint * 0.72)
                }
            }
        }
    }

    mutating func meadow(_ plant: SceneryFoliage) {
        let horizontal = Float(width) / 256
        for _ in 0..<(width == 128 ? 86 : 133) {
            let start = V2((128 + 74 * rng.signed()) * horizontal, 252)
            let height = (plant == .lupines ? 126 : 190) * (0.4 + 0.6 * rng.unit())
            let shift = (52 * rng.signed() + 12) * horizontal
            let leaf = mix(V3(0.074, 0.109, 0.019), V3(0.311, 0.37, 0.083), rng.unit())
            let knee = start + V2(shift * 0.29, -height * 0.61)
            let end = start + V2(shift, -height)
            stroke(start, knee, 2.6, leaf * 0.61)
            stroke(knee, end, 1.45, leaf)
            if plant == .sedge && height > 150 {
                stroke(end, end + V2(shift * 0.26, -32), 3.2, V3(0.54, 0.36, 0.137))
            }
        }
        guard plant == .lupines else { return }
        for _ in 0..<10 {
            let stem = V2(128 + 91 * rng.signed(), 246)
            let spike = V2(24 * rng.signed(), -195 + 38 * rng.signed())
            stroke(stem, stem + spike, 2, V3(0.148, 0.226, 0.039))
            let tint = mix(V3(0.123, 0.047, 0.31), V3(0.45, 0.22, 0.54), rng.unit())
            for j in 0..<26 {
                let t = Float(j) / 26
                let p = stem + spike * (0.68 + 0.32 * t)
                let width: Float = j.isMultiple(of: 2) ? -1 : 1
                let end = p + V2(width * (11 - 8 * t), -5)
                stroke(p, end, 4.5, mix(tint, V3(0.79, 0.67, 0.86), t * t * 0.68))
            }
        }
    }
}
