import Foundation

/// SI units. The world is Y-up, and gravity is the magnitude of downward
/// acceleration. Solver work changes the integration accuracy, never the
/// simulation clock or the number of input samples per second.
public struct WorldPhysics: Codable, Equatable, Sendable {
    public static let standardGravity: Double = 9.80665
    public static let standardPressure: Double = 101_325
    public static let standardTension: Double = 0.073
    /// Reference fresh water at 20 °C and standard pressure, Pa·s.
    public static let standardDynamicViscosity: Double = 0.0010016
    public var gravity: Double
    public var waterDensity: Double
    /// Resolved Newtonian shear in Pa·s. Nil retains the legacy transport
    /// model and its existing numerical smoothing and bed resistance.
    public var dynamicViscosity: Double?
    public var kinematicViscosity: Double { (dynamicViscosity ?? 0) / waterDensity }
    /// Degrees Celsius and absolute pascals. The gas is a dry-air mixture.
    public var airTemperature, airPressure: Double
    /// A scene-wide N/m override. Leaving it unset preserves the regular
    /// water interface and lets particle solvers opt into cohesive forces.
    public var surfaceTension: Double?
    public var interfaceTension: Double { surfaceTension ?? Self.standardTension }
    public var airDensity: Double { airPressure / (287.05 * (airTemperature + 273.15)) }
    /// Dry-air propagation, calibrated to 343 m/s at 20 °C.
    public var soundSpeed: Double { 343 * sqrt((airTemperature + 273.15) / 293.15) }
    public var liquidSoundSpeed: Double { AcousticMedium(liquidDensity: waterDensity).speed }
    /// Player controls historically used a faster fall than a loose object.
    /// Set this multiplier to one for the same free fall as a rigid body.
    public var characterGravityScale: Double
    public var substeps, velocityIterations, positionIterations: Int
    /// Maximum first-order reflections per transient. Zero keeps only the
    /// direct sound and any explicitly authored room return.
    public var reflectionPaths: Int

    public init(gravity: Double = standardGravity, waterDensity: Double = 1000,
                characterGravityScale: Double = 22 / standardGravity, substeps: Int = 4,
                velocityIterations: Int = 24, positionIterations: Int = 10,
                airTemperature: Double = 20, airPressure: Double = standardPressure, surfaceTension: Double? = nil,
                reflectionPaths: Int = 2, dynamicViscosity: Double? = nil) {
        self.gravity = gravity
        self.waterDensity = waterDensity
        self.dynamicViscosity = dynamicViscosity
        self.airTemperature = airTemperature
        self.airPressure = airPressure
        self.surfaceTension = surfaceTension
        self.characterGravityScale = characterGravityScale
        self.substeps = substeps
        self.velocityIterations = velocityIterations
        self.positionIterations = positionIterations
        self.reflectionPaths = reflectionPaths
    }

    public var isValid: Bool {
        (0...100).contains(gravity) && (1...20_000).contains(waterDensity) &&
        (0...1000).contains(dynamicViscosity ?? 0) &&
        (-90...100).contains(airTemperature) && (1000...500_000).contains(airPressure) &&
        (0...1).contains(interfaceTension) && (0...10).contains(characterGravityScale) && (1...16).contains(substeps) &&
        (1...64).contains(velocityIterations) && (1...48).contains(positionIterations) && (0...4).contains(reflectionPaths)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        gravity = try c.decodeIfPresent(Double.self, forKey: .gravity) ?? gravity
        waterDensity = try c.decodeIfPresent(Double.self, forKey: .waterDensity) ?? waterDensity
        dynamicViscosity = try c.decodeIfPresent(Double.self, forKey: .dynamicViscosity)
        airTemperature = try c.decodeIfPresent(Double.self, forKey: .airTemperature) ?? airTemperature
        airPressure = try c.decodeIfPresent(Double.self, forKey: .airPressure) ?? airPressure
        surfaceTension = try c.decodeIfPresent(Double.self, forKey: .surfaceTension)
        characterGravityScale = try c.decodeIfPresent(Double.self, forKey: .characterGravityScale) ?? characterGravityScale
        substeps = try c.decodeIfPresent(Int.self, forKey: .substeps) ?? substeps
        velocityIterations = try c.decodeIfPresent(Int.self, forKey: .velocityIterations) ?? velocityIterations
        positionIterations = try c.decodeIfPresent(Int.self, forKey: .positionIterations) ?? positionIterations
        reflectionPaths = try c.decodeIfPresent(Int.self, forKey: .reflectionPaths) ?? reflectionPaths
    }

    func binding(_ ocean: Ocean) -> Ocean {
        var sea = ocean
        sea.gravity = Float(gravity)
        sea.waterDensity = Float(waterDensity)
        sea.tension = interfaceTension
        sea.airDensity = Float(airDensity)
        sea.kinematicViscosity = Float(kinematicViscosity)
        return sea
    }

    /// Weak viscous damping over one oscillation of a gravity-capillary
    /// wave. A driven spectrum is continuously replenished, so uptime
    /// must not age every ripple out of the water.
    static func rippleTransfer(k: Float, omega: Float, viscosity: Float) -> Float {
        guard viscosity > 0 else { return 1 }
        guard omega > 0 else { return 0 }
        return expf(-4 * .pi * viscosity * k * k / omega)
    }

    func binding(_ environment: SceneEnvironment) -> SceneEnvironment {
        var sky = environment
        sky.ocean = sky.ocean.map(binding)
        return sky
    }
}
