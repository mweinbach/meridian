import Foundation

extension EnvironmentRecipe {
    public static let maximumLights = 64
    /// The largest value a half float, the GPU panorama and the Radiance
    /// loader keep. The generator keeps every pixel at or below it.
    public static let peakRadiance: Float = 65504

    /// Throws a message naming the first field that is out of range.
    public func validate() throws {
        func fail(_ message: String) -> ModelingError { ModelingError("Environment recipe: " + message) }
        func check(_ value: Float?, _ range: ClosedRange<Float>, _ name: String) throws {
            guard let value else { return }
            guard value.isFinite, range.contains(value) else {
                throw fail("\(name) must be in \(range.lowerBound)...\(range.upperBound)")
            }
        }
        func colour(_ value: V3?, _ name: String, limit: Float = 65504) throws {
            guard let value else { return }
            guard value.validRadiance, value.max() <= limit else { throw fail("\(name) must be linear RGB in 0...\(limit)") }
        }
        func azimuth(_ value: Float?, _ name: String) throws { try check(value, -1e6...1e6, name) }
        guard Self.widths.contains(width), width.isMultiple(of: 2) else {
            throw fail("width must be an even number in \(Self.widths.lowerBound)...\(Self.widths.upperBound)")
        }
        if sky != nil && backdrop != nil { throw fail("use either a sky or a backdrop, not both") }
        if let sky {
            let model = sky.model ?? .physical
            try check(sky.turbidity, 1...10, "sky.turbidity")
            try check(sky.groundAlbedo, 0...1, "sky.groundAlbedo")
            try check(sky.intensity, 0...1000, "sky.intensity")
            try check(sky.elevation, -90...90, "sky.elevation")
            try azimuth(sky.azimuth, "sky.azimuth")
            try colour(sky.zenith, "sky.zenith")
            try colour(sky.horizon, "sky.horizon")
            try colour(sky.nadir, "sky.nadir")
            try check(sky.exponent, 0.05...8, "sky.exponent")
            if model != .gradient, sky.zenith != nil || sky.horizon != nil || sky.nadir != nil || sky.exponent != nil {
                throw fail("zenith, horizon, nadir and exponent belong to the gradient sky")
            }
            if model != .physical, sky.turbidity != nil { throw fail("turbidity belongs to the physical sky") }
            if model == .gradient, sky.elevation != nil || sky.azimuth != nil {
                throw fail("a gradient sky has no sun; place the sun with a sun layer")
            }
            if sun != nil, sky.elevation != nil || sky.azimuth != nil {
                throw fail("set the sun's direction once, on the sun layer")
            }
        }
        if let backdrop {
            try colour(backdrop.top, "backdrop.top")
            try colour(backdrop.bottom, "backdrop.bottom")
            try check(backdrop.elevation, -90...90, "backdrop.elevation")
            try check(backdrop.spread, 0.1...180, "backdrop.spread")
        }
        for (name, disc) in [("sun", sun), ("moon", moon)] {
            guard let disc else { continue }
            try check(disc.elevation, -90...90, name + ".elevation")
            try azimuth(disc.azimuth, name + ".azimuth")
            try check(disc.size, 0.05...30, name + ".size")
            try colour(disc.color, name + ".color")
            if let color = disc.color, color.max() <= 0 { throw fail("\(name).color must not be black") }
            try check(disc.temperature, EnvironmentColor.temperatures, name + ".temperature")
            try check(disc.irradiance, 0...1e6, name + ".irradiance")
            try check(disc.radiance, 0...1e9, name + ".radiance")
            try check(disc.softness, 0...1, name + ".softness")
            try check(disc.limb, 0...1, name + ".limb")
            if disc.irradiance != nil && disc.radiance != nil { throw fail("give \(name).irradiance or \(name).radiance, not both") }
            if disc.color != nil && disc.temperature != nil { throw fail("give \(name).color or \(name).temperature, not both") }
        }
        if let clouds {
            try check(clouds.coverage, 0...1, "clouds.coverage")
            try check(clouds.scale, 0.1...10, "clouds.scale")
            try check(clouds.height, 0.25...4, "clouds.height")
            try check(clouds.density, 0...1, "clouds.density")
            try colour(clouds.color, "clouds.color", limit: 16)
        }
        if let stars {
            try check(stars.density, 0...1, "stars.density")
            try check(stars.brightness, 0...1, "stars.brightness")
            try check(stars.spread, 0...12, "stars.spread")
        }
        if let ground {
            try colour(ground.color, "ground.color", limit: 1)
            try check(ground.haze, 0...90, "ground.haze")
            try check(ground.mirror, 0...1, "ground.mirror")
        }
        let lights = self.lights ?? []
        guard lights.count <= Self.maximumLights else { throw fail("use at most \(Self.maximumLights) lights") }
        for (i, light) in lights.enumerated() {
            let name = "lights[\(i)]"
            try azimuth(light.azimuth, name + ".azimuth")
            try check(light.elevation, -90...90, name + ".elevation")
            try check(light.width, 0.1...170, name + ".width")
            try check(light.height, 0.1...170, name + ".height")
            try check(light.rotation, -1e6...1e6, name + ".rotation")
            try colour(light.color, name + ".color")
            try check(light.temperature, EnvironmentColor.temperatures, name + ".temperature")
            try check(light.radiance, 0...65504, name + ".radiance")
            try check(light.softness, 0...1, name + ".softness")
            try check(light.inner, 0...0.95, name + ".inner")
            if light.color != nil && light.temperature != nil { throw fail("give \(name).color or \(name).temperature, not both") }
            if light.inner != nil && light.shape != .ring { throw fail("\(name).inner belongs to a ring") }
            if light.height != nil && (light.shape == .disc || light.shape == .ring) {
                throw fail("\(name) is round; give its diameter as width")
            }
        }
    }

    /// The direction the sky's scattering and the sun layer share, if any.
    var sunDirection: V3? {
        if let sun { return EnvironmentColor.direction(azimuth: sun.azimuth ?? 0, elevation: sun.elevation ?? 45) }
        guard let sky, (sky.model ?? .physical) != .gradient else { return nil }
        return EnvironmentColor.direction(azimuth: sky.azimuth ?? 0, elevation: sky.elevation ?? 45)
    }

    /// The seed for one layer: its own, or the recipe's mixed with a salt.
    func seed(_ own: UInt32?, salt: UInt32) -> UInt32 {
        if let own { return own }
        var h = (seed ?? 1) &* 0x9e37_79b9 ^ salt &* 0x85eb_ca6b
        h = (h ^ (h >> 15)) &* 0x2c1b_3c6d
        return h ^ (h >> 12)
    }
}
