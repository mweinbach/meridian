import Foundation

/// A rig in double precision for generating clips: rest transforms, a pose
/// of offsets from rest in the same form clips store, forward kinematics,
/// turns in model space and two-bone reach. Generators pose it tick by tick
/// and then hand the offsets to the existing key reduction.
struct ClipRig {
    struct Link {
        let parent: Int
        let node: Int
        let name: String?
        let restT: D3
        let restQ: TrackRotation
        let restS: D3
    }

    struct Frame {
        var t: D3
        var q: TrackRotation
        var s: D3
    }

    let links: [Link]
    let byName: [String: Int]
    let byAlias: [String: Int]
    /// Offsets from rest, per link: a turn in the joint's own axes and a
    /// translation in its parent's space.
    var turn: [TrackRotation]
    var shift: [D3]
    private(set) var world: [Frame] = []

    init(_ scene: GLTFScene) throws {
        guard let rig = scene.rig else { throw TrackError("The model has no skin") }
        links = rig.links.map { link in
            var pose = scene.poses[link.node]
            if pose.matrix != nil { pose.setLocal(pose.transform) }
            return Link(parent: link.parent, node: link.node, name: link.name, restT: D3(pose.translation),
                        restQ: TrackRotation(pose.rotation).normalized, restS: D3(pose.scale))
        }
        byName = rig.byName
        byAlias = rig.byAlias.filter { $0.value >= 0 }
        turn = Array(repeating: .identity, count: links.count)
        shift = Array(repeating: D3(0, 0, 0), count: links.count)
        update()
    }

    /// Recompute every frame in model space from the offsets.
    mutating func update() {
        var frames: [Frame] = []
        frames.reserveCapacity(links.count)
        for (i, link) in links.enumerated() {
            let q = (link.restQ * turn[i]).normalized, t = link.restT + shift[i]
            if link.parent < 0 { frames.append(Frame(t: t, q: q, s: link.restS)); continue }
            let p = frames[link.parent]
            frames.append(Frame(t: p.t + p.q.rotate(p.s * t), q: (p.q * q).normalized, s: p.s * link.restS))
        }
        world = frames
    }

    mutating func reset() {
        turn = Array(repeating: .identity, count: links.count)
        shift = Array(repeating: D3(0, 0, 0), count: links.count)
        update()
    }

    /// Rest frames in model space.
    var rest: [Frame] {
        var copy = self
        copy.reset()
        return copy.world
    }

    func position(_ i: Int) -> D3 { world[i].t }

    /// Turn a joint's model-space frame by `r` about its own origin.
    mutating func turnWorld(_ i: Int, by r: TrackRotation) {
        let parentQ = links[i].parent < 0 ? TrackRotation.identity : world[links[i].parent].q
        let target = (r * world[i].q).normalized
        let local = (parentQ.conjugate * target).normalized
        turn[i] = (links[i].restQ.conjugate * local).normalized
        update()
    }

    /// Set a joint's model-space orientation outright.
    mutating func orient(_ i: Int, to q: TrackRotation) {
        turnWorld(i, by: (q * world[i].q.conjugate).normalized)
    }

    /// Turn a joint so the direction to `point` (now) points towards `goal`.
    mutating func aim(_ i: Int, from point: D3, to goal: D3) {
        let o = world[i].t
        turnWorld(i, by: .arc(point - o, goal - o))
    }

    /// Place the end of a two-bone chain at `goal`, bending towards `pole`.
    /// Returns false when the goal was out of reach and the chain stretched.
    @discardableResult
    mutating func reach(root a: Int, joint b: Int, end c: Int, goal: D3, pole: D3) -> Bool {
        let pa = world[a].t, pb = world[b].t, pc = world[c].t
        let upper = norm(pb - pa), lower = norm(pc - pb)
        let request = goal - pa, distance = norm(request)
        guard upper > 0, lower > 0, distance > 1e-9 else { return false }
        let reachable = min(upper + lower - 1e-9, max(abs(upper - lower) + 1e-9, distance))
        let axis = request / distance
        var bend = (pole - pa) - axis * dotD(axis, pole - pa)
        if norm(bend) < 1e-9 { bend = (pb - pa) - axis * dotD(axis, pb - pa) }
        if norm(bend) < 1e-9 { bend = D3(0, 0, 1) - axis * axis.z }
        bend /= norm(bend)
        let along = (upper * upper - lower * lower + reachable * reachable) / (2 * reachable)
        let height = max(0, upper * upper - along * along).squareRoot()
        let knee = pa + axis * along + bend * height
        aim(a, from: pb, to: knee)
        aim(b, from: world[c].t, to: pa + axis * reachable)
        return reachable >= distance - 1e-6
    }

    /// Samples in the form `JointSamples` reduces: the current offsets.
    func append(to samples: inout [JointSamples], joints: [Int]) {
        for (n, i) in joints.enumerated() {
            samples[n].rotation.append(turn[i])
            samples[n].translation.append(shift[i])
            samples[n].scale.append(D3(1, 1, 1))
        }
    }
}

func norm(_ v: D3) -> Double { (v * v).sum().squareRoot() }
func dotD(_ a: D3, _ b: D3) -> Double { (a * b).sum() }

extension TrackRotation {
    /// Shortest turn taking direction `a` to direction `b`.
    static func arc(_ a: D3, _ b: D3) -> TrackRotation {
        let na = norm(a), nb = norm(b)
        guard na > 1e-12, nb > 1e-12 else { return .identity }
        let u = a / na, v = b / nb
        let c = dotD(u, v)
        if c < -1 + 1e-12 {
            let side = abs(u.x) < 0.8 ? D3(1, 0, 0) : D3(0, 1, 0)
            return TrackRotation(axis: cross3(u, side), angle: .pi)
        }
        let axis = cross3(u, v)
        return TrackRotation(w: 1 + c, x: axis.x, y: axis.y, z: axis.z).normalized
    }
}
