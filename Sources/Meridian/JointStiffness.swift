import Foundation

/// Raises the inertia a jointed body is solved with, for one slice.
///
/// A force held through a lever arm resists the body turning, as the tension
/// in a string resists plucking. That stiffness is `(F · r) − r Fᵀ` for a
/// force F at arm r, and it is in none of the rows: they hold the anchors
/// together and know nothing of what the load does when the body turns. On
/// a light link under a heavy load it makes a vibration far faster than a
/// substep, which a solver that moves first and corrects afterwards turns
/// into a buckling chain and a falling weight.
///
/// The cure is the one an implicit integrator applies: add the stiffness
/// times the substep squared to the inertia. Here the body's moment about
/// each of its own axes is raised only as far as keeps that vibration to
/// a bounded angle per substep, so a body whose loads are in proportion to
/// its inertia is not touched at all, and a pendulum keeps its period. The
/// body itself is changed and not just the joint rows, because contacts
/// solved against a different inertia would never agree with the joints.
struct JointStiffness {
    /// Measurement only. False solves every body with its own inertia.
    var enabled = true
    private(set) var poses: [JointPose] = []
    private var stiffness: [D3] = []
    /// The bodies raised for this slice and the inverse moments they really have.
    private var raised: [(slot: Int, moments: D3)] = []

    /// Largest angle, squared, that the fastest turning mode may advance in a
    /// substep. A chain's modes run to twice the rate of one link's alone.
    static let limit = 0.25

    /// `still` marks the links of mechanisms that are asleep: nothing
    /// solves them, so they keep the pose and the inertia they have.
    mutating func prepare(_ links: [MechanismLink], loads: [[Double]], dead: [Bool], still: [Bool],
                          _ bodies: inout [RigidBody], substep: Double, warm: Bool) {
        if stiffness.count != bodies.count { stiffness = Array(repeating: .zero, count: bodies.count) }
        let fresh = poses.count != links.count
        if fresh { poses.removeAll(keepingCapacity: true) }
        for (index, link) in links.enumerated() where fresh || !still[index] {
            let a = bodies[link.i], b = bodies[link.j]
            let pose = JointPose(link.joint, positionA: a.position, orientationA: a.orientation, positionB: b.position,
                                 orientationB: b.orientation)
            if fresh { poses.append(pose) } else { poses[index] = pose }
        }
        guard enabled, warm else { return }
        var loaded = false
        for (index, link) in links.enumerated() where !dead[index] && !still[index] {
            let pose = poses[index]
            var force = D3.zero
            for (n, slot) in link.slots.enumerated() where slot.axis < 3 && slot.role != .drive {
                force += pose.axis(slot.axis) * loads[index][n]
            }
            guard force != .zero else { continue }
            loaded = true
            for (slot, arm) in [(link.i, pose.ra), (link.j, pose.armB)] where bodies[slot].inverseMass > 0 {
                let basis = bodies[slot].basis, along = force.projected(on: arm)
                func about(_ e: D3) -> Double { abs(along - arm.projected(on: e) * force.projected(on: e)) }
                stiffness[slot] += D3(about(basis.x), about(basis.y), about(basis.z))
            }
        }
        guard loaded else { return }
        let most = Self.limit / (substep * substep)
        for (index, link) in links.enumerated() where !still[index] {
            for slot in [link.i, link.j] where stiffness[slot] != .zero {
                let k = stiffness[slot], own = bodies[slot].inverseMoments
                stiffness[slot] = .zero
                let held = D3(k.x > 0 ? min(own.x, most / k.x) : own.x, k.y > 0 ? min(own.y, most / k.y) : own.y,
                              k.z > 0 ? min(own.z, most / k.z) : own.z)
                guard held != own else { continue }
                raised.append((slot, own))
                bodies[slot].inverseMoments = held
            }
        }
    }

    /// Free flight between slices turns each body with its own inertia.
    mutating func restore(_ bodies: inout [RigidBody]) {
        for (slot, moments) in raised { bodies[slot].inverseMoments = moments }
        raised.removeAll(keepingCapacity: true)
    }
}
