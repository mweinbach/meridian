import Foundation

/// Fractions of the undamaged force/torque limits. Rates are per second.
/// An intact bond below endurance can carry its load indefinitely.
public struct BondMaterial: Codable, Equatable, Sendable {
    public var endurance, yieldPoint: Double
    public var plasticRate, fatigueRate, recovery: Double
    /// Metres of permanent shear or compression at full plastic yield.
    public var yieldTravel: Double
    /// Local pulse energy at the bond centre corresponding to ultimate load, joules.
    public var impactEnergy: Double

    public init(endurance: Double = 0.4, yieldPoint: Double = 0.75, plasticRate: Double = 2,
                fatigueRate: Double = 0.4, recovery: Double = 3, yieldTravel: Double = 0.01,
                impactEnergy: Double = 50) {
        self.endurance = endurance
        self.yieldPoint = yieldPoint
        self.plasticRate = plasticRate
        self.fatigueRate = fatigueRate
        self.recovery = recovery
        self.yieldTravel = yieldTravel
        self.impactEnergy = impactEnergy
    }

    public var isValid: Bool {
        0 <= endurance && endurance <= yieldPoint && yieldPoint < 1
            && (0...60).contains(plasticRate) && (0...60).contains(fatigueRate) && (0...60).contains(recovery)
            && (0...1).contains(yieldTravel) && (0.0001...1e15).contains(impactEnergy)
    }

    /// Compact authored materials can override just one property.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        endurance = try c.decodeIfPresent(Double.self, forKey: .endurance) ?? endurance
        yieldPoint = try c.decodeIfPresent(Double.self, forKey: .yieldPoint) ?? yieldPoint
        plasticRate = try c.decodeIfPresent(Double.self, forKey: .plasticRate) ?? plasticRate
        fatigueRate = try c.decodeIfPresent(Double.self, forKey: .fatigueRate) ?? fatigueRate
        recovery = try c.decodeIfPresent(Double.self, forKey: .recovery) ?? recovery
        yieldTravel = try c.decodeIfPresent(Double.self, forKey: .yieldTravel) ?? yieldTravel
        impactEnergy = try c.decodeIfPresent(Double.self, forKey: .impactEnergy) ?? impactEnergy
    }

    static let requirements = "bond needs 0 ≤ endurance ≤ yieldPoint < 1, rates in 0...60, yieldTravel in 0...1 m and impactEnergy in 0.0001...1e15 J"

    func validateGlue(_ id: String, strength: Double?, torque: Double?) throws {
        guard isValid else { throw SceneError.invalidEntity(id, reason: Self.requirements) }
        guard strength != nil || torque != nil else {
            throw SceneError.invalidEntity(id, reason: "progressive glue needs bondStrength or bondTorque")
        }
    }
}

/// One fixed connection. Stress relaxes, permanent set and fatigue do not.
/// A failed link stays in the document for inspection and repair, with no
/// solver rows, collision suppression or sleeping attachment.
public struct BondDamage: Codable, Equatable, Sendable {
    public enum Cause: String, Codable, Sendable { case overload, plasticYield, fatigue, cut }

    /// Peak normalized reaction this tick, and the part still recovering from past ticks.
    public private(set) var load = 0.0, stress = 0.0
    public private(set) var plastic = 0.0, fatigue = 0.0
    /// Irreversible change of the rest point in B's local coordinates.
    public private(set) var slip = D3.zero
    public private(set) var pendingLoad = 0.0
    public private(set) var cause: Cause?
    /// Nil until the failure is released by the bounded fracture pass.
    public private(set) var failedTick: Int?

    public init() {}

    public var damage: Double { min(1, plastic + fatigue) }
    public var failed: Bool { failedTick != nil }

    var isValid: Bool {
        (0...1e30).contains(load) && (0...1).contains(stress) && (0...1).contains(plastic)
            && (0...1).contains(fatigue) && plastic + fatigue <= 1.0000001
            && (0...1e30).contains(pendingLoad) && slip.norm <= plastic + 1e-7
            && (failedTick.map { $0 >= 0 && cause != nil } ?? true)
            && (cause == nil || load + damage >= 0.9999999 || cause == .cut)
    }

    /// Stress is a short-lived memory of excess load. The endurance limit
    /// separates elastic service from fatigue, yield adds permanent crushing.
    /// A weakened ligament can rupture below its original rated capacity.
    mutating func advance(load ratio: Double, material: BondMaterial, reaction: D3 = .zero) {
        guard cause == nil else { return }
        let dt = Game.timeStep
        load = min(1e30, max(pendingLoad, ratio))
        pendingLoad = 0
        let over = max(0, load - material.endurance)
        stress = min(1, max(load, stress - material.recovery * dt))
        if load >= 1 {
            cause = .overload
            return
        }
        let flow = max(0, load - material.yieldPoint)
        let increment = min(1 - damage, material.plasticRate * dt * flow)
        plastic += increment
        if increment > 0, reaction.norm > 0 {
            slip -= (reaction / reaction.norm) * (material.yieldTravel * increment)
        }
        fatigue += min(1 - damage, material.fatigueRate * dt * over * over)
        if load + damage >= 1 {
            cause = flow > 0 && plastic >= fatigue ? .plasticYield : .fatigue
        }
    }

    mutating func strike(_ ratio: Double) {
        guard cause == nil else { return }
        pendingLoad = min(1e30, pendingLoad + ratio)
    }

    mutating func release(at tick: Int) {
        pendingLoad = 0
        if cause == nil { cause = .cut }
        failedTick = tick
    }
}

extension Joint {
    var separated: Bool { bondDamage?.failed == true }

    var deformed: Joint {
        guard let slip = bondDamage?.slip, slip != .zero else { return self }
        var copy = self
        copy.frameB.position += slip
        return copy
    }

    /// Sleeping links keep their last sustained reaction, including across a save.
    /// A progressive fixed joint has exactly six lock rows in B's orthogonal frame.
    func restingLoad(_ loads: [Double]?) -> Double {
        guard let loads, loads.count == 6 else { return 0 }
        let force = breakForce.map { D3(loads[0], loads[1], loads[2]).norm / $0 } ?? 0
        let torque = breakTorque.map { D3(loads[3], loads[4], loads[5]).norm / $0 } ?? 0
        return max(force, torque)
    }
}
