import Foundation

/// Scene-linear RGB at the renderer's internal resolution, in top-to-bottom row order.
public struct HDRFrame: Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [V3]

    /// Requires a valid render size and one color per pixel.
    public init(width: Int, height: Int, pixels: [V3]) {
        precondition(RenderSettings.validSize(width, height) && pixels.count == width * height)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Reconstruct in linear light, compensate exposure, then encode opaque sRGB.
    public func rgba8(settings: RenderSettings) -> [UInt8] {
        let count = settings.width * settings.height * 4
        return Array(unsafeUninitializedCapacity: count) { buffer, initialized in
            encode(settings, into: buffer, components: 4)
            initialized = count
        }
    }

    /// Binary P6 image, using the same display transform as `rgba8`.
    public func ppm(settings: RenderSettings) -> Data {
        var data = Data("P6\n\(settings.width) \(settings.height)\n255\n".utf8)
        let offset = data.count
        data.count += settings.width * settings.height * 3
        data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            let output = UnsafeMutableBufferPointer(rebasing: bytes.bindMemory(to: UInt8.self)[offset...])
            encode(settings, into: output, components: 3)
        }
        return data
    }

    func encode(_ settings: RenderSettings, into output: UnsafeMutableBufferPointer<UInt8>, components: Int) {
        let gain = exp2f(settings.exposure)
        let transfer = DisplayTransfer.shared
        resample(to: settings) { color, pixel in
            let index = pixel * components
            output[index] = transfer.byte(color.x * gain)
            output[index + 1] = transfer.byte(color.y * gain)
            output[index + 2] = transfer.byte(color.z * gain)
            if components == 4 { output[index + 3] = 255 }
        }
    }

    /// Linear-light reconstruction at the output size, without exposure.
    public func resampled(to settings: RenderSettings) -> HDRFrame {
        if width == settings.width && height == settings.height { return self }
        let pixels = [V3](unsafeUninitializedCapacity: settings.width * settings.height) { buffer, count in
            resample(to: settings) { buffer[$1] = $0 }
            count = buffer.count
        }
        return HDRFrame(width: settings.width, height: settings.height, pixels: pixels)
    }

    /// Visit every output pixel once with its linear reconstruction.
    @inline(__always) func resample(to settings: RenderSettings, _ put: (V3, Int) -> Void) {
        if width == settings.width && height == settings.height {
            for i in pixels.indices { put(pixels[i], i) }
            return
        }

        // Stream one row at a time. For a mixed-axis resize, shrink first to keep the
        // amount of work proportional to the larger image, not the larger of each axis.
        let byColumn = height == settings.height || (width > settings.width && height < settings.height)
        let lineSize = byColumn ? height : width
        let sourceStep = byColumn ? width : 1
        let outputStep = byColumn ? settings.width : 1
        let lineStep = byColumn ? 1 : settings.width
        let first = Filter.plan(from: byColumn ? width : height,
                                to: byColumn ? settings.width : settings.height,
                                stride: byColumn ? 1 : width)
        let targetSize = byColumn ? settings.height : settings.width
        if lineSize == targetSize {
            for (i, filter) in first.enumerated() {
                for j in 0..<lineSize {
                    put(filter.sample(pixels, base: j * sourceStep), i * lineStep + j * outputStep)
                }
            }
            return
        }
        let second = Filter.plan(from: lineSize, to: targetSize, stride: 1)
        var line = [V3](repeating: .zero, count: lineSize)
        for (i, filter) in first.enumerated() {
            for j in line.indices { line[j] = filter.sample(pixels, base: j * sourceStep) }
            for (j, tap) in second.enumerated() {
                put(tap.sample(line, base: 0), i * lineStep + j * outputStep)
            }
        }
    }
}

/// Precompute sample offsets and weights just once per axis.
private enum Filter {
    case area(Int, Int, Int, V3)
    case cubic(Int, Int, Int, Int, V4)

    static func plan(from source: Int, to target: Int, stride: Int) -> [Filter] {
        if source > target {
            // Integer interval endpoints in units of 1/target avoid seams at exact boundaries.
            return (0..<target).map { i in
                let start = i * source
                let end = start + source
                let first = start / target
                let last = (end - 1) / target
                let weights = V3(Float((first + 1) * target - start), Float(target),
                                 Float(end - last * target)) / Float(source)
                return .area(first * stride, last * stride, stride, weights)
            }
        }
        return (0..<target).map { i in
            let position = (Float(i) + 0.5) * Float(source) / Float(target) - 0.5
            let j = Int(position.rounded(.down))
            let t = position - Float(j)
            let t2 = t * t
            let t3 = t2 * t
            let weights = V4(-t + 2 * t2 - t3, 2 - 5 * t2 + 3 * t3,
                             t + 4 * t2 - 3 * t3, t3 - t2) * 0.5
            return .cubic(max(0, j - 1) * stride, max(0, j) * stride,
                          min(source - 1, j + 1) * stride, min(source - 1, j + 2) * stride, weights)
        }
    }

    @inline(__always) func sample(_ pixels: [V3], base: Int) -> V3 {
        switch self {
        case let .area(first, last, step, w):
            var sum = pixels[base + first] * w.x + pixels[base + last] * w.z
            var i = first + step
            while i < last {
                sum += pixels[base + i] * w.y
                i += step
            }
            return sum
        case let .cubic(a, b, c, d, w):
            // Catmull-Rom, limited to the central pair to avoid halos around HDR highlights.
            let left = pixels[base + b]
            let right = pixels[base + c]
            let center = left * w.y + right * w.z
            let value = center + pixels[base + a] * w.x + pixels[base + d] * w.w
            let lower = left.replacing(with: right, where: left .> right)
            let upper = left.replacing(with: right, where: left .< right)
            return value.clamped(lowerBound: lower, upperBound: upper)
        }
    }
}

/// Invert the ACES filmic fit and sRGB once at the 255 rounding boundaries. This gives
/// 8-bit quantization without a per-channel power function or interpolating a color LUT.
private struct DisplayTransfer: Sendable {
    static let shared = DisplayTransfer()
    private let thresholds: [Float]
    private let bins: [UInt8]

    private init() {
        var limits = [Float]()
        limits.reserveCapacity(256)
        for n in 0..<255 {
            let s = (Double(n) + 0.5) / 255
            let y = s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
            // Solve y = x(2.51x + 0.03) / (x(2.43x + 0.59) + 0.14) for positive x.
            let a = 2.51 - 2.43 * y
            let b = 0.03 - 0.59 * y
            let x = ((b * b + 4 * a * 0.14 * y).squareRoot() - b) / (2 * a)
            limits.append(Float(x))
        }
        limits.append(.infinity)
        thresholds = limits
        // Start at the exact code for the left edge of each bin. Beyond 8 the fit clips to white.
        var code = 0
        bins = (0..<(8 * 2048)).map { i in
            while Float(i) / 2048 >= limits[code] { code += 1 }
            return UInt8(code)
        }
    }

    @inline(__always) func byte(_ x: Float) -> UInt8 {
        guard x > 0 else { return 0 } // Includes NaN.
        guard x < 8 else { return 255 }
        var code = Int(bins[Int(x * 2048)])
        while x >= thresholds[code] { code += 1 }
        return UInt8(code)
    }
}
