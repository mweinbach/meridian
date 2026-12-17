import Foundation

extension Game {
    /// Generate a pose clip for a rigged model from a recipe, store it under
    /// `name` like any authored clip, and measure it as it plays back.
    @discardableResult
    public func generateClip(model key: String, name: String, recipe: ClipRecipe,
                             tolerance: PoseTolerance = PoseTolerance()) throws -> GeneratedClip {
        guard tolerance.isValid else { throw TrackError("Tolerances must be 0...1") }
        guard let scene = assets.models[key]?.scene, scene.rig != nil else { throw TrackError("Model \(key) has no skin") }
        var rig = try ClipRig(scene)
        let limbs = try ClipLimbs(rig, mapping: TravelBody.bipedMapping(recipe.joints, rig: rig))
        let body = try ClipBody(rig, limbs, forward: recipe.forward)
        let joints = rig.links.indices.filter { rig.links[$0].name != nil && scene.poses[rig.links[$0].node].matrix == nil }
        var samples = Array(repeating: JointSamples(), count: joints.count)
        var clip = PoseClip(model: key, duration: 1)
        var report = GeneratedClip(name: name, duration: 0, joints: 0, keys: 0, loop: true, roles: limbs.roles)
        var planted: [[(tick: Int, flat: Bool)]] = [[], []]
        var feet = limbs.legs.map { $0?.foot }
        // Six legs measure their knees against each leg's own bend.
        var sprawled: [TravelLeg]?
        let manyLegged = try Self.manyLegged(recipe, rig: rig)

        switch recipe.kind {
        case _ where manyLegged != nil:
            let cycle = try leggedCycle(&rig, recipe: recipe, legs: manyLegged!, joints: joints, into: &samples)
            clip.duration = Double(cycle.period)
            if recipe.rootMotion ?? false { clip.rootMotion = PoseRootMotion(joint: rig.links[limbs.hips].name!, mode: .accumulate) }
            report.rootSpeed = cycle.speed
            report.roles = cycle.body.roles
            planted = cycle.planted
            feet = cycle.body.legs.map(\.foot)
            if cycle.body.hexapod { sprawled = cycle.body.legs }
        case .trot, .pace, .canter, .gallop:
            throw TrackError("\(recipe.kind.rawValue) is a four-legged gait")
        case .tripod, .ripple:
            throw TrackError("\(recipe.kind.rawValue) is a six-legged gait")
        case .walk, .jog, .run, .sneak:
            let gait = Gait(recipe, legLength: body.legLength)
            guard gait.cadence.isFinite, gait.cadence >= 10, gait.stride.isFinite, gait.stride >= 0 else {
                throw TrackError("Cadence must be at least 10 steps a minute and stride a positive length")
            }
            let ticks = max(8, Int((7200 / gait.cadence).rounded()))
            let distance = 2 * gait.stride
            let rootMotion = recipe.rootMotion ?? false
            for t in 0...ticks {
                let plans = gait.pose(&rig, limbs, body, phase: Double(t) / Double(ticks), distance: distance, rootMotion: rootMotion)
                for side in 0..<2 { if let plan = plans[side] { planted[side].append((t, plan.flat)) } }
                rig.append(to: &samples, joints: joints)
            }
            clip.duration = Double(ticks)
            if rootMotion { clip.rootMotion = PoseRootMotion(joint: rig.links[limbs.hips].name!, mode: .accumulate) }
            report.rootSpeed = distance / (Double(ticks) / 60)
        case .idle:
            (clip.duration, clip.morphs) = try idleSamples(&rig, limbs, body, recipe, scene: scene, joints: joints, into: &samples)
        case .wave, .point, .reach, .nod, .shakeHead, .look, .sit, .stand:
            clip.duration = try gestureSamples(&rig, limbs, body, recipe, joints: joints, into: &samples)
            clip.loop = false
            report.loop = false
        case .secondary:
            clip = try secondaryClip(scene: scene, model: key, rig: &rig, recipe: recipe, tolerance: tolerance)
        case .transition:
            let (made, resume) = try transitionClip(scene: scene, model: key, rig: rig, limbs: limbs, recipe: recipe, tolerance: tolerance)
            clip = made
            report.loop = false
            report.continueAt = resume
        }
        if recipe.kind != .secondary && recipe.kind != .transition {
            for (n, i) in joints.enumerated() {
                let (r, t, s) = try samples[n].curves(tolerance, start: 0)
                guard r != nil || t != nil || s != nil else { continue }
                clip.joints.append(JointCurves(joint: rig.links[i].name!, rotation: r, translation: t, scale: s))
            }
        }
        try setPoseClip(clip, named: name)
        report.duration = clip.duration
        report.joints = clip.joints.count
        report.keys = clip.joints.reduce(0) { $0 + [$1.rotation, $1.translation, $1.scale].compactMap { $0?.first?.keys.count }.reduce(0, +) }
        if planted.allSatisfy(\.isEmpty), recipe.kind != .secondary, recipe.kind != .transition {
            // Idles and gestures keep both feet down throughout.
            let all = (0...Int(clip.duration.rounded(.up))).map { (tick: $0, flat: true) }
            planted = feet.map { _ in all }
        }
        try measure(clip, named: name, limbs: limbs, body: body, feet: feet, planted: planted, sprawled: sprawled, report: &report)
        return report
    }

    /// Play the stored clip back through the model and measure it: planted
    /// foot drift in the world, the loop seam, knee direction and limits.
    private func measure(_ clip: PoseClip, named name: String, limbs: ClipLimbs, body: ClipBody, feet: [Int?],
                         planted: [[(tick: Int, flat: Bool)]], sprawled: [TravelLeg]? = nil, report: inout GeneratedClip) throws {
        guard let scene = assets.models[clip.model]?.scene, let rig = scene.rig else { return }
        let ticks = Int(clip.duration.rounded(.up))
        var poses: [[GLTFPose]] = []
        for t in 0...ticks {
            poses.append(try scene.sampled(PoseSample(current: ClipSample(clip: name, time: Float(Double(t) / 60), loop: false))))
        }
        let frames = poses.map { PoseFrames(rig, local: $0) }
        func at(_ t: Int, _ i: Int) -> D3 { D3(frames[t].frames[i].t) }
        var seam = 0.0
        for link in rig.links where link.name != nil {
            let a = TrackRotation(poses[0][link.node].rotation), b = TrackRotation(poses[ticks][link.node].rotation)
            seam = max(seam, a.angle(to: b))
        }
        report.loopSeam = report.loop ? seam : nil
        if planted.contains(where: { !$0.isEmpty }) {
            let speed = report.rootSpeed ?? 0
            var slide = 0.0
            for (side, foot) in feet.enumerated() where side < planted.count {
                guard let link = foot else { continue }
                var anchor: D3?
                for entry in planted[side] {
                    guard entry.flat, entry.tick <= ticks else { anchor = nil; continue }
                    let travel = clip.rootMotion == nil ? body.forward * (speed * Double(entry.tick) / 60) : D3(0, 0, 0)
                    let p = at(entry.tick, link) + travel
                    if let a = anchor { slide = max(slide, norm(p - a)) } else { anchor = p }
                }
            }
            report.footSlide = slide
        }
        var backwards = 0
        for t in 0...ticks {
            for leg in sprawled ?? [] where leg.bentBackwards(hip: at(t, leg.thigh), knee: at(t, leg.shin), ankle: at(t, leg.foot), left: body.left) {
                backwards += 1
            }
            for leg in sprawled == nil ? limbs.legs.compactMap({ $0 }) : [] {
                let hip = at(t, leg.thigh), knee = at(t, leg.shin), ankle = at(t, leg.foot)
                let line = ankle - hip, n = norm(line)
                guard n > 1e-9 else { continue }
                let off = knee - hip - line * (dotD(knee - hip, line) / (n * n))
                if dotD(off, body.forward) < -0.005 * body.legLength { backwards += 1 }
            }
        }
        report.kneeBackwards = backwards
        var violations = 0
        for limit in scene.jointLimits {
            guard let i = rig.byName[limit.joint] else { continue }
            let node = rig.links[i].node
            for pose in poses {
                let angles = JointOffset(rest: scene.poses[node], posed: pose[node]).rotation
                if (0..<3).contains(where: { angles[$0] < limit.min[$0] - 1e-3 || angles[$0] > limit.max[$0] + 1e-3 }) { violations += 1 }
            }
        }
        report.limitViolations = violations
    }
}
