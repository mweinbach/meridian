import Foundation

/// Offline simulation settings for a bake. `rate` divides each 60 Hz tick
/// for the solvers that integrate in substeps: rigid bodies, fabric and
/// liquids run `rate` times as many substeps of a proportionally shorter
/// step. The other knobs override solver work separately. Authored timing,
/// keys, cues, sequence ticks and audio, stays on the 60 Hz clock because
/// `Game.step` still runs once per tick. Gameplay never sees these settings:
/// they live on the bake's own fork and are not saved.
public struct SimulationQuality: Codable, Equatable, Hashable, Sendable {
    public static let rates = 1...16
    /// Multiple of 60 Hz for substepping solvers.
    public var rate: Int?
    /// Rigid substeps per tick before `rate`, replacing the scene's.
    public var substeps: Int?
    public var velocityIterations, positionIterations: Int?
    /// Liquid constraint iterations per substep, replacing each tank's.
    public var liquidIterations: Int?
    /// Fabric substeps per tick before `rate`, replacing each sheet's.
    public var fabricSubsteps: Int?
    /// Absolute cloth, rope and soft-body steps at 60 Hz, independent of the rigid rate.
    public var deformableSubsteps: Int?
    /// Particle integrations per tick per interacting group, in thousands.
    public var deformableBudget: Int?

    public init(rate: Int? = nil, substeps: Int? = nil, velocityIterations: Int? = nil, positionIterations: Int? = nil,
                liquidIterations: Int? = nil, fabricSubsteps: Int? = nil, deformableSubsteps: Int? = nil,
                deformableBudget: Int? = nil) {
        self.rate = rate
        self.substeps = substeps
        self.velocityIterations = velocityIterations
        self.positionIterations = positionIterations
        self.liquidIterations = liquidIterations
        self.fabricSubsteps = fabricSubsteps
        self.deformableSubsteps = deformableSubsteps
        self.deformableBudget = deformableBudget
    }

    /// Nil fields keep the scene's settings; all nil, or rate 1 alone, is gameplay-exact.
    public var isExact: Bool {
        (rate ?? 1) == 1 && substeps == nil && velocityIterations == nil && positionIterations == nil
            && liquidIterations == nil && fabricSubsteps == nil && deformableSubsteps == nil && deformableBudget == nil
    }

    public func validate() throws {
        func check(_ ok: Bool, _ message: String) throws { if !ok { throw SimulationCacheError.invalid(message) } }
        try check(Self.rates.contains(rate ?? 1), "rate must be \(Self.rates.lowerBound)...\(Self.rates.upperBound)")
        try check((1...16).contains(substeps ?? 1), "substeps must be 1...16")
        try check((1...128).contains(velocityIterations ?? 1), "velocityIterations must be 1...128")
        try check((1...96).contains(positionIterations ?? 1), "positionIterations must be 1...96")
        try check((1...32).contains(liquidIterations ?? 1), "liquidIterations must be 1...32")
        try check(Deformable.substepRange.contains(deformableSubsteps ?? 1), "deformableSubsteps must be 1...64")
        try check((1...6400).contains(deformableBudget ?? 1), "deformableBudget must be 1...6400")
        try check((1...8).contains(fabricSubsteps ?? 1), "fabricSubsteps must be 1...8")
        try check((substeps ?? 4) * (rate ?? 1) <= 256, "substeps × rate must be at most 256")
    }

    func physics(_ base: WorldPhysics) -> WorldPhysics {
        var p = base
        p.substeps = (substeps ?? base.substeps) * (rate ?? 1)
        p.velocityIterations = velocityIterations ?? base.velocityIterations
        p.positionIterations = positionIterations ?? base.positionIterations
        return p
    }

    func liquid(_ base: LiquidSettings) -> LiquidSettings {
        var s = base
        s.substeps = base.substeps * (rate ?? 1)
        s.iterations = liquidIterations ?? base.iterations
        return s
    }

    func deformableSteps(_ authored: Int, particles: Int) -> Int {
        let requested = deformableSubsteps ?? authored
        guard let deformableBudget else { return requested }
        // A connected group has to share its time grid. Never skip a whole tick.
        return min(requested, max(1, deformableBudget * 1000 / particles))
    }

    func fabricSteps(_ base: Int) -> Int { (fabricSubsteps ?? base) * (rate ?? 1) }
}
