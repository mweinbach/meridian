import Foundation

/// Velocity response to one unit of impulse along an axis. Inverting mass in
/// principal coordinates avoids constructing or inverting world-space matrices.
struct AxisResponse {
    let axis, angularA, angularB: D3
    let denominator: Double

    init(_ axis: D3, _ a: RigidBody, _ b: RigidBody, _ ra: D3, _ rb: D3) {
        self.axis = axis
        let x = ra.crossed(with: axis), y = rb.crossed(with: axis)
        angularA = a.inverseInertia(x)
        angularB = b.inverseInertia(y)
        denominator = a.inverseMass + b.inverseMass + x.projected(on: angularA) + y.projected(on: angularB)
    }
}

/// Opposing torques act about the tangent axis of the relative spin.
/// The same accumulated normal load that bounds friction bounds this
/// rolling moment. An implicit angular impulse cannot reverse the roll.
private struct RollingResistance {
    let axis, responseA, responseB: D3
    let inverse, radius, arm, before: Double
    private(set) var impulse = 0.0

    init?(_ a: RigidBody, _ b: RigidBody, contact: ContactSurface, normal: D3, slip: Double) {
        guard contact.rollingLimit > 0 else { return nil }
        let spin = a.motion.angular - b.motion.angular
        let tangent = spin - normal * spin.projected(on: normal)
        before = tangent.norm
        radius = contact.rollingRadius
        guard before * radius > max(1e-9, slip) else { return nil }
        axis = tangent / before
        responseA = a.inverseInertia(axis)
        responseB = b.inverseInertia(axis)
        inverse = axis.projected(on: responseA + responseB)
        guard inverse > 0 else { return nil }
        arm = contact.rollingLimit * (1 - slip / (before * radius))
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
}

struct PhysicsConstraint {
    /// The unit generalized impulse of a broad hit is the sum of all
    /// loaded rows divided by their total normal impulse. Evaluate its
    /// mobility on both rigid bodies before they change pose.
    struct PatchLoad {
        var total = 0.0
        var linear = D3.zero, angularA = D3.zero, angularB = D3.zero

        func mass(_ a: RigidBody, _ b: RigidBody) -> Float {
            let translation = (a.inverseMass + b.inverseMass) * linear.projected(on: linear)
            let rotation = angularA.projected(on: a.inverseInertia(angularA))
                         + angularB.projected(on: b.inverseInertia(angularB))
            return Float(total * total / (translation + rotation))
        }
    }

    let i, j, report: Int
    /// Manifold key of the two shapes, which may be fixtures of i and j.
    let shapes: UInt64
    let point: D3
    private let feature: ContactFeature
    private let warm: ContactLoad?
    /// The approach is no faster than the loads driving it: support, not a blow.
    private let steady: Bool
    private let localA: V3
    private let localB: V3?
    private let ra, rb: D3
    private let massA, massB: Double
    private let normal, u, v: AxisResponse
    private let friction, bounce, correction, supportSpeed: Double
    private let tangentMass: D3
    private let incident: D3
    private let incoming: V3
    private let water: FluidContact?
    private let wetness: Float
    private var rolling: RollingResistance?
    private var displacement = 0.0, slide = SIMD2<Double>.zero
    private(set) var impulse = 0.0
    /// Whether the row can move each of its bodies. One that cannot be
    /// moved is read by the solve and never written.
    var movesA: Bool { massA > 0 }
    var movesB: Bool { massB > 0 }

    init(_ i: Int, _ j: Int, report: Int, a: RigidBody, b: RigidBody, hit: PhysicsHit,
         point: D3, surface: ContactSurface, localA: V3, localB: V3?, duration: Double,
         shapes: UInt64 = 0, warm: ContactLoad? = nil, holds: Bool = true) {
        self.i = i
        self.j = j
        self.report = report
        self.shapes = shapes
        self.warm = warm
        feature = hit.feature
        self.point = point
        self.localA = localA
        self.localB = localB
        ra = hit.arm
        rb = j == 0 ? .zero : (a.position - b.position) + hit.arm
        massA = a.inverseMass
        massB = b.inverseMass
        let n = hit.normal
        normal = AxisResponse(n, a, b, ra, rb)
        let va = a.motion.velocity(at: ra), vb = b.motion.velocity(at: rb)
        incident = va - vb
        let pair = surface.pair
        water = surface.water
        wetness = surface.wetness
        let speed = incident.projected(on: n)
        let slop = min(0.00001, min(a.half.min(), b.half.min()) * 0.01)
        // Reconstruct the normal gap at the start of this swept slice.
        // A fall across a real gap can strike even within the first slice.
        // Sustained loads include buoyancy, drag and the induced torque.
        let driven = a.external.velocity(at: ra) - b.external.velocity(at: rb)
        let bias = max(0, -driven.projected(on: n))
        // A resting body is put back where the slice found it, so it may
        // rest a hair clear of the surface: by no more than its loads
        // carry it in the slice, which is how it came to touch, and no
        // farther than a fall that lands slower than a tenth of a metre a
        // second. Across a wider gap it strikes.
        let clear = holds && bias > 0 ? min(bias * duration, 0.005 * duration / bias) : 0
        let touching = hit.depth + speed * duration >= -slop - clear
        // A nearby CCD split can be arbitrarily short. Use the fixed
        // clock for the noise floor so that it cannot mask a real blow.
        supportSpeed = touching ? bias + slop / Game.timeStep : 1e-6
        steady = -speed <= supportSpeed
        let other = j == 0 ? a.material : b.material
        let restitution = pair?.restitution ?? Double(min(a.material.restitution, other.restitution))
        bounce = speed < -max(0.5, supportSpeed) ? -speed * restitution : 0
        friction = pair?.friction ?? Double(a.material.friction * other.friction).squareRoot()
        if surface.rollingLimit > 0 {
            rolling = RollingResistance(a, b, contact: surface, normal: n, slip: (incident - speed * n).norm)
        }
        // A no-slip rolling patch is stationary relative to the bed while
        // the sphere's center continues sweeping through the liquid.
        let av = rolling == nil ? va : a.motion.linear
        let bv = rolling == nil ? vb : b.motion.linear
        incoming = V3(av.projected(on: av) >= bv.projected(on: bv) ? av : bv)
        // A nearly touching vertex can support the face, but must still allow
        // the position solve to close the gap while levelling the manifold.
        correction = (hit.depth - slop) * 0.85

        let tangent = abs(n.x) > 0.7 ? D3(n.y, -n.x, 0) : D3(0, n.z, -n.y)
        let t = tangent / tangent.norm
        u = AxisResponse(t, a, b, ra, rb)
        v = AxisResponse(n.crossed(with: t), a, b, ra, rb)
        let coupling = ra.crossed(with: v.axis).projected(on: u.angularA)
            + rb.crossed(with: v.axis).projected(on: u.angularB)
        let determinant = u.denominator * v.denominator - coupling * coupling
        tangentMass = D3(v.denominator, -coupling, u.denominator) / max(determinant, (massA + massB) * (massA + massB))
    }

    /// Work is the final accumulated impulse dotted with the mean contact
    /// velocity across the solve. Measuring once here avoids counting the
    /// same energy on every iteration or when a friction row is relaxed.
    func accumulate(in contact: inout Contact, a: RigidMotion, b: RigidMotion, load: inout PatchLoad) {
        let total = Double(contact.impulse) + impulse
        contact.point += (point - contact.point) * (impulse / total)
        let weight = Float(impulse / total)
        contact.addSurface(wetness: wetness, water: water, weight: weight)
        contact.localPointA = contact.localPointA.map { $0 + (localA - $0) * weight } ?? localA
        if let localB { contact.localPointB = contact.localPointB.map { $0 + (localB - $0) * weight } ?? localB }
        contact.impulse = Float(total)
        let after = a.velocity(at: ra) - b.velocity(at: rb)
        let closing = max(0, -incident.projected(on: normal.axis))
        let tangent = hypot(incident.projected(on: u.axis), incident.projected(on: v.axis))
        let roll = (rolling?.before ?? 0) * (rolling?.radius ?? 0)
        if contact.incidentVelocity == nil ||
            (closing > supportSpeed && closing > Double(contact.closingSpeed)) ||
            (contact.closingSpeed == 0 && max(tangent, roll) > Double(max(contact.tangentSpeed, contact.rollingSpeed))) {
            contact.incidentVelocity = incoming
            contact.normal = V3(normal.axis)
        }
        contact.tangentSpeed = max(contact.tangentSpeed, Float(tangent))
        if closing > supportSpeed && closing > Double(contact.closingSpeed) {
            contact.closingSpeed = Float(closing)
            contact.effectiveMass = Float(1 / normal.denominator)
        } else if contact.effectiveMass == 0 {
            contact.effectiveMass = Float(1 / normal.denominator)
        }
        let normalLoss = -0.5 * impulse * normal.axis.projected(on: incident + after)
        if closing > supportSpeed {
            contact.impactImpulse += Float(impulse)
            let p = impulse * normal.axis
            load.total += impulse
            load.linear += p
            load.angularA += ra.crossed(with: p)
            load.angularB += rb.crossed(with: p)
        }
        if closing > supportSpeed || normalLoss < 0 {
            contact.impactEnergy += Float(normalLoss)
        }
        let drag = u.axis * slide.x + v.axis * slide.y
        contact.frictionWork += Float(-0.5 * drag.projected(on: incident + after))
        if let rolling, rolling.impulse != 0 {
            let final = rolling.axis.projected(on: a.angular - b.angular)
            contact.rollingWork += Float(-0.5 * rolling.impulse * (rolling.before + final))
            contact.rollingSpeed = max(contact.rollingSpeed, Float(roll))
        }
    }

    private func push(_ delta: Double, _ a: inout RigidMotion, _ b: inout RigidMotion) {
        let force = normal.axis * delta
        a.linear += force * massA
        b.linear -= force * massB
        a.angular += normal.angularA * delta
        b.angular -= normal.angularB * delta
    }

    /// Start the solve from the load this point carried last time instead of
    /// from zero. In a resting stack that is already the answer, and each
    /// iteration only corrects what changed. Friction and rolling resume in
    /// world axes and are clamped to the cone of the resumed normal load.
    mutating func warmStart(_ a: inout RigidMotion, _ b: inout RigidMotion, duration: Double) {
        guard let warm, warm.normal > 0 else { return }
        impulse = warm.normal * duration
        push(impulse, &a, &b)
        rolling?.begin(&a, &b, warm.rolling * duration, load: impulse)
        guard friction > 0, warm.friction != .zero else { return }
        var next = SIMD2(warm.friction.projected(on: u.axis), warm.friction.projected(on: v.axis)) * duration
        let limit = friction * impulse
        let squared = (next * next).sum()
        if squared > limit * limit { next *= limit / squared.squareRoot() }
        slide = next
        let drag = u.axis * next.x + v.axis * next.y
        a.linear += drag * massA
        b.linear -= drag * massB
        a.angular += u.angularA * next.x + v.angularA * next.y
        b.angular -= u.angularB * next.x + v.angularB * next.y
    }

    /// The sustained load to resume from. A blow, or a slice that continuous
    /// collision cut short, measures an impulse and not the steady force, so
    /// it may not raise the estimate. It may lower it: when the solver took
    /// back part of what was resumed, the point no longer bears that much,
    /// and resuming the old figure again would push the bodies apart.
    func load(over duration: Double, sustained: Bool) -> ContactLoad? {
        guard impulse > 0 else { return nil }
        let scale = 1 / duration
        if !(steady && sustained) {
            guard let warm else { return nil }
            if impulse * scale >= warm.normal { return warm }
        }
        return ContactLoad(feature: feature, normal: impulse * scale,
                           friction: (u.axis * slide.x + v.axis * slide.y) * scale,
                           rolling: rolling.map { $0.axis * ($0.impulse * scale) } ?? .zero)
    }

    /// Sequential impulses with unilateral normal constraints. Project the total
    /// two-dimensional friction impulse onto the Coulomb disk, not a square.
    mutating func solve(_ a: inout RigidMotion, _ b: inout RigidMotion) -> Double {
        let velocity = a.velocity(at: ra) - b.velocity(at: rb)
        let speed = velocity.projected(on: normal.axis)
        let change = max(-impulse, (bounce - speed) / normal.denominator)
        impulse += change
        push(change, &a, &b)
        var error = abs(change) * normal.denominator
        if let angular = rolling?.solve(&a, &b, load: impulse) { error = max(error, angular) }
        if friction == 0 || (impulse == 0 && slide == .zero) { return error }
        let relative = a.velocity(at: ra) - b.velocity(at: rb)
        let x = relative.projected(on: u.axis), y = relative.projected(on: v.axis)
        var next = slide - SIMD2(tangentMass.x * x + tangentMass.y * y, tangentMass.y * x + tangentMass.z * y)
        let limit = friction * impulse
        let squared = (next * next).sum()
        if squared > limit * limit { next *= limit / squared.squareRoot() }
        let delta = next - slide
        slide = next
        let drag = u.axis * delta.x + v.axis * delta.y
        a.linear += drag * massA
        b.linear -= drag * massB
        a.angular += u.angularA * delta.x + v.angularA * delta.y
        b.angular -= u.angularB * delta.x + v.angularB * delta.y
        return max(error, abs(delta.x) * u.denominator, abs(delta.y) * v.denominator)
    }

    /// A separate position solve prevents an edit that embeds a body in a wall
    /// or terrain from injecting the depenetration energy into its next flight.
    mutating func project(_ a: inout RigidMotion, _ b: inout RigidMotion) -> Double {
        let shift = (a.velocity(at: ra) - b.velocity(at: rb)).projected(on: normal.axis)
        let change = max(-displacement, (correction - shift) / normal.denominator)
        displacement += change
        push(change, &a, &b)
        return abs(change) * normal.denominator
    }
}

extension Contact {
    /// Blend by resolved load, including all substeps. Dry rows dilute
    /// coverage but cannot reduce the pressure at a nearby submerged row.
    mutating func addSurface(wetness row: Float, water sample: FluidContact?, weight: Float) {
        let old = wetness ?? 0
        wetness = old + (row - old) * weight
        guard sample != nil || water != nil else { return }
        let prior = submergedFraction ?? 0
        let covered = prior + ((sample == nil ? 0 : 1) - prior) * weight
        submergedFraction = covered
        guard let sample else { return }
        guard let previous = water, covered > 0 else { water = sample; return }
        let t = weight / covered
        // Never create a fictitious liquid by mixing different domains.
        guard previous.kind == sample.kind, previous.entity == sample.entity else {
            if t > 0.5 { water = sample }
            return
        }
        water = FluidContact(kind: sample.kind, entity: sample.entity,
            depth: previous.depth + (sample.depth - previous.depth) * t,
            velocity: previous.velocity + (sample.velocity - previous.velocity) * t,
            density: sample.density, gravity: sample.gravity, surfaceTension: sample.surfaceTension,
            dynamicViscosity: sample.dynamicViscosity)
    }

    /// One row can give energy back to another during a coupled solve.
    /// Keep positive source weights, but only spend the net physical loss.
    mutating func finishWork() {
        guard impactEnergy < 0 || frictionWork < 0 || rollingWork < 0 else { return }
        let net = max(0, impactEnergy + frictionWork + rollingWork)
        let positive = max(0, impactEnergy) + max(0, frictionWork) + max(0, rollingWork)
        let factor = positive > 0 ? net / positive : 0
        impactEnergy = max(0, impactEnergy) * factor
        frictionWork = max(0, frictionWork) * factor
        rollingWork = max(0, rollingWork) * factor
    }
}
