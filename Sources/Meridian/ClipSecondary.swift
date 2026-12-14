import Foundation

/// Secondary motion and transitions, both built on another clip of the same
/// model: the source is sampled tick by tick, changed, and reduced to keys.
extension Game {
    /// A clip's length in ticks and whether it loops, imported or authored.
    func clipTicks(_ scene: GLTFScene, _ name: String) throws -> (ticks: Int, loops: Bool) {
        guard let clip = scene.clips.first(where: { $0.name == name }) else { throw TrackError("The model has no clip named '\(name)'") }
        return (max(1, Int((Double(clip.duration) * 60).rounded())), clip.authored?.loops ?? true)
    }

    /// Put the rig in a clip's pose at a tick.
    func pose(_ rig: inout ClipRig, scene: GLTFScene, clip: String, tick: Double, loop: Bool) throws {
        let local = try scene.sampled(PoseSample(current: ClipSample(clip: clip, time: Float(tick / 60), loop: loop)))
        for (i, link) in rig.links.enumerated() {
            let offset = JointOffset(rest: scene.poses[link.node], posed: local[link.node])
            rig.turn[i] = offset.turn.normalized
            rig.shift[i] = D3(offset.translation[0], offset.translation[1], offset.translation[2])
        }
        rig.update()
    }

    /// Every named joint's offsets as curves, for a clip built from samples.
    func clipJoints(_ rig: ClipRig, _ scene: GLTFScene, _ samples: [JointSamples], _ joints: [Int], _ tolerance: PoseTolerance) throws -> [JointCurves] {
        var out: [JointCurves] = []
        for (n, i) in joints.enumerated() {
            let (r, t, s) = try samples[n].curves(tolerance, start: 0)
            guard r != nil || t != nil || s != nil else { continue }
            out.append(JointCurves(joint: rig.links[i].name!, rotation: r, translation: t, scale: s))
        }
        return out
    }

    /// Overlap down a chain (a tail, hair, antennae, a cape's bones): each
    /// bone's tip trails where the source clip puts it through a damped
    /// spring, then the bone turns towards the trailing tip. The spring runs
    /// two cycles before the recorded one and the seam is eased closed.
    func secondaryClip(scene: GLTFScene, model: String, rig: inout ClipRig, recipe: ClipRecipe, tolerance: PoseTolerance) throws -> PoseClip {
        guard let source = recipe.clip else { throw TrackError("secondary needs clip, the motion to add overlap to") }
        guard let names = recipe.chain, names.count >= 2 else { throw TrackError("secondary needs chain: at least two joints from root to tip") }
        let chain = try names.map { name -> Int in
            guard let i = rig.byName[name] else { throw TrackError("No joint named '\(name)'") }
            return i
        }
        for k in 1..<chain.count {
            var p = rig.links[chain[k]].parent
            while p >= 0 && p != chain[k - 1] { p = rig.links[p].parent }
            guard p == chain[k - 1] else { throw TrackError("\(names[k]) is not below \(names[k - 1]); list the chain from root to tip") }
        }
        let (ticks, _) = try clipTicks(scene, source)
        let joints = rig.links.indices.filter { rig.links[$0].name != nil && scene.poses[rig.links[$0].node].matrix == nil }
        var samples = Array(repeating: JointSamples(), count: joints.count)
        let omega = 2 * Double.pi * max(0.05, recipe.frequency ?? 2.5) * (1 - 0.6 * min(1, max(0, recipe.drag ?? 0.3)))
        let zeta = max(0, recipe.dampingRatio ?? 0.4), droop = recipe.gravity ?? 0
        var tips: [D3] = [], speeds: [D3] = []
        let dt = 1.0 / 60 / 4
        for t in 0...(3 * ticks) {
            try pose(&rig, scene: scene, clip: source, tick: Double(t % ticks), loop: true)
            for k in 0..<(chain.count - 1) {
                let origin = rig.position(chain[k]), goal = rig.position(chain[k + 1]), length = norm(goal - origin)
                if tips.count <= k { tips.append(goal); speeds.append(D3(0, 0, 0)) }
                for _ in 0..<4 {
                    let a = (goal - tips[k]) * (omega * omega) - speeds[k] * (2 * zeta * omega) - D3(0, droop, 0)
                    speeds[k] += a * dt
                    tips[k] += speeds[k] * dt
                }
                let reach = tips[k] - origin
                if norm(reach) > 1e-9 { tips[k] = origin + reach / norm(reach) * length }
                rig.aim(chain[k], from: goal, to: tips[k])
            }
            if t >= 2 * ticks { rig.append(to: &samples, joints: joints) }
        }
        var clip = PoseClip(model: model, duration: Double(ticks), joints: try clipJoints(rig, scene, samples, joints, tolerance))
        clip = try clip.loopMatched(blend: Double(min(12, ticks / 4)))
        return clip
    }

    /// An in-between from one clip to another over `duration` ticks: both
    /// keep playing while the pose blends, and the destination starts at the
    /// tick whose foot placement best matches the source, so steps carry on.
    func transitionClip(scene: GLTFScene, model: String, rig: ClipRig, limbs: ClipLimbs, recipe: ClipRecipe,
                        tolerance: PoseTolerance) throws -> (PoseClip, Double) {
        guard let from = recipe.clip, let to = recipe.to else { throw TrackError("transition needs clip and to") }
        let (_, fromLoops) = try clipTicks(scene, from)
        let (toTicks, toLoops) = try clipTicks(scene, to)
        let blend = Int((recipe.duration ?? 20).rounded())
        guard (1...3600).contains(blend) else { throw TrackError("A transition lasts 1...3600 ticks") }
        let start = recipe.fromTick ?? 0
        var a = rig, b = rig
        func feet(_ r: ClipRig) -> [D3] {
            let hips = r.position(limbs.hips) * D3(1, 0, 1)
            return limbs.legs.compactMap { $0 }.map { r.position($0.foot) - hips }
        }
        var land: Double
        if let toTick = recipe.toTick {
            land = toTick - Double(blend)
        } else {
            try pose(&a, scene: scene, clip: from, tick: start, loop: fromLoops)
            let want = feet(a)
            var best = Double.infinity
            land = 0
            for t in 0..<toTicks {
                try pose(&b, scene: scene, clip: to, tick: Double(t), loop: toLoops)
                let have = feet(b)
                let cost = zip(want, have).reduce(0.0) { $0 + dotD($1.0 - $1.1, $1.0 - $1.1) }
                if cost < best - 1e-12 { best = cost; land = Double(t) }
            }
        }
        if toLoops { land -= Double(toTicks) * (land / Double(toTicks)).rounded(.down) }
        let joints = rig.links.indices.filter { rig.links[$0].name != nil && scene.poses[rig.links[$0].node].matrix == nil }
        var samples = Array(repeating: JointSamples(), count: joints.count)
        for t in 0...blend {
            try pose(&a, scene: scene, clip: from, tick: start + Double(t), loop: fromLoops)
            try pose(&b, scene: scene, clip: to, tick: land + Double(t), loop: toLoops)
            let u = Double(t) / Double(blend), w = u * u * (3 - 2 * u)
            for (n, i) in joints.enumerated() {
                let qa = a.turn[i], qb = b.turn[i].near(qa)
                samples[n].rotation.append(qa.slerp(qb, w).normalized)
                samples[n].translation.append(a.shift[i] + (b.shift[i] - a.shift[i]) * w)
                samples[n].scale.append(D3(1, 1, 1))
            }
        }
        let clip = PoseClip(model: model, duration: Double(blend), loop: false, joints: try clipJoints(rig, scene, samples, joints, tolerance))
        var resume = land + Double(blend)
        if toLoops { resume -= Double(toTicks) * (resume / Double(toTicks)).rounded(.down) }
        return (clip, resume)
    }
}
