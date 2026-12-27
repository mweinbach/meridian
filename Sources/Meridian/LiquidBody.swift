import Foundation

/// One dynamic collider's velocity solution for the current tank. Contact
/// geometry follows its prescribed sweep, while every parcel sees the
/// impulses already delivered by the preceding parcels and substeps.
struct LiquidBody {
    var body: RigidBody
    var changed = false
    let frame: Basis
    private let center, translation: D3

    init(_ entity: Entity, frame: Basis, tankCenter: D3, shape: ColliderShape? = nil) {
        let rigid = RigidBody(entity, shape: shape)
        body = rigid
        self.frame = frame
        // Subtract the two large translations before adding the local offset.
        center = frame.inverse(entity.position - tankCenter + Basis(entity).rotate(rigid.shape?.center ?? .zero))
        translation = frame.inverse(entity.velocity)
    }

    /// The accepted rigid pose is the end of this tick. Rewind only
    /// its prescribed translation. The child's angular sweep must not
    /// change the reference point of the parent's inertia tensor.
    func arm(at point: V3, beforeEnd remaining: Float) -> D3 {
        D3(point) - center + translation * Double(remaining)
    }
}

/// Inelastic contact between a parcel and an oriented body. Solve for
/// change in parcel speed. The impulse in N·s is this value times its mass.
struct LiquidConstraint {
    let particle, index: Int
    let localNormal: D3
    private let normal, torque, linearGain, angularGain: D3
    private let denominator: Double
    private(set) var accumulated = 0.0
    private(set) var dissipatedPerMass = 0.0
    let obstacle: Int
    let separation: Float

    init(particle: Int, index: Int, axis: V3, arm: D3, mass: Double, target: LiquidBody,
         obstacle: Int, separation: Float) {
        self.obstacle = obstacle
        self.separation = separation
        self.particle = particle
        self.index = index
        // The arm is a difference in tank space, even far from world zero.
        localNormal = D3(axis) / D3(axis).norm
        normal = target.frame.rotate(localNormal)
        torque = target.frame.rotate(arm).crossed(with: normal)
        linearGain = normal * (mass * target.body.inverseMass)
        angularGain = target.body.inverseInertia(torque) * mass
        denominator = 1 + mass * target.body.inverseMass + torque.projected(on: angularGain)
    }

    mutating func solve(_ velocity: inout V3, _ target: inout LiquidBody, speedSquared: Double) -> Double {
        let fluid = D3(velocity), normalSpeed = fluid.projected(on: localNormal)
        let motion = target.body.motion
        let closure = motion.linear.projected(on: normal) + motion.angular.projected(on: torque) - normalSpeed
        // Other contacts may have relieved this one. Release only as much
        // impulse as this row has previously applied. Water cannot pull.
        let change = max(-accumulated, closure / denominator)
        if change == 0 { return 0 }
        // Budget the impulse before applying it. Clipping only the fluid
        // afterwards would create an unbalanced kick from a fast paddle.
        let transverse2 = max(0, fluid.projected(on: fluid) - normalSpeed * normalSpeed)
        let maxNormal = max(0, speedSquared - transverse2).squareRoot()
        let delta = change > 0 ? min(change, max(0, maxNormal - normalSpeed))
                               : max(change, min(0, -maxNormal - normalSpeed))
        if delta == 0 { return 0 }
        let linear = motion.linear - linearGain * delta
        let angular = motion.angular - angularGain * delta
        guard linear.inWorld, angular.inWorld else { return 0 }
        target.body.motion = RigidMotion(linear: linear, angular: angular)
        target.changed = true
        velocity = V3(fluid + localNormal * delta)
        // Signed impulse work. Releasing a constraint in a later
        // iteration subtracts work, rather than counting that hit twice.
        dissipatedPerMass += delta * (closure - 0.5 * denominator * delta)
        accumulated += delta
        return abs(delta) * denominator
    }
}
