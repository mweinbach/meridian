import Foundation

/// Constrain the distance between two anchors. Anchor offsets are in metres in
/// each body's rotating frame. Omitting b fixes anchorB in Double world space.
public struct DistanceJoint: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable { case rod, rope, spring }
    public var a: String
    public var b: String?
    public var anchorA, anchorB: D3
    public var length: Double
    public var mode: Mode
    public var frequency, dampingRatio: Double
    /// Viscous resistance to rod swing relative to the carrier at B,
    /// measured in N·m·s per radian. Independent of axial spring damping.
    public var swingDamping: Double?
    public var breakForce: Double?
    public var collideConnected: Bool
    public var wireRadius: Float?
    public var wireColor: V3?

    public init(a: String, b: String? = nil, anchorA: D3 = .zero, anchorB: D3 = .zero, length: Double,
                mode: Mode = .rod, frequency: Double = 3, dampingRatio: Double = 0.65,
                breakForce: Double? = nil, collideConnected: Bool = true, wireRadius: Float? = nil, wireColor: V3? = nil,
                swingDamping: Double? = nil) {
        self.a = a
        self.b = b
        self.anchorA = anchorA
        self.anchorB = anchorB
        self.length = length
        self.mode = mode
        self.frequency = frequency
        self.dampingRatio = dampingRatio
        self.swingDamping = swingDamping
        self.breakForce = breakForce
        self.collideConnected = collideConnected
        self.wireRadius = wireRadius
        self.wireColor = wireColor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(a: c.decode(String.self, forKey: .a), b: c.decodeIfPresent(String.self, forKey: .b),
                      anchorA: c.decodeIfPresent(D3.self, forKey: .anchorA) ?? .zero,
                      anchorB: c.decodeIfPresent(D3.self, forKey: .anchorB) ?? .zero,
                      length: c.decode(Double.self, forKey: .length),
                      mode: c.decodeIfPresent(Mode.self, forKey: .mode) ?? .rod,
                      frequency: c.decodeIfPresent(Double.self, forKey: .frequency) ?? 3,
                      dampingRatio: c.decodeIfPresent(Double.self, forKey: .dampingRatio) ?? 0.65,
                      breakForce: c.decodeIfPresent(Double.self, forKey: .breakForce),
                      collideConnected: c.decodeIfPresent(Bool.self, forKey: .collideConnected) ?? true,
                      wireRadius: c.decodeIfPresent(Float.self, forKey: .wireRadius),
                      wireColor: c.decodeIfPresent(V3.self, forKey: .wireColor),
                      swingDamping: c.decodeIfPresent(Double.self, forKey: .swingDamping))
    }

    func validate(_ name: String, in entities: [String: Entity]) throws {
        func fail(_ reason: String) -> SceneError { .invalidSnapshot(reason: "Joint \(name): \(reason)") }
        guard !name.isEmpty, name.count <= 160 else { throw SceneError.invalidSnapshot(reason: "A joint name has 1 to 160 characters") }
        guard a != b else { throw fail("connects \(a) to itself") }
        guard anchorA.inWorld, anchorB.inWorld else { throw fail("anchors must lie within 1e13 m") }
        if let swingDamping {
            guard mode == .rod else { throw fail("swingDamping applies only to a rod") }
            guard (0...1e9).contains(swingDamping) else { throw fail("swingDamping must be 0...1e9") }
        }
        guard wireRadius.map({ (0.0001...1000).contains($0) }) != false else { throw fail("wireRadius must be 0.0001...1000 m") }
        guard wireColor?.validRadiance != false else { throw fail("wireColor must be linear RGB in 0...65504") }
        guard (0.0001...1e9).contains(length) else { throw fail("length is \(length) m; use 0.0001...1e9 m") }
        guard (0.01...60).contains(frequency) else { throw fail("frequency is \(frequency) Hz; use 0.01...60 Hz") }
        guard (0...4).contains(dampingRatio) else { throw fail("dampingRatio is \(dampingRatio); use 0...4") }
        guard breakForce.map({ (0.0001...1e15).contains($0) }) != false else { throw fail("breakForce must be 0.0001...1e15 N") }
        for id in [a, b].compactMap({ $0 }) {
            guard let entity = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist, but joint \(name) connects it") }
            guard entity.collides, entity.body?.kind != .trigger, entity.fracture == nil else {
                throw SceneError.invalidEntity(id, reason: "must be solid or have a body, and not be a trigger or a fracture wall, for joint \(name) to hold it")
            }
        }
        let ownerA = entities[a].flatMap { Physics.dynamicOwner($0, in: entities) }
        let ownerB = b.flatMap { entities[$0] }.flatMap { Physics.dynamicOwner($0, in: entities) }
        // Nil denotes a static endpoint. A constraint between fixtures
        // on one dynamic owner would act against itself.
        guard ownerA != ownerB else {
            throw SceneError.invalidEntity(a, reason: "belongs to the same dynamic body as \(b ?? ""), \(ownerA ?? ""), so joint \(name) would pull that body against itself")
        }
    }
}

extension Game {
    public func setJoint(_ joint: DistanceJoint?, named name: String) throws {
        if let joint {
            guard joints.count < 4096 || joints[name] != nil else {
                throw SceneError.invalidSnapshot(reason: "The scene already has 4096 distance joints; remove one first")
            }
            guard mechanisms.joints[name] == nil, mechanisms.couplings[name] == nil
            else { throw JointError("Joint \(name): a six-axis joint or coupling already has this name") }
            try joint.validate(name, in: entities)
        }
        joints[name] = joint
        jointMeshes[name] = nil
        physicsWorld.forget(joint: name)
        wakePhysics()
    }
}

struct JointLink {
    let name: String
    let joint: DistanceJoint
    let i, j: Int
    /// Position among the links of this tick, for the load it resumes from.
    var row = 0

    /// The velocity of A relative to the rotating carrier at the *same*
    /// point gives the angular velocity times the lever arm. Equal and
    /// opposite impulses there conserve linear and angular momentum.
    func dampSwing(_ bodies: inout [RigidBody], dt: Double) {
        guard let damping = joint.swingDamping, damping > 0 else { return }
        let a = bodies[i], b = bodies[j]
        let ra = a.basis.rotate(joint.anchorA)
        let rb = j == 0 ? D3.zero : b.basis.rotate(joint.anchorB)
        let delta = (a.position - (j == 0 ? joint.anchorB : b.position)) + (ra - rb)
        let length = delta.norm
        guard length > 1e-8 else { return }
        let n = delta / length, arm = rb + delta
        let v = a.motion.velocity(at: ra) - b.motion.velocity(at: arm)
        let tangent = v - n * v.projected(on: n)
        let speed = tangent.norm
        guard speed > 1e-10 else { return }
        let response = AxisResponse(tangent / speed, a, b, ra, arm)
        let impulse = -speed / (response.denominator + length * length / (dt * damping))
        bodies[i].motion.linear += response.axis * (impulse * a.inverseMass)
        bodies[i].motion.angular += response.angularA * impulse
        bodies[j].motion.linear -= response.axis * (impulse * b.inverseMass)
        bodies[j].motion.angular -= response.angularB * impulse
    }
}

/// One scalar row of the same sequential impulse solve as the contact
/// manifold. A rope only pulls. Springs use implicit damping and compliance
/// in effective-mass space, so changing mass doesn't retune their frequency.
struct JointConstraint {
    let link: JointLink
    let ra, rb: D3
    let massA, massB: Double
    let axis: AxisResponse
    let correction, bias, softness: Double
    private var displacement = 0.0
    private(set) var impulse = 0.0
    private let limit, dt, warm: Double
    private(set) var broken = false
    /// Newtons along the axis over this slice, the load to resume from.
    var force: Double { impulse / dt }

    init(_ link: JointLink, _ a: RigidBody, _ b: RigidBody, duration dt: Double, warm: Double = 0) {
        self.link = link
        self.dt = dt
        self.warm = warm
        let joint = link.joint
        limit = (joint.breakForce ?? .infinity) * dt
        ra = a.basis.rotate(joint.anchorA)
        rb = link.j == 0 ? .zero : b.basis.rotate(joint.anchorB)
        let base = link.j == 0 ? joint.anchorB : b.position
        let separation = (a.position - base) + (ra - rb)
        let distance = separation.norm
        let n = distance > 1e-10 ? separation / distance : D3(1, 0, 0)
        massA = a.inverseMass
        massB = b.inverseMass
        axis = AxisResponse(n, a, b, ra, rb)
        let error = distance - joint.length
        if joint.mode == .spring {
            let omega = 2 * Double.pi * joint.frequency
            let stiffness = omega * omega / axis.denominator
            let damping = 2 * joint.dampingRatio * omega / axis.denominator
            softness = 1 / (dt * (damping + dt * stiffness))
            bias = error * dt * stiffness * softness
            correction = 0
        } else {
            softness = 0
            bias = joint.mode == .rope ? min(0, error) / dt : 0
            correction = joint.mode == .rope && error < 0 ? -error : -0.92 * error
        }
    }

    private func push(_ delta: Double, _ a: inout RigidMotion, _ b: inout RigidMotion) {
        a.linear += axis.axis * (massA * delta)
        b.linear -= axis.axis * (massB * delta)
        a.angular += axis.angularA * delta
        b.angular -= axis.angularB * delta
    }

    /// Resume from the tension of the previous solve. A rope still cannot
    /// push, and a resumed load alone never breaks the connection.
    mutating func warmStart(_ a: inout RigidMotion, _ b: inout RigidMotion) {
        var start = warm * dt
        if link.joint.mode == .rope { start = min(0, start) }
        start = max(-limit, min(limit, start))
        guard start != 0 else { return }
        impulse = start
        push(start, &a, &b)
    }

    mutating func solve(_ a: inout RigidMotion, _ b: inout RigidMotion) -> Double {
        if broken { return 0 }
        let relative = a.velocity(at: ra) - b.velocity(at: rb)
        let speed = relative.projected(on: axis.axis)
        var delta = -(speed + bias + softness * impulse) / (axis.denominator + softness)
        if link.joint.mode == .rope { delta = min(-impulse, delta) }
        if abs(impulse + delta) > limit {
            // Transmit only the load the connection can bear. The rest of
            // the body's momentum survives the break.
            delta = copysign(limit, impulse + delta) - impulse
            broken = true
        }
        impulse += delta
        push(delta, &a, &b)
        return abs(delta) * axis.denominator
    }

    mutating func project(_ a: inout RigidMotion, _ b: inout RigidMotion) -> Double {
        guard link.joint.mode != .spring else { return 0 }
        let shift = (a.velocity(at: ra) - b.velocity(at: rb)).projected(on: axis.axis)
        var delta = (correction - shift) / axis.denominator
        if link.joint.mode == .rope { delta = min(-displacement, delta) }
        displacement += delta
        push(delta, &a, &b)
        return abs(delta) * axis.denominator
    }
}
