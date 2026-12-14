import Foundation

/// One joint of an authored skeleton. The rest transform is local: relative
/// to the parent joint, or to model space for a root.
public struct SkeletonJoint: Codable, Sendable, Equatable {
    /// Yaw, pitch and roll bounds from rest in radians: the same convention
    /// and validity as a constraint's `JointLimit`, without repeating the name.
    public struct Limit: Codable, Sendable, Equatable {
        public var min, max: [Double]

        public init(min: [Double], max: [Double]) {
            self.min = min
            self.max = max
        }
    }

    public var name: String
    public var parent: String?
    /// Rest translation in meters.
    public var position: V3
    /// Rest rotation, default identity.
    public var rotation: Quaternion?
    /// Rest scale, default one.
    public var scale: V3?
    /// Display tip as an offset in the joint's own axes. A leaf joint with a
    /// tail also weights like a bone of that length; without one it is a point.
    public var tail: V3?
    /// Applied by chain IK and limit constraints that do not list the joint.
    public var limit: Limit?

    public init(name: String, parent: String? = nil, position: V3 = .zero, rotation: Quaternion? = nil,
                scale: V3? = nil, tail: V3? = nil, limit: Limit? = nil) {
        self.name = name
        self.parent = parent
        self.position = position
        self.rotation = rotation
        self.scale = scale
        self.tail = tail
        self.limit = limit
    }

    /// A joint at its parent's origin needs only a name.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        parent = try c.decodeIfPresent(String.self, forKey: .parent)
        position = try c.decodeIfPresent(V3.self, forKey: .position) ?? .zero
        rotation = try c.decodeIfPresent(Quaternion.self, forKey: .rotation)
        scale = try c.decodeIfPresent(V3.self, forKey: .scale)
        tail = try c.decodeIfPresent(V3.self, forKey: .tail)
        limit = try c.decodeIfPresent(Limit.self, forKey: .limit)
    }

    var local: GLTFAffine {
        let q = rotation ?? .identity
        return .trs(position, V4(Float(q.x), Float(q.y), Float(q.z), Float(q.w)), scale ?? V3(repeating: 1))
    }

    /// Write a local transform back into position, rotation and scale.
    mutating func setLocal(_ transform: GLTFAffine) {
        let parts = transform.decomposed
        position = parts.translation
        let q = Quaternion(x: Double(parts.rotation.x), y: Double(parts.rotation.y), z: Double(parts.rotation.z),
                           w: Double(parts.rotation.w)).normalized ?? .identity
        rotation = q == .identity ? nil : q
        scale = parts.scale == V3(repeating: 1) ? nil : parts.scale
    }

    var jointLimit: JointLimit? { limit.map { JointLimit(joint: name, min: $0.min, max: $0.max) } }
}

/// Named joints in a forest: any number of roots, each placed in model space.
/// Joints are kept parents before children, otherwise in authored order, and
/// that order is the joint index of every skin bound to the skeleton.
public struct Skeleton: Codable, Sendable, Equatable {
    public static let maximumJoints = 1024
    public var joints: [SkeletonJoint]

    public init(joints: [SkeletonJoint] = []) { self.joints = joints }

    public func index(of name: String) -> Int? { joints.firstIndex { $0.name == name } }

    func joint(_ name: String) throws -> Int {
        guard let i = index(of: name) else { throw ModelingError("No joint named '\(name)'") }
        return i
    }

    /// Check names, parents, cycles and values, and return the skeleton with
    /// parents ordered before their children.
    public func validated() throws -> Skeleton {
        guard (1...Self.maximumJoints).contains(joints.count) else {
            throw ModelingError("A skeleton needs 1...\(Self.maximumJoints) joints")
        }
        var byName: [String: Int] = [:]
        for (i, joint) in joints.enumerated() {
            guard joint.name.contains(where: { !$0.isWhitespace }), joint.name.count <= 160 else {
                throw ModelingError("Joint \(i) needs a name of at most 160 characters")
            }
            guard byName.updateValue(i, forKey: joint.name) == nil else { throw ModelingError("Two joints are named '\(joint.name)'") }
            let q = joint.rotation ?? .identity, s = joint.scale ?? V3(repeating: 1)
            guard joint.position.within(1e6), q.isValid, s.within(1e6), min(abs(s.x), abs(s.y), abs(s.z)) >= 1e-6,
                  joint.tail?.within(1e6) != false else {
                throw ModelingError("Joint '\(joint.name)' needs finite values, a unit rotation and a scale within 1e-6...1e6")
            }
            guard joint.jointLimit?.isValid != false else {
                throw ModelingError("Joint '\(joint.name)' limits need three min ≤ max angles within ±2π")
            }
        }
        var order: [Int] = [], placed = [Bool](repeating: false, count: joints.count)
        // Repeated passes keep authored order among joints whose parents are placed.
        while order.count < joints.count {
            let before = order.count
            for (i, joint) in joints.enumerated() where !placed[i] {
                if let parent = joint.parent {
                    guard let p = byName[parent] else { throw ModelingError("Joint '\(joint.name)' has no parent named '\(parent)'") }
                    guard placed[p] else { continue }
                }
                placed[i] = true
                order.append(i)
            }
            guard order.count > before else {
                let stuck = joints.indices.first { !placed[$0] }!
                throw ModelingError("Joint '\(joints[stuck].name)' is its own ancestor")
            }
        }
        return Skeleton(joints: order.map { joints[$0] })
    }

    /// Parent index of each joint, -1 for a root. Needs validated order.
    var parents: [Int] {
        var byName: [String: Int] = [:]
        for (i, joint) in joints.enumerated() { byName[joint.name] = i }
        return joints.map { $0.parent.flatMap { byName[$0] } ?? -1 }
    }

    /// Rest transform of each joint in model space. Needs validated order.
    var restWorld: [GLTFAffine] {
        let parents = parents
        var world: [GLTFAffine] = []
        world.reserveCapacity(joints.count)
        for (i, joint) in joints.enumerated() {
            world.append(parents[i] < 0 ? joint.local : world[parents[i]].applied(to: joint.local))
        }
        return world
    }

    /// Joint heads in model space, in joint order.
    public var restPositions: [V3] { restWorld.map(\.t) }

    func descendants(of root: Int) -> [Int] {
        let parents = parents
        var inside = [Bool](repeating: false, count: joints.count)
        inside[root] = true
        for i in joints.indices where parents[i] >= 0 && inside[parents[i]] { inside[i] = true }
        return joints.indices.filter { inside[$0] }
    }
}

extension SIMD3 where Scalar == Float {
    /// Finite and within ±limit on every axis.
    func within(_ limit: Float) -> Bool { abs(x) <= limit && abs(y) <= limit && abs(z) <= limit }
}

extension GLTFAffine {
    /// Inverse of an invertible affine transform.
    func inverted() throws -> GLTFAffine {
        var inverse = try linearInverse()
        inverse.t = -inverse.direction(t)
        return inverse
    }
}

extension Skeleton {
    /// The rest hierarchy of a skinned model: every rig link, helpers
    /// included, so an imported rig can be edited and bound again.
    init(_ scene: GLTFScene) throws {
        guard let rig = scene.rig else { throw ModelingError("The model has no skin") }
        var names: [String] = [], used = Set<String>()
        for link in rig.links {
            let stem = link.name ?? scene.nodeNames[link.node] ?? "Node \(link.node)"
            var name = stem, suffix = 2
            while !used.insert(name).inserted {
                name = "\(stem) #\(suffix)"
                suffix += 1
            }
            names.append(name)
        }
        joints = rig.links.enumerated().map { i, link in
            var joint = SkeletonJoint(name: names[i], parent: link.parent < 0 ? nil : names[link.parent])
            joint.setLocal(scene.poses[link.node].transform)
            return joint
        }
        self = try validated()
    }
}
