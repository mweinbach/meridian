import Foundation

/// What a renderer needs to know about a generated sun or moon.
public struct EnvironmentDiscReport: Codable, Sendable, Equatable {
    public let direction: V3
    public let azimuth, elevation: Float
    /// Angular diameter in degrees, after any widening to fit the format.
    public let size: Float
    /// RGB irradiance on a surface facing the disc: environment.sunColor units.
    public let irradiance: V3
    /// Mean luminance of the disc's face.
    public let radiance: Float
    /// Set when the requested disc was too small to hold its energy below
    /// the half-float limit, and was widened to the size reported.
    public let requestedSize: Float?
    public let inImage: Bool
}

/// A sun or moon drawn into a panorama with its total irradiance conserved
/// exactly, whatever the image size: a sub-pixel disc still lights a scene.
struct EnvironmentDisc: Sendable {
    let direction: V3
    let softness, limb: Float
    var radius: Float
    let irradiance: V3
    let inImage: Bool

    /// Resolve a layer. `fallback` is the irradiance used when the layer
    /// gives no brightness: sunlight through a physical sky, for example.
    init(_ layer: EnvironmentRecipe.Disc, moon: Bool, fallback: V3?) {
        direction = EnvironmentColor.direction(azimuth: layer.azimuth ?? 0, elevation: layer.elevation ?? (moon ? 30 : 45))
        radius = (layer.size ?? (moon ? 0.52 : 0.53)) * .pi / 360
        softness = layer.softness ?? (moon ? 0.03 : 0.04)
        limb = layer.limb ?? (moon ? 0.1 : 0.6)
        inImage = layer.inImage ?? true
        let hue = layer.temperature.map(EnvironmentColor.blackbody)
            ?? layer.color.map { $0 / max(1e-6, EnvironmentColor.luminance($0)) }
        let defaultHue = fallback.map { $0 / max(1e-6, EnvironmentColor.luminance($0)) }
            ?? EnvironmentColor.blackbody(moon ? 4300 : 5600)
        var light: V3
        if let irradiance = layer.irradiance {
            light = (hue ?? defaultHue) * irradiance
        } else if let face = layer.radiance {
            light = (hue ?? defaultHue) * face * Self.solidAngle(radius: radius, softness: softness, limb: limb)
        } else if let color = layer.color {
            light = color
        } else if let fallback {
            light = (hue ?? defaultHue) * EnvironmentColor.luminance(fallback)
        } else {
            light = (hue ?? defaultHue) * (moon ? 0.03 : 4.6)
        }
        irradiance = light
    }

    /// Relative brightness at `angle` radians from the centre.
    private static func profile(_ angle: Float, radius: Float, softness: Float, limb: Float) -> Float {
        let x = angle / radius
        let edge: Float
        if softness > 0 {
            let t = saturate((1 + softness - x) / (2 * softness))
            edge = t * t * (3 - 2 * t)
        } else {
            edge = x <= 1 ? 1 : 0
        }
        guard edge > 0 else { return 0 }
        let mu = (max(0, 1 - min(1, x) * min(1, x))).squareRoot()
        return edge * (1 - limb * (1 - mu))
    }

    /// The disc's solid angle weighted by its brightness profile.
    static func solidAngle(radius: Float, softness: Float, limb: Float) -> Float {
        let outer = Double(radius * (1 + softness)), steps = 2000
        var total = 0.0
        for i in 0..<steps {
            let a = (Double(i) + 0.5) / Double(steps) * outer
            total += Double(profile(Float(a), radius: radius, softness: softness, limb: limb)) * 2 * .pi * sin(a) * outer / Double(steps)
        }
        return Float(total)
    }

    func report(requested: Float?) -> EnvironmentDiscReport {
        let angles = EnvironmentColor.angles(direction)
        let size = radius * 360 / .pi
        let face = EnvironmentColor.luminance(irradiance) / max(1e-12, Self.solidAngle(radius: radius, softness: softness, limb: limb))
        return EnvironmentDiscReport(direction: direction, azimuth: angles.azimuth, elevation: angles.elevation, size: size,
                                     irradiance: irradiance, radiance: face,
                                     requestedSize: requested.flatMap { abs($0 - size) > 1e-4 ? $0 : nil }, inImage: inImage)
    }

    /// Pixel weights covering the disc, normalised so that the weighted
    /// solid angles sum to one.
    func footprint(width: Int, height: Int) -> [(index: Int, weight: Float)] {
        let reach = radius * (1 + softness)
        let pixel = Float.pi / Float(height)
        let angles = EnvironmentColor.angles(direction)
        let elevation = angles.elevation * .pi / 180
        let top = max(0, Int(((0.5 - (elevation + reach + pixel) / .pi) * Float(height)).rounded(.down)))
        let bottom = min(height - 1, Int(((0.5 - (elevation - reach - pixel) / .pi) * Float(height)).rounded(.down)))
        let n = max(2, min(12, Int((3 * pixel / radius).rounded(.up))))
        let cosine = cosf(min(.pi / 2, reach + 2 * pixel))
        var cells = [(index: Int, weight: Float)](), total = 0.0
        guard top <= bottom else { return [] }
        for row in top...bottom {
            let rowTop = 0.5 - Float(row) / Float(height), rowBottom = 0.5 - Float(row + 1) / Float(height)
            let highest = max(abs(rowTop), abs(rowBottom)) * .pi
            let narrowest = max(1e-4, cosf(min(.pi / 2, highest)))
            let span = min(Float(width), ((reach + 2 * pixel) / narrowest) / (2 * .pi) * Float(width) + 2)
            let middle = (0.5 + angles.azimuth / 360) * Float(width)
            let first = Int((middle - span).rounded(.down)), last = Int((middle + span).rounded(.up))
            var columns = Set<Int>()
            for c in first...max(first, last) { columns.insert(((c % width) + width) % width) }
            for column in columns.sorted() {
                let centre = EnvironmentColor.panorama(u: (Float(column) + 0.5) / Float(width), v: (Float(row) + 0.5) / Float(height))
                guard dot(centre, direction) >= cosine else { continue }
                var sum: Float = 0, weights: Float = 0
                for a in 0..<n {
                    for b in 0..<n {
                        let v = (Float(row) + (Float(b) + 0.5) / Float(n)) / Float(height)
                        let d = EnvironmentColor.panorama(u: (Float(column) + (Float(a) + 0.5) / Float(n)) / Float(width), v: v)
                        let w = max(0, cosf((0.5 - v) * .pi))
                        let angle = acosf(max(-1, min(1, dot(d, direction))))
                        sum += w * Self.profile(angle, radius: radius, softness: softness, limb: limb)
                        weights += w
                    }
                }
                guard sum > 0, weights > 0 else { continue }
                let weight = sum / weights
                cells.append((row * width + column, weight))
                total += Double(weight) * EnvironmentColor.pixelSolidAngle(row: row, width: width, height: height)
            }
        }
        if total <= 0 {
            // Smaller than a sample: put the whole disc in the pixel it falls in.
            let u = 0.5 + angles.azimuth / 360, v = 0.5 - elevation / .pi
            let row = min(height - 1, max(0, Int(v * Float(height))))
            let column = ((Int((u * Float(width)).rounded(.down)) % width) + width) % width
            return [(row * width + column, Float(1 / EnvironmentColor.pixelSolidAngle(row: row, width: width, height: height)))]
        }
        return cells.map { ($0.index, Float(Double($0.weight) / total)) }
    }
}

/// Seeded stars: uniform directions, with brightness following the count of
/// real stars per magnitude, so faint stars far outnumber bright ones.
struct EnvironmentStars: Sendable {
    let count: Int
    let brightest, spread: Float
    let seed: UInt32

    init(_ layer: EnvironmentRecipe.Stars, seed: UInt32) {
        count = Int((layer.density ?? 0.3) * 24000)
        brightest = (layer.brightness ?? 0.2) * 1e-4
        spread = layer.spread ?? 6
        self.seed = seed
    }

    private func random(_ i: Int, _ k: UInt32) -> Float {
        var h = UInt32(truncatingIfNeeded: i) &* 0x27d4_eb2d ^ seed &* 0x1656_67b1 ^ k &* 0x9e37_79b9
        h = (h ^ (h >> 15)) &* 0x85eb_ca6b
        h = (h ^ (h >> 13)) &* 0xc2b2_ae35
        return Float(h ^ (h >> 16)) * 0x1p-32
    }

    /// Each star's direction and RGB irradiance.
    func stars() -> [(direction: V3, light: V3)] {
        (0..<count).map { i in
            let z = 1 - 2 * random(i, 1), phi = 2 * Float.pi * random(i, 2)
            let r = max(0, 1 - z * z).squareRoot()
            let span = powf(10, 0.5 * spread) - 1
            let magnitude = 2 * log10f(1 + random(i, 3) * span)
            let hue = EnvironmentColor.blackbody(3200 + 8800 * random(i, 4) * random(i, 4))
            return (V3(r * cosf(phi), z, r * sinf(phi)), hue * (brightest * powf(10, -0.4 * magnitude)))
        }
    }
}
