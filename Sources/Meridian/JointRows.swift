import Foundation

/// Where a joint stands for two body poses: the separation of its frames
/// along B's axes, and A's twist and swing relative to B. The solver builds
/// its rows from this and reports read the same numbers.
struct JointPose {
    /// From each body's centre to A's frame origin. Equal and opposite
    /// forces at that one point conserve momentum however far a slide extends.
    let ra, armB: D3
    let bx, by, bz, ax: D3
    /// A's frame origin from B's, along B's frame axes, in metres.
    let offset: D3
    /// A's frame in B's.
    let relative: Quaternion
    let twist, swingY, swingZ: Double
    /// Angle between the two twist axes and the unit axis that opens it.
    let swing: Double
    let swingAxis: D3?

    init(_ joint: Joint, positionA: D3, orientationA: Quaternion, positionB: D3, orientationB: Quaternion) {
        let frameA = orientationA * joint.frameA.rotation, frameB = orientationB * joint.frameB.rotation
        ra = orientationA.rotate(joint.frameA.position)
        // Subtract the two centres first, to keep detail far from the origin.
        armB = (positionA - positionB) + ra
        let separation = armB - orientationB.rotate(joint.frameB.position)
        (bx, by, bz) = frameB.axes
        ax = frameA.axes.x
        offset = D3(separation.projected(on: bx), separation.projected(on: by), separation.projected(on: bz))
        let r = frameB.conjugate * frameA
        relative = r
        // The turn about X left after the swing is taken out.
        var angle = 2 * atan2(r.x, r.w)
        if angle > .pi { angle -= 2 * .pi } else if angle < -.pi { angle += 2 * .pi }
        twist = angle
        let x = ax.projected(on: bx), y = ax.projected(on: by), z = ax.projected(on: bz)
        // With the other swing locked the axis stays in one plane, and the
        // angle is good through a half turn. Otherwise it is an elevation.
        swingY = joint.angular[2].motion == .locked ? atan2(-z, x) : asin(max(-1, min(1, -z)))
        swingZ = joint.angular[1].motion == .locked ? atan2(y, x) : asin(max(-1, min(1, y)))
        let opening = bx.crossed(with: ax), sine = opening.norm
        swing = atan2(sine, x)
        swingAxis = sine > 1e-9 ? opening / sine : nil
    }

    func coordinate(_ k: Int) -> Double { k < 3 ? offset[k] : k == 3 ? twist : k == 4 ? swingY : swingZ }

    /// Unit axis about which the relative angular velocity is the rate of an
    /// angular coordinate. A motor turns about A's own axle instead of the
    /// bisector, so that steering a wheel does not change its drive.
    func axis(_ k: Int, driven: Bool = false) -> D3 {
        switch k {
        case 0: return bx
        case 1: return by
        case 2: return bz
        case 3:
            let sum = ax + bx, length = sum.norm
            return driven || length < 1e-6 ? ax : sum / length
        case 4:
            let n = bz.crossed(with: ax), length = n.norm
            return length > 1e-9 ? n / length : by
        default:
            let n = ax.crossed(with: by), length = n.norm
            return length > 1e-9 ? n / length : bz
        }
    }

    /// The largest swing the cone allows in the present direction: an
    /// ellipse whose half-axes are the two swing ranges.
    func coneLimit(_ joint: Joint) -> Double? {
        guard let axis = swingAxis, let y = joint.angular[1].limit?.upper, let z = joint.angular[2].limit?.upper,
              y > 0, z > 0 else { return nil }
        let u = axis.projected(on: by) / y, v = axis.projected(on: bz) / z
        return 1 / (u * u + v * v).squareRoot()
    }

    /// Rotation vector, in B's frame, of the turn from a target orientation to the present one.
    func error(from target: Quaternion) -> D3 { (relative * target.conjugate).rotationVector }
}

/// One scalar row of a joint in the same sequential-impulse solve as
/// contacts. Its speed is `linear · (vA − vB) + angularA · ωA − angularB · ωB`.
struct JointRow {
    let link, slot, i, j: Int
    let linear, angularA, angularB, responseA, responseB: D3
    let massA, massB: Double
    /// Speed change per unit impulse: `free` for the two bodies alone, and
    /// `reduced` with this joint's own locks holding, which is what a stop,
    /// a motor or a spring at the end of a lever really moves. `k` is the
    /// one the iteration steps by: reduced while the locks are solved
    /// together, free while they are iterated, where a longer step diverges.
    let free: Double
    var reduced: Double
    var k: Double
    let turning: Bool
    var bias = 0.0, softness = 0.0
    var lower = -Double.infinity, upper = Double.infinity
    var impulse = 0.0
    /// The load resumed at the start of the slice, when the row is a
    /// reaction that positions are led by. See `MechanismState.lead`.
    var resumed = 0.0
    var leads = true
    /// The row of a motor, which adds speed of its own instead of answering a load.
    var drives = false
    /// A spring, a soft stop or one row of an orientation drive.
    var sprung = false
    /// A spring whose `maxForce` is zero (`Ragdoll.slack`), so it can never push.
    var slack = false
    /// Adds speed of its own, where a lock or a rigid stop only answers.
    var pushes: Bool { drives || sprung }
    /// Position pass: the shift wanted along the row and the bounds on what
    /// has been shifted so far. A row with `projects` false is velocity only.
    var correction = 0.0, shiftLower = -Double.infinity, shiftUpper = Double.infinity
    var displacement = 0.0
    var projects = false
    /// A rigid lock, solved together with the other locks of its island.
    var block = false
    /// One of three rows that share a load kept as a world vector.
    var vector = false
    /// The locks of this row's own joint, and what each gives back per unit
    /// of this row's impulse. Empty for a lock, and for a row whose joint
    /// has none. See `MechanismRows.answer`.
    var held = 0..<0
    var relief = SIMD8<Double>()

    /// Along `axis` through A's frame origin.
    init(link: Int, slot: Int, i: Int, j: Int, _ a: RigidBody, _ b: RigidBody, along axis: D3, _ pose: JointPose) {
        self.init(link: link, slot: slot, i: i, j: j, a, b, linear: axis, angularA: pose.ra.crossed(with: axis),
                  angularB: pose.armB.crossed(with: axis), turning: false)
    }

    /// About `axis`.
    init(link: Int, slot: Int, i: Int, j: Int, _ a: RigidBody, _ b: RigidBody, about axis: D3) {
        self.init(link: link, slot: slot, i: i, j: j, a, b, linear: .zero, angularA: axis, angularB: axis, turning: true)
    }

    private init(link: Int, slot: Int, i: Int, j: Int, _ a: RigidBody, _ b: RigidBody, linear: D3, angularA: D3,
                 angularB: D3, turning: Bool) {
        self.link = link
        self.slot = slot
        self.i = i
        self.j = j
        self.linear = linear
        self.angularA = angularA
        self.angularB = angularB
        self.turning = turning
        massA = a.inverseMass
        massB = b.inverseMass
        responseA = a.inverseInertia(angularA)
        responseB = b.inverseInertia(angularB)
        free = (massA + massB) * linear.projected(on: linear) + angularA.projected(on: responseA) + angularB.projected(on: responseB)
        reduced = free
        k = free
    }

    func speed(_ a: RigidMotion, _ b: RigidMotion) -> Double {
        linear.projected(on: a.linear - b.linear) + angularA.projected(on: a.angular) - angularB.projected(on: b.angular)
    }

    func push(_ delta: Double, _ a: inout RigidMotion, _ b: inout RigidMotion) {
        a.linear += linear * (massA * delta)
        a.angular += responseA * delta
        b.linear -= linear * (massB * delta)
        b.angular -= responseB * delta
    }

    /// The force or torque this row transmits per unit impulse, in world axes.
    var direction: D3 { turning ? angularA : linear }

    /// How one row's unit impulse changes the speed of another: an entry of
    /// J M⁻¹ Jᵀ. Rows that share no moving body are independent.
    func coupling(_ q: JointRow) -> Double {
        var sum = 0.0
        let along = linear.projected(on: q.linear)
        if massA > 0 {
            if i == q.i { sum += massA * along + angularA.projected(on: q.responseA) }
            else if i == q.j { sum -= massA * along + angularA.projected(on: q.responseB) }
        }
        if massB > 0 {
            if j == q.j { sum += massB * along + angularB.projected(on: q.responseB) }
            else if j == q.i { sum -= massB * along + angularB.projected(on: q.responseA) }
        }
        return sum
    }

    mutating func lock(error: Double) {
        correction = -0.92 * error
        projects = true
    }

    /// A stop on one side of a range. Rigid stops are speculative: the row
    /// exists before the stop is reached and lets the axis arrive exactly at
    /// it, so a fast door cannot pass through its limit in one slice. With
    /// `speculativeProjection` (`PhysicsChange.paired`), a rigid stop with
    /// `gap >= 0` also projects in the position pass so another row's shift
    /// cannot roll a resting limb across its stop while leaving non-crossing
    /// shifts untouched. Returns false when the stop cannot be reached in this
    /// slice.
    mutating func limit(_ limit: Joint.Limit, at value: Double, approach: Double, dt: Double,
                        span: SliceSpan? = nil, speculativeProjection: Bool = true) -> Bool {
        if limit.lower == limit.upper {
            lock(error: value - limit.lower)
            return true
        }
        let below = value - limit.lower, above = limit.upper - value
        let low = below <= above, gap = low ? below : above
        if let stiffness = limit.stiffness {
            guard gap < 0, span?.elapsed != 0 else { return false }
            soften(stiffness: stiffness, damping: limit.damping ?? 0, error: low ? gap : -gap, dt: dt, span: span, closing: approach)
            if low { lower = 0 } else { upper = 0 }
            return true
        }
        guard gap <= max(turning ? 0.05 : 0.02, 2 * abs(approach) * dt) else { return false }
        let bounce = limit.restitution ?? 0, margin = max(gap, 0) / dt
        if low {
            lower = 0
            var target = -margin
            if bounce > 0, approach < -0.5, gap + approach * dt < 0 { target = max(target, -bounce * approach) }
            bias = -target
        } else {
            upper = 0
            var target = margin
            if bounce > 0, approach > 0.5, gap - approach * dt < 0 { target = min(target, -bounce * approach) }
            bias = -target
        }
        if gap < 0 {
            projects = true
            correction = low ? -0.92 * gap : 0.92 * gap
            if low { shiftLower = 0 } else { shiftUpper = 0 }
        } else if speculativeProjection {
            projects = true
            correction = low ? -gap : gap
            if low { shiftLower = 0 } else { shiftUpper = 0 }
        }
        return true
    }

    mutating func bound(_ most: Double) {
        lower = -most
        upper = most
    }

    mutating func solve(_ a: inout RigidMotion, _ b: inout RigidMotion) -> Double {
        let next = min(upper, max(lower, impulse - (speed(a, b) + bias + softness * impulse) / (k + softness)))
        let delta = next - impulse
        impulse = next
        push(delta, &a, &b)
        return abs(delta) * k
    }

    mutating func project(_ a: inout RigidMotion, _ b: inout RigidMotion) -> Double {
        let next = min(shiftUpper, max(shiftLower, displacement + (correction - speed(a, b)) / k))
        let delta = next - displacement
        displacement = next
        push(delta, &a, &b)
        return abs(delta) * k
    }
}

