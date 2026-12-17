import Foundation

/// World-space yaw rotates the light, background and specular reflections
/// together. Background gain and blur affect primary camera rays only.
public struct SkyLight: Codable, Sendable, Equatable {
    public var map: String
    public var rotation, intensity, background, blur: Float
    public var tint: V3
    /// Elevation in radians of the lowest photographed sky to use. This
    /// excludes nearby objects in a ground-based probe from the distant dome.
    public var horizon: Float?

    public init(map: String, rotation: Float = 0, intensity: Float = 1, tint: V3 = V3(repeating: 1),
                background: Float = 1, blur: Float = 0, horizon: Float? = nil) {
        self.map = map
        self.rotation = rotation
        self.intensity = intensity
        self.tint = tint
        self.background = background
        self.blur = blur
        self.horizon = horizon
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(map: try c.decode(String.self, forKey: .map))
        rotation = try c.decodeIfPresent(Float.self, forKey: .rotation) ?? rotation
        intensity = try c.decodeIfPresent(Float.self, forKey: .intensity) ?? intensity
        tint = try c.decodeIfPresent(V3.self, forKey: .tint) ?? tint
        background = try c.decodeIfPresent(Float.self, forKey: .background) ?? background
        blur = try c.decodeIfPresent(Float.self, forKey: .blur) ?? blur
        horizon = try c.decodeIfPresent(Float.self, forKey: .horizon)
    }

    public var isValid: Bool {
        !map.isEmpty && abs(rotation) <= 1e6 && (0...10000).contains(intensity) &&
        (0...16).contains(background) && (0...12).contains(blur) && tint.validRadiance && tint.max() <= 16 &&
        (0...1.35).contains(horizon ?? 0)
    }
}

/// Lambert-convolved order-two spherical harmonics stored as a polynomial.
/// Coefficients include the latitude solid angle and the 1/pi diffuse factor.
public final class EnvironmentProbe: Sendable {
    public let panorama: Texture2D
    public let average: V3
    @_spi(MeridianShaders) public let diffuse: [V3]

    public init(panorama: Texture2D) {
        self.panorama = panorama
        let sky = panorama.levels.first { $0.width <= 256 } ?? panorama.levels[0]
        var coefficients = [D3](repeating: .zero, count: 9)
        var total = 0.0, mean = D3.zero
        for j in 0..<sky.height {
            let elevation = (0.5 - (Double(j) + 0.5) / Double(sky.height)) * .pi
            let y = sin(elevation), weight = cos(elevation)
            for i in 0..<sky.width {
                let a = ((Double(i) + 0.5) / Double(sky.width) - 0.5) * (2 * .pi)
                let x = sin(a) * weight, z = -cos(a) * weight
                let c = sky.pixels[j * sky.width + i]
                let energy = D3(Double(c.x), Double(c.y), Double(c.z)) * weight
                total += weight
                mean += energy
                coefficients[0] += energy * (0.375 + 1.875 * z * z)
                coefficients[1] += energy * (2 * x)
                coefficients[2] += energy * (2 * y)
                coefficients[3] += energy * (2 * z)
                coefficients[4] += energy * (1.875 * (x*x - z*z))
                coefficients[5] += energy * (1.875 * (y*y - z*z))
                coefficients[6] += energy * (3.75 * x * y)
                coefficients[7] += energy * (3.75 * x * z)
                coefficients[8] += energy * (3.75 * y * z)
            }
        }
        average = V3(mean / total)
        if sky.width < 4 || sky.height < 2 {
            diffuse = [average] + [V3](repeating: .zero, count: 8)
        } else {
            diffuse = coefficients.map { V3($0 / total) }
        }
    }

    public convenience init(radiance data: Data) throws {
        let pixels = try Texture2D(radiance: data)
        guard pixels.levels[0].width == 2 * pixels.levels[0].height else {
            throw ModelingError("Use a 2:1 equirectangular Radiance .hdr panorama")
        }
        self.init(panorama: pixels)
    }

    /// A Radiance .hdr or OpenEXR panorama, told apart by its first bytes.
    public convenience init(file data: Data) throws {
        guard data.starts(with: [0x76, 0x2f, 0x31, 0x01]) else { try self.init(radiance: data); return }
        try self.init(panorama: Texture2D(environmentEXR: data))
    }
}

public struct ImageLighting: Sendable, Equatable {
    public let probe: EnvironmentProbe
    public let sky: SkyLight
    let cosine, sine: Float
    let gain: V3
    let lastLevel: Float

    public init(probe: EnvironmentProbe, sky: SkyLight) {
        self.probe = probe
        self.sky = sky
        cosine = cosf(sky.rotation)
        sine = sinf(sky.rotation)
        gain = sky.tint * sky.intensity
        lastLevel = Float(probe.panorama.levels.count - 1)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.probe === rhs.probe && lhs.sky == rhs.sky }

    private func local(_ d: V3) -> V3 {
        V3(d.x * cosine + d.z * sine, d.y, d.z * cosine - d.x * sine)
    }

    public func irradiance(_ normal: V3) -> V3 {
        let n = local(normal), c = probe.diffuse
        var value = c[0] + c[1] * n.x + c[2] * n.y + c[3] * n.z
        value += c[4] * (n.x*n.x) + c[5] * (n.y*n.y) + c[6] * (n.x*n.y)
        value += c[7] * (n.x*n.z) + c[8] * (n.y*n.z)
        return gain * V3(max(0, value.x), max(0, value.y), max(0, value.z))
    }

    public func radiance(_ ray: V3, lod: Float = 0) -> V3 {
        let d = local(ray)
        let u = 0.5 + atan2f(d.x, -d.z) / (2 * Float.pi)
        let v = 0.5 - asinf(max(-1, min(1, d.y))) / Float.pi
        let mip = min(lastLevel, max(0, lod))
        let edge = 0.5 / Float(probe.panorama.levels[Int(ceilf(mip))].height)
        let p = probe.panorama.sample(V2(u, min(1-edge, max(edge, v))), lod: mip)
        return gain * V3(p.x, p.y, p.z)
    }

    public func skyRadiance(_ direction: V3, lod: Float) -> V3 {
        guard let horizon = sky.horizon, horizon > 0 else { return radiance(direction, lod: lod) }
        let elevation = horizon + asinf(saturate(direction.y)) * (1 - 2 * horizon / .pi)
        let length = max(0.000001, hypotf(direction.x, direction.z))
        let horizontal = cosf(elevation) / length
        return radiance(V3(direction.x * horizontal, sinf(elevation), direction.z * horizontal), lod: lod)
    }

    public func background(_ d: V3) -> V3 { skyRadiance(d, lod: sky.blur) * sky.background }

    public func reflection(_ direction: V3, roughness: Float) -> V3 {
        let bias = 2 * log2f(max(0.02, roughness)) - 1.4
        return radiance(direction, lod: max(0, lastLevel + bias))
    }
}
