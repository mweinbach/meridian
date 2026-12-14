import Foundation

/// Which bones of a skeleton become bodies and how each is joined to the
/// nearest chosen bone above it. Bodies are fitted to the skinned mesh, so a
/// description holds no sizes. Directions are in the model's own space.
public struct RagdollDescription: Codable, Equatable, Sendable {
    /// The collider fitted to a bone's skin. A bone that names none is a
    /// capsule when it runs to one described child and is longer than it is
    /// wide, as an arm or a shin is, and a box otherwise.
    public enum Shape: String, Codable, Sendable, CaseIterable { case box, sphere, capsule }

    public struct Bone: Codable, Equatable, Sendable {
        public var joint: String
        public var shape: Shape?
        /// coneTwist when omitted. A hinge, ball or fixed joint also works.
        public var kind: Joint.Kind?
        /// Cone-twist: half range of twist about the bone, in radians.
        public var twist: Double?
        /// Cone-twist: half ranges of swing about the joint's Y and Z.
        public var swing: [Double]?
        /// Hinge: the direction the bone folds towards, such as backwards
        /// for a knee. The pin is then the bone's direction × `bend`.
        public var bend: D3?
        /// Hinge: the pin itself, instead of `bend`.
        public var axis: D3?
        /// Hinge: lower and upper angle in radians. Zero is the rest pose.
        public var range: [Double]?
        /// Share of the ragdoll's mass. Without any shares, mass follows volume.
        public var mass: Double?
        public var mode: Ragdoll.Mode?

        public init(_ joint: String, shape: Shape? = nil, kind: Joint.Kind? = nil, twist: Double? = nil,
                    swing: [Double]? = nil, bend: D3? = nil, axis: D3? = nil, range: [Double]? = nil,
                    mass: Double? = nil, mode: Ragdoll.Mode? = nil) {
            self.joint = joint
            self.shape = shape
            self.kind = kind
            self.twist = twist
            self.swing = swing
            self.bend = bend
            self.axis = axis
            self.range = range
            self.mass = mass
            self.mode = mode
        }
    }

    /// Parent before child is not required; bones are ordered by the skeleton.
    public var bones: [Bone]
    /// Kilograms shared among the bodies. 70 when omitted.
    public var mass: Double?
    public var friction, restitution: Float?
    /// Dry resistance of every free joint axis in N·m, which settles a limp body.
    public var jointFriction: Double?

    public init(bones: [Bone], mass: Double? = nil, friction: Float? = nil, restitution: Float? = nil,
                jointFriction: Double? = nil) {
        self.bones = bones
        self.mass = mass
        self.friction = friction
        self.restitution = restitution
        self.jointFriction = jointFriction
    }

    func validate() throws {
        func fail(_ reason: String) -> JointError { JointError("Ragdoll description: \(reason)") }
        guard (1...256).contains(bones.count) else { throw fail("needs 1 to 256 bones") }
        guard (mass ?? 70) > 0.001, (mass ?? 70) <= 1e9 else { throw fail("mass is above 0.001 and at most 1e9 kg") }
        guard (0...10).contains(friction ?? 0.8), (0...1).contains(restitution ?? 0) else { throw fail("friction is 0...10 and restitution 0...1") }
        guard (0...1e15).contains(jointFriction ?? 0) else { throw fail("jointFriction is 0...1e15 N·m") }
        for bone in bones {
            func bad(_ reason: String) -> JointError { fail("bone \(bone.joint) \(reason)") }
            let kind = bone.kind ?? .coneTwist
            guard [.coneTwist, .hinge, .ball, .fixed].contains(kind) else { throw bad("takes a coneTwist, hinge, ball or fixed joint") }
            guard bone.mass.map({ $0 > 0 && $0 <= 1e9 }) != false else { throw bad("mass share must be above 0") }
            guard (0...Double.pi).contains(bone.twist ?? 0.5) else { throw bad("twist is 0...π rad") }
            if let swing = bone.swing {
                guard swing.count == 2, swing.allSatisfy({ (0...3.1).contains($0) }) else { throw bad("swing is two half ranges of 0...3.1 rad") }
            }
            if let range = bone.range {
                guard range.count == 2, range[0] <= 0, range[1] >= 0, range[0] >= -Double.pi, range[1] <= Double.pi
                else { throw bad("range is [lower, upper] within ±π rad and includes 0, the rest pose") }
            }
            for direction in [bone.bend, bone.axis].compactMap({ $0 }) {
                guard direction.norm > 1e-6, direction.norm < 1e6 else { throw bad("bend and axis must be nonzero directions") }
            }
            guard bone.bend == nil || bone.axis == nil else { throw bad("takes a bend direction or a pin axis, not both") }
        }
    }
}

extension Model {
    /// A ragdoll for a humanoid skeleton, found by the usual joint names
    /// (Mixamo, Biped and the like): cone-twist hips, spine, shoulders and
    /// neck, hinged elbows and knees, with a person's mass distribution.
    /// Joints the skeleton lacks are left out; it needs at least its hips.
    public func humanoidRagdoll(mass: Double = 70) throws -> RagdollDescription {
        guard let rig = scene?.rig else { throw JointError("Ragdoll description: the model has no skin") }
        typealias Bone = RagdollDescription.Bone
        func named(_ alias: String) -> String? {
            guard let index = rig.byAlias[alias], index >= 0 else { return nil }
            return rig.links[index].name
        }
        var bones = [Bone]()
        func add(_ alias: String, _ make: (String) -> Bone) { if let name = named(alias) { bones.append(make(name)) } }
        guard let hips = named("hips") else {
            throw JointError("Ragdoll description: no hips joint found among " + rig.names.prefix(8).joined(separator: ", ")
                             + "; describe the bones instead")
        }
        bones.append(Bone(hips, mass: 0.15))
        add("spine") { Bone($0, twist: 0.3, swing: [0.35, 0.45], mass: 0.14) }
        add("chest") { Bone($0, twist: 0.3, swing: [0.3, 0.4], mass: 0.15) }
        add("upperchest") { Bone($0, twist: 0.2, swing: [0.2, 0.3], mass: 0.10) }
        add("neck") { Bone($0, twist: 0.4, swing: [0.4, 0.5], mass: 0.02) }
        add("head") { Bone($0, shape: .sphere, twist: 0.6, swing: [0.5, 0.6], mass: 0.07) }
        let forward = D3(0, 0, 1)
        for side in ["l", "r"] {
            add(side + "shoulder") { Bone($0, twist: 0.2, swing: [0.3, 0.3], mass: 0.01) }
            add(side + "arm") { Bone($0, shape: .capsule, twist: 0.8, swing: [1.3, 1.3], mass: 0.03) }
            add(side + "forearm") { Bone($0, shape: .capsule, kind: .hinge, bend: forward, range: [-0.05, 2.4], mass: 0.02) }
            add(side + "hand") { Bone($0, twist: 0.4, swing: [0.6, 0.8], mass: 0.008) }
            add(side + "thigh") { Bone($0, shape: .capsule, twist: 0.5, swing: [0.7, 1.2], mass: 0.10) }
            add(side + "shin") { Bone($0, shape: .capsule, kind: .hinge, bend: -forward, range: [-0.05, 2.4], mass: 0.05) }
            add(side + "foot") { Bone($0, twist: 0.3, swing: [0.4, 0.6], mass: 0.015) }
        }
        return RagdollDescription(bones: bones, mass: mass, jointFriction: mass * 0.01)
    }
}
