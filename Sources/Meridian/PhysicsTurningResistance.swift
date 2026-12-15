import Foundation

/// A moment that resists one body turning on another where they touch,
/// about one axis, bounded by the normal load the point carries times a
/// lever arm. Two bodies meet over a small patch and not at a point, and
/// that is where both kinds come from.
///
/// Rolling: the patch deforms and its centre of pressure shifts ahead of
/// the roll, so the load opposes it with that shift as its arm. The axis is
/// the tangent part of the relative spin. A body at rest has no spin to
/// take an axis from, and was given no row at all: on a slope it was set
/// rolling for a slice before anything resisted, and never stood still.
/// Its axis is now the one its loads are about to roll it on.
///
/// Spinning: sliding friction spread over the patch resists a turn about
/// the contact normal, with two thirds of the patch radius as its arm.
/// Nothing resisted that before, and a ball spun in place for ever.
///
/// Either is an implicit angular impulse, so it stops a turn and cannot
/// reverse one.
struct TurningResistance {
    let axis, responseA, responseB: D3
    /// `before` is the turning rate about `axis` when the slice began.
    let inverse, radius, arm, before: Double
    private(set) var impulse = 0.0

    /// `slip` is how fast the two surfaces slide over one another, and
    /// `driven` what the loads of this substep added to that.
    init?(rolling a: RigidBody, _ b: RigidBody, contact: ContactSurface, normal: D3, slip: Double, driven: D3) {
        guard contact.rollingLimit > 0 else { return nil }
        let spin = a.motion.angular - b.motion.angular
        let tangent = spin - normal * spin.projected(on: normal)
        let rate = tangent.norm
        radius = contact.rollingRadius
        if rate * radius > max(1e-9, slip) {
            before = rate
            axis = tangent / rate
            arm = contact.rollingLimit * (1 - slip / (before * radius))
        } else {
            // Standing still: nothing moves here but what the loads just added.
            let pull = driven - normal * driven.projected(on: normal), size = pull.norm
            guard contact.holdsStill, size > 0, slip <= size * (1 + 1e-6) else { return nil }
            before = 0
            axis = normal.crossed(with: pull) / size
            arm = contact.rollingLimit
        }
        responseA = a.inverseInertia(axis)
        responseB = b.inverseInertia(axis)
        inverse = axis.projected(on: responseA + responseB)
        guard inverse > 0 else { return nil }
    }

    /// The same by the travel of the point of contact, which is what rolls.
    /// `slide` is the velocity at which a's surface slides over b's in the
    /// contact plane, and `driven` what the loads of this substep added to
    /// it. That part is a load and not a motion: friction is about to take
    /// it back, and counted as sliding it left a ball that crept down a
    /// slope almost unresisted, so the slide is taken without it. See
    /// `RollingPatch`.
    init?(travelling a: RigidBody, _ b: RigidBody, contact: ContactSurface, normal: D3, slide: D3, driven: D3) {
        guard contact.rollingLimit > 0 else { return nil }
        let spin = a.motion.angular - b.motion.angular
        radius = contact.rollingRadius
        var pull = driven - normal * driven.projected(on: normal), slip = slide - pull
        var travel = slip * contact.lean + spin.crossed(with: normal) * radius, pushed = slide
        if let track = contact.track {
            travel = track * travel.projected(on: track)
            slip = track * slip.projected(on: track)
            pull = track * pull.projected(on: track)
            pushed = track * slide.projected(on: track)
        }
        let speed = travel.norm, sliding = slip.norm, size = pull.norm
        // Nothing slides here but what the loads just added.
        let still = pushed.norm <= size * (1 + 1e-6)
        // With `held`: a point that travels slower than one substep of the
        // loads would carry it is starting from rest. The travel it has left
        // is too little to be a direction, and the loads' is the one to hold.
        let starting = contact.catches && contact.holdsStill && size > 0 && speed <= size && still
        if 2 * speed > max(2e-9, sliding) && !starting {
            axis = normal.crossed(with: travel) / speed
            before = spin.projected(on: axis)
            arm = contact.rollingLimit * (1 - sliding / (2 * speed))
        } else {
            // Standing still: nothing moves here but what the loads just added.
            guard contact.holdsStill, size > 0, still else { return nil }
            before = 0
            axis = normal.crossed(with: pull) / size
            arm = contact.rollingLimit
        }
        responseA = a.inverseInertia(axis)
        responseB = b.inverseInertia(axis)
        inverse = axis.projected(on: responseA + responseB)
        guard inverse > 0 else { return nil }
    }

    init?(spinning a: RigidBody, _ b: RigidBody, contact: ContactSurface, normal: D3) {
        guard contact.spinLimit > 0 else { return nil }
        axis = normal
        radius = contact.rollingRadius
        arm = contact.spinLimit
        before = normal.projected(on: a.motion.angular - b.motion.angular)
        responseA = a.inverseInertia(axis)
        responseB = b.inverseInertia(axis)
        inverse = axis.projected(on: responseA + responseB)
        guard inverse > 0 else { return nil }
    }

    /// Resume from the moment carried last time, about the present axis and
    /// within the present bound.
    mutating func begin(_ a: inout RigidMotion, _ b: inout RigidMotion, _ moment: D3, load: Double) {
        impulse = min(arm * load, max(-arm * load, moment.projected(on: axis)))
        a.angular += responseA * impulse
        b.angular -= responseB * impulse
    }

    mutating func solve(_ a: inout RigidMotion, _ b: inout RigidMotion, load: Double) -> Double {
        let speed = axis.projected(on: a.angular - b.angular)
        let next = min(arm * load, max(-arm * load, impulse - speed / inverse))
        let delta = next - impulse
        impulse = next
        a.angular += responseA * delta
        b.angular -= responseB * delta
        return abs(delta) * inverse * radius
    }

    /// Joules taken out: the moment times the mean turning rate of the slice.
    func work(_ a: RigidMotion, _ b: RigidMotion) -> Double {
        -0.5 * impulse * (before + axis.projected(on: a.angular - b.angular))
    }
}
