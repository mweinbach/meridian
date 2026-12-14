import Foundation

/// Idles and one-shot gestures. Feet stay planted by reach; arms hang from a
/// T-pose first; every motion eases in and out so it can be layered.
extension Game {
    /// A seamless idle: breathing, a slow weight shift and a seeded look
    /// around, with blinks when the model has a morph target named blink.
    func idleSamples(_ rig: inout ClipRig, _ limbs: ClipLimbs, _ body: ClipBody, _ recipe: ClipRecipe, scene: GLTFScene,
                     joints: [Int], into samples: inout [JointSamples]) throws -> (Double, [MorphCurve]?) {
        let ticks = Int((recipe.duration ?? 480).rounded())
        guard (60...PoseClip.maximumTicks).contains(Double(ticks)) else { throw TrackError("An idle lasts 60...216000 ticks") }
        let l = body.legLength, tau = 2 * Double.pi
        let breaths = max(1, (Double(ticks) / 60 / 3.6).rounded())
        let breathe = recipe.breathing ?? 0.035, shift = (recipe.weightShift ?? 0.04) * l, look = recipe.lookAround ?? 0.45
        let seed = recipe.seed ?? 1
        // Noise that loops: blend the signal with itself one period later.
        func loopNoise(_ t: Double, _ salt: UInt64) -> Double {
            let x = t / 60 * 0.3, period = Double(ticks) / 60 * 0.3, w = t / Double(ticks)
            let a = GeneratorSignal.fbm(x, seed: seed &+ salt, octaves: 2, lacunarity: 2, gain: 0.5)
            let b = GeneratorSignal.fbm(x - period, seed: seed &+ salt, octaves: 2, lacunarity: 2, gain: 0.5)
            return a * (1 - w) + b * w
        }
        for t in 0...ticks {
            let time = Double(t), u = time / Double(ticks)
            rig.reset()
            rig.move(limbs.hips, by: body.up * (-0.025 * l) + body.left * (shift * sin(tau * u)))
            rig.turnWorld(limbs.hips, by: body.roll(-0.6 * shift / l * sin(tau * u)))
            let breath = sin(tau * breaths * u)
            for joint in limbs.spine { rig.turnWorld(joint, by: body.pitch(-breathe * breath / Double(max(1, limbs.spine.count)))) }
            if let head = limbs.head {
                let yaw = look * loopNoise(time, 11), pitch = 0.3 * look * loopNoise(time, 29)
                rig.orient(head, to: body.yaw(yaw) * body.pitch(pitch + 0.5 * breathe * breath) * body.rest[head].q)
            }
            plantFeet(&rig, limbs, body)
            for arm in limbs.arms.compactMap({ $0 }) {
                rig.lowerArm(arm, body: body)
                rig.turnWorld(arm.arm, by: body.roll(0))
                rig.turnWorld(arm.forearm, by: body.pitch(-0.2 - 0.05 * breath))
            }
            rig.append(to: &samples, joints: joints)
        }
        // Blinks on any morph target whose name contains "blink".
        var morphs: [MorphCurve] = []
        for (node, names) in scene.morphNames.enumerated() {
            guard let nodeName = scene.nodeNames[node] else { continue }
            for (target, name) in names.enumerated() where name.lowercased().contains("blink") {
                var keys = [CurveKey(tick: 0, value: 0, interpolation: .linear)]
                var at = 70 + Double(GeneratorSignal.unit(seed, target) * 60).rounded()
                while at + 9 < Double(ticks) {
                    keys += [CurveKey(tick: at, value: 0, interpolation: .linear), CurveKey(tick: at + 4, value: 1, interpolation: .linear),
                             CurveKey(tick: at + 9, value: 0, interpolation: .linear)]
                    at += 150 + (GeneratorSignal.unit(seed, Int(at)) * 120).rounded()
                }
                keys.append(CurveKey(tick: Double(ticks), value: 0, interpolation: .linear))
                morphs.append(MorphCurve(node: nodeName, target: target, curve: Curve(keys: keys)))
            }
        }
        return (Double(ticks), morphs.isEmpty ? nil : morphs)
    }

    /// Feet back on their rest ankles, knees bending forward.
    func plantFeet(_ rig: inout ClipRig, _ limbs: ClipLimbs, _ body: ClipBody) {
        for (side, leg) in limbs.legs.enumerated() {
            guard let leg, let ankle = body.ankles[side] else { continue }
            rig.reach(root: leg.thigh, joint: leg.shin, end: leg.foot, goal: ankle,
                      pole: rig.position(leg.shin) + body.forward * body.legLength)
            rig.orient(leg.foot, to: body.rest[leg.foot].q)
        }
    }

    /// One gesture eased in over the first quarter and out over the last,
    /// or, for sit and stand, carried through the whole duration.
    func gestureSamples(_ rig: inout ClipRig, _ limbs: ClipLimbs, _ body: ClipBody, _ recipe: ClipRecipe,
                        joints: [Int], into samples: inout [JointSamples]) throws -> Double {
        let ticks = Int((recipe.duration ?? (recipe.kind == .sit || recipe.kind == .stand ? 90 : 120)).rounded())
        guard (8...PoseClip.maximumTicks).contains(Double(ticks)) else { throw TrackError("A gesture lasts 8...216000 ticks") }
        let side = recipe.side == "left" ? 0 : 1
        let l = body.legLength, tau = 2 * Double.pi, count = recipe.count ?? (recipe.kind == .wave ? 3 : 2)
        func smooth(_ x: Double) -> Double { let u = min(1, max(0, x)); return u * u * (3 - 2 * u) }
        let point: D3? = recipe.at.map { D3($0[0], $0.count > 1 ? $0[1] : 0, $0.count > 2 ? $0[2] : 0) }
        if (recipe.kind == .point || recipe.kind == .reach), point == nil, recipe.at != nil { throw TrackError("at must be [x,y,z]") }
        let needsArm: Set<ClipRecipe.Kind> = [.wave, .point, .reach]
        if needsArm.contains(recipe.kind), limbs.arms[side] == nil { throw TrackError("No \(side == 0 ? "left" : "right") arm found; map its joints") }
        if [.nod, .shakeHead, .look].contains(recipe.kind), limbs.head == nil { throw TrackError("No head joint found; map joints.head") }
        for t in 0...ticks {
            let u = Double(t) / Double(ticks)
            let e = smooth(u / 0.25) * smooth((1 - u) / 0.25)
            rig.reset()
            var sit = 0.0
            if recipe.kind == .sit { sit = smooth(u) } else if recipe.kind == .stand { sit = 1 - smooth(u) }
            if sit > 0 {
                let depth = recipe.amount ?? 0.42 * l
                rig.move(limbs.hips, by: body.up * (-depth * sit) - body.forward * (0.38 * l * sit))
                let lean = 0.5 * sin(.pi * sit) + 0.12 * sit
                for joint in limbs.spine { rig.turnWorld(joint, by: body.pitch(lean / Double(max(1, limbs.spine.count)))) }
            }
            if let head = limbs.head {
                switch recipe.kind {
                case .nod: rig.orient(head, to: body.pitch((recipe.amount ?? 0.25) * e * max(0, sin(tau * count * u))) * body.rest[head].q)
                case .shakeHead: rig.orient(head, to: body.yaw((recipe.amount ?? 0.4) * e * sin(tau * count * u)) * body.rest[head].q)
                case .look:
                    if let point {
                        let eye = body.rest[head].t, d = point - eye
                        let flat = D3(d.x, 0, d.z)
                        let yaw = atan2(dotD(cross3(body.forward, flat), body.up), dotD(body.forward, flat))
                        let pitch = -atan2(d.y, max(1e-9, norm(flat)))
                        rig.orient(head, to: body.yaw(yaw * e) * body.pitch(pitch * e) * body.rest[head].q)
                    } else {
                        rig.orient(head, to: body.yaw((recipe.amount ?? 0.6) * e) * body.rest[head].q)
                    }
                default: rig.orient(head, to: body.rest[head].q)
                }
            }
            plantFeet(&rig, limbs, body)
            for (k, arm) in limbs.arms.enumerated() {
                guard let arm else { continue }
                rig.lowerArm(arm, body: body)
                guard k == side, needsArm.contains(recipe.kind) else {
                    rig.turnWorld(arm.forearm, by: body.pitch(-0.2))
                    continue
                }
                let shoulder = rig.position(arm.arm), down = rig.position(arm.hand)
                let upper = norm(rig.position(arm.forearm) - shoulder), total = upper + norm(rig.position(arm.hand) - rig.position(arm.forearm))
                let outward = body.left * (k == 0 ? 1 : -1)
                switch recipe.kind {
                case .wave:
                    let raised = shoulder + (outward * 0.55 + body.up * 0.35 + body.forward * 0.15) * upper
                    let elbow = rig.position(arm.forearm)
                    rig.aim(arm.arm, from: elbow, to: elbow + (raised - elbow) * e)
                    let swing = (recipe.amount ?? 0.45) * sin(tau * count * u) * e
                    let hand = rig.position(arm.hand), elbowNow = rig.position(arm.forearm)
                    let up = (body.up * cos(swing) + outward * sin(swing)) * norm(hand - elbowNow)
                    rig.aim(arm.forearm, from: hand, to: hand + (elbowNow + up - hand) * e)
                case .point:
                    let goal = point ?? shoulder + body.forward * 2 + body.up * 0.2
                    let straight = shoulder + (goal - shoulder) / max(1e-9, norm(goal - shoulder)) * (total * 0.995)
                    rig.reach(root: arm.arm, joint: arm.forearm, end: arm.hand, goal: down + (straight - down) * e,
                              pole: shoulder - body.up * l + outward * l * 0.3)
                case .reach:
                    let goal = point ?? shoulder + body.forward * total * 0.8
                    rig.reach(root: arm.arm, joint: arm.forearm, end: arm.hand, goal: down + (goal - down) * e,
                              pole: shoulder - body.up * l - body.forward * l * 0.5 + outward * l * 0.3)
                default: break
                }
            }
            rig.append(to: &samples, joints: joints)
        }
        return Double(ticks)
    }
}
