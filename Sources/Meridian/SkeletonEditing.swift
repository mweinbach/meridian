import Foundation

/// Rest-pose edits. Each keeps every other joint where it is in model space
/// unless it says otherwise, and leaves the skeleton validated.
extension Skeleton {
    /// Local transform that puts a joint at `world` under `parent`.
    private func local(_ world: GLTFAffine, under parent: String?) throws -> GLTFAffine {
        guard let parent else { return world }
        return try restWorld[joint(parent)].inverted().applied(to: world)
    }

    /// Add a joint. `head` places it in model space instead of by its local position.
    public mutating func add(_ joint: SkeletonJoint, head: V3? = nil) throws {
        var added = joint
        if let head {
            var world = added.parent == nil ? added.local : try restWorld[self.joint(added.parent!)].applied(to: added.local)
            world.t = head
            added.setLocal(try local(world, under: added.parent))
        }
        joints.append(added)
        self = try validated()
    }

    /// Put a new joint between `child` and its parent. It sits at `head` in
    /// model space, or halfway along the bone, with the parent's orientation.
    public mutating func insert(_ name: String, above child: String, head: V3? = nil) throws {
        let c = try joint(child), world = restWorld, parent = joints[c].parent
        var frame = try parent.map { world[try joint($0)] } ?? .identity
        frame.t = head ?? (parent == nil ? world[c].t : (frame.t + world[c].t) * 0.5)
        var added = SkeletonJoint(name: name, parent: parent)
        added.setLocal(try local(frame, under: parent))
        joints.insert(added, at: c)
        joints[c + 1].parent = name
        joints[c + 1].setLocal(try frame.inverted().applied(to: world[c]))
        self = try validated()
    }

    /// Remove a joint. Its children move to its parent and stay where they
    /// are in model space. Returns the parent, which takes over its weights.
    @discardableResult
    public mutating func remove(_ name: String) throws -> String? {
        let i = try joint(name), world = restWorld, parent = joints[i].parent
        guard joints.count > 1 else { throw ModelingError("A skeleton keeps at least one joint") }
        for c in joints.indices where joints[c].parent == name {
            joints[c].parent = parent
            joints[c].setLocal(try local(world[c], under: parent))
        }
        joints.remove(at: i)
        self = try validated()
        return parent
    }

    public mutating func rename(_ name: String, to new: String) throws {
        let i = try joint(name)
        guard new != name else { return }
        joints[i].name = new
        for c in joints.indices where joints[c].parent == name { joints[c].parent = new }
        self = try validated()
    }

    /// Move a joint under another parent, or make it a root, in place.
    public mutating func reparent(_ name: String, to parent: String?) throws {
        let i = try joint(name), world = restWorld
        if let parent {
            let p = try joint(parent)
            guard !descendants(of: i).contains(p) else { throw ModelingError("'\(parent)' is '\(name)' or one of its descendants") }
        }
        joints[i].parent = parent
        joints[i].setLocal(try local(world[i], under: parent))
        self = try validated()
    }

    /// Change a joint's rest transform. `head` is a model-space position and
    /// wins over a local `position`. Children stay where they are in model
    /// space unless `childrenFollow` carries the subtree along.
    public mutating func move(_ name: String, head: V3? = nil, position: V3? = nil, rotation: Quaternion? = nil,
                              scale: V3? = nil, childrenFollow: Bool = false) throws {
        let i = try joint(name), world = restWorld
        if let position { joints[i].position = position }
        if let rotation {
            guard let unit = rotation.normalized else { throw ModelingError("A rotation needs a direction") }
            joints[i].rotation = unit == .identity ? nil : unit
        }
        if let scale { joints[i].scale = scale == V3(repeating: 1) ? nil : scale }
        if let head {
            var frame = joints[i].parent == nil ? joints[i].local : try world[joint(joints[i].parent!)].applied(to: joints[i].local)
            frame.t = head
            joints[i].setLocal(try local(frame, under: joints[i].parent))
        }
        if !childrenFollow {
            let moved = restWorld[i]
            for c in joints.indices where joints[c].parent == name {
                joints[c].setLocal(try moved.inverted().applied(to: world[c]))
            }
        }
        self = try validated()
    }
}

extension Skeleton {
    /// The name with its left/right token swapped, by the rules pose
    /// mirroring uses: `Left`/`Right`, `.L`/`.R`, `_L`/`_R`, `L_`/`R_` and the like.
    public static func mirroredName(_ name: String) -> String? {
        for (a, b) in RigMirror.words + RigMirror.words.map({ ($1, $0) }) where name.contains(a) {
            return name.replacingOccurrences(of: a, with: b)
        }
        for (a, b) in RigMirror.suffixes + RigMirror.suffixes.map({ ($1, $0) }) where name.hasSuffix(a) {
            return String(name.dropLast(a.count)) + b
        }
        for (a, b) in RigMirror.prefixes + RigMirror.prefixes.map({ ($1, $0) }) where name.hasPrefix(a) {
            return b + String(name.dropFirst(a.count))
        }
        return nil
    }

    /// Reflect the chain rooted at `root` across the plane through the model
    /// origin whose normal is `axis` (0 x, 1 y, 2 z). Each joint gets a
    /// counterpart named by swapping its left/right token; an existing
    /// counterpart is replaced. A counterpart's parent is its parent's
    /// counterpart, or the shared parent when that has no side. Rest frames
    /// are exact reflections, so mirrored poses need no correction.
    /// Returns the counterpart names in chain order.
    @discardableResult
    public mutating func mirror(_ root: String, axis: Int = 0) throws -> [String] {
        guard (0..<3).contains(axis) else { throw ModelingError("Mirror axis is x, y or z") }
        let chain = descendants(of: try joint(root)), world = restWorld
        var sign = V3(repeating: 1)
        sign[axis] = -1
        let sources = chain.map { joints[$0].name }
        var names: [String: String] = [:]
        for i in chain {
            guard let other = Self.mirroredName(joints[i].name) else {
                throw ModelingError("Joint '\(joints[i].name)' has no left/right token to swap; name it like '\(joints[i].name).L'")
            }
            names[joints[i].name] = other
        }
        guard Set(names.values).isDisjoint(with: names.keys) else {
            throw ModelingError("The chain under '\(root)' already holds both sides")
        }
        var result = self
        result.joints.removeAll { names.values.contains($0.name) }
        // S W S for S = diag(sign): reflect each axis vector, then flip the mirrored axis back.
        func reflected(_ m: GLTFAffine) -> GLTFAffine {
            var r = GLTFAffine(x: m.x * sign, y: m.y * sign, z: m.z * sign, t: m.t * sign)
            switch axis {
            case 0: r.x = -r.x
            case 1: r.y = -r.y
            default: r.z = -r.z
            }
            return r
        }
        for i in chain {
            let source = joints[i]
            let parent = source.parent.map { names[$0] ?? (Self.mirroredName($0).flatMap { result.index(of: $0) == nil ? nil : $0 } ?? $0) }
            var copy = SkeletonJoint(name: names[source.name]!, parent: parent, tail: source.tail.map { $0 * sign })
            if let limit = source.limit {
                // Yaw is about Y, pitch about X and roll about Z: a reflection
                // reverses the turns about the two axes lying in the mirror plane.
                var low = limit.min, high = limit.max
                for (angle, about) in [(0, 1), (1, 0), (2, 2)] where about != axis {
                    (low[angle], high[angle]) = (-limit.max[angle], -limit.min[angle])
                }
                copy.limit = SkeletonJoint.Limit(min: low, max: high)
            }
            result.joints.append(copy)
            result = try result.validated()
            let at = try result.joint(copy.name)
            let frame = reflected(world[i])
            let under = try parent.map { try result.restWorld[result.joint($0)].inverted().applied(to: frame) } ?? frame
            result.joints[at].setLocal(under)
        }
        self = try result.validated()
        return sources.map { names[$0]! }
    }
}
