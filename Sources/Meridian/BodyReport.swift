import Foundation

/// Angular momentum is about the center of mass, in world axes. Energy
/// is in joules, with zero potential at the world's Y = 0 datum.
public struct BodyReport: Encodable, Sendable {
    public let tick: Int
    public let position, velocity, angularVelocity: D3
    public let mass: Double
    public let principalInertia: D3
    public let momentum, angularMomentum: D3
    public let kineticEnergy, potentialEnergy: Double
    public let sleeping: Bool
    public let water: WaterLoad?
    /// Joules lost by drag during the last accepted tick. The viscous
    /// share heats the liquid and never excites a second pressure source.
    public let hydraulicWork, viscousHeat, waveWork: Double?
    /// World position of the centre of mass when the collider puts it
    /// somewhere other than the entity's origin: a hull or a decomposition
    /// of an off-centre mesh. Absent otherwise.
    public var centerOfMass: D3? = nil
    /// What resists the body rolling and spinning on each collider it
    /// touches. Absent when it touches nothing it could roll on.
    public var turning: [TurningReport]? = nil
    /// True when a motor, a spring or a soft stop pushes the mechanism the
    /// body belongs to, so that the position pass bounds how far it is
    /// turned. Absent otherwise.
    public var driven: Bool? = nil
}

extension Game {
    public func bodyReport(_ id: String) -> BodyReport? {
        guard let entity = worldEntity(id), entity.body?.kind == .dynamic else { return nil }
        let body = rigidBody(entity), mass = Double(body.material.mass)
        let spin = body.motion.angular
        let angularMomentum = body.basis.rotate(body.basis.inverse(spin) / body.inverseMoments)
        let kinetic = (mass * entity.velocity.projected(on: entity.velocity) + spin.projected(on: angularMomentum)) / 2
        let potential = mass * physics.gravity * Double(body.material.gravity) * body.position.y
        let report=liveOcean?.field3D?.report
        let work=report?.bodies[id] != nil ? report?.impacts.reduce(0.0) { $0+($1.body==id ? $1.joules:0) } : nil
        var summary = BodyReport(tick: tick, position: entity.position, velocity: entity.velocity, angularVelocity: spin,
                          mass: mass, principalInertia: 1 / body.inverseMoments,
                          momentum: entity.velocity * mass, angularMomentum: angularMomentum,
                          kineticEnergy: kinetic, potentialEnergy: potential, sleeping: physicsRest.sleeping(id),
                          water: waterLoad(id), hydraulicWork: work ?? dragWork[id]?.energy, viscousHeat: dragWork[id]?.viscousHeat,
                          waveWork: dragWork[id]?.waveWork)
        if body.shape?.center ?? .zero != .zero { summary.centerOfMass = body.position }
        let turning = turningReports(id)
        if !turning.isEmpty { summary.turning = turning }
        if drivenByMotor(id) { summary.driven = true }
        return summary
    }
}
