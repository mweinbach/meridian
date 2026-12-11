import Foundation

/// Optional controls for the surface film on materials using the skin profile.
/// Amounts are normalized art controls. The game clock, in seconds, drives
/// recovery toward the equilibrium coverage independently of precipitation.
public struct SkinSettings: Codable, Equatable, Sendable {
    public var initialOil: Float
    public var oil: Float
    /// Seconds to close half the gap between initial and equilibrium coverage.
    public var halfTime: Float
    /// Sample local oil potential from linear ORM blue on dielectric skin.
    /// Author this channel with a metallic factor of zero. Alpha still masks
    /// the entire skin response, including its subsurface diffusion.
    public var oilMap: Bool

    public init(initialOil: Float = 0.35, oil: Float = 0.8, halfTime: Float = 3600, oilMap: Bool = false) {
        self.initialOil = initialOil
        self.oil = oil
        self.halfTime = halfTime
        self.oilMap = oilMap
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        initialOil = try c.decodeIfPresent(Float.self, forKey: .initialOil) ?? initialOil
        oil = try c.decodeIfPresent(Float.self, forKey: .oil) ?? oil
        halfTime = try c.decodeIfPresent(Float.self, forKey: .halfTime) ?? halfTime
        oilMap = try c.decodeIfPresent(Bool.self, forKey: .oilMap) ?? oilMap
    }

    public var isValid: Bool {
        (0...1).contains(initialOil) && (0...1).contains(oil) && halfTime.isFinite && halfTime > 0
    }

    public func coverage(at seconds: Float) -> Float {
        initialOil + (oil - initialOil) * (1 - exp2f(-max(0, seconds) / halfTime))
    }
}

extension RenderScene {
    /// Uniform and mapped coverage, residual surface water, and profile enable.
    /// Evaluate the clock once per frame, including on paused and replayed shots.
    public var skinUniform: V4 {
        guard let skin, skin.isValid else { return .zero }
        let amount = skin.coverage(at: time)
        return V4(skin.oilMap ? 0 : amount, skin.oilMap ? amount : 0, weather?.wetness ?? 0, 1)
    }
}
