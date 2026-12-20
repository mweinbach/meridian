import Foundation

extension V3 {
    var validRadiance: Bool {
        (0...65504).contains(x) && (0...65504).contains(y) && (0...65504).contains(z)
    }
}

/// World-space direction, or local when attached to an entity. Angles
/// measure the inner and outer half cones in radians.
public struct SpotCone: Codable, Sendable, Equatable {
    public var direction: V3
    public var inner, outer: Float
    /// Opt in to visible light shafts in fog. Zero keeps the light surface-only.
    public var scattering: Float?

    public init(direction: V3 = V3(0, -1, 0), inner: Float = 0.35, outer: Float = 0.6, scattering: Float? = nil) {
        self.direction = direction
        self.inner = inner
        self.outer = outer
        self.scattering = scattering
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        direction = try c.decode(V3.self, forKey: .direction)
        inner = try c.decodeIfPresent(Float.self, forKey: .inner) ?? inner
        outer = try c.decodeIfPresent(Float.self, forKey: .outer) ?? outer
        scattering = try c.decodeIfPresent(Float.self, forKey: .scattering)
    }

    public var isValid: Bool {
        let size = length(direction)
        return size > 0 && size.isFinite && inner >= 0 && outer <= .pi / 2 && outer - inner >= 0.001
            && (0...8).contains(scattering ?? 0)
    }
}

public struct PointLight: Codable, Sendable, Equatable {
    public var position: D3
    public var color: V3
    public var intensity: Float
    public var radius: Float
    public var cone: SpotCone?
    /// Optional shadow toggle. `nil` disables shadows in rasterizers and keeps them enabled in path tracers.
    /// In rasterizers, local shadow maps apply only to spot lights (`cone != nil`).
    public var castsShadow: Bool?
    /// Optional collection names this light restricts illumination to (omitted when `nil`).
    public var includeCollections: [String]?
    /// Optional collection names excluded from this light's illumination (omitted when `nil`).
    public var excludeCollections: [String]?

    public init(position: D3, color: V3 = V3(repeating: 1), intensity: Float = 20, radius: Float = 10,
                cone: SpotCone? = nil, castsShadow: Bool? = nil,
                includeCollections: [String]? = nil, excludeCollections: [String]? = nil) {
        self.position = position
        self.color = color
        self.intensity = intensity
        self.radius = radius
        self.cone = cone
        self.castsShadow = castsShadow
        self.includeCollections = includeCollections
        self.excludeCollections = excludeCollections
    }

    public var isLightLinked: Bool {
        LightLinking.isLinked(include: includeCollections, exclude: excludeCollections)
    }

    public var linkFault: String? {
        LightLinking.fault(include: includeCollections, exclude: excludeCollections)
    }

    public var isValid: Bool {
        position.inWorld && color.validRadiance && (0...1e9).contains(intensity) && (0.001...1e6).contains(radius)
            && cone?.isValid != false && linkFault == nil
    }

    public func attached(to entity: Entity) -> PointLight {
        let basis = Basis(entity)
        var result = self
        result.position = entity.position + basis.rotate(position * D3(entity.scale))
        if let cone { result.cone?.direction = V3(basis.rotate(D3(normalized(cone.direction)))) }
        return result
    }

    /// Keep authored order stable for the indirect visibility cache. Only rank
    /// an oversubscribed set, by estimated influence at its nearest extent.
    static func active(_ lights: [PointLight], to eye: D3) -> [PointLight] {
        let valid = lights.filter { $0.isValid && $0.intensity > 0 && $0.color.max() > 0 }
        guard valid.count > 32 else { return valid }
        var best = [(score: Double, index: Int)]()
        best.reserveCapacity(32)
        for (i, light) in valid.enumerated() {
            let distance = max(0, (light.position - eye).norm - Double(light.radius))
            let score = Double(light.intensity * light.color.max()) / (1 + distance * distance)
            let slot = best.firstIndex { $0.score < score } ?? best.count
            if slot == 32 { continue }
            if best.count == 32 { best.removeLast() }
            best.insert((score, i), at: slot)
        }
        return best.sorted { $0.index < $1.index }.map { valid[$0.index] }
    }
}

public struct SceneEnvironment: Codable, Sendable, Equatable {
    public var sunDirection = normalized(V3(-0.65, 0.38, -0.74))
    public var sunColor = V3(5.8, 4.4, 3.0)
    public var fogDensity: Float = 0.00053
    public var lights: [PointLight] = []
    /// Gain for the local ray-traced irradiance field in raster renderers.
    public var indirect: Float?
    /// The most real-time lights made of emitting surfaces, 0...32. Absent
    /// means 32; zero leaves every emitter as a glow that lights nothing.
    public var emitterBudget: Int?
    public var skyLight: SkyLight?
    /// Half the width of the local sun-shadow volume. Set this for a close set.
    public var shadowRadius: Float?
    /// Maximum projected vertex displacement in raster pixels. Zero keeps
    /// the original mesh for every view, including shadows.
    public var geometryError: Float?
    /// Optional GPU mip budget for raster materials. Critical maps such as
    /// coverage silhouettes and the shoreline mask remain at full resolution.
    public var textureBudgetMiB: Int?
    public var effects: SceneEffects?
    public var weather: Weather?
    public var weatherSystem: WeatherSystem?
    public var ocean: Ocean?
    public var skin: SkinSettings?
    public var cycle: DayCycle?
    public var soundMix: SoundMix?
    /// Optional scene-level compositing and color grading stack.
    public var grade: CompositeStack?

    public init() {}

    public var isValid: Bool {
        let magnitude = length(sunDirection)
        return magnitude > 0 && magnitude.isFinite && sunColor.validRadiance && (0...10).contains(fogDensity)
            && (0...4).contains(indirect ?? 0) && (0.1...1000).contains(shadowRadius ?? 60)
            && (0...16).contains(geometryError ?? 1) && (0...EmitterLights.most).contains(emitterBudget ?? 0)
            && (1...16384).contains(textureBudgetMiB ?? 1)
            && skyLight?.isValid != false && effects?.isValid != false && ocean?.isValid != false && skin?.isValid != false
            && lights.allSatisfy(\.isValid) && weather?.isValid != false && weatherSystem?.isValid != false
            && cycle?.isValid != false && soundMix?.isValid != false && grade?.isValid != false
    }
}
