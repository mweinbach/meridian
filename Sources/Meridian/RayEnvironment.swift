import Foundation

/// Importance sampling for image light whose energy sits in a small part of
/// the sphere: a sun, a moon or studio softboxes. Without it a bright disc
/// is found only by chance, one path in thousands, and renders as fireflies.
/// Panoramas whose light is spread out keep plain BSDF sampling, so every
/// existing sky renders exactly as before.
struct RayEnvironment: Sendable {
    /// Light is concentrated when pixels at least this many times brighter
    /// than the mean carry at least `share` of the image's energy.
    static let contrast: Float = 8, share: Float = 0.25

    let lighting: ImageLighting
    /// Size of the importance map, the running sum of its rows, the running
    /// sum along each row, and each pixel's density relative to uniform.
    /// The Metal path tracer uploads these and samples them the same way.
    let width, height: Int
    let rows: [Float]
    let columns: [Float]
    let density: [Float]

    init?(_ lighting: ImageLighting?) {
        guard let lighting else { return nil }
        let level = lighting.probe.panorama.levels.first { $0.width <= 1024 } ?? lighting.probe.panorama.levels.last!
        let w = level.width, h = level.height
        guard w >= 4, h >= 2 else { return nil }
        var weights = [Float](repeating: 0, count: w * h)
        var energy = 0.0, area = 0.0
        for j in 0..<h {
            let cosine = cosf((0.5 - (Float(j) + 0.5) / Float(h)) * .pi)
            for i in 0..<w {
                let p = level[j * w + i]
                let value = max(0, EnvironmentColor.luminance(V3(p.x, p.y, p.z)) * cosine)
                weights[j * w + i] = value
                energy += Double(value)
                area += Double(cosine)
            }
        }
        guard energy > 0 else { return nil }
        let mean = Float(energy / area)
        var bright = 0.0
        for j in 0..<h {
            let cosine = cosf((0.5 - (Float(j) + 0.5) / Float(h)) * .pi)
            for i in 0..<w where weights[j * w + i] > Self.contrast * mean * cosine { bright += Double(weights[j * w + i]) }
        }
        guard Float(bright / energy) >= Self.share else { return nil }
        // Radiance lookups filter bilinearly, so light from a bright pixel
        // reaches its neighbours. Sampling each pixel by the brightest of its
        // 3×3 neighbourhood keeps radiance / pdf bounded beside a small sun.
        var luminance = [Float](repeating: 0, count: w * h)
        for j in 0..<h {
            let cosine = cosf((0.5 - (Float(j) + 0.5) / Float(h)) * .pi)
            for i in 0..<w { luminance[j * w + i] = cosine > 0 ? weights[j * w + i] / cosine : 0 }
        }
        energy = 0
        for j in 0..<h {
            let cosine = cosf((0.5 - (Float(j) + 0.5) / Float(h)) * .pi)
            for i in 0..<w {
                var peak: Float = 0
                for y in max(0, j - 1)...min(h - 1, j + 1) {
                    for x in [(i + w - 1) % w, i, (i + 1) % w] { peak = max(peak, luminance[y * w + x]) }
                }
                weights[j * w + i] = peak * cosine
                energy += Double(peak * cosine)
            }
        }
        var marginal = [Float](repeating: 0, count: h), conditional = [Float](repeating: 0, count: w * h)
        var running = 0.0
        for j in 0..<h {
            var line = 0.0
            for i in 0..<w {
                line += Double(weights[j * w + i])
                conditional[j * w + i] = Float(line)
            }
            if line > 0 { for i in 0..<w { conditional[j * w + i] /= Float(line) } }
            running += line
            marginal[j] = Float(running / energy)
        }
        marginal[h - 1] = 1
        self.lighting = lighting
        width = w
        height = h
        rows = marginal
        columns = conditional
        let scale = Float(Double(w * h) / energy)
        density = weights.map { $0 * scale }
    }

    private static func search(_ cdf: [Float], _ start: Int, _ count: Int, _ key: Float) -> Int {
        var low = start, high = start + count - 1
        while low < high {
            let mid = (low + high) / 2
            if key < cdf[mid] { high = mid } else { low = mid + 1 }
        }
        return low - start
    }

    private func world(_ l: V3) -> V3 {
        V3(l.x * lighting.cosine - l.z * lighting.sine, l.y, l.z * lighting.cosine + l.x * lighting.sine)
    }

    /// A world direction drawn in proportion to the image's luminance, and
    /// its probability per steradian.
    func sample(_ rng: inout RaySampler) -> (direction: V3, pdf: Float) {
        let a = rng.next(), b = rng.next()
        let j = Self.search(rows, 0, height, a)
        let rowLow = j == 0 ? 0 : rows[j - 1], rowHigh = rows[j]
        let i = Self.search(columns, j * width, width, b)
        let columnLow = i == 0 ? 0 : columns[j * width + i - 1], columnHigh = columns[j * width + i]
        let fu = (b - columnLow) / max(1e-12, columnHigh - columnLow)
        let fv = (a - rowLow) / max(1e-12, rowHigh - rowLow)
        let u = (Float(i) + saturate(fu)) / Float(width), v = (Float(j) + saturate(fv)) / Float(height)
        let local = EnvironmentColor.panorama(u: u, v: v)
        let cosine = max(1e-6, cosf((0.5 - v) * .pi))
        return (world(local), density[j * width + i] / (2 * .pi * .pi * cosine))
    }

    /// Probability per steradian that `sample` returns `direction`.
    func pdf(_ direction: V3) -> Float {
        let d = V3(direction.x * lighting.cosine + direction.z * lighting.sine, direction.y,
                   direction.z * lighting.cosine - direction.x * lighting.sine)
        let u = 0.5 + atan2f(d.x, -d.z) / (2 * .pi)
        let y = max(-1, min(1, d.y))
        let v = 0.5 - asinf(y) / .pi
        let i = min(width - 1, max(0, Int(u * Float(width)))), j = min(height - 1, max(0, Int(v * Float(height))))
        let cosine = max(1e-6, (1 - y * y).squareRoot())
        return density[j * width + i] / (2 * .pi * .pi * cosine)
    }
}
