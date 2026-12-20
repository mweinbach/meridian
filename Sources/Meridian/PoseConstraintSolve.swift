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
        guard let name = c.joint, let j = rig.byName[name] else { throw GLTFError("Unknown constraint joint") }
        let node = rig.links[j].node
        switch c.kind {
        case .limitLocation:
            var pose = local[node]
            if pose.matrix != nil { pose.setLocal(pose.transform) }
            let rest = poses[node].translation
            var offset = pose.translation - rest
            if let lo = c.min {
                for k in 0..<3 { offset[k] = Swift.max(offset[k], Float(lo[k])) }
            }
            if let hi = c.max {
                for k in 0..<3 { offset[k] = Swift.min(offset[k], Float(hi[k])) }
            }
            pose.translation = rest + offset
            local[node] = pose
            frames.refresh(from: j, local: local)
            return
        case .limitScale:
            var pose = local[node]
            if pose.matrix != nil { pose.setLocal(pose.transform) }
            let rest = poses[node].scale
            var factor = V3(
                abs(rest.x) > 1e-12 ? pose.scale.x / rest.x : 1,
                abs(rest.y) > 1e-12 ? pose.scale.y / rest.y : 1,
                abs(rest.z) > 1e-12 ? pose.scale.z / rest.z : 1
            )
            if let lo = c.min {
                for k in 0..<3 { factor[k] = Swift.max(factor[k], Float(lo[k])) }
            }
            if let hi = c.max {
                for k in 0..<3 { factor[k] = Swift.min(factor[k], Float(hi[k])) }
            }
            pose.scale = V3(rest.x * factor.x, rest.y * factor.y, rest.z * factor.z)
            local[node] = pose
            frames.refresh(from: j, local: local)
            return
        case .floor:
            guard let goal = c.target else { return }
            let target = try resolve(goal, frames)
            let localNormal = D3(normalized(c.axis ?? V3(0, 1, 0)))
            let planeRot = target.rotation.map { TrackRotation($0).normalized } ?? .identity
            let normal = planeRot.rotate(localNormal)
            let nLen = (normal * normal).sum().squareRoot()
            guard nLen > 1e-12 else { return }
            let unitNormal = normal / nLen
            let origin = D3(target.point)
            let current = D3(frames.frames[j].t)
            let offset = c.floorOffset ?? 0
            let signed = ((current - origin) * unitNormal).sum()
            if signed < offset {
                let pushed = V3(current + unitNormal * (offset - signed))
                let parent = frames.parent(j)
                var pose = local[node]
                if pose.matrix != nil { pose.setLocal(pose.transform) }
                pose.translation = try parent.linearInverse().direction(pushed - parent.t)
                local[node] = pose
                frames.refresh(from: j, local: local)
            }
            return
        case .followPath:
            guard let rawPoint = c.pathPoint else { return }
            var goalPoint = rawPoint
            var goalRotation = c.pathRotation
            if let goal = c.target, goal.joint != nil {
                let anchor = try resolve(goal, frames)
                let aRot = anchor.rotation.map { TrackRotation($0).normalized } ?? .identity
                let scaled = D3(rawPoint) * D3(anchor.scale)
                goalPoint = anchor.point + V3(aRot.rotate(scaled))
                if let r = rawRotationOrNil(c.pathRotation) {
                    goalRotation = (aRot * r).normalized.gltf
                }
            }
            if c.followCurve, let rotation = goalRotation {
                try frames.turn(j, by: (TrackRotation(rotation) * frames.orientation(j).conjugate).normalized, local: &local)
            }
            let parent = frames.parent(j)
            var pose = local[node]
            if pose.matrix != nil { pose.setLocal(pose.transform) }
            pose.translation = try parent.linearInverse().direction(goalPoint - parent.t)
            local[node] = pose
            frames.refresh(from: j, local: local)
            try clamp(limits, frames: &frames, local: &local)
            return
        case .copyLocation, .copyRotation, .limitDistance, .dampedTrack, .stretchTo, .splineIK:
            try applyExtended(c, rig: rig, joint: j, limits: limits, frames: &frames, local: &local)
            return
        case .chain, .aim, .copyTransform, .childOf, .copyScale:
            break
        case .limitRotation:
            return
        }
        guard let goal = c.target else { throw GLTFError("Unknown constraint target") }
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
                let parent = frames.parent(j)
                var pose = local[node]
                if pose.matrix != nil { pose.setLocal(pose.transform) }
                pose.translation = try parent.linearInverse().direction(target.point - parent.t)
                local[node] = pose
                frames.refresh(from: j, local: local)
            }
            try clamp(limits, frames: &frames, local: &local)
        case .childOf:
            var goalPoint = target.point
            var goalRot = target.rotation
            var goalScale = target.scale
            if let inverse = c.inverse {
                let pQuat: Quaternion
                if let r = target.rotation {
                    pQuat = Quaternion(x: Double(r.x), y: Double(r.y), z: Double(r.z), w: Double(r.w)).normalized ?? .identity
                } else {
                    pQuat = .identity
                }
                let parentModel = ConstraintTransform(translation: D3(target.point), quaternion: pQuat, scale: D3(target.scale))
                let combined = parentModel.applied(to: inverse)
                goalPoint = V3(combined.translation)
                let q = combined.quaternion
                goalRot = V4(Float(q.x), Float(q.y), Float(q.z), Float(q.w))
                goalScale = V3(combined.factors)
            }
            if c.rotation, let rotation = goalRot {
                try frames.turn(j, by: (TrackRotation(rotation) * frames.orientation(j).conjugate).normalized, local: &local)
            }
            if c.scaleChannel {
                let parentScale = frames.parent(j).decomposed.scale
                var pose = local[node]
                if pose.matrix != nil { pose.setLocal(pose.transform) }
                pose.scale = V3(
                    abs(parentScale.x) > 1e-6 ? Swift.min(1e4, Swift.max(1e-4, goalScale.x / parentScale.x)) : pose.scale.x,
                    abs(parentScale.y) > 1e-6 ? Swift.min(1e4, Swift.max(1e-4, goalScale.y / parentScale.y)) : pose.scale.y,
                    abs(parentScale.z) > 1e-6 ? Swift.min(1e4, Swift.max(1e-4, goalScale.z / parentScale.z)) : pose.scale.z
                )
                local[node] = pose
                frames.refresh(from: j, local: local)
            }
            if c.position {
                let parent = frames.parent(j)
                var pose = local[node]
                if pose.matrix != nil { pose.setLocal(pose.transform) }
                pose.translation = try parent.linearInverse().direction(goalPoint - parent.t)
                local[node] = pose
                frames.refresh(from: j, local: local)
            }
            try clamp(limits, frames: &frames, local: &local)
        case .copyScale:
            let mask = c.axes ?? [true, true, true]
            let parentScale = frames.parent(j).decomposed.scale
            var pose = local[node]
            if pose.matrix != nil { pose.setLocal(pose.transform) }
            for k in 0..<3 where mask[k] {
                guard abs(parentScale[k]) > 1e-6 else { continue }
                pose.scale[k] = Swift.min(1e4, Swift.max(1e-4, target.scale[k] / parentScale[k]))
            }
            local[node] = pose
            frames.refresh(from: j, local: local)
        case .limitRotation, .limitLocation, .limitScale, .floor, .followPath,
             .copyLocation, .copyRotation, .limitDistance, .dampedTrack, .stretchTo, .splineIK:
            break
        }
    }

    private func rawRotationOrNil(_ v: V4?) -> TrackRotation? {
        v.map { TrackRotation($0).normalized }
    }

    func resolve(_ target: ResolvedTarget, _ frames: PoseFrames) throws -> (point: V3, rotation: V4?, scale: V3) {
        guard let joint = target.joint else { return (target.point, target.rotation, target.scale) }
        guard let rig, let i = rig.byName[joint] else { throw GLTFError("Unknown target joint \(joint)") }
        let parts = frames.frames[i].decomposed
        let frame = TrackRotation(parts.rotation).normalized
        let point = frames.frames[i].t + V3(frame.rotate(D3(target.offset)))
        return (point, (frame * TrackRotation(target.turn)).normalized.gltf, parts.scale)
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
    func clamp(_ limits: [JointLimit], only link: Int? = nil, frames: inout PoseFrames, local: inout [GLTFPose]) throws {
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
