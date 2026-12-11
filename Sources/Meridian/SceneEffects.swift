import Foundation

/// Authoring controls for soft directional shadows and the raster camera.
/// The angular radius is measured in radians. A value of zero keeps the
/// original compact shadow filter. Use a larger value for a broad source.
public struct SceneEffects: Codable, Equatable, Sendable {
    public var sunAngle: Float
    public var occlusion, vignette, saturation: Float
    public var bloom: Bool
    /// Optional wider shadow cascade beyond the actor or focal plane.
    public var farShadowRadius: Float?

    public init(sunAngle: Float = 0.00465, occlusion: Float = 0.6, vignette: Float = 0.14,
                saturation: Float = 1, bloom: Bool = true, farShadowRadius: Float? = nil) {
        self.sunAngle = sunAngle
        self.occlusion = occlusion
        self.vignette = vignette
        self.saturation = saturation
        self.bloom = bloom
        self.farShadowRadius = farShadowRadius
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        sunAngle = try c.decodeIfPresent(Float.self, forKey: .sunAngle) ?? sunAngle
        occlusion = try c.decodeIfPresent(Float.self, forKey: .occlusion) ?? occlusion
        vignette = try c.decodeIfPresent(Float.self, forKey: .vignette) ?? vignette
        saturation = try c.decodeIfPresent(Float.self, forKey: .saturation) ?? saturation
        bloom = try c.decodeIfPresent(Bool.self, forKey: .bloom) ?? bloom
        farShadowRadius = try c.decodeIfPresent(Float.self, forKey: .farShadowRadius)
    }

    var isValid: Bool {
        (0...0.62).contains(sunAngle) && (0...2).contains(occlusion) &&
        (0...1).contains(vignette) && (0...2).contains(saturation) && (0.1...5000).contains(farShadowRadius ?? 60)
    }

    func cameraParameters(_ camera: Camera, height: Int) -> V4? {
        guard occlusion > 0 || vignette > 0 || saturation != 1 else { return nil }
        let focal = 0.5 * Float(height) / tanf(camera.fovY * 0.5)
        return V4(focal, occlusion, vignette, saturation)
    }
}
