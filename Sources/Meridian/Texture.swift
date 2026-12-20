import Foundation

public enum TextureError: Error, Equatable, Sendable, LocalizedError {
    case invalidDimensions, invalidPixels, unsupportedFormat, invalidPPM, invalidPNG, invalidCompressedData, invalidEXR

    public var errorDescription: String? {
        switch self {
        case .invalidDimensions: "Texture dimensions must be positive, at most 16,384 per axis and 67,108,864 pixels total."
        case .invalidPixels: "Texture requires one finite RGBA value per pixel."
        case .unsupportedFormat: "Expected a PNG, PPM (P3/P6) or OpenEXR texture."
        case .invalidPPM: "Malformed PPM header or raster."
        case .invalidPNG: "Invalid PNG structure, checksum or pixel data."
        case .invalidCompressedData: "Invalid PNG compressed stream or unexpected decompressed size."
        case .invalidEXR: "Expected a single-part scanline OpenEXR with R, G and B (or Y) channels stored as HALF or FLOAT."
        }
    }
}

/// Thread-safe, write-once cache for a single `Bool` on an immutable asset.
private final class OpacityBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool?

    func get(_ compute: () -> Bool) -> Bool {
        lock.lock()
        if let value { lock.unlock(); return value }
        lock.unlock()
        let computed = compute()
        lock.lock()
        if let existing = value { lock.unlock(); return existing }
        value = computed
        lock.unlock()
        return computed
    }
}

/// Immutable, linear RGBA mip pyramid. Row zero is at the top; texel centers
/// are at (x + 0.5, y + 0.5) divided by the level dimensions.
public final class Texture2D: Sendable {
    let digestBox = DigestBox()
    private let opaqueBox = OpacityBox()
    public struct Level: Sendable {
        public let width: Int
        public let height: Int
        /// Keep legacy and high-dynamic-range levels in scene-linear floats.
        /// Large byte maps retain their source precision through GPU upload.
        public enum Storage: Sendable {
            case linear([V4])
            case rgba8([SIMD4<UInt8>], sRGB: Bool)
            case gray16([UInt16])
            /// The pages of a `LiveTexture` level: bytes as `rgba8`, read in place.
            case tiled(LiveTexturePages)
        }
        public let storage: Storage
        static let packingThreshold = 2048 * 2048
        public var count: Int { width * height }

        public var storageByteCount: Int {
            switch storage {
            case .linear: count * MemoryLayout<V4>.stride
            case .rgba8, .tiled: count * 4
            case .gray16: count * 2
            }
        }

        var isGray16: Bool {
            if case .gray16 = storage { return true }
            return false
        }

        /// Explicitly materialize the whole linear image. For single texels
        /// use level[index] so a large byte texture stays compact.
        public var pixels: [V4] {
            if case let .linear(values) = storage { return values }
            return (0..<count).map { self[$0] }
        }

        @inline(__always)
        public subscript(index: Int) -> V4 {
            switch storage {
            case .linear(let values): return values[index]
            case .rgba8(let values, let sRGB):
                let p = values[index]
                if !sRGB { return V4(p) / 255 }
                let linear = TextureTransfer.byte
                return V4(linear[Int(p.x)], linear[Int(p.y)], linear[Int(p.z)], Float(p.w) / 255)
            case .gray16(let values):
                let v = Float(values[index]) / 65535
                return V4(v, v, v, 1)
            case .tiled(let pages):
                let p = pages[index]
                if !pages.sRGB { return V4(p) / 255 }
                let linear = TextureTransfer.byte
                return V4(linear[Int(p.x)], linear[Int(p.y)], linear[Int(p.z)], Float(p.w) / 255)
            }
        }

        public init(width: Int, height: Int, pixels: [V4]) throws {
            try Self.checkSize(width, height)
            guard pixels.count == width * height,
                  pixels.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite })
            else { throw TextureError.invalidPixels }
            self.init(validatedWidth: width, height: height, pixels: pixels)
        }

        // The decoders call this before computing any byte or allocation counts.
        static func checkSize(_ width: Int, _ height: Int) throws {
            guard (1...16_384).contains(width), (1...16_384).contains(height),
                  width * height <= 8192 * 8192 else { throw TextureError.invalidDimensions }
        }

        init(validatedWidth width: Int, height: Int, pixels: [V4]) {
            self.init(validatedWidth: width, height: height, storage: .linear(pixels))
        }

        init(validatedWidth width: Int, height: Int, storage: Storage) {
            self.width = width
            self.height = height
            self.storage = storage
        }

        @inline(__always)
        static func encoded(_ p: V4, sRGB: Bool) -> SIMD4<UInt8> {
            SIMD4(pngByte(p.x, sRGB: sRGB), pngByte(p.y, sRGB: sRGB), pngByte(p.z, sRGB: sRGB), pngByte(p.w))
        }

        fileprivate func reduced(alphaWeighted: Bool = false) -> Level {
            let w = max(1, width / 2), h = max(1, height / 2)
            let next: Storage
            switch storage {
            case .linear:
                next = .linear(reduceTexels(w, h, alphaWeighted) { $0 })
            case .rgba8(_, let sRGB):
                let bytes = reduceTexels(w, h, alphaWeighted) { Self.encoded($0, sRGB: sRGB) }
                next = .rgba8(bytes, sRGB: sRGB)
            case .tiled(let pages):
                next = .rgba8(reduceTexels(w, h, alphaWeighted) { Self.encoded($0, sRGB: pages.sRGB) }, sRGB: pages.sRGB)
            case .gray16:
                next = .gray16(reduceTexels(w, h, false) { UInt16((saturate($0.x) * 65535).rounded()) })
            }
            return Level(validatedWidth: w, height: h, storage: next)
        }

        private func reduceTexels<T>(_ w: Int, _ h: Int, _ alphaWeighted: Bool, store: (V4) -> T) -> [T] {
            var result = [T]()
            result.reserveCapacity(w * h)

            // For a 2m+1 -> m reduction, destination i covers three texels
            // in the ratio (m-i) : m : (i+1). Include both partial edges.
            @inline(__always)
            func texel(_ i: Int) -> V4 {
                let c = self[i]
                if !alphaWeighted { return c }
                let a = saturate(c.w)
                return V4(c.x * a, c.y * a, c.z * a, a)
            }

            @inline(__always)
            func row(_ start: Int, _ x: Int) -> V4 {
                let i = start + x * 2
                if width == 1 { return texel(i) }
                if width.isMultiple(of: 2) { return texel(i) * 0.5 + texel(i + 1) * 0.5 }
                return area(texel(i), texel(i + 1), texel(i + 2), x, w)
            }

            @inline(__always)
            func area(_ a: V4, _ b: V4, _ c: V4, _ i: Int, _ m: Int) -> V4 {
                let sum = SIMD4<Double>(a) * Double(m - i) + SIMD4<Double>(b) * Double(m)
                return V4((sum + SIMD4<Double>(c) * Double(i + 1)) / Double(m * 2 + 1))
            }

            for y in 0..<h {
                let start = y * 2 * width
                for x in 0..<w {
                    var value = row(start, x)
                    if height > 1 {
                        let b = row(start + width, x)
                        value = height.isMultiple(of: 2) ? value * 0.5 + b * 0.5 :
                            area(value, b, row(start + 2 * width, x), y, h)
                    }
                    if alphaWeighted, value.w > 0 {
                        value /= V4(value.w, value.w, value.w, 1)
                    }
                    result.append(store(value))
                }
            }
            return result
        }

        fileprivate func scaledCoverage(at cutoff: Float, from bin: Int) -> Level {
            if case .rgba8(let values, let sRGB) = storage {
                // Map the chosen bin to the first representable passing
                // code. Rounding 0.55 to the nearest byte gives 140/255,
                // which would discard the very texels selected above.
                let threshold = Int((cutoff * 255).rounded(.up))
                let adjusted = values.map { p in
                    SIMD4(p.x, p.y, p.z, UInt8(clamping: Int(p.w) * threshold / bin))
                }
                return Level(validatedWidth: width, height: height, storage: .rgba8(adjusted, sRGB: sRGB))
            }
            let scale = cutoff * 255 / Float(bin)
            let adjusted = pixels.map { V4($0.x, $0.y, $0.z, saturate($0.w * scale)) }
            return Level(validatedWidth: width, height: height, pixels: adjusted)
        }

        @inline(__always)
        fileprivate func bilinear(_ wrapped: V2) -> V4 {
            let p = wrapped * V2(Float(width), Float(height)) - V2(repeating: 0.5)
            let x = p.x.rounded(.down), y = p.y.rounded(.down)
            let tx = p.x - x, ty = p.y - y
            let left = x < 0 ? width - 1 : Int(x)
            let right = left + 1 == width ? 0 : left + 1
            let top = y < 0 ? height - 1 : Int(y)
            let bottom = top + 1 == height ? 0 : top + 1
            let i = top * width, j = bottom * width
            let a = self[i + left] * (1 - tx) + self[i + right] * tx
            let b = self[j + left] * (1 - tx) + self[j + right] * tx
            return a * (1 - ty) + b * ty
        }
    }

    public let levels: [Level]
    /// Total logical pixel storage across all resident mip levels.
    public var storageByteCount: Int { levels.reduce(0) { $0 + $1.storageByteCount } }

    /// Whether every base-level texel is fully opaque (computed at most once per texture).
    var isOpaque: Bool {
        opaqueBox.get {
            guard let base = levels.first else { return true }
            switch base.storage {
            case .gray16:
                return true
            case .rgba8(let values, _):
                return values.allSatisfy { $0.w == 255 }
            case .tiled(let pages):
                for i in 0..<base.count where pages[i].w != 255 { return false }
                return true
            case .linear(let values):
                return values.allSatisfy { $0.w >= 0.999 }
            }
        }
    }

    private init(levels: [Level]) { self.levels = levels }

    /// Build alpha-tested mips in premultiplied space so transparent edges
    /// don't bleed into visible hair cards or leaves. Select the closest
    /// attainable coverage per level, leaving the full-resolution art intact.
    public func preservingCoverage(at cutoff: Float) -> Texture2D {
        guard cutoff > 0, cutoff <= 1, levels.count > 1 else { return self }
        let base = levels[0]
        let covered = (0..<base.count).reduce(0) { $0 + (base[$1].w >= cutoff ? 1 : 0) }
        guard covered > 0, covered < base.count else { return self }
        let ratio = Double(covered) / Double(base.count)
        var pyramid = [base], source = base
        while source.width > 1 || source.height > 1 {
            source = source.reduced(alphaWeighted: true)
            var histogram = [Int](repeating: 0, count: 256)
            var visible = 0
            for i in 0..<source.count {
                let value = source[i]
                histogram[Int(saturate(value.w) * 255)] += 1
                if value.w >= cutoff { visible += 1 }
            }
            let target = Int((Double(source.count) * ratio).rounded())
            var error = abs(visible - target), sum = 0, chosen = 0
            for bin in (1...255).reversed() where histogram[bin] > 0 {
                sum += histogram[bin]
                if abs(sum - target) < error {
                    error = abs(sum - target)
                    chosen = bin
                }
            }
            pyramid.append(chosen == 0 ? source : source.scaledCoverage(at: cutoff, from: chosen))
        }
        return Texture2D(levels: pyramid)
    }

    // Packed charts must never mix neighboring regions at coarser mip levels.
    init(singleLevel: Level) {
        levels = [singleLevel]
    }

    /// A snapshot of a live texture: its levels as they are.
    init(liveLevels: [Level]) {
        levels = liveLevels
    }

    init(base: Level) {
        var pyramid = [base]
        var current = base
        while current.width > 1 || current.height > 1 {
            current = current.reduced()
            pyramid.append(current)
        }
        levels = pyramid
    }

    /// Accepts linear, potentially HDR color values or raw data such as normals.
    public convenience init(width: Int, height: Int, pixels: [V4]) throws {
        try self.init(base: Level(width: width, height: height, pixels: pixels))
    }

    /// Decode PNG, PPM or OpenEXR. Disable sRGB conversion for normal and
    /// material maps. OpenEXR is always linear and keeps values above 1.
    /// Alpha is always linear; channels are filtered independently.
    public convenience init(data: Data, sRGB: Bool = true) throws {
        if data.starts(with: TextureEXR.magic) {
            try self.init(base: TextureEXR.decode(data))
            return
        }
        let base: Level = try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            if bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
                return try TexturePNG.decode(bytes, sRGB: sRGB)
            }
            if bytes.starts(with: [80, 54]) || bytes.starts(with: [80, 51]) {
                return try TexturePPM.decode(bytes, sRGB: sRGB)
            }
            throw TextureError.unsupportedFormat
        }
        self.init(base: base)
    }

    /// Repeat addressing, bilinear within levels and linear between levels.
    public func sample(_ uv: V2, lod: Float) -> V4 {
        guard uv.x.isFinite, uv.y.isFinite else { return .zero }
        let wrapped = uv - V2(uv.x.rounded(.down), uv.y.rounded(.down))
        let last = levels.count - 1
        if lod >= Float(last) {
            let level = levels[last]
            return level.count == 1 ? level[0] : level.bilinear(wrapped)
        }
        if !(lod > 0) { return levels[0].bilinear(wrapped) }
        let i = Int(lod), t = lod - Float(i)
        let a = levels[i].bilinear(wrapped)
        if t == 0 { return a }
        return a * (1 - t) + levels[i + 1].bilinear(wrapped) * t
    }
}

/// Different cards can share a map and threshold. Keep only derived levels
/// for recently used combinations, with a fixed working-set limit.
struct MaskedTextures {
    private struct Entry {
        let source, result: Texture2D
        let cutoff: Float
        var cost: Int { result.levels.dropFirst().reduce(0) { $0 + $1.count } }
    }
    private var entries = [Entry]()
    private var cost = 0

    mutating func filtered(_ map: Texture2D?, cutoff: Float) -> Texture2D? {
        guard let map else { return nil }
        if let cached = entries.first(where: { $0.source === map && $0.cutoff == cutoff }) { return cached.result }
        let entry = Entry(source: map, result: map.preservingCoverage(at: cutoff), cutoff: cutoff)
        let addition = entry.cost
        while !entries.isEmpty && (entries.count >= 32 || cost + addition > 8_388_608) {
            cost -= entries.removeFirst().cost
        }
        entries.append(entry)
        cost += addition
        return entry.result
    }
}

/// Share transfer curves between decoders and across texture loads. PPM may
/// also use an arbitrary channel maximum, not just 8 or 16 bits.
struct TextureTransfer {
    private static func linear(_ value: Float) -> Float {
        value <= 0.04045 ? value / 12.92 : powf((value + 0.055) / 1.055, 2.4)
    }

    static let byte = (0...255).map { linear(Float($0) / 255) }
    private static let word = (0...65535).map { linear(Float($0) / 65535) }
    private let curve: [Float]?
    private let maximum: Float
    private let sRGB: Bool

    init(maximum: Int, sRGB: Bool) {
        self.maximum = Float(maximum)
        self.sRGB = sRGB
        if sRGB && maximum == 255 { curve = Self.byte }
        else if sRGB && maximum == 65535 { curve = Self.word }
        else { curve = nil }
    }

    func color(_ value: Int) -> Float {
        if let curve { return curve[value] }
        let normalized = Float(value) / maximum
        return sRGB ? Self.linear(normalized) : normalized
    }

    func alpha(_ value: Int) -> Float { Float(value) / maximum }
}
