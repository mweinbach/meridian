import Foundation

extension GLTFScene {
    /// Evaluate constraints in authored order after forward kinematics. Each
    /// sees the result of the ones before it.
    func constrain(_ constraints: [ConstraintSample], local: inout [GLTFPose]) throws {
        guard !constraints.isEmpty else { return }
        guard let rig else { throw GLTFError("Constraints need a skin") }
        var frames = PoseFrames(rig, local: local)
        for c in constraints {
            let before = local
            try apply(c, rig: rig, frames: &frames, local: &local)
            if c.influence < 1 {
                for n in local.indices where local[n].matrix == nil {
                    var blended = before[n]
                    if blended.matrix != nil { blended.setLocal(blended.transform) }
                    try blended.blend(towards: local[n], c.influence)
                    local[n] = blended
                }
                frames = PoseFrames(rig, local: local)
            }
        }
    }

    private func apply(_ c: ConstraintSample, rig: GLTFRig, frames: inout PoseFrames, local: inout [GLTFPose]) throws {
        let limits = jointLimits.isEmpty ? c.limits
            : c.limits + jointLimits.filter { own in !c.limits.contains { $0.joint == own.joint } }
        if c.kind == .limitRotation { return try clamp(limits, frames: &frames, local: &local) }
        guard let name = c.joint, let j = rig.byName[name], let goal = c.target else { throw GLTFError("Unknown constraint joint") }
        let target = try resolve(goal, frames)
        switch c.kind {
        case .chain:
            guard let rootName = c.root, let root = rig.byName[rootName] else { throw GLTFError("Unknown chain root") }
            try solveChain(root: root, tip: j, target: target.point, pole: try c.pole.map { try resolve($0, frames).point },
                           iterations: c.iterations, limits: limits, frames: &frames, local: &local)
        case .aim:
            try aim(j, at: target.point, axis: c.axis, up: c.up, frames: &frames, local: &local)
            try clamp(limits, frames: &frames, local: &local)
        case .copyTransform:
            if c.rotation, let rotation = target.rotation {
                try frames.turn(j, by: (TrackRotation(rotation) * frames.orientation(j).conjugate).normalized, local: &local)
            }
            if c.position {
                let node = rig.links[j].node, parent = frames.parent(j)
                var pose = local[node]
                if pose.matrix != nil { pose.setLocal(pose.transform) }
                pose.translation = try parent.linearInverse().direction(target.point - parent.t)
                local[node] = pose
                frames.refresh(from: j, local: local)
            }
            try clamp(limits, frames: &frames, local: &local)
        case .limitRotation: break
        }
    }

    private func resolve(_ target: ResolvedTarget, _ frames: PoseFrames) throws -> (point: V3, rotation: V4?) {
        guard let joint = target.joint else { return (target.point, target.rotation) }
        guard let rig, let i = rig.byName[joint] else { throw GLTFError("Unknown target joint \(joint)") }
        let frame = frames.orientation(i)
        let point = frames.frames[i].t + V3(frame.rotate(D3(target.offset)))
        return (point, (frame * TrackRotation(target.turn)).normalized.gltf)
    }

    /// Chain links from root to tip, including helper nodes between joints.
    func chain(root: Int, tip: Int) -> [Int] {
        guard let rig else { return [] }
        var path = [tip], i = tip
        while i != root && i >= 0 { i = rig.links[i].parent; path.append(i) }
        return i == root ? path.reversed() : []
    }

    private func solveChain(root: Int, tip: Int, target: V3, pole: V3?, iterations: Int, limits: [JointLimit],
                            frames: inout PoseFrames, local: inout [GLTFPose]) throws {
        let links = chain(root: root, tip: tip)
        guard links.count >= 2 else { throw GLTFError("Invalid chain") }
        let hand = frames.orientation(tip)
        for _ in 0..<(limits.isEmpty ? 1 : 4) {
            let points = links.map { D3(frames.frames[$0].t) }
            guard let goal = ChainIK.solve(points, target: D3(target), pole: pole.map(D3.init), iterations: iterations) else {
                throw GLTFError("Invalid chain lengths or target")
            }
            for k in 0..<(links.count - 1) {
                let now = D3(frames.frames[links[k + 1]].t - frames.frames[links[k]].t)
                let want = goal[k + 1] - D3(frames.frames[links[k]].t)
                try frames.turn(links[k], by: TrackRotation(from: now, to: want), local: &local)
                try clamp(limits, only: links[k], frames: &frames, local: &local)
            }
        }
        // Keep the hand or foot facing the way the motion had it.
        try frames.turn(tip, by: (hand * frames.orientation(tip).conjugate).normalized, local: &local)
        try clamp(limits, only: tip, frames: &frames, local: &local)
    }

    private func aim(_ j: Int, at point: V3, axis: V3?, up: V3?, frames: inout PoseFrames, local: inout [GLTFPose]) throws {
        guard let rig else { return }
        let rest = try rig.links[j].world.linearInverse()
        let pointer = normalized(axis ?? rest.direction(V3(0, 0, 1)))
        let current = frames.frames[j].direction(pointer), want = point - frames.frames[j].t
        guard length(want) > 1e-6, length(current) > 0 else { return }
        try frames.turn(j, by: TrackRotation(from: D3(current), to: D3(want)), local: &local)
        guard let up else { return }
        // Roll about the aim so the up axis lies in the plane of aim and model up.
        let aim = D3(normalized(want)), side = D3(normalized(frames.frames[j].direction(normalized(up))))
        func flat(_ v: D3) -> D3 { v - aim * (v * aim).sum() }
        let have = flat(side), need = flat(D3(0, 1, 0))
        guard (have * have).sum() > 1e-12, (need * need).sum() > 1e-12 else { return }
        let angle = atan2((cross3(have, need) * aim).sum(), (have * need).sum())
        try frames.turn(j, by: TrackRotation(axis: aim, angle: angle), local: &local)
    }

    /// Clamp joints' offsets from rest to their yaw, pitch and roll bounds.
    private func clamp(_ limits: [JointLimit], only link: Int? = nil, frames: inout PoseFrames, local: inout [GLTFPose]) throws {
        guard let rig else { return }
        for limit in limits {
            guard let i = rig.byName[limit.joint], link == nil || link == i else { continue }
            let node = rig.links[i].node
            guard local[node].matrix == nil else { continue }
            let offset = (TrackRotation(poses[node].rotation).conjugate * TrackRotation(local[node].rotation)).normalized
            let angles = offset.angles
            let bounded = (0..<3).map { min(limit.max[$0], max(limit.min[$0], angles[$0])) }
            guard bounded != angles else { continue }
            local[node].rotation = (TrackRotation(poses[node].rotation) *
                                    TrackRotation(yaw: bounded[0], pitch: bounded[1], roll: bounded[2])).normalized.gltf
            frames.refresh(from: i, local: local)
        }
    }
}
