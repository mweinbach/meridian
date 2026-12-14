import Foundation

/// One bone's body in the actor's scaled model space, in metres: where the
/// skeleton joint sits, which way the bone runs, and the box around the skin
/// that follows it.
struct RagdollFit {
    /// Index of the parent bone in the fitted list, or nil for the root.
    var parent: Int?
    var origin, direction, center, size: D3
    var rotation: Quaternion
    /// The skeleton joint's own rest rotation in model space.
    var jointRotation: Quaternion
    /// Whether the bone runs to one described child, as an arm or a shin
    /// does. Any other body is squared to the model's axes.
    var limb = false
}

extension Model {
    /// Fit a box to every chosen joint from the skin it carries. A vertex
    /// belongs to the joint that weighs most on it, or to the nearest chosen
    /// joint above that one. The box runs along the bone and spans the 3rd to
    /// the 97th percentile, so a stray vertex does not inflate it. Returned in
    /// skeleton order with the positions of `joints` it came from.
    func fitBones(_ joints: [String], scale: V3) throws -> (order: [Int], fits: [RagdollFit], lowest: Double) {
        guard let scene, let rig = scene.rig else { throw JointError("Ragdoll: the model has no skin") }
        var bone = [Int](repeating: -1, count: rig.links.count)
        for (index, name) in joints.enumerated() {
            guard let link = rig.byName[name] else {
                throw JointError("Ragdoll: the model has no joint named \(name). It has " + rig.names.prefix(12).joined(separator: ", "))
            }
            guard bone[link] < 0 else { throw JointError("Ragdoll: joint \(name) is listed twice") }
            bone[link] = index
        }
        let order = rig.links.indices.filter { bone[$0] >= 0 }
        var position = [Int](repeating: -1, count: joints.count)
        for (n, link) in order.enumerated() { position[bone[link]] = n }
        func owner(_ link: Int) -> Int? {
            var i = link
            while i >= 0 {
                if bone[i] >= 0 { return position[bone[i]] }
                i = rig.links[i].parent
            }
            return nil
        }
        let s = D3(scale)
        var fits = order.map { link -> RagdollFit in
            let world = rig.links[link].world
            let parent = rig.links[link].parent
            let q = TrackRotation(world.decomposed.rotation)
            return RagdollFit(parent: parent < 0 ? nil : owner(parent), origin: D3(world.t) * s, direction: .zero, center: .zero,
                              size: .zero, rotation: .identity, jointRotation: Quaternion(x: q.x, y: q.y, z: q.z, w: q.w))
        }
        guard fits[0].parent == nil, fits.dropFirst().allSatisfy({ $0.parent != nil }) else {
            throw JointError("Ragdoll: every bone must descend from the first, \(rig.links[order[0]].name ?? "the root")")
        }
        var linkOf = [Int: Int]()
        for (index, link) in rig.links.enumerated() { linkOf[link.node] = index }
        var points = [[D3]](repeating: [], count: fits.count)
        var lowest = Double.infinity
        for (node, point) in try scene.skinPoints() {
            points[linkOf[node].flatMap(owner) ?? 0].append(D3(point) * s)
            lowest = min(lowest, Double(point.y) * s.y)
        }
        var children = [[Int]](repeating: [], count: fits.count)
        for (n, fit) in fits.enumerated() { if let p = fit.parent { children[p].append(n) } }
        for n in fits.indices {
            let origin = fits[n].origin, cloud = points[n]
            var centroid = D3.zero
            for p in cloud { centroid += p - origin }
            if !cloud.isEmpty { centroid /= Double(cloud.count) }
            let single = children[n].count == 1 ? fits[children[n][0]].origin - origin : nil
            var direction = single ?? centroid
            let length = direction.norm
            if length < 0.01 { direction = D3(0, 1, 0) } else { direction /= length }
            if single == nil {
                // A foot, a hand, a head or a pelvis has no one bone to run
                // along. Square to the model it rests flat, as a sole should.
                let most = max(abs(direction.x), abs(direction.y), abs(direction.z))
                direction = abs(direction.y) == most ? D3(0, direction.y < 0 ? -1 : 1, 0)
                    : abs(direction.x) == most ? D3(direction.x < 0 ? -1 : 1, 0, 0) : D3(0, 0, direction.z < 0 ? -1 : 1)
            }
            var side = D3(0, 0, 1) - direction * direction.z
            if side.norm < 0.2 { side = D3(0, 1, 0) - direction * direction.y }
            let y = side / side.norm, z = direction.crossed(with: y)
            let axes = [direction, y, z]
            var low = D3.zero, high = D3.zero
            if cloud.count >= 8 {
                for k in 0..<3 {
                    let along = cloud.map { ($0 - origin).projected(on: axes[k]) }.sorted()
                    low[k] = along[along.count * 3 / 100]
                    high[k] = along[along.count - 1 - along.count * 3 / 100]
                }
                if single != nil {
                    // A limb's body ends where the next one begins.
                    low.x = max(low.x, -0.05 * length)
                    high.x = min(high.x, 1.05 * length)
                }
            } else {
                let reach = single == nil ? 0.1 : length
                (low, high) = (D3(0, -0.2 * reach, -0.2 * reach), D3(reach, 0.2 * reach, 0.2 * reach))
            }
            for k in 0..<3 where high[k] - low[k] < 0.02 {
                let middle = 0.5 * (low[k] + high[k])
                (low[k], high[k]) = (middle - 0.01, middle + 0.01)
            }
            let middle = (low + high) * 0.5
            fits[n].direction = direction
            fits[n].limb = single != nil
            fits[n].center = origin + direction * middle.x + y * middle.y + z * middle.z
            fits[n].size = high - low
            fits[n].rotation = Quaternion(x: direction, y: y, z: z)
        }
        return (order.map { bone[$0] }, fits, lowest.isFinite ? lowest : 0)
    }
}

/// The collider of one bone: the entity that carries it and what it holds.
struct RagdollCollider {
    var mesh: String
    var shape: Body.Shape?
    var settings: ColliderSettings?
    var scale: V3
    var volume: Double
}

extension RagdollDescription.Shape {
    /// The shape of a bone whose description names none: a capsule for a
    /// limb that is longer than it is wide, a box for everything else.
    static func fitting(_ fit: RagdollFit) -> Self {
        fit.limb && fit.size.x > 0.5 * (fit.size.y + fit.size.z) ? .capsule : .box
    }

    /// The collider that stands for a fitted box. A capsule lies along the
    /// bone when the bone runs to one child, and otherwise along the longest
    /// side of the box. Its radius is the mean of the other two half sides,
    /// and at most half its length, so its caps end where the box did.
    func collider(_ fit: RagdollFit) -> RagdollCollider {
        let size = fit.size
        switch self {
        case .sphere:
            let d = (size.x + size.y + size.z) / 3
            return RagdollCollider(mesh: "sphere", shape: .sphere, scale: V3(repeating: Float(d)), volume: Double.pi / 6 * d * d * d)
        case .box:
            return RagdollCollider(mesh: "cube", scale: V3(size), volume: size.x * size.y * size.z)
        case .capsule:
            let axis = fit.limb || size.x >= max(size.y, size.z) ? 0 : (size.y >= size.z ? 1 : 2)
            let length = size[axis]
            let radius = min(0.25 * (size[(axis + 1) % 3] + size[(axis + 2) % 3]), 0.5 * length)
            var scale = D3(repeating: 2 * radius)
            scale[axis] = length
            let body = Body(shape: .capsule, collider: ColliderSettings(axis: [.x, .y, .z][axis]))
            return RagdollCollider(mesh: "cube", shape: .capsule, settings: body.collider, scale: V3(scale),
                                   volume: body.volume(scale: V3(scale)))
        }
    }
}
