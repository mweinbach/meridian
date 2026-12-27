import Foundation

/// A skinned actor's skeleton as rigid bodies joined by six-axis joints,
/// filed under the actor's entity id. Each bone is an ordinary hidden
/// collider and each link an ordinary `Joint`, so everything that reads or
/// edits bodies and joints applies. The ragdoll adds what ties them to the
/// skeleton: which body carries which skeleton joint, and how far the
/// simulation, not the animation, decides the pose.
public struct Ragdoll: Codable, Equatable, Sendable {
    /// What moves a bone while the ragdoll's weight is above zero.
    /// `animated` keeps its body on the clip, pushing what it meets;
    /// `powered` simulates it with a drive towards the clip's pose relative
    /// to its parent; `limp` simulates it with no drive at all.
    public enum Mode: String, Codable, Sendable, CaseIterable { case animated, powered, limp }

    public struct Bone: Codable, Equatable, Sendable {
        /// Skeleton joint, by its name in the model.
        public var joint: String
        /// Entity id of the collider that stands for it.
        public var body: String
        /// The six-axis joint to its parent bone. The root has none.
        public var link: String?
        /// The skeleton joint's frame in the body's own axes, in metres.
        public var offset: Joint.Frame
        /// Overrides the ragdoll's mode for this bone.
        public var mode: Mode?

        public init(joint: String, body: String, link: String? = nil, offset: Joint.Frame = .identity, mode: Mode? = nil) {
            self.joint = joint
            self.body = body
            self.link = link
            self.offset = offset
            self.mode = mode
        }
    }

    /// Curves in ticks of one clock. A keyed value replaces the stored one.
    public struct Keys: Codable, Equatable, Sendable {
        public var weight, power: Curve?

        public init(weight: Curve? = nil, power: Curve? = nil) {
            self.weight = weight
            self.power = power
        }

        var isEmpty: Bool { weight == nil && power == nil }
    }

    /// Parent before child. The first bone is the root.
    public var bones: [Bone]
    /// 0 shows the animation and carries every body along it; 1 shows the
    /// simulation. In between the bodies simulate and the visible skeleton
    /// is blended, which is how a fallen character returns to a clip.
    public var weight: Double
    /// Strength of the drives on powered bones, 0...1.
    public var power: Double
    public var mode: Mode
    /// Drive of a powered bone at full power. A frequency is relative to
    /// everything the joint moves: the limb beyond it against the rest of
    /// the body. `maxForce` is its torque limit in N·m.
    public var drive: Joint.Spring
    /// While the weight is 1 the actor entity follows a simulated root bone, so the
    /// clip that takes over plays where the body came to rest.
    public var follow: Bool
    /// Height of the actor's origin above the lowest point of its skin at
    /// rest. A following actor stands that far above the lowest body.
    public var ground: Double
    /// Keys by clock: "" is the world clock, any other name a sequence.
    public var keys: [String: Keys]?
    /// Opt in to supported balance and physical get-ups. Nil keeps passive simulation.
    public var balance: Balance?
    /// A world-space impulse to deliver once the named bone is released.
    public var hit: Hit?
    /// Solver feedback and phase clocks travel with snapshots and timeline seeks.
    public internal(set) var controller: BalanceState?

    public static let defaultDrive = Joint.Spring(frequency: 5, dampingRatio: 1)

    public init(bones: [Bone], weight: Double = 0, power: Double = 1, mode: Mode = .powered,
                drive: Joint.Spring = Ragdoll.defaultDrive, follow: Bool = true, ground: Double = 0,
                keys: [String: Keys]? = nil, balance: Balance? = nil) {
        self.bones = bones
        self.weight = weight
        self.power = power
        self.mode = mode
        self.drive = drive
        self.follow = follow
        self.ground = ground
        self.keys = keys
        self.balance = balance
    }

    private enum CodingKeys: String, CodingKey {
        case bones, weight, power, mode, drive, follow, ground, keys, balance, hit, controller
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(bones: c.decode([Bone].self, forKey: .bones),
                      weight: c.decodeIfPresent(Double.self, forKey: .weight) ?? 0,
                      power: c.decodeIfPresent(Double.self, forKey: .power) ?? 1,
                      mode: c.decodeIfPresent(Mode.self, forKey: .mode) ?? .powered,
                      drive: c.decodeIfPresent(Joint.Spring.self, forKey: .drive) ?? Ragdoll.defaultDrive,
                      follow: c.decodeIfPresent(Bool.self, forKey: .follow) ?? true,
                      ground: c.decodeIfPresent(Double.self, forKey: .ground) ?? 0,
                      keys: c.decodeIfPresent([String: Keys].self, forKey: .keys),
                      balance: c.decodeIfPresent(Balance.self, forKey: .balance))
        hit = try c.decodeIfPresent(Hit.self, forKey: .hit)
        controller = try c.decodeIfPresent(BalanceState.self, forKey: .controller)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bones, forKey: .bones)
        if weight != 0 { try c.encode(weight, forKey: .weight) }
        if power != 1 { try c.encode(power, forKey: .power) }
        if mode != .powered { try c.encode(mode, forKey: .mode) }
        if drive != Ragdoll.defaultDrive { try c.encode(drive, forKey: .drive) }
        if !follow { try c.encode(false, forKey: .follow) }
        if ground != 0 { try c.encode(ground, forKey: .ground) }
        if keys?.isEmpty == false { try c.encode(keys, forKey: .keys) }
        try c.encodeIfPresent(balance, forKey: .balance)
        try c.encodeIfPresent(hit, forKey: .hit)
        try c.encodeIfPresent(controller, forKey: .controller)
    }

    func mode(of bone: Bone) -> Mode { bone.mode ?? mode }

    /// The drive of one powered joint at a power: the frequency falls with
    /// its root, so stiffness and the torque limit both scale linearly.
    func drive(power: Double) -> Joint.Spring {
        var spring = drive
        spring.target = 0
        if power >= 1 { return spring }
        if let frequency = spring.frequency {
            spring.frequency = frequency * power.squareRoot()
            if spring.frequency! < 0.01 { return Ragdoll.slack }
        } else {
            spring.stiffness = spring.stiffness.map { $0 * power }
            spring.damping = spring.damping.map { $0 * power }
            if (spring.stiffness ?? 0) + (spring.damping ?? 0) <= 0 { return Ragdoll.slack }
        }
        spring.maxForce = spring.maxForce.map { $0 * power }
        return spring
    }

    /// A drive that never pushes. Limp joints keep it so that their rows,
    /// and the loads kept for them, stay in place when power returns.
    static let slack = Joint.Spring(frequency: 1, dampingRatio: 1, maxForce: 0)

    func validate(_ actor: String, in entities: [String: Entity], joints: [String: Joint], assets: Assets,
                  others: [String: Ragdoll]) throws {
        func fail(_ reason: String) -> JointError { JointError("Ragdoll \(actor): \(reason)") }
        guard let entity = entities[actor] else { throw fail("no entity named \(actor)") }
        guard let rig = assets.models[entity.mesh]?.scene?.rig else { throw fail("\(actor) has no skinned model") }
        guard entity.parent == nil else { throw fail("\(actor) has a parent; a ragdoll's actor stands at the root of the scene") }
        guard (1...256).contains(bones.count) else { throw fail("needs 1 to 256 bones") }
        guard (0...1).contains(weight), (0...1).contains(power) else { throw fail("weight and power are 0...1") }
        guard abs(ground) <= 1e6 else { throw fail("ground is a height within ±1e6 m") }
        if let reason = drive.validate() { throw fail("drive \(reason)") }
        var seenJoints = Set<String>(), seenBodies = Set<String>(), seenLinks = Set<String>()
        for (index, bone) in bones.enumerated() {
            guard rig.byName[bone.joint] != nil else { throw fail("the model has no joint named \(bone.joint)") }
            guard seenJoints.insert(bone.joint).inserted else { throw fail("joint \(bone.joint) has two bones") }
            guard seenBodies.insert(bone.body).inserted else { throw fail("body \(bone.body) stands for two bones") }
            guard let body = entities[bone.body] else { throw fail("no entity named \(bone.body)") }
            guard body.parent == nil, body.body != nil, body.body?.kind != .trigger, body.fracture == nil, bone.body != actor
            else { throw fail("\(bone.body) must be a body at the root of the scene, and not the actor itself") }
            guard bone.offset.position.inWorld, bone.offset.rotation.isValid
            else { throw fail("bone \(bone.joint) needs a finite offset and a unit rotation") }
            for (name, other) in others where name != actor {
                guard !other.bones.contains(where: { $0.body == bone.body })
                else { throw fail("\(bone.body) already belongs to ragdoll \(name)") }
            }
            guard let link = bone.link else {
                guard index == 0 else { throw fail("bone \(bone.joint) needs a link to its parent; only the first bone is the root") }
                continue
            }
            guard index > 0 else { throw fail("the first bone is the root and takes no link") }
            guard seenLinks.insert(link).inserted else { throw fail("joint \(link) links two bones") }
            guard let joint = joints[link] else { throw fail("no six-axis joint named \(link)") }
            guard joint.a == bone.body, let parent = joint.b, bones[..<index].contains(where: { $0.body == parent })
            else { throw fail("joint \(link) must join \(bone.body) as a to an earlier bone as b") }
        }
        if let balance {
            try balance.validate(actor, rig: rig, joints: seenJoints)
        } else if controller != nil {
            throw fail("a balance state needs active balance")
        }
        if let controller, !controller.isValid { throw fail("invalid balance state") }
        if let hit {
            guard let bone = bones.first(where: { $0.joint == hit.joint }), mode(of: bone) != .animated,
                  let mass = entities[bone.body]?.body?.mass, hit.impulse.inWorld,
                  hit.impulse.norm > 0, hit.impulse.norm <= 40 * Double(mass)
            else { throw fail("a hit needs a simulated joint and a nonzero impulse adding at most 40 m/s") }
        }
        for (clock, keyed) in keys ?? [:] {
            for (label, curve) in [("weight", keyed.weight), ("power", keyed.power)] {
                guard let curve else { continue }
                if let problem = curve.problem { throw fail("\(label) keys on \(clock.isEmpty ? "the world clock" : clock): \(problem)") }
            }
        }
    }
}
