import Foundation

enum TerrainMaterials {
    private static func smooth(_ low: Float, _ high: Float, _ value: Float) -> Float {
        let t = saturate((value - low) / (high - low))
        return t * t * (3 - 2 * t)
    }

    // Linear multipliers for the neutral aggregate map. Use the geometry
    // slope (1 - up component) before introducing the fine-scale normals.
    static func biomeTint(height h: Float, slope: Float) -> V3 {
        let meadow = V3(0.29, 0.40, 0.14), forest = V3(0.12, 0.25, 0.12)
        var tint = mix(meadow, forest, smooth(12, 60, h))
        tint = mix(V3(1.05, 0.83, 0.56), tint, smooth(1.8, 6, h))
        let shale = max(smooth(0.055, 0.225, slope), smooth(65, 132, h))
        tint = mix(tint, V3(0.51, 0.52, 0.56), shale)
        tint = mix(tint, V3(1.94, 2.12, 2.39), smooth(135, 185, h - 185 * slope))
        return tint * (0.43 + 0.57 * smooth(0.12, 1.2, h))
    }

    /// Matches Metal's `biomeTint(height, slope, deposit)` for terrain parity.
    static func biomeTint(height h: Float, slope: Float, deposit: Float) -> V3 {
        let meadow = mix(V3(0.16, 0.33, 0.073), V3(0.54, 0.47, 0.12), deposit)
        var g = mix(meadow, V3(0.073, 0.21, 0.087), smooth(12, 60, h))
        g = mix(V3(1.05, 0.83, 0.56), g, smooth(1.8, 6, h))
        let rock = mix(V3(0.24, 0.30, 0.41), V3(0.74, 0.61, 0.48), deposit)
        let crag = smooth(0.06, 0.25, slope + 0.10 * (deposit - 0.5))
        g = mix(g, rock, max(crag, smooth(65, 132, h)))
        let snow = smooth(150, 178, h - 180 * slope + 64 * (0.5 - deposit))
        g = mix(g, V3(1.99, 2.19, 2.50), snow)
        return g * (0.35 + 0.65 * smooth(0.12, 1.2, h))
    }

    // Both maps are powers of two. Relief is expressed in texel widths,
    // making the derivative and the tangent-space convention (+U,+V,out)
    // independent of world scale. Differentiate *across* the repeating seam.
    private static func normals(_ relief: [Float], side: Int) -> Texture2D {
        let mask = side - 1
        var pixels = [V4]()
        pixels.reserveCapacity(side * side)
        for y in 0..<side {
            let row = y * side
            let above = ((y - 1) & mask) * side, below = ((y + 1) & mask) * side
            for x in 0..<side {
                let dx = relief[row + ((x - 1) & mask)] - relief[row + ((x + 1) & mask)]
                let dy = relief[above + x] - relief[below + x]
                let n = normalized(V3(dx, dy, 2))
                pixels.append(V4(n * 0.5 + V3(repeating: 0.5), 1))
            }
        }
        return try! Texture2D(width: side, height: side, pixels: pixels)
    }

    // Periodic value noise. Integer shears rotate the different scales of
    // bedding and fractures without breaking either boundary of the tile.
    private struct Grain {
        let side: Int
        let values: [Float]

        init(side: Int, field: TerrainField) {
            self.side = side
            values = (0..<(side * side)).map { i in
                Float(field.random(Double(i), 0, channel: 31)) * 2 - 1
            }
        }

        func sample(_ x: Int, _ y: Int, shift: Int) -> Float {
            let span = 1 << shift, mask = (side >> shift) - 1
            let i = (x >> shift) & mask, j = (y >> shift) & mask
            let next = (i + 1) & mask
            let top = j * side, bottom = ((j + 1) & mask) * side
            let s = Float(x & (span - 1)) / Float(span)
            let t = Float(y & (span - 1)) / Float(span)
            let u = s * s * (3 - 2 * s), v = t * t * (3 - 2 * t)
            let a = values[top + i] * (1 - u) + values[top + next] * u
            let b = values[bottom + i] * (1 - u) + values[bottom + next] * u
            return a + v * (b - a)
        }
    }

    static let ground: Material = {
        let side = 1024 // Eight metres, just under 8 mm per sample.
        let field = TerrainField(seed: 0x4836)
        let grain = Grain(side: side, field: field)
        var colors = [V4](), relief = [Float]()
        colors.reserveCapacity(side * side)
        relief.reserveCapacity(side * side)
        for y in 0..<side {
            for x in 0..<side {
                let soil = grain.sample(x, y - x, shift: 7)
                let bed = grain.sample(x - y, x + y, shift: 5)
                // Warp the bedding before cutting joints across it. The offset
                // itself repeats, so the inclined mineral bands tile in both axes.
                let bend = Int(29 * soil + 8 * bed)
                let band = grain.sample(x + y, 3 * y - x + bend, shift: 5)
                let seam = grain.sample(x + y + bend, y, shift: 6)
                let chips = grain.sample(x, y, shift: 3)
                let grit = grain.sample(x + y, y, shift: 2)
                let sand = grain.values[y * side + x]
                let fracture = abs(seam + 0.32 * bed + 0.11 * chips + 0.05 * grit)
                let cleft = (1 - smooth(0.012, 0.11, fracture)) * smooth(-0.74, 0.14, soil - bed)
                let vein = abs(band + 0.42 * soil + 0.08 * grit)
                let quartz = (1 - smooth(0.014, 0.14, vein)) * smooth(-0.08, 0.56, bed + 0.22 * chips)
                let moss = smooth(-0.26, 0.45, soil + 0.35 * bed + 0.2 * grit)
                let base = mix(V3(0.47, 0.38, 0.32), V3(0.37, 0.43, 0.39), moss)
                let fleck = 0.16 * chips + 0.2 * grit + 0.24 * sand
                let strata = 0.24 * bed + 0.19 * soil + 0.12 * band
                let light = max(0.08, 1 + fleck + strata + 0.47 * quartz) * (1 - 0.64 * cleft)
                colors.append(V4(base * light, 1))
                let earth = 7.2 * soil + 4.1 * bed + 1.4 * band + 1.12 * chips
                relief.append(earth + 0.48 * grit + 0.32 * sand + 0.46 * quartz - 2.25 * cleft)
            }
        }
        scatter(on: &colors, relief: &relief, side: side, field: field)
        let albedo = try! Texture2D(width: side, height: side, pixels: colors)
        return Material(roughness: 0.89, albedo: albedo, normalMap: normals(relief, side: side), kind: .terrain)
    }()

    // Deposit broken stone and narrow straw-like fragments, including the
    // portion of each footprint which wraps around to the opposite edge.
    private static func scatter(on colors: inout [V4], relief: inout [Float], side: Int, field: TerrainField) {
        let mask = side - 1
        for index in 0..<14_000 {
            func random(_ channel: UInt64) -> Float {
                Float(field.random(Double(index), 1, channel: channel))
            }
            let x = Int(random(1) * Float(side)), y = Int(random(2) * Float(side))
            let angle = random(3) * (2 * .pi)
            let dx = cosf(angle), dy = sinf(angle)
            let fiber = index >= 9_000
            let size = random(4)
            let length = 1.2 + size * size * (fiber ? 9 : 6.5)
            let width = fiber ? 0.95 : length * (0.42 + 0.47 * random(5))
            let tint = fiber ? V3(0.57, 0.49, 0.31) : V3(0.48, 0.47, 0.46)
            let color = tint * (0.6 + random(6) * 0.74)
            let radius = Int(length.rounded(.up))
            for j in -radius...radius {
                let row = ((y + j) & mask) * side
                for i in -radius...radius {
                    let u = (Float(i) * dx + Float(j) * dy) / length
                    let v = (Float(j) * dx - Float(i) * dy) / width
                    // A bevel on one side breaks the symmetry of each chip.
                    let r = max(u * u + v * v, 1.46 * u - 0.38 * v - 0.29)
                    guard r < 1 else { continue }
                    let p = row + ((x + i) & mask)
                    let edge = saturate((1 - r) * 4)
                    let bevel = min(1, (1 - r) * 1.6)
                    let shade = 0.58 + 0.38 * bevel + 0.14 * u + colors[p].x * 0.16
                    colors[p] += (V4(color * shade, 1) - colors[p]) * edge
                    relief[p] += width * bevel * (fiber ? 0.42 : 0.53)
                }
            }
        }
    }

    static let lake: Material = {
        // A directional wave spectrum, from a long fetch down to wind ripples.
        // Integral wave vectors close exactly at 48 m. Normalizing each band
        // by its discrete gradient keeps the small ripples visible in glints.
        let side = 512, mask = side - 1
        let field = TerrainField(seed: 0x317a)
        let angular = 2 * Float.pi / Float(side)
        let sine = (0..<side).map { sinf(Float($0) * angular) }
        var relief = [Float](repeating: 0, count: side * side)
        for wave in 0..<30 {
            let band = wave / 5
            let spread = 0.86 + 0.16 * Float(band)
            let direction = 0.89 + spread * (2 * Float(field.random(Double(wave), 0, channel: 1)) - 1)
            let frequency = Float(4 << band) * (1 + Float(wave % 5) * 0.14)
            let kx = Int((frequency * cosf(direction)).rounded())
            let ky = Int((frequency * sinf(direction)).rounded())
            let phase = Int(field.random(Double(wave), 0, channel: 2) * Double(side))
            let dx = sine[kx & mask], dy = sine[ky & mask]
            let amplitude = 0.039 / (dx * dx + dy * dy).squareRoot()
            for y in 0..<side {
                var t = phase + y * ky
                for x in 0..<side {
                    let sample = sine[t & mask]
                    relief[y * side + x] += amplitude * (sample + 0.18 * sample * sample)
                    t += kx
                }
            }
        }
        let trough = V3(0.011, 0.089, 0.12), crest = V3(0.039, 0.201, 0.208)
        let colors = relief.map { V4(mix(trough, crest, saturate(0.44 + 0.17 * $0)), 1) }
        let albedo = try! Texture2D(width: side, height: side, pixels: colors)
        return Material(roughness: 0.12, albedo: albedo, normalMap: normals(relief, side: side), kind: .water)
    }()
}
