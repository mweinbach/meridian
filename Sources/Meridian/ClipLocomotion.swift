import Foundation

/// Walk, jog, run and sneak cycles. Feet are placed by two-bone reach so a
/// planted foot keeps still in the world while the body moves at the
/// reported root speed; heel and toe roll pivot about the contact point.
struct Gait {
    var stride, cadence, stance, stepHeight, bounce, sway, twist, armSwing, elbow, lean, crouch, heel, toe, headPitch: Double
    var runs: Bool
}

extension Gait {
    /// Presets per kind, in leg lengths and radians, then the mood, then any explicit field.
    init(_ recipe: ClipRecipe, legLength l: Double) {
        switch recipe.kind {
        case .jog: self = Gait(stride: 1.0 * l, cadence: 150, stance: 0.42, stepHeight: 0.16 * l, bounce: 0.05 * l, sway: 0.02 * l,
                               twist: 0.1, armSwing: 0.5, elbow: 1.3, lean: 0.1, crouch: 0.05 * l, heel: 0.12, toe: 0.45, headPitch: 0, runs: true)
        case .run: self = Gait(stride: 1.35 * l, cadence: 168, stance: 0.36, stepHeight: 0.24 * l, bounce: 0.06 * l, sway: 0.015 * l,
                               twist: 0.14, armSwing: 0.8, elbow: 1.5, lean: 0.2, crouch: 0.06 * l, heel: 0.06, toe: 0.55, headPitch: 0, runs: true)
        case .sneak: self = Gait(stride: 0.5 * l, cadence: 80, stance: 0.7, stepHeight: 0.14 * l, bounce: 0.015 * l, sway: 0.035 * l,
                                 twist: 0.06, armSwing: 0.12, elbow: 1.0, lean: 0.3, crouch: 0.16 * l, heel: 0.05, toe: 0.3, headPitch: -0.15, runs: false)
        default: self = Gait(stride: 0.75 * l, cadence: 112, stance: 0.62, stepHeight: 0.1 * l, bounce: 0.03 * l, sway: 0.03 * l,
                             twist: 0.08, armSwing: 0.3, elbow: 0.25, lean: 0.04, crouch: 0.03 * l, heel: 0.22, toe: 0.4, headPitch: 0, runs: false)
        }
        switch recipe.mood ?? .neutral {
        case .tired: stride *= 0.85; cadence *= 0.85; stepHeight *= 0.6; armSwing *= 0.5; lean += 0.12; headPitch += 0.3; bounce *= 0.7
        case .sad: stride *= 0.8; cadence *= 0.9; armSwing *= 0.3; lean += 0.08; headPitch += 0.45; stepHeight *= 0.7
        case .proud: stride *= 1.05; armSwing *= 1.25; lean -= 0.06; headPitch -= 0.12; sway *= 0.8
        case .happy: bounce *= 1.7; stepHeight *= 1.3; cadence *= 1.08; armSwing *= 1.2
        case .neutral: break
        }
        if let v = recipe.cadence { cadence = v }
        if let v = recipe.strideLength { stride = v }
        if let speed = recipe.speed {
            if recipe.strideLength != nil, recipe.cadence == nil { cadence = speed * 60 / stride } else { stride = speed * 60 / cadence }
        }
        if let v = recipe.stance { stance = v }
        if let v = recipe.stepHeight { stepHeight = v }
        if let v = recipe.bounce { bounce = v }
        if let v = recipe.hipSway { sway = v }
        if let v = recipe.hipTwist { twist = v }
        if let v = recipe.armSwing { armSwing = v }
        if let v = recipe.elbowBend { elbow = v }
        if let v = recipe.lean { lean = v }
        if let v = recipe.crouch { crouch = v }
        if let v = recipe.heelRoll { heel = v }
        if let v = recipe.toeRoll { toe = v }
    }
}

/// Where a foot is at one phase of the cycle: the ankle goal in model space,
/// its pitch (positive lifts the toes) and whether it is planted flat.
struct FootPlan {
    var ankle: D3
    var pitch: Double
    var flat: Bool
}

extension Gait {
    func foot(phase p: Double, rest: D3, body: ClipBody, distance d: Double, travel: Double) -> FootPlan {
        let s = min(0.9, max(0.1, stance)), a = s * d / 2
        let heelEnd = 0.15, toeStart = 0.65
        func pivot(_ theta: Double) -> D3 {
            let v = theta >= 0 ? body.forward * body.heelBack + body.up * body.ankleHeight
                               : body.forward * -body.toeFront + body.up * body.ankleHeight
            return body.pitch(-theta).rotate(v) - v
        }
        var along: Double, lift = 0.0, theta: Double, flat = false
        if p < s {
            let u = p / s
            along = a - 2 * a * u
            if u < heelEnd { theta = heel * (1 - u / heelEnd) }
            else if u > toeStart { theta = -toe * (u - toeStart) / (1 - toeStart) }
            else { theta = 0; flat = u > heelEnd + 0.02 && u < toeStart - 0.02 }
        } else {
            let u = (p - s) / (1 - s), m = -d * (1 - s)
            let u2 = u * u, u3 = u2 * u
            along = (2 * u3 - 3 * u2 + 1) * -a + (u3 - 2 * u2 + u) * m + (-2 * u3 + 3 * u2) * a + (u3 - u2) * m
            lift = stepHeight * 16 * u2 * (1 - u) * (1 - u)
            let e = u2 * (3 - 2 * u)
            theta = -toe + (heel + toe) * e
        }
        let flatAnkle = D3(rest.x, body.ankleHeight, rest.z) * D3(1, 0, 1) + body.up * body.ankleHeight
            + body.forward * (along + travel) + body.up * lift
        return FootPlan(ankle: flatAnkle + pivot(theta), pitch: theta, flat: flat)
    }

    /// Pose one tick of the cycle. `phase` runs 0...1 over the cycle; with
    /// root motion the hips travel `distance` per cycle and so do the feet.
    func pose(_ rig: inout ClipRig, _ limbs: ClipLimbs, _ body: ClipBody, phase: Double, distance d: Double, rootMotion: Bool) -> [FootPlan?] {
        rig.reset()
        let s = min(0.9, max(0.1, stance)), tau = 2 * Double.pi
        let travel = rootMotion ? d * phase : 0
        let lowest = runs ? -1.0 : 1.0
        var hips = body.up * (-crouch + lowest * bounce * 0.5 * cos(2 * tau * (phase - s / 2)))
        hips += body.left * (sway * cos(tau * (phase - s / 2))) + body.forward * travel
        rig.move(limbs.hips, by: hips)
        let twistNow = -twist * cos(tau * phase)
        rig.turnWorld(limbs.hips, by: body.yaw(twistNow) * body.roll(0.25 * twist * sin(tau * (phase - s / 2))))
        let plans: [FootPlan?] = limbs.legs.enumerated().map { side, leg in
            guard leg != nil, let rest = body.ankles[side] else { return nil }
            let p = (phase + (side == 0 ? 0 : 0.5)).truncatingRemainder(dividingBy: 1)
            return foot(phase: p, rest: rest, body: body, distance: d, travel: travel)
        }
        // Lower the hips wherever a leg could not reach its foot.
        var drop = 0.0
        for (side, leg) in limbs.legs.enumerated() {
            guard let leg, let plan = plans[side] else { continue }
            let thigh = rig.position(leg.thigh), goal = plan.ankle
            let horizontal = goal - thigh - body.up * dotD(goal - thigh, body.up)
            let reach = 0.985 * body.legLength
            let need = dotD(thigh - goal, body.up) - max(0, reach * reach - dotD(horizontal, horizontal)).squareRoot()
            drop = max(drop, need)
        }
        if drop > 0 { rig.move(limbs.hips, by: body.up * -drop) }
        for (k, joint) in limbs.spine.enumerated() {
            let share = 1 / Double(limbs.spine.count)
            rig.turnWorld(joint, by: body.pitch(lean * share) * body.yaw(-twistNow * (k == limbs.spine.count - 1 ? 1.6 : 0.6) * share * 2))
        }
        if let head = limbs.head { rig.orient(head, to: body.pitch(headPitch) * body.rest[head].q) }
        for (side, leg) in limbs.legs.enumerated() {
            guard let leg, let plan = plans[side] else { continue }
            let knee = rig.position(leg.shin)
            rig.reach(root: leg.thigh, joint: leg.shin, end: leg.foot, goal: plan.ankle, pole: knee + body.forward * body.legLength)
            rig.orient(leg.foot, to: body.pitch(-plan.pitch) * body.rest[leg.foot].q)
            if let toe = leg.toe, plan.pitch < 0 { rig.orient(toe, to: body.rest[toe].q) }
        }
        for (side, arm) in limbs.arms.enumerated() {
            guard let arm else { continue }
            rig.lowerArm(arm, body: body)
            let swing = (side == 0 ? 1.0 : -1.0) * armSwing * cos(tau * phase)
            rig.turnWorld(arm.arm, by: body.pitch(swing))
            rig.turnWorld(arm.forearm, by: body.pitch(-(elbow + 0.3 * max(0, -swing))))
        }
        return plans
    }
}
