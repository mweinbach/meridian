import Foundation

/// Resolved normal work on one scene collider in the last 60 Hz tick.
/// These joules are already included in LiquidDissipation.boundaryEnergy.
public struct LiquidBoundaryWork: Codable, Equatable, Sendable {
    public let collider: String
    public let energy, volume: Double
    /// Sum of compressive impulses and net impulse on the solid, in N·s.
    /// Opposing loads can cancel in the vector while still dissipating work.
    public let impulse: Double
    public let momentum: D3
    /// Work-weighted surface location and outward direction in tank space.
    public let point, normal: V3
    /// The pressure centroid is offset from the face by the parcel radius.
    public let fluidCenter: V3
    public let effectiveVolume: Double
    public let coupling, exposure, offsetSeconds: Double

    static let limit = 8

    func valid(for settings: LiquidSettings) -> Bool {
        !collider.isEmpty && energy.isFinite && energy > 0 && volume.isFinite && volume > 0 &&
        effectiveVolume > 0 && effectiveVolume <= volume * 1.00001 &&
        impulse.isFinite && impulse > 0 && momentum.norm <= impulse * 1.00001 &&
        abs(dot(normal, normal) - 1) < 0.0001 && (0...Game.timeStep).contains(offsetSeconds) &&
        (0...1).contains(coupling) && (0...1).contains(exposure) &&
        (0..<3).allSatisfy { max(abs(point[$0]), abs(fluidCenter[$0])) <= settings.size[$0] * 0.5 + 0.0001 * settings.spacing }
    }

    /// Aggregate before selecting the strongest receivers. Many small
    /// parcels at one face can do more work than a single large impact.
    struct Sum {
        private var work = FlowWork()
        private var impulse = 0.0, moment = 0.0
        private var momentum = D3.zero, direction = D3.zero, faceMoment = D3.zero
        private var strongest = 0.0, fallback = V3.zero

        mutating func add(energy: Double, volume: Double, impulse: Double, fluidCenter: V3, point: V3, normal: V3,
                          coupling: Double, exposure: Double, beforeEnd: Float) {
            work.add(energy, volume: volume, at: fluidCenter, exposure: exposure, coupling: coupling)
            faceMoment += D3(point) * energy
            self.impulse += impulse
            momentum -= D3(normal) * impulse
            direction += D3(normal) * energy
            moment += Double(beforeEnd) * energy
            if energy > strongest { strongest = energy; fallback = normal }
        }

        func result(_ collider: String) -> LiquidBoundaryWork {
            let d = direction.norm
            let normal = d > work.energy * 1e-8 ? V3(direction / d) : fallback
            return LiquidBoundaryWork(collider: collider, energy: work.energy, volume: work.volume,
                                      impulse: impulse, momentum: momentum, point: V3(faceMoment / work.energy), normal: normal,
                                      fluidCenter: work.center, effectiveVolume: work.effectiveVolume ?? work.volume,
                                      coupling: work.coupling, exposure: work.exposure,
                                      offsetSeconds: Game.timeStep - moment / work.energy)
        }
    }
}
