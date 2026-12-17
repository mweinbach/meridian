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
    /// Closing speed (m/s) at or above which a contact counts as a blow: it may
    /// bounce when restitution is set, and may not raise a kept warm-start load.
    static let blowSpeed = 0.5

    /// The approach is no faster than the loads driving it: support, not a blow.
    private let steady: Bool
    /// Already touching at the start of the slice (under each body's own normal
    /// drive, so equal-gravity dynamic pairs keep their floor-like clearance)
    /// and closing slower than `blowSpeed`. Used by `PhysicsChange.carried` to
    /// retain a warm-start load only when the velocity solve leaves closing speed.
    private let mayCarry: Bool
    private let carryNoise: Double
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
    private var rolling, twist: TurningResistance?
    /// With `shared`: the moment against spin is bounded by what the
    /// friction against sliding leaves of the point's budget.
    private let shares: Bool
    private var displacement = 0.0, slide = SIMD2<Double>.zero
    private(set) var impulse = 0.0
    /// Whether the row can move each of its bodies. One that cannot be
    /// moved is read by the solve and never written.
    var movesA: Bool { massA > 0 }
    var movesB: Bool { massB > 0 }

    init(_ i: Int, _ j: Int, report: Int, a: RigidBody, b: RigidBody, hit: PhysicsHit,
         point: D3, surface: ContactSurface, localA: V3, localB: V3?, duration: Double,
         shapes: UInt64 = 0, warm: ContactLoad? = nil, holds: Bool = true, face: Bool = false,
         stacked: Bool = true) {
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
        let noise = slop / Game.timeStep
        supportSpeed = touching ? bias + noise : 1e-6
        steady = -speed <= supportSpeed
        // Between two dynamic bodies in the same gravity, `driven` cancels to
        // zero even when they rest on each other; use each body's own inward
        // normal drive for the start-of-slice clearance so `carried` keeps
        // already-touching dynamic-dynamic contacts while rejecting gap drops.
        let drive = max(bias, max(0, -a.external.velocity(at: ra).projected(on: n)),
                        max(0, b.external.velocity(at: rb).projected(on: n)))
        let carryClear = holds && drive > 0 ? min(drive * duration, 0.005 * duration / drive) : 0
        mayCarry = hit.depth + speed * duration >= -slop - carryClear && -speed < Self.blowSpeed
        // A flat face patch (with a centroid `meanSupport` row across 3+ corners)
        // shares its weight across redundant rows. When a stack rocks, keeping a
        // corner or re-impact row on a sub-slop-per-slice residual ratchets the
        // tilt from side to side. Require a residual closing past `slop` within
        // the slice itself (`slop / duration`), while keeping the per-tick floor
        // (`slop / Game.timeStep`) for single-point and edge contacts.
        carryNoise = face ? (duration > 0 ? max(noise, slop / duration) : .infinity) : noise
        let other = j == 0 ? a.material : b.material
        let restitution = pair?.restitution ?? Double(min(a.material.restitution, other.restitution))
        // Clipped flat face patches keep up to 8 corners down to `-margin`
        // (`depth < 0`) plus a centroid `meanSupport` row averaging their
        // depths. `correction` already allows the position pass to close those
        // gaps; match it in the velocity pass with the speculative target
        // `depth / duration` for already-touching, slow-closing rows
        // (`mayCarry`) so hovering corners and the centroid cannot catch a
        // tilting face in mid-air and pry the touching corner off. Apply it to
        // every `ContactPatch.general` flat face patch (`a.shape != nil ||
        // b.shape != nil`) and to primitive box-box flat face patches on coarse
        // slices where `clear` / `carryClear` saturates (`drive * drive >
        // 0.005`, i.e. 1 and 2 substeps under standard gravity). Fast blows
        // keep restitution, gap-crossing landings stay untouched, and
        // default-substep `BoxTest` / 2-point patches stay on `0` (where
        // speculative bias reduced `carried` warm-start retention on `pile` and
        // `ragdolls` and lowered damping on `bridge`).
        if speed < -max(Self.blowSpeed, supportSpeed) {
            bounce = -speed * restitution
        } else if stacked && mayCarry && face && (a.shape != nil || b.shape != nil || drive * drive > 0.005)
            && hit.depth < 0 && duration > 0 {
            bounce = hit.depth / duration
        } else {
            bounce = 0
        }
        friction = pair?.friction ?? Double(a.material.friction * other.friction).squareRoot()
        if surface.rollingLimit > 0 {
            let slide = incident - speed * n
            rolling = surface.travels
                ? TurningResistance(travelling: a, b, contact: surface, normal: n, slide: slide, driven: driven)
                : TurningResistance(rolling: a, b, contact: surface, normal: n, slip: slide.norm, driven: driven)
        }
        if surface.spinLimit > 0 { twist = TurningResistance(spinning: a, b, contact: surface, normal: n) }
        shares = surface.shares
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
    func accumulate(in contact: inout Contact, a: RigidMotion, b: RigidMotion, load: inout PatchLoad,
                    thrust: inout D3) {
        thrust += normal.axis * impulse + u.axis * slide.x + v.axis * slide.y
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
            contact.rollingWork += Float(rolling.work(a, b))
            contact.rollingSpeed = max(contact.rollingSpeed, Float(roll))
        }
        if let twist, twist.impulse != 0 { contact.rollingWork += Float(twist.work(a, b)) }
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
        twist?.begin(&a, &b, warm.rolling * duration, load: impulse)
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

    /// The sustained load to resume from. A slice that continuous collision
    /// cut short, or a real blow (closing at or above `blowSpeed`), measures
    /// an impulse and not the steady force, so it may not raise the estimate.
    /// With `carry` (`PhysicsChange.carried`), an already-touching sustained
    /// contact closing below `blowSpeed` also keeps its load when the velocity
    /// solve still leaves closing speed past `slop / Game.timeStep` (or past
    /// `slop / duration` on a flat face patch with a centroid `meanSupport`
    /// row, so redundant corners cannot ratchet a rocking stack), so a contact
    /// loaded across a joint or mass ratio cannot stay trapped in a cold start
    /// while converged contacts keep the `steady` rule.
    /// It may always lower the estimate: when the solver took back part of what
    /// was resumed, the point no longer bears that much, and resuming the old
    /// figure again would push the bodies apart.
    func load(over duration: Double, sustained: Bool, a: RigidMotion = RigidMotion(), b: RigidMotion = RigidMotion(),
              carry: Bool = true) -> ContactLoad? {
        guard impulse > 0 else { return nil }
        let scale = 1 / duration
        let keep = sustained && (steady || (carry && mayCarry
            && (a.velocity(at: ra) - b.velocity(at: rb)).projected(on: normal.axis) < -carryNoise))
        if !keep {
            guard let warm else { return nil }
            if impulse * scale >= warm.normal { return warm }
        }
        // One moment in world axes: rolling about a tangent, spin about the normal.
        var moment = rolling.map { $0.axis * ($0.impulse * scale) } ?? .zero
        if let twist { moment += twist.axis * (twist.impulse * scale) }
        return ContactLoad(feature: feature, normal: impulse * scale,
                           friction: (u.axis * slide.x + v.axis * slide.y) * scale, rolling: moment)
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
        // One patch has one budget of friction. A corner sliding with the
        // whole of it has none left to resist spin: so the bound against
        // spin is the load less what the slide already takes, on the
        // circle (slide / μN)² + (spin / arm N)² ≤ 1.
        var turning = impulse
        if shares, friction > 0 {
            let budget = friction * impulse
            turning = max(0, budget * budget - (slide * slide).sum()).squareRoot() / friction
        }
        if let angular = twist?.solve(&a, &b, load: turning) { error = max(error, angular) }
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
