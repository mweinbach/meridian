import Foundation

/// A looping four- or six-legged cycle: one period of steady travel at constant
/// speed, planned and solved by the same footstep machinery as
/// `generateTravel`, then held in place (or carried as root motion).
struct QuadrupedCycle {
    let body: TravelBody
    let period: Int
    let speed: Double
    /// Per leg and local tick of the cycle, whether the paw is planted.
    let planted: [[(tick: Int, flat: Bool)]]
}

extension Game {
    /// Whether a clip recipe makes a many-legged cycle, and on how many legs:
    /// trot, pace, canter and gallop on four; tripod and ripple on six; a walk
    /// on four only when `legs` asks (or auto finds four); a wave on six only
    /// when `legs` asks for six (or auto finds six), otherwise it is the hand gesture.
    static func manyLegged(_ recipe: ClipRecipe, rig: ClipRig) throws -> TravelRecipe.Legs? {
        func found(_ legs: TravelRecipe.Legs) -> Bool {
            (try? TravelBody(rig, joints: recipe.joints, forward: recipe.forward, legs: legs)) != nil
        }
        switch recipe.kind {
        case .trot, .pace, .canter, .gallop:
            if recipe.legs == .hexapod { throw TrackError("\(recipe.kind.rawValue) is a four-legged gait; six legs use tripod, ripple or wave") }
            return .quadruped
        case .tripod, .ripple:
            if recipe.legs == .quadruped || recipe.legs == .biped {
                throw TrackError("\(recipe.kind.rawValue) is a six-legged gait; legs must be hexapod or auto")
            }
            return .hexapod
        case .wave:
            switch recipe.legs {
            case .hexapod?: return .hexapod
            case .auto?: return found(.hexapod) ? .hexapod : nil
            case .quadruped?: throw TrackError("wave on legs is a six-legged gait; four legs walk, trot, pace, canter or gallop")
            default: return nil
            }
        case .walk:
            switch recipe.legs {
            case nil, .biped?: return nil
            case .quadruped?: return .quadruped
            case .hexapod?: throw TrackError("Six legs walk with wave, ripple or tripod")
            case .auto?:
                if found(.hexapod) { throw TrackError("This rig has six legs; it walks with wave, ripple or tripod") }
                return found(.quadruped) ? .quadruped : nil
            }
        case .jog, .run, .sneak:
            if recipe.legs == .quadruped { throw TrackError("A quadruped walks, trots, paces, canters or gallops") }
            if recipe.legs == .hexapod { throw TrackError("Six legs walk with wave, ripple or tripod") }
            return nil
        default: return nil
        }
    }

    /// Sample one cycle of a four- or six-legged gait into `samples`, ticks 0...period.
    func leggedCycle(_ rig: inout ClipRig, recipe: ClipRecipe, legs: TravelRecipe.Legs, joints: [Int],
                     into samples: inout [JointSamples]) throws -> QuadrupedCycle {
        var travel = TravelRecipe()
        switch recipe.kind {
        case .walk: travel.gait = .walk
        case .trot: travel.gait = .trot
        case .pace: travel.gait = .pace
        case .canter: travel.gait = .canter
        case .gallop: travel.gait = .gallop
        case .tripod: travel.gait = .tripod
        case .ripple: travel.gait = .ripple
        case .wave: travel.gait = .wave
        default: throw TrackError("\(recipe.kind.rawValue) is not a many-legged cycle")
        }
        travel.legs = legs
        travel.joints = recipe.joints
        travel.forward = recipe.forward
        travel.stepHeight = recipe.stepHeight
        travel.lean = recipe.lean
        travel.mood = recipe.mood
        let body = try TravelBody(rig, joints: recipe.joints, forward: recipe.forward, legs: legs)
        let gaits = try TravelGaits(travel, body: body)
        let ground = TravelGround(game: self, enabled: false, exclude: nil, above: 0, below: 0, floor: 0)
        let planner = TravelPlanner(body: body, gaits: gaits, ground: ground, recipe: travel, scale: 1)
        let speed = recipe.speed ?? gaits.cruise
        guard speed.isFinite, speed > 0.05, speed <= 30 else { throw TrackError("speed must be 0.05...30 m/s") }
        var g = planner.gait(speed: speed)
        if let cadence = recipe.cadence {
            guard cadence.isFinite, cadence >= 10 else { throw TrackError("Cadence must be at least 10 cycles a minute") }
            g.rate = cadence / 60
        }
        // A whole number of ticks per cycle, so the loop closes exactly.
        let period = max(8, Int((60 / g.rate).rounded()))
        g.rate = 60 / Double(period)
        // Three cycles to settle, one to sample, and room for the solver's smoothing to look ahead.
        let total = 4 * period + 60
        let ahead = headingDirection(headingYaw(body.body.forward))
        var root = TravelRoot()
        for k in 0...total {
            root.position.append(ahead * (speed * Double(k) / 60))
            root.yaw.append(0)
            root.speed.append(speed)
            root.spin.append(0)
        }
        root.stop = total
        var plan = TravelPlan(steps: [])
        plan.phase = (0...total).map { Double($0) / Double(period) }
        plan.gait = Array(repeating: g, count: total + 1)
        plan.motion = Array(repeating: min(1, max(0.25, speed / gaits.cruise)), count: total + 1)
        plan.duration = total
        let duty = g.duty, p = Double(period)
        plan.steps = body.legs.indices.map { i in
            let o = g.offsets[i] - g.offsets[i].rounded(.down)
            let start = planner.neutral(i, root, 0)
            var steps = [TravelFootstep(leg: i, foot: body.legs[i].label, lift: 0, land: 0, position: [start.x, 0, start.z], yaw: 0)]
            for c in 0..<(total / period + 2) {
                let lift = (Double(c) + duty - o) * p, land = (Double(c) + 1 - o) * p
                guard lift > 0 else { continue }
                // Land under where the girdle will be at mid-stance.
                let target = planner.neutral(i, root, Int((land + duty * p / 2).rounded()))
                steps.append(TravelFootstep(leg: i, foot: body.legs[i].label, lift: lift, land: land,
                                            position: [target.x, 0, target.z], yaw: 0))
            }
            return steps
        }
        let feet = TravelFeet(body: body, plan: plan, ground: ground, scale: 1, variation: 0, seed: 1)
        let solver = TravelSolver(body: body, feet: feet, plan: plan, root: root, scale: 1, bank: 1, load: 0)
        let first = 3 * period
        let carry = recipe.rootMotion ?? false
        var planted = Array(repeating: [(tick: Int, flat: Bool)](), count: body.legs.count)
        for t in 0...period {
            let states = solver.pose(&rig, tick: first + t)
            if carry { rig.move(body.limbs.hips, by: body.body.forward * (speed * Double(t) / 60)) }
            for (i, s) in states.enumerated() { planted[i].append((t, s.flat)) }
            rig.append(to: &samples, joints: joints)
        }
        return QuadrupedCycle(body: body, period: period, speed: speed, planted: planted)
    }
}
