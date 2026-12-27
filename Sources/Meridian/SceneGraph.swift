import Foundation

// Intrinsic TRS with scale carried separately, so a rotated child never inherits shear.
// The basis and world translation stay double precision until a draw is emitted.
struct Basis {
    let x, y, z: D3

    init(x: D3, y: D3, z: D3) {
        self.x = x
        self.y = y
        self.z = z
    }

    init(_ e: Entity) {
        if let q = e.orientation { self.init(q) } else { self.init(pitch: e.pitch ?? 0, yaw: e.yaw, roll: e.roll ?? 0) }
    }

    init(pitch: Float, yaw: Float, roll: Float) {
        let roll = Double(roll), pitch = Double(pitch), yaw = Double(yaw)
        let a = cos(roll), b = sin(roll), c = cos(pitch), d = sin(pitch), u = cos(yaw), v = sin(yaw)
        x = D3(u*a - v*d*b, c*b, v*a + u*d*b)
        y = D3(-u*b - v*d*a, c*a, -v*b + u*d*a)
        z = D3(-v*c, -d, u*c)
    }

    func rotate(_ point: D3) -> D3 { x * point.x + y * point.y + z * point.z }
    func inverse(_ point: D3) -> D3 { D3((x * point).sum(), (y * point).sum(), (z * point).sum()) }

    func compose(_ e: inout Entity, relative: Bool) {
        let local = Basis(e)
        let rotate = relative ? self.inverse : self.rotate
        Basis(x: rotate(local.x), y: rotate(local.y), z: rotate(local.z)).apply(to: &e)
    }

    /// Pitch within ±π/2. Looking straight up or down leaves yaw and roll
    /// about the same axis, so the whole turn is reported as yaw.
    var angles: (pitch: Double, yaw: Double, roll: Double) {
        let vertical = abs(z.y) > 1 - 1e-12
        return (asin(-max(-1, min(1, z.y))), vertical ? atan2(x.z, x.x) : atan2(-z.x, z.z),
                vertical ? 0 : atan2(x.y, y.y))
    }

    /// Author the rotation as single-precision angles, the legacy form.
    func apply(to e: inout Entity) {
        let angles = self.angles
        e.yaw = Float(angles.yaw)
        let pitch = Float(angles.pitch), roll = Float(angles.roll)
        e.pitch = pitch == 0 ? nil : pitch
        e.roll = roll == 0 ? nil : roll
    }
}

extension Entity {
    /// Combine with a parent's rotation, or express relative to it. A scene
    /// authored in angles keeps composing in angles exactly as before. Once
    /// either side carries a quaternion the result does too, so a fixture on
    /// a tumbling body is never rounded through single-precision angles.
    mutating func compose(under parent: Entity, relative: Bool) {
        guard orientation != nil || parent.orientation != nil else {
            return Basis(parent).compose(&self, relative: relative)
        }
        let frame = parent.rotation
        orientation = ((relative ? frame.conjugate : frame) * rotation).normalized ?? rotation
    }
}

extension Entity {
    func relative(to anchor: Entity) -> Entity {
        var child = self
        child.parent = anchor.id
        let basis = Basis(anchor)
        child.scale /= anchor.scale
        child.position = basis.inverse(position - anchor.position) / D3(anchor.scale)
        child.compose(under: anchor, relative: true)
        return child
    }

    func resolved(in entities: [String: Entity], models: [String: Model] = [:], clock: PoseClock? = nil,
                  localPoses: [String: Entity]? = nil) -> Entity? {
        var first = localPoses?[id] ?? self
        clock?.place(&first)
        guard parent != nil else { return joint == nil ? first : nil }
        var path: [Entity] = [first]
        while let key = path.last?.parent {
            guard path.count < 64, var ancestor = localPoses?[key] ?? entities[key] else { return nil }
            clock?.place(&ancestor)
            path.append(ancestor)
        }
        var root = path.removeLast()
        while var child = path.popLast() {
            if let joint = child.joint {
                // Physics runs independently of skinning: a collider may not
                // inherit even an indirect visual-only joint transform.
                guard !collides, let model = models[root.mesh], model.jointNames.contains(joint) else { return nil }
                if let clock {
                    let source = root.retarget.flatMap { models[$0.source] }
                    guard let delta = model.jointDelta(joint, animation: root.animation, retarget: root.retarget,
                                                       source: source, time: Float(clock.worldTick) / 60,
                                                       sample: clock.sample(root)), child.applyJoint(delta) else { return nil }
                }
            }
            let basis = Basis(root)
            child.position = root.position + basis.rotate(child.position * D3(root.scale))
            child.scale *= root.scale
            guard child.position.inWorld, child.scale.max() <= 1e9, child.scale.min() >= 0.000001 else { return nil }
            child.compose(under: root, relative: false)
            if root.hidden == true { child.hidden = true }
            root = child
        }
        return root
    }

    /// Why `resolved(in:models:)` gives nil, in words. Only for errors.
    func hierarchyFault(in entities: [String: Entity], models: [String: Model] = [:]) -> String {
        guard parent != nil else { return "joint \(joint ?? "") needs a parent whose model has that joint" }
        var path: [Entity] = [self]
        while let key = path.last?.parent {
            guard path.count < 64 else { return "has more than 64 ancestors, or its parents form a loop" }
            guard let ancestor = entities[key] else {
                return path.count == 1 ? "parent \(key) does not exist" : "ancestor \(key) does not exist"
            }
            path.append(ancestor)
        }
        let root = path.last!
        for child in path.dropLast() {
            guard let joint = child.joint else { continue }
            guard !collides else {
                return "is solid or has a body, so it cannot follow joint \(joint); only visual children follow a joint"
            }
            guard models[root.mesh]?.jointNames.contains(joint) == true else {
                return "joint \(joint) is not a joint of \(root.mesh), the model of \(root.id)"
            }
        }
        return "its position or scale composed with its parents leaves the world limits"
    }

    private mutating func applyJoint(_ delta: GLTFAffine) -> Bool {
        guard delta != .identity else { return true }
        // Keep the attachment orthogonal under non-uniform animated scale.
        // Factor stretch out before extracting rotation, just like parent TRS.
        let frame = Basis(self)
        let u = delta.direction(V3(frame.x)), v = delta.direction(V3(frame.y)), w = delta.direction(V3(frame.z))
        let x = normalized(u), z = normalized(cross(x, v))
        guard dot(z, w) > 0 else { return false }
        let y = cross(z, x)
        let offset = Basis(x: D3(delta.x), y: D3(delta.y), z: D3(delta.z))
        position = offset.rotate(position) + D3(delta.t)
        var stretch = V3(length(u), dot(y, v), dot(z, w))
        // Roundoff from a rigid skin transform otherwise rebuilds the
        // attachment's cloth rest grid every tick and drops its velocity.
        for i in 0..<3 where abs(stretch[i] - 1) < 0.00001 { stretch[i] = 1 }
        scale *= stretch
        Basis(x: D3(x), y: D3(y), z: D3(z)).apply(to: &self)
        return true
    }
}

extension Game {
    public func reparent(_ id: String, to parent: String?) throws {
        guard var entity = worldEntity(id) else {
            throw SceneError.invalidEntity(id, reason: entities[id].map { $0.hierarchyFault(in: entities, models: assets.models) }
                ?? "does not exist")
        }
        entity.hidden = entities[id]?.hidden
        entity.joint = nil
        if let parent {
            guard let anchor = worldEntity(parent) else {
                throw SceneError.invalidEntity(parent, reason: entities[parent].map { $0.hierarchyFault(in: entities, models: assets.models) }
                    ?? "does not exist, so nothing can be parented to it")
            }
            entity = entity.relative(to: anchor)
        } else {
            entity.parent = nil
        }
        try upsert(entity)
    }

    func subtree(_ root: String) -> [String] {
        var children = [String: [String]]()
        for (key, entity) in entities {
            if let parent = entity.parent { children[parent, default: []].append(key) }
        }
        var order = [root], i = 0
        while i < order.count {
            if let list = children[order[i]] { order.append(contentsOf: list.sorted()) }
            i += 1
        }
        return order
    }

    /// Copies the complete subtree. The offset is in the root's parent space.
    public func clone(_ id: String, as name: String, offset: D3 = .zero) throws {
        guard entities[id] != nil else { throw SceneError.invalidEntity(id, reason: "does not exist, so it cannot be cloned") }
        guard !name.isEmpty else { throw SceneError.invalidEntity(name, reason: "a clone needs a nonempty name") }
        guard entities[name] == nil else { throw SceneError.invalidEntity(name, reason: "already exists; choose another name for the clone") }
        let ids = subtree(id)
        func renamed(_ key: String) -> String { key == id ? name : name + "/" + key }
        for source in ids where entities[renamed(source)] != nil {
            throw SceneError.invalidEntity(renamed(source), reason: "already exists, and the clone of \(source) would take its name")
        }
        do {
            for source in ids {
                var copy = entities[source]!
                copy.id = renamed(source)
                if source == id { copy.position += offset } else { copy.parent = copy.parent.map(renamed) }
                try upsert(copy)
            }
            // Bind only after every cloned child exists, and keep references
            // outside the duplicated subtree pointed at the original scene.
            for source in ids {
                guard var actions = triggers[source] else { continue }
                for old in ids { actions = actions.renaming(old, to: renamed(old)) }
                try setTrigger(TriggerBinding(enter: actions.enter, exit: actions.exit, once: actions.once), on: renamed(source))
            }
            for source in ids {
                guard var graph = logic[source]?.graph else { continue }
                for old in ids { graph = graph.renaming(old, to: renamed(old)) }
                try setLogic(graph, on: renamed(source))
            }
        } catch {
            remove(name)
            throw error
        }
    }

    /// Nearest double-sided triangle within the camera's depth range, not just its bounding box.
    public func pick(uv: V2, aspect: Float) -> String? {
        surfaceHit(uv: uv, aspect: aspect)?.id
    }
}
