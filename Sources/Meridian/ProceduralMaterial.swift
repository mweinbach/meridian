import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// A repeatable surface in UV space. Pigment and the packed map use linear
/// factors. Only the stored base color is sRGB. All noise and derivatives wrap.
public struct MaterialRecipe: Codable, Equatable, Sendable {
    public enum Pattern: String, CaseIterable, Codable, Sendable {
        case waxedCanvas, cottonTwill, wool, leather, rope, weatheredTimber, paintedSteel, brushedMetal, concrete, granite, iris, waterRipple

        var defaults: (V3, Float, Float) {
            switch self {
            case .waxedCanvas: (V3(0.48, 0.188, 0.028), 0.54, 0)
            case .cottonTwill: (V3(0.38, 0.161, 0.035), 0.735, 0)
            case .wool: (V3(0.17, 0.027, 0.026), 0.89, 0)
            case .leather: (V3(0.088, 0.037, 0.016), 0.47, 0)
            case .rope: (V3(0.31, 0.245, 0.132), 0.79, 0)
            case .weatheredTimber: (V3(0.196, 0.124, 0.073), 0.78, 0)
            case .paintedSteel: (V3(0.082, 0.166, 0.175), 0.46, 0)
            case .brushedMetal: (V3(0.59, 0.53, 0.43), 0.31, 1)
            case .concrete: (V3(0.265, 0.245, 0.214), 0.85, 0)
            case .granite: (V3(0.18, 0.192, 0.198), 0.73, 0)
            case .iris: (V3(0.053, 0.081, 0.073), 0.172, 0)
            case .waterRipple: (V3(0.86, 0.95, 0.98), 0.105, 0)
            }
        }
    }

    public var pattern: Pattern
    public var size: Int
    public var seed: UInt32
    public var color: V3
    public var roughness, metallic, wear, relief: Float
    public var surface: FootstepSurface?
    public var physicalMaterial: String?
    /// Also write a linear 16-bit displacement field with mid-gray at zero.
    public var heightMap: Bool?

    public init(pattern: Pattern, size: Int = 512, seed: UInt32 = 1, color: V3? = nil,
                roughness: Float? = nil, metallic: Float? = nil, wear: Float = 0.35, relief: Float = 1,
                heightMap: Bool? = nil) {
        self.pattern = pattern
        self.size = size
        self.seed = seed
        let defaults = pattern.defaults
        self.color = color ?? defaults.0
        self.roughness = roughness ?? defaults.1
        self.metallic = metallic ?? defaults.2
        self.wear = wear
        self.relief = relief
        self.heightMap = heightMap
        switch pattern {
        case .weatheredTimber: surface = .wood
        case .brushedMetal, .paintedSteel: surface = .metal
        case .concrete, .granite: surface = .stone
        case .waterRipple: surface = .water
        default: surface = nil
        }
    }

    public struct Maps: Sendable {
        public let color, normal, orm: Data
        public let height: Data?
    }

    private func validate() throws {
        guard (64...8192).contains(size), [color.x, color.y, color.z, roughness, metallic, wear].allSatisfy({ (0...1).contains($0) }),
              (0...4).contains(relief) else {
            throw ModelingError("Material size must be 64...8192, color and finish 0...1, relief 0...4")
        }
    }

    /// Logical CPU pixel storage for this exact recipe once decoded. GPU
    /// copies, encoded files and temporary processing buffers are separate.
    public func storageEstimate() throws -> (mipLevels: Int, bytesByMap: [String: Int]) {
        try validate()
        var side = size, count = 0, levels = 0
        while side > 0 {
            count += side * side
            side /= 2
            levels += 1
        }
        let bytes = count * (size * size >= Texture2D.Level.packingThreshold ? 4 : MemoryLayout<V4>.stride)
        var result = ["color": bytes, "normal": bytes, "orm": bytes]
        if heightMap == true { result["height"] = count * 2 }
        return (levels, result)
    }

    public func generate() throws -> Maps {
        try validate()
        let compress = size * size > Texture2D.Level.packingThreshold
        func image(_ format: PNGScanlines.Format = .rgb) -> PNGScanlines {
            PNGScanlines(width: size, height: size, format: format, compress: compress)
        }
        let colorImage = image(), normal = image(), orm = image()
        let height = heightMap == true ? image(.gray16) : nil
        // A writer belongs to one channel. Different channels can compress
        // concurrently, but every writer sees its own bands in row order.
        nonisolated(unsafe) let channels: [(PNGScanlines, KeyPath<Band, [UInt8]>)] = [
            (colorImage, \.color), (normal, \.normal), (orm, \.orm)
        ] + (height.map { [($0, \Band.height)] } ?? [])
        // Every band owns its output and a single halo row on either side.
        // Workers join before the ordered write, so concurrency cannot affect
        // gradients, checksums or the number of rows retained between batches.
        let rows = min(size, 524_288 / size)
        let count = (size + rows - 1) / rows
        #if canImport(Dispatch)
        let workers = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2, count))
        #else
        let workers = 1
        #endif
        for first in stride(from: 0, to: count, by: workers) {
            let n = min(workers, count - first)
            let bands = [Band](unsafeUninitializedCapacity: n) { buffer, initialized in
                nonisolated(unsafe) let target = buffer.baseAddress!
                @Sendable func makeBand(_ index: Int) {
                    let start = (first + index) * rows
                    target.advanced(by: index).initialize(to: bake(start..<min(size, start + rows)))
                }
                #if canImport(Dispatch)
                if n > 1 { DispatchQueue.concurrentPerform(iterations: n, execute: makeBand) }
                else { makeBand(0) }
                #else
                makeBand(0)
                #endif
                initialized = n
            }
            let tasks = min(workers, channels.count)
            @Sendable func encode(_ task: Int) {
                for i in stride(from: task, to: channels.count, by: tasks) {
                    let (writer, key) = channels[i]
                    for band in bands { writer.append(band[keyPath: key]) }
                }
            }
            #if canImport(Dispatch)
            if tasks > 1 { DispatchQueue.concurrentPerform(iterations: tasks, execute: encode) }
            else { encode(0) }
            #else
            encode(0)
            #endif
        }
        return Maps(color: colorImage.finish(), normal: normal.finish(), orm: orm.finish(), height: height?.finish())
    }

    private struct Band: Sendable {
        var color, normal, orm, height: [UInt8]

        init(texels: Int, displacement: Bool) {
            color = [UInt8](repeating: 0, count: texels * 3)
            normal = [UInt8](repeating: 0, count: texels * 3)
            orm = [UInt8](repeating: 0, count: texels * 3)
            height = displacement ? [UInt8](repeating: 0, count: texels * 2) : []
        }
    }

    private func bake(_ rows: Range<Int>) -> Band {
        let count = rows.count * size
        var result = Band(texels: count, displacement: heightMap == true)
        var field = [Float](repeating: 0, count: count + 2 * size)
        let step = 1 / Float(size)
        for y in -1...rows.count {
            let v = (Float((rows.lowerBound + y + size) % size) + 0.5) * step
            for x in 0..<size {
                let p = texel((Float(x) + 0.5) * step, v)
                let i = y * size + x
                field[i + size] = p.height
                guard i >= 0, i < count else { continue }
                result.color[i * 3] = pngByte(p.base.x, sRGB: true)
                result.color[i * 3 + 1] = pngByte(p.base.y, sRGB: true)
                result.color[i * 3 + 2] = pngByte(p.base.z, sRGB: true)
                result.orm[i * 3] = pngByte(p.ao)
                result.orm[i * 3 + 1] = pngByte(max(0.045, p.roughness))
                result.orm[i * 3 + 2] = pngByte(p.metallic)
                if heightMap == true {
                    // Independent of normal strength. A flat normal can be
                    // useful where the mesh already resolves all the relief.
                    let code = UInt16((saturate(0.5 + p.height / 8) * 65535).rounded())
                    result.height[i * 2] = UInt8(code >> 8)
                    result.height[i * 2 + 1] = UInt8(truncatingIfNeeded: code)
                }
            }
        }
        let depth = relief * Float(size) / 512
        for y in 0..<rows.count {
            let row = (y + 1) * size
            for x in 0..<size {
                let dx = field[row + (x + size - 1) % size] - field[row + (x + 1) % size]
                let dy = field[row + x - size] - field[row + x + size]
                let n = normalized(V3(dx * depth, dy * depth, 1)) * 0.5 + 0.5
                let i = (y * size + x) * 3
                result.normal[i] = pngByte(n.x)
                result.normal[i + 1] = pngByte(n.y)
                result.normal[i + 2] = pngByte(n.z)
            }
        }
        return result
    }

    struct Texel {
        var base: V3
        var height, ao, roughness, metallic: Float
    }

    // Tile each lattice independently so warping the sample domain cannot
    // introduce a seam at either edge. All lattice resolutions are powers of 2.
    func noise(_ u: Float, _ v: Float, _ w: Int, _ h: Int) -> Float {
        let x = u * Float(w), y = v * Float(h)
        let i = Int(floorf(x)), j = Int(floorf(y))
        let dx = x - Float(i), dy = y - Float(j)
        let s = dx * dx * (3 - 2 * dx), t = dy * dy * (3 - 2 * dy)
        func hash(_ a: Int, _ b: Int) -> Float {
            var k = UInt32(a & (w - 1)) &* 0x9e3779b1 ^ UInt32(b & (h - 1)) &* 0x85ebca77 ^ seed
            k = (k ^ (k >> 16)) &* 0x7feb352d
            k = (k ^ (k >> 15)) &* 0x846ca68b
            return Float(k >> 8) / 8388608 - 1
        }
        let a = hash(i, j) * (1 - s) + hash(i + 1, j) * s
        let b = hash(i, j + 1) * (1 - s) + hash(i + 1, j + 1) * s
        return a + (b - a) * t
    }

    func texel(_ u: Float, _ v: Float) -> Texel {
        if pattern == .iris { return eye(u, v) }
        if pattern == .waterRipple { return waterRipple(u, v) }
        let broad = noise(u, v, 4, 4), patch = noise(u, v, 16, 16)
        let grit = noise(u, v, 64, 64), grain = noise(u, v, 256, 256)
        let dust = noise(u, v, 512, 512)
        let field = broad * 0.48 + patch * 0.28 + grit * 0.15 + grain * 0.09
        var base = color * (1 + field * (0.25 + wear * 0.6))
        var r = roughness + field * 0.12, m = metallic, ao: Float = 1
        var h = grit * 0.08 + grain * 0.06 + dust * 0.038
        let tau = Float.pi * 2
        switch pattern {
        case .iris, .waterRipple: break
        case .cottonTwill:
            // A 2/1 twill repeats every three yarns. Offset the pick at each
            // warp, leaving a diagonal float with a visible cross-thread.
            let repeatCount = min(72, max(4, size / 15))
            let warp = u * Float(3 * repeatCount) + 0.046 * patch
            let weft = v * Float(3 * repeatCount) + 0.039 * grit
            let over = 1 - softwareSmooth(0.34, 0.65, cosf((warp - weft) * (tau / 3)))
            let a = cosf(tau * warp), b = cosf(tau * weft)
            let yarn = b + (a - b) * over
            let rib = cosf((warp - weft) * (tau / 3) + 0.73)
            let slub = noise(u, v, 512, 16) * over + noise(u, v, 16, 512) * (1 - over)
            let abrasion = wear * (0.66 * patch + 0.34 * grit)
            h = 0.033 * yarn + 0.019 * rib + 0.029 * slub + 0.015 * dust + 0.018 * grit
            let fibers: Float = 0.037 * yarn + 0.032 * rib + 0.075 * slub + 0.057 * dust
            base = color * (1 + 0.128 * field + fibers + 0.107 * abrasion)
            r = roughness + 0.042 * slub + 0.058 * abrasion + 0.024 * dust - 0.021 * yarn
            ao = 0.978 + 0.022 * yarn
        case .waxedCanvas:
            let a = tau * (u * 82 + patch * 0.16)
            let b = tau * (v * 98 + grit * 0.065)
            let weave = cosf(a) * cosf(b) + 0.34 * (sinf(2 * a) + sinf(2 * b))
            let wax = saturate(0.68 + patch * 0.4 + grit * 0.24 - wear)
            h = h * 0.45 + weave * 0.086
            base *= 1 + weave * 0.087 + dust * 0.09 - wax * 0.13
            r += weave * 0.055 - wax * 0.15
        case .wool:
            let a = tau * (u * 36 + patch * 0.19)
            let b = tau * (v * 48 + broad * 0.3 + 0.41 * abs(sinf(a * 0.5)))
            let stitch = -cosf(a) * 0.57 - cosf(b) * 0.43
            let ply = sinf(a * 3 + b * 2 + grain * 0.65)
            h += stitch * 0.42 + ply * 0.05 + dust * 0.078
            let variation: Float = 1 + stitch * 0.3 + ply * 0.072 + grain * 0.17 + dust * 0.14
            base *= variation
            ao = 0.9 + stitch * 0.18
        case .leather:
            let crease = powf(saturate(1 - 2.4 * abs(grit + grain * 0.14 + patch * 0.22)), 3)
            h += grain * 0.096 - crease * 0.21
            base *= 1 - crease * 0.29 + grain * 0.084
            r += grain * 0.07 + crease * 0.16
            ao -= crease * 0.16
        case .rope:
            let a = tau * (u * 3 + v * 6 + grit * 0.036)
            let b = tau * (u * 42 + v * 65 + grain * 0.08)
            let strand = powf(abs(cosf(a * 0.5)), 0.62)
            h += 1.8 * strand + sinf(b) * 0.104
            base *= 0.45 + strand * 0.72 + sinf(b) * 0.1 + grain * 0.12
            ao = 0.56 + strand * 0.48
        case .weatheredTimber:
            let warp = u + broad * 0.02 + noise(u, v, 8, 4) * 0.008 + patch * 0.003
            let fiber = noise(warp, v, 128, 8)
            let ring = sinf(tau * (warp * 17 + fiber * 0.05 + grain * 0.013))
            let split = saturate((-fiber - 0.54 + patch * 0.2) * 4)
            let variation: Float = 0.93 + fiber * 0.25 + ring * 0.095 + dust * 0.087 - split * 0.49
            base *= variation
            base = mix(base, V3(repeating: 0.35), wear * saturate(grit * 0.18 + patch * 0.3 + 0.15))
            h += ring * 0.15 + fiber * 0.21 - split * 0.57
            ao -= split * 0.36
        case .paintedSteel:
            let surface = field * 0.8 + grit * 0.14 + grain * 0.2 + dust * 0.052
            let chip = saturate((surface + wear * 0.82 - 0.74) * 26) * min(1, wear * 24)
            let oxide = saturate(0.46 + patch * 0.68 + grain * 0.51 + dust * 0.28)
            let rust = mix(V3(0.044, 0.018, 0.01), V3(0.31, 0.085, 0.021), oxide)
            base = mix(base, rust, chip)
            r += chip * 0.28 + grain * 0.038
            m += chip * (1 - oxide) * 0.78
            h = h * 0.3 - chip * 0.235 + chip * grain * 0.088
        case .brushedMetal:
            let line = noise(u + broad * 0.013, v, 8, 512)
            base *= 1 + line * 0.092 - wear * saturate(grit + grain * 0.43) * 0.37
            r += line * 0.13 + dust * 0.06
            h = line * 0.063 + dust * 0.022
        case .granite, .concrete:
            let rock = pattern == .granite
            let pits = saturate((-grain - grit * 0.38 - 0.56) * 3.6)
            let flecks = saturate((grain + dust * 0.58 - 0.43) * 2)
            let variation: Float = 1 + (grit * 0.23 + dust * 0.31 + flecks * 0.64) * (rock ? 1 : 0.46) - pits * 0.48
            base *= variation
            base += V3(0.052, 0.028, 0.017) * (flecks * patch)
            h += broad * 1.7 + patch * 0.58 + grit * (rock ? 0.43 : 0.2) - pits * 0.29
            ao -= pits * 0.39
            r += pits * 0.18 - flecks * 0.17 + grain * 0.11
            if rock && size > 2048 {
                // Split quartz, feldspar and dark inclusions along warped
                // crystal boundaries. Integer shears preserve both tile seams.
                let blend = min(1, Float(size - 2048) / 2048)
                let x = u + 0.005 * grit + 0.00056 * dust
                let y = v + 0.0036 * patch - 0.00042 * grain
                let crystal = noise(x + y, y - x, 256, 256)
                let fracture = noise(x - y, x, 1024, 512)
                let shard = noise(2 * x + y, 2 * y - x, 512, 512)
                let quartz = softwareSmooth(0.23, 0.44, 0.72 * crystal + 0.34 * fracture + 0.32 * dust)
                let mica = softwareSmooth(0.27, 0.46, 0.54 * shard - 0.61 * crystal - 0.18 * grain)
                let pit = softwareSmooth(0.55, 0.78, -0.44 * grain - 0.4 * fracture - 0.5 * shard)
                let quartzTint = V3(1.02, 0.85, 0.68) * (quartz * (0.79 + 0.2 * patch))
                let minerals = V3(repeating: 1 - 0.73 * mica - 0.32 * pit) + quartzTint
                let tone = 0.92 + field * (0.27 + 0.3 * wear) + 0.19 * fracture + 0.12 * shard
                base = mix(base, color * minerals * max(0.1, tone), blend)
                // Dark grains mostly change pigment. Reserve deep relief and
                // occlusion for eroded gaps so mica does not read as holes.
                let rockForm = broad * 1.7 + patch * 0.58 + grit * 0.34 + grain * 0.032
                let face = 0.036 * crystal + 0.018 * fracture + 0.013 * (quartz - mica)
                h += (rockForm + face - pit * (0.08 + wear * 0.07) - h) * blend
                ao += (1 - 0.36 * pit - ao) * blend
                r += (roughness + 0.065 * fracture - 0.13 * quartz - 0.07 * mica + 0.14 * pit - r) * blend
            }
        }
        if size > 2048 {
            // Add material-specific fine structure only once the map can
            // resolve it. Keep the UV-space scale of the main features fixed.
            let fine = min(1, Float(size - 2048) / 2048)
            let micro = max(0, Float(size - 4096) / 4096)
            let fiber: Float
            switch pattern {
            case .weatheredTimber, .rope:
                fiber = noise(u, v, 1024, 128) * fine + noise(u, v, 2048, 256) * micro * 0.55
            case .brushedMetal:
                fiber = noise(u, v, 32, 1024) * fine + noise(u, v, 64, 2048) * micro * 0.55
            case .cottonTwill, .waxedCanvas, .wool:
                let a = noise(u, v, 2048, 128), b = noise(u, v, 128, 2048)
                fiber = (a + b) * (0.55 * fine) + noise(u, v, 4096, 4096) * micro * 0.3
            default:
                fiber = noise(u, v, 1024, 1024) * fine + noise(u, v, 2048, 2048) * micro * 0.55
            }
            let strength: Float = pattern == .granite || pattern == .concrete ? 1 : 0.48
            base *= 1 + fiber * (0.096 * strength)
            h += fiber * (0.011 * strength)
            r += fiber * (0.054 * strength)
        }
        return Texel(base: base, height: h, ao: ao, roughness: r, metallic: m)
    }

    /// A 30 mm frontal chart, centered on the optical axis. Striae run in
    /// polar space below a smooth tear film. Catchlights come from the scene.
    private func eye(_ u: Float, _ v: Float) -> Texel {
        let x = (u - 0.5) * 30, y = (v - 0.5) * 30
        let r = sqrtf(x*x + y*y), turn = atan2f(y, x) / (2 * .pi)
        func ramp(_ a: Float, _ b: Float, _ x: Float) -> Float {
            let t = saturate((x - a) / (b - a))
            return t * t * (3 - 2 * t)
        }
        let blood = noise(u, v, 16, 16)
        let edge = ramp(5.6, 12.5, r)
        let vein = turn * 61 + 0.28 * blood + 0.062 * noise(u, v, 64, 64)
        let thread = powf(max(0, cosf(vein * 2 * .pi)), 44) * saturate(blood + 0.38) * edge
        var base = mix(V3(0.236, 0.211, 0.19), V3(0.129, 0.064, 0.047), edge * 0.78 + thread * 0.52)
        base *= 1 + blood * 0.063
        if r < 6.9 {
            let radial = r / 6.15
            let flow = noise(turn, radial, 32, 4)
            let a = turn + flow * 0.0023 + 0.0013 * sinf(radial * 18)
            let spokes = noise(a, radial, 128, 4)
            let silk = noise(a + 0.0006 * spokes, radial, 512, 8)
            let crypt = noise(a, radial, 64, 8)
            let band = r + flow * 0.215 + crypt * 0.25 + spokes * 0.16
            let collar = ramp(2.36, 2.85, band) * (1 - ramp(3.20, 3.92, band))
            let striae = 1 + spokes * 0.4 + silk * 0.26 + crypt * 0.3 + flow * 0.28
            let iris = mix(color, V3(0.162, 0.082, 0.021), 0.53 * collar) * striae
            let limbus = ramp(5.02, 6.12, r + flow * 0.18 + silk * 0.056)
            let ring = mix(iris, V3(0.012, 0.015, 0.014), limbus * 0.95)
            let pupil = ramp(2.17, 2.38, r + silk * 0.044 + flow * 0.064)
            let central = mix(V3(0.0013, 0.0017, 0.0019), ring, pupil)
            base = mix(central, base, ramp(5.97, 6.69, r + flow * 0.087))
        }
        let lid = 1 - 0.54 * ramp(0.2, 5.35, -y + x*x*0.023)
        return Texel(base: base * lid, height: 0, ao: 1, roughness: roughness, metallic: metallic)
    }
}

func pngByte(_ value: Float, sRGB: Bool = false) -> UInt8 {
    let x = saturate(value)
    let encoded = sRGB ? (x <= 0.0031308 ? 12.92 * x : 1.055 * powf(x, 1 / 2.4) - 0.055) : x
    return UInt8((encoded * 255).rounded())
}
