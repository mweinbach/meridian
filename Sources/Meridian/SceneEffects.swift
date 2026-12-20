import Foundation

/// Validation error thrown when `AmbientOcclusionSettings` contains an out-of-range value.
public struct AmbientOcclusionError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Optional deterministic horizon-based ground-truth ambient occlusion (GTAO).
/// When absent or disabled, `SceneEffects.occlusion` continues to drive the
/// legacy 20-tap fixed-radius contact shading probe unchanged.
public struct AmbientOcclusionSettings: Codable, Equatable, Sendable {
    public static let radiusRange: ClosedRange<Float> = 0.05...20.0
    public static let strengthRange: ClosedRange<Float> = 0...4.0
    public static let biasRange: ClosedRange<Float> = 0...0.5
    public static let directionsRange: ClosedRange<Int> = 1...8
    public static let stepsRange: ClosedRange<Int> = 2...12
    public static let falloffRange: ClosedRange<Float> = 0.1...100.0

    public var enabled: Bool
    public var radius: Float
    public var strength: Float
    public var bias: Float
    public var directions: Int
    public var steps: Int
    public var falloff: Float
    public var bilateral: Bool

    public init(enabled: Bool = false, radius: Float = 0.75, strength: Float = 1.0,
                bias: Float = 0.05, directions: Int = 4, steps: Int = 6,
                falloff: Float = 2.0, bilateral: Bool = true) {
        self.enabled = enabled
        self.radius = radius
        self.strength = strength
        self.bias = bias
        self.directions = directions
        self.steps = steps
        self.falloff = falloff
        self.bilateral = bilateral
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        radius = try c.decodeIfPresent(Float.self, forKey: .radius) ?? radius
        strength = try c.decodeIfPresent(Float.self, forKey: .strength) ?? strength
        bias = try c.decodeIfPresent(Float.self, forKey: .bias) ?? bias
        directions = try c.decodeIfPresent(Int.self, forKey: .directions) ?? directions
        steps = try c.decodeIfPresent(Int.self, forKey: .steps) ?? steps
        falloff = try c.decodeIfPresent(Float.self, forKey: .falloff) ?? falloff
        bilateral = try c.decodeIfPresent(Bool.self, forKey: .bilateral) ?? bilateral
    }

    public var isValid: Bool {
        radius.isFinite && Self.radiusRange.contains(radius)
            && strength.isFinite && Self.strengthRange.contains(strength)
            && bias.isFinite && Self.biasRange.contains(bias)
            && Self.directionsRange.contains(directions)
            && Self.stepsRange.contains(steps)
            && falloff.isFinite && Self.falloffRange.contains(falloff)
    }

    public func validate(prefix: String = "effects.ambientOcclusion") throws {
        func check(_ value: Float, in range: ClosedRange<Float>, _ name: String) throws {
            guard value.isFinite && range.contains(value) else {
                throw AmbientOcclusionError("\(prefix).\(name): found \(value); allowed \(range.lowerBound)...\(range.upperBound)")
            }
        }
        try check(radius, in: Self.radiusRange, "radius")
        try check(strength, in: Self.strengthRange, "strength")
        try check(bias, in: Self.biasRange, "bias")
        guard Self.directionsRange.contains(directions) else {
            throw AmbientOcclusionError("\(prefix).directions: found \(directions); allowed \(Self.directionsRange.lowerBound)...\(Self.directionsRange.upperBound)")
        }
        guard Self.stepsRange.contains(steps) else {
            throw AmbientOcclusionError("\(prefix).steps: found \(steps); allowed \(Self.stepsRange.lowerBound)...\(Self.stepsRange.upperBound)")
        }
        try check(falloff, in: Self.falloffRange, "falloff")
    }
}

/// Authoring controls for soft directional shadows and the raster camera.
/// The angular radius is measured in radians. A value of zero keeps the
/// original compact shadow filter. Use a larger value for a broad source.
public struct SceneEffects: Codable, Equatable, Sendable {
    public var sunAngle: Float
    public var occlusion, vignette, saturation: Float
    public var bloom: Bool
    /// Optional wider shadow cascade beyond the actor or focal plane.
    public var farShadowRadius: Float?
    /// Optional horizon-based GTAO; omitted when `nil`. When enabled, suppresses
    /// the legacy 20-tap `occlusion` probe so ambient occlusion is not doubled.
    public var ambientOcclusion: AmbientOcclusionSettings? = nil

    public init(sunAngle: Float = 0.00465, occlusion: Float = 0.6, vignette: Float = 0.14,
                saturation: Float = 1, bloom: Bool = true, farShadowRadius: Float? = nil,
                ambientOcclusion: AmbientOcclusionSettings? = nil) {
        self.sunAngle = sunAngle
        self.occlusion = occlusion
        self.vignette = vignette
        self.saturation = saturation
        self.bloom = bloom
        self.farShadowRadius = farShadowRadius
        self.ambientOcclusion = ambientOcclusion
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
        ambientOcclusion = try c.decodeIfPresent(AmbientOcclusionSettings.self, forKey: .ambientOcclusion)
    }

    var isValid: Bool {
        (0...0.62).contains(sunAngle) && (0...2).contains(occlusion) &&
        (0...1).contains(vignette) && (0...2).contains(saturation) && (0.1...5000).contains(farShadowRadius ?? 60) &&
        (ambientOcclusion?.isValid != false)
    }

    var activeAmbientOcclusion: AmbientOcclusionSettings? {
        guard let ao = ambientOcclusion, ao.enabled else { return nil }
        return ao
    }

    func cameraParameters(_ camera: Camera, height: Int) -> V4? {
        let occ: Float = ambientOcclusion?.enabled == true ? 0 : occlusion
        guard occ > 0 || vignette > 0 || saturation != 1 else { return nil }
        let focal = 0.5 * Float(height) / tanf(camera.fovY * 0.5)
        return V4(focal, occ, vignette, saturation)
    }
}
