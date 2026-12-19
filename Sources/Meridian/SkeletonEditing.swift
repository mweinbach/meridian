import Foundation

/// Rest-pose edits. Each keeps every other joint where it is in model space
/// unless it says otherwise, and leaves the skeleton validated.
extension Skeleton {
    /// A joint's rest frame in model space: head position and orthonormal/scaled
    /// local X, Y and Z axis vectors.
    public struct RestFrame: Sendable, Equatable {
        public var position, x, y, z: V3

        public init(position: V3, x: V3, y: V3, z: V3) {
            self.position = position
            self.x = x
            self.y = y
            self.z = z
        }
    }

    /// Model-space rest frames for every joint, in joint order. Needs validated order.
    public var restFrames: [RestFrame] {
        restWorld.map { RestFrame(position: $0.t, x: $0.x, y: $0.y, z: $0.z) }
    }

    /// Return a joint name not yet used in this skeleton, starting from `base`.
    public func uniqueJointName(_ base: String) -> String {
        let stem = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = stem.isEmpty ? "Bone" : stem
        if index(of: root) == nil { return root }
        var n = 2
        while true {
            let pad = n < 10 ? "00\(n)" : n < 100 ? "0\(n)" : "\(n)"
            let candidate = "\(root).\(pad)"
            if index(of: candidate) == nil { return candidate }
            n += 1
        }
    }

    /// Primary child of joint index `i`: the child lying most along the joint's
    /// local +Y axis (glTF's bone axis), breaking ties by joint order.
    private func primaryChild(of i: Int, world: [GLTFAffine]) -> Int? {
        let name = joints[i].name
        let head = world[i].t
        let upLen = length(world[i].y)
        let up = upLen > 1e-8 ? world[i].y / upLen : V3(0, 1, 0)
        var best: (index: Int, align: Float)?
        for c in joints.indices where joints[c].parent == name {
            let delta = world[c].t - head
            let dist = length(delta)
            guard dist > 1e-8 else { continue }
            let align = dot(delta / dist, up)
            if best.map({ align > $0.align + 1e-6 }) ?? true { best = (c, align) }
        }
        return best?.index
    }
    /// Local transform that puts a joint at `world` under `parent`.
    private func local(_ world: GLTFAffine, under parent: String?) throws -> GLTFAffine {
        guard let parent else { return world }
        return try restWorld[joint(parent)].inverted().applied(to: world)
    }

    /// Apply an edit to a copy, so a failed edit leaves the skeleton as it was.
    private mutating func commit(_ edit: (inout Skeleton) throws -> Void) throws {
        var next = self
        try edit(&next)
        self = try next.validated()
    }

    /// Add a joint. `head` places it in model space instead of by its local position.
    public mutating func add(_ joint: SkeletonJoint, head: V3? = nil) throws {
        try commit { s in
            var added = joint
            if let head {
                var world = added.parent == nil ? added.local : try s.restWorld[s.joint(added.parent!)].applied(to: added.local)
                world.t = head
                added.setLocal(try s.local(world, under: added.parent))
            }
            s.joints.append(added)
        }
    }

    /// Put a new joint between `child` and its parent. It sits at `head` in
    /// model space, or halfway along the bone, with the parent's orientation.
    public mutating func insert(_ name: String, above child: String, head: V3? = nil) throws {
        try commit { s in
            let c = try s.joint(child), world = s.restWorld, parent = s.joints[c].parent
            var frame = try parent.map { world[try s.joint($0)] } ?? .identity
            frame.t = head ?? (parent == nil ? world[c].t : (frame.t + world[c].t) * 0.5)
            var added = SkeletonJoint(name: name, parent: parent)
            added.setLocal(try s.local(frame, under: parent))
            s.joints.insert(added, at: c)
            s.joints[c + 1].parent = name
            s.joints[c + 1].setLocal(try frame.inverted().applied(to: world[c]))
        }
    }

    /// Remove a joint. Its children move to its parent and stay where they
    /// are in model space. Returns the parent, which takes over its weights.
    @discardableResult
    public mutating func remove(_ name: String) throws -> String? {
        let parent = joints[try joint(name)].parent
        try commit { s in
            let i = try s.joint(name), world = s.restWorld
            guard s.joints.count > 1 else { throw ModelingError("A skeleton keeps at least one joint") }
            for c in s.joints.indices where s.joints[c].parent == name {
                s.joints[c].parent = parent
                s.joints[c].setLocal(try s.local(world[c], under: parent))
            }
            s.joints.remove(at: i)
        }
        return parent
    }

    public mutating func rename(_ name: String, to new: String) throws {
        guard new != name else { return }
        try commit { s in
            let i = try s.joint(name)
            s.joints[i].name = new
            for c in s.joints.indices where s.joints[c].parent == name { s.joints[c].parent = new }
        }
    }

    /// Move a joint under another parent, or make it a root, in place.
    public mutating func reparent(_ name: String, to parent: String?) throws {
        try commit { s in
            let i = try s.joint(name), world = s.restWorld
            if let parent {
                let p = try s.joint(parent)
                guard !s.descendants(of: i).contains(p) else { throw ModelingError("'\(parent)' is '\(name)' or one of its descendants") }
            }
            // The new parent may come later in the list; order it first so its rest frame can be read.
            let placed = world[i]
            s.joints[i].parent = parent
            s = Skeleton(joints: try s.validated().joints)
            let moved = try s.joint(name)
            s.joints[moved].setLocal(try s.local(placed, under: parent))
        }
    }

    /// Change a joint's rest transform. `head` is a model-space position and
    /// wins over a local `position`. Children stay where they are in model
    /// space unless `childrenFollow` carries the subtree along.
    public mutating func move(_ name: String, head: V3? = nil, position: V3? = nil, rotation: Quaternion? = nil,
                              scale: V3? = nil, childrenFollow: Bool = false) throws {
        try commit { s in
            let i = try s.joint(name), world = s.restWorld
            if let position { s.joints[i].position = position }
            if let rotation {
                guard let unit = rotation.normalized else { throw ModelingError("A rotation needs a direction") }
                s.joints[i].rotation = unit == .identity ? nil : unit
            }
            if let scale { s.joints[i].scale = scale == V3(repeating: 1) ? nil : scale }
            if let head {
                let parent = s.joints[i].parent
                var frame = try parent.map { world[try s.joint($0)].applied(to: s.joints[i].local) } ?? s.joints[i].local
                frame.t = head
                s.joints[i].setLocal(try s.local(frame, under: parent))
            }
            if !childrenFollow {
                let moved = s.restWorld[i]
                for c in s.joints.indices where s.joints[c].parent == name {
                    s.joints[c].setLocal(try moved.inverted().applied(to: world[c]))
                }
            }
        }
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

    /// Rotate a joint's rest orientation by `angle` radians about its local
    /// bone axis (+Y). Children stay where they are in model space unless
    /// `childrenFollow` carries the subtree along.
    public mutating func roll(_ name: String, by angle: Double, childrenFollow: Bool = false) throws {
        guard angle.isFinite else { throw ModelingError("Roll angle must be finite") }
        let i = try joint(name)
        let current = joints[i].rotation ?? .identity
        let spin = Quaternion(axis: D3(0, 1, 0), angle: angle)
        guard let next = (current * spin).normalized else { throw ModelingError("Roll produced an invalid rotation") }
        try move(name, rotation: next, childrenFollow: childrenFollow)
    }

    /// Split the bone starting at `name` into two segments at its midpoint.
    /// For a joint with children, inserts a new joint above its primary child;
    /// for a leaf joint, places a child halfway along its tail (or a default
    /// 0.25 m span along local +Y when no tail is set). Returns the new joint name.
    @discardableResult
    public mutating func subdivide(_ name: String, named newName: String? = nil) throws -> String {
        let chosen = newName ?? uniqueJointName("\(name).mid")
        try commit { s in
            let i = try s.joint(name)
            let world = s.restWorld
            if let childIndex = s.primaryChild(of: i, world: world) {
                try s.insert(chosen, above: s.joints[childIndex].name)
            } else {
                let tail: V3
                if let existing = s.joints[i].tail, length(existing) > 1e-6 {
                    tail = existing
                } else {
                    tail = V3(0, 0.25, 0)
                }
                let half = tail * 0.5
                s.joints[i].tail = half
                let added = SkeletonJoint(name: chosen, parent: name, position: half, tail: half)
                try s.add(added)
            }
        }
        return chosen
    }

    /// Mirror every sided top-level chain on `side` (`>= 0` positive, `< 0`
    /// negative) across the plane through the origin with normal `axis`
    /// (0 x, 1 y, 2 z), reusing `mirror(_:axis:)`. Returns all created or
    /// replaced counterpart names in deterministic order.
    @discardableResult
    public mutating func symmetrize(axis: Int = 0, side: Int = 1) throws -> [String] {
        guard (0..<3).contains(axis) else { throw ModelingError("Symmetrize axis is x, y or z") }
        let ordered = try validated()
        let world = ordered.restWorld
        let sign: Float = side < 0 ? -1 : 1
        var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
        for frame in world {
            low = pointwiseMin(low, frame.t)
            high = pointwiseMax(high, frame.t)
        }
        let tolerance = max(1e-5, 1e-4 * length(high - low))
        func isPreferredSide(_ name: String, _ coord: Float) -> Bool {
            if abs(coord) > tolerance { return coord * sign > tolerance }
            let words = sign >= 0 ? RigMirror.words.map(\.0) : RigMirror.words.map(\.1)
            let suffixes = sign >= 0 ? RigMirror.suffixes.map(\.0) : RigMirror.suffixes.map(\.1)
            let prefixes = sign >= 0 ? RigMirror.prefixes.map(\.0) : RigMirror.prefixes.map(\.1)
            return words.contains(where: { name.contains($0) })
                || suffixes.contains(where: { name.hasSuffix($0) })
                || prefixes.contains(where: { name.hasPrefix($0) })
        }
        var selected = Set<Int>()
        for i in ordered.joints.indices {
            let joint = ordered.joints[i]
            guard Self.mirroredName(joint.name) != nil else { continue }
            if isPreferredSide(joint.name, world[i].t[axis]) {
                selected.insert(i)
            }
        }
        let parentIndices = ordered.parents
        let roots = ordered.joints.indices.filter { i in
            guard selected.contains(i) else { return false }
            let p = parentIndices[i]
            return p < 0 || !selected.contains(p)
        }
        guard !roots.isEmpty else {
            let label = side < 0 ? "negative" : "positive"
            throw ModelingError("No sided joints found on the \(label) side of axis \(["x", "y", "z"][axis]) to symmetrize")
        }
        var next = ordered
        var created: [String] = []
        for r in roots {
            let rootName = ordered.joints[r].name
            created.append(contentsOf: try next.mirror(rootName, axis: axis))
        }
        self = try next.validated()
        return created
    }
}
