import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Thin lens with a 24 mm vertical gate by default. Focus distance and
/// aperture radius are converted to metres before sampling the world.
public struct CameraLens: Codable, Equatable, Sendable {
    public var fStop: Float
    public var focusDistance: Float?
    public var sensorHeightMM: Float?
    /// Optional per-shot size for the local high-detail shadow map.
    public var shadowRadius: Float?

    public init(fStop: Float, focusDistance: Float? = nil, sensorHeightMM: Float? = nil, shadowRadius: Float? = nil) {
        self.fStop = fStop
        self.focusDistance = focusDistance
        self.sensorHeightMM = sensorHeightMM
        self.shadowRadius = shadowRadius
    }

    public var isValid: Bool {
        (0.7...64).contains(fStop) && (0.01...1e9).contains(focusDistance ?? 5)
            && (1...70).contains(sensorHeightMM ?? 24) && (0.1...1000).contains(shadowRadius ?? 60)
    }
}

extension Camera {
    /// Infinity blur in pixels, focus in metres, physical aperture radius and
    /// the projected radius of a 3.6 mm skin diffusion profile at one metre.
    public func opticalParameters(height: Int) -> V4 {
        // Parallel views have constant skin diffusion in screen pixels. A
        // negative w distinguishes that radius from the unit-depth scale.
        if let orthographicHeight { return V4(0, 1, 0, -0.0036 * Float(height) / orthographicHeight) }
        let projection = 0.5 / tanf(fovY * 0.5)
        let scale = projection * Float(height)
        let skin = scale * 0.0036
        guard let lens else { return V4(0, 1, 0, skin) }
        let focalLength = (lens.sensorHeightMM ?? 24) * 0.001 * projection
        let focus = max(lens.focusDistance ?? 5, focalLength * 1.01)
        let aperture = focalLength / (2 * lens.fStop)
        // Use the focused image-plane distance for the raster estimate.
        let radius = scale * aperture / (focus - focalLength)
        return V4(radius, focus, aperture, skin)
    }

    public func needsOpticalPass(_ draws: [Draw], height: Int) -> Bool {
        if lens != nil && !isOrthographic { return true }
        let reach = abs(opticalParameters(height: height).w) / 0.65
        let axis = forward
        return draws.contains { $0.material.kind == .skin && (isOrthographic || dot($0.offset, axis) - $0.radius < reach) }
    }
}

/// A bounded disk gather for raster previews. Reject focused foreground taps
/// over a blurred background. Subsurface diffusion samples skin alone, within
/// a small depth interval, using separate red, green and blue kernel widths.
enum LensFilter {
    static let disk: [V2] = (0..<20).map { i in
        let radius = ((Float(i) + 0.5) / 20).squareRoot(), angle = Float(i) * 2.3999632
        return V2(cosf(angle), sinf(angle)) * radius
    }

    // The same depth-weighted tent used by meridianOpticalBackground. A plate
    // texel represents four source pixels on each axis, centered between them.
    private struct Background {
        let width, height: Int
        let pixels: [V4]

        init(_ image: [V3], depth: UnsafeBufferPointer<Float>, width w: Int, height h: Int, optics: V4) {
            let cols = (w + 3) / 4 + 1, rows = (h + 3) / 4
            width = cols
            height = rows
            pixels = [V4](unsafeUninitializedCapacity: cols * rows) { buffer, count in
                nonisolated(unsafe) let target = buffer.baseAddress!
                nonisolated(unsafe) let z = depth.baseAddress!
                eachRow(rows) { y in
                    var running = V4.zero
                    target.advanced(by: y * cols).initialize(to: running)
                    for x in 0..<(cols - 1) {
                        var tile = V4.zero
                        for v in -2..<6 {
                            let row = min(h - 1, max(0, y * 4 + v)) * w
                            let vertical = 4 - abs(Float(v) - 1.5)
                            for u in -2..<6 {
                                let i = row + min(w - 1, max(0, x * 4 + u))
                                let coc = optics.x * (1 - optics.y / max(0.0001, abs(z[i])))
                                let weight = softwareSmooth(2.8, 6, coc) * vertical * (4 - abs(Float(u) - 1.5))
                                tile += V4(image[i], 1) * weight
                            }
                        }
                        running += tile / 256
                        target.advanced(by: y * cols + x + 1).initialize(to: running)
                    }
                }
                count = cols * rows
            }
        }

        // Integrate each horizontal chord from a radiance and coverage prefix
        // sum. Only the first and last texels of a chord need interpolation.
        @inline(__always) func chord(_ row: Int, _ x: Float) -> V4 {
            let u = min(Float(width - 1), max(0, x))
            let i = min(Int(u), width - 2)
            return pixels[row + i] + (pixels[row + i + 1] - pixels[row + i]) * (u - Float(i))
        }

        func gather(_ center: V2, radius: Float) -> V4 {
            let lo = center.y - radius, hi = center.y + radius
            let first = max(0, Int(lo)), last = min(height - 1, Int(hi))
            var sum = V4.zero
            for y in first...last {
                let a = max(Float(y), lo), b = min(Float(y + 1), hi)
                let dy = (a + b) * 0.5 - center.y
                let span = max(0, radius * radius - dy * dy).squareRoot()
                let row = y * width
                sum += (chord(row, center.x + span) - chord(row, center.x - span)) * (b - a)
            }
            return sum
        }
    }

    private static func eachRow(_ height: Int, _ row: @Sendable (Int) -> Void) {
        #if canImport(Dispatch)
        DispatchQueue.concurrentPerform(iterations: height, execute: row)
        #else
        for y in 0..<height { row(y) }
        #endif
    }

    static func apply(_ pixels: [V3], depth: UnsafeBufferPointer<Float>, width: Int, height: Int, optics: V4) -> [V3] {
        let background = optics.x > 6 ? Background(pixels, depth: depth, width: width, height: height, optics: optics) : nil
        return [V3](unsafeUninitializedCapacity: pixels.count) { buffer, count in
            nonisolated(unsafe) let destination = buffer.baseAddress!
            nonisolated(unsafe) let zBuffer = depth.baseAddress!
            eachRow(height) { y in
                for x in 0..<width {
                    let index = y * width + x
                    let base = pixels[index], z = zBuffer[index]
                    let distance = max(0.0001, abs(z))
                    let blur = min(22, optics.x * abs(1 - optics.y / distance))
                    let diffusion = z < 0 ? min(12, optics.w < 0 ? -optics.w : optics.w / distance) : 0
                    let radius = max(blur, diffusion)
                    if radius < 0.65 {
                        destination.advanced(by: index).initialize(to: base)
                        continue
                    }
                    var sum = base, weight = V3(repeating: 1)
                    let skin = diffusion > blur
                    let wide = !skin && distance > optics.y ? softwareSmooth(6, 10, radius) : 0
                    var area = V4.zero
                    if wide > 0, let background {
                        let center = (V2(Float(x), Float(y)) + 0.5) * 0.25
                        // Subtract 4 times the tent and box variances, 2.75 + 16/12.
                        let extent = (radius * radius - 16.333).squareRoot() * 0.25
                        area = background.gather(center, radius: extent)
                    }
                    for tap in disk where wide < 1 {
                        let u = min(width - 1, max(0, x + Int((tap.x * radius).rounded())))
                        let v = min(height - 1, max(0, y + Int((tap.y * radius).rounded())))
                        let k = v * width + u, sample = zBuffer[k]
                        let w: V3
                        if skin {
                            guard sample < 0, abs(sample - z) < 0.012 else { continue }
                            let r2 = (tap * tap).sum()
                            w = V3(exp2f(-3 * r2), exp2f(-10 * r2), exp2f(-24 * r2))
                        } else {
                            let depth = max(0.0001, abs(sample))
                            let disc = optics.x * abs(1 - optics.y / depth)
                            if depth < distance && disc + 0.5 < radius * (tap * tap).sum().squareRoot() { continue }
                            w = V3(repeating: 1)
                        }
                        sum += pixels[k] * w
                        weight += w
                    }
                    var filtered = sum / weight
                    if area.w > 1e-4 { filtered = mix(filtered, V3(area.x, area.y, area.z) / area.w, wide) }
                    let amount = skin ? V3(0.58, 0.42, 0.27) : V3(repeating: saturate(radius - 0.65))
                    destination.advanced(by: index).initialize(to: base + (filtered - base) * amount)
                }
            }
            count = pixels.count
        }
    }
}
