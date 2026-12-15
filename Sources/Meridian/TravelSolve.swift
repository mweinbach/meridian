import Foundation

/// Solves the body over the planned feet, one tick at a time, in the
/// model's own space under the moving root: the hips (and a quadruped's
/// shoulders) ride over the feet with bounce, sway and a lean into turns
/// and acceleration, drop where a leg cannot reach, and every leg is
/// placed by two-bone reach with the foot turned to its footprint.
struct TravelSolver {
    let body: TravelBody
    let feet: TravelFeet
    let plan: TravelPlan
    let root: TravelRoot
    let scale: Double
    let bank: Double
    /// 0…1 weight carried in the arms.
    let load: Double
    /// Smoothed horizontal acceleration of the root per tick, world.
    let acceleration: [D3]
    /// Smoothed amount of motion, 0…1.
    let motion: [Double]

    init(body: TravelBody, feet: TravelFeet, plan: TravelPlan, root: TravelRoot, scale: Double, bank: Double, load: Double) {
        self.body = body
        self.feet = feet
        self.plan = plan
        self.root = root
        self.scale = scale
        self.bank = bank
        self.load = min(1, max(0, load))
        let n = plan.duration + 1
        var accel = (0..<n).map { k -> D3 in
            let a = root.position[root.at(k - 6)], b = root.position[root.at(k)], c = root.position[root.at(k + 6)]
            return (a + c - b * 2) * D3(1, 0, 1) * (3600.0 / 36)
        }
        accel = TravelSolver.smooth(accel, radius: 8)
        acceleration = accel
        motion = TravelSolver.smooth(plan.motion.prefix(n).map { D3($0, 0, 0) }, radius: 10).map(\.x)
    }

    /// Two passes of a centred box filter.
    static func smooth(_ values: [D3], radius r: Int) -> [D3] {
        guard values.count > 1, r > 0 else { return values }
        var out = values
        for _ in 0..<2 {
            let source = out
            for k in source.indices {
                var sum = D3(0, 0, 0)
                for j in (k - r)...(k + r) { sum += source[min(source.count - 1, max(0, j))] }
                out[k] = sum / Double(2 * r + 1)
            }
        }
        return out
    }

    /// Pose tick `k` into the rig. Returns the foot states used.
    func pose(_ rig: inout ClipRig, tick k: Int) -> [TravelFootState] {
        let b = body.body, t = Double(k)
        let g = plan.gait[min(k, plan.gait.count - 1)], phi = plan.phase[min(k, plan.phase.count - 1)]
        let m = motion[min(k, motion.count - 1)]
        let p = root.position[root.at(k)], yaw = TravelRoot.turn(root.yaw[root.at(k)])
        let inverse = yaw.conjugate
        func model(_ w: D3) -> D3 { inverse.rotate(w - p) / scale }
        rig.reset()
        let states = body.legs.indices.map { feet.state($0, at: t) }
        let tau = 2 * Double.pi
        // Weight on each leg peaks mid-stance; the hips rise over it when walking and sink into it when running.
        func load(_ legs: [Int]) -> Double {
            legs.map { i in states[i].stance.map { sin(.pi * $0) } ?? 0 }.reduce(0, +) / Double(max(1, legs.count))
        }
        func girdle(_ n: Int) -> [Int] { body.legs.indices.filter { body.legs[$0].girdle == n } }
        func support(_ legs: [Int]) -> Double { legs.map { states[$0].support }.reduce(0, +) / Double(max(1, legs.count)) }
        let meanLoad = g.duty * 2 / .pi
        func rise(_ legs: [Int]) -> Double { g.bounce * g.vault * (load(legs) - meanLoad) * m - g.crouch * max(m, 0.3) }
        let f0 = phi + g.offsets[0] - (phi + g.offsets[0]).rounded(.down)
        // Lean into turns and acceleration, pivoting about the ground under the hips.
        let a = inverse.rotate(acceleration[min(k, acceleration.count - 1)])
        let push = norm(a), lean = min(0.35, atan(push / 9.81) * bank)
        let tilt = push > 1e-6 ? TrackRotation(axis: cross3(b.up, a / push), angle: lean * (body.hexapod ? 0.3 : body.quadruped ? 0.5 : 1)) : .identity
        // Slope under the body, for leaning uphill.
        let ahead = root.position[root.at(k + 15)], behind = root.position[root.at(k - 15)]
        let run = norm((ahead - behind) * D3(1, 0, 1))
        let slope = run > 0.05 ? atan((ahead.y - behind.y) / run) : 0
        let hind = body.hexapod ? Array(body.legs.indices) : girdle(0)
        var hips = b.up * ((support(hind) - p.y) / scale + rise(hind))
        if !body.multi {
            hips += b.left * (g.sway * m * cos(tau * (f0 - g.duty / 2)))
        }
        rig.move(body.limbs.hips, by: hips)
        let pelvis = rig.position(body.limbs.hips)
        let base = D3(pelvis.x, body.groundY, pelvis.z)
        rig.move(body.limbs.hips, by: tilt.rotate(pelvis - base) - (pelvis - base))
        rig.turnWorld(body.limbs.hips, by: tilt)
        if body.quadruped {
            poseQuadruped(&rig, tick: k, states: states, g: g, phi: phi, m: m, slope: slope, model: model)
        } else if body.hexapod {
            poseHexapod(&rig, tick: k, states: states, g: g, m: m, model: model)
        } else {
            let twist = -g.twist * m * cos(tau * f0)
            rig.turnWorld(body.limbs.hips, by: b.yaw(twist) * b.roll(0.25 * g.twist * m * sin(tau * (f0 - g.duty / 2))))
            dropForReach(&rig, legs: hind, states: states, model: model)
            let spine = body.limbs.spine
            for (n, joint) in spine.enumerated() {
                let share = 1 / Double(spine.count)
                rig.turnWorld(joint, by: b.pitch((g.lean + 0.5 * slope) * share) * b.yaw(-twist * (n == spine.count - 1 ? 1.6 : 0.6) * share * 2))
            }
            if let head = body.limbs.head {
                rig.orient(head, to: b.yaw(-anticipation(k)) * b.pitch(g.headPitch - 0.3 * slope) * b.rest[head].q)
            }
        }
        for (i, leg) in body.legs.enumerated() {
            let s = states[i]
            let knee = rig.position(leg.shin), goal = model(s.ankle)
            // A sprawled leg bends toward its own direction; others along the body's forward axis.
            // Six legs keep the knee out to the side, not straight up over the back.
            let pole: D3
            if body.hexapod, let bend = leg.bend,
               let p = Self.sprawledPole(hip: rig.position(leg.thigh), goal: goal, bend: bend, up: b.up, length: leg.length) {
                pole = p
            } else if let bend = leg.bend {
                pole = knee + bend * leg.length
            } else {
                pole = knee + b.forward * (b.legLength * leg.pole)
            }
            rig.reach(root: leg.thigh, joint: leg.shin, end: leg.foot, goal: goal, pole: pole)
            rig.orient(leg.foot, to: (inverse * s.turn).normalized * b.rest[leg.foot].q)
            if let toe = leg.toe, s.rolled < 0 || body.multi { rig.orient(toe, to: (inverse * s.ground).normalized * b.rest[toe].q) }
        }
        if !body.multi { poseArms(&rig, g: g, f0: f0, m: m) }
        return states
    }

    /// Pole for a sprawled six-legged leg: a direction in the plane
    /// perpendicular to the hip–ankle line, tilted 37° above the horizontal
    /// (y = 0.60) toward the leg's own bend side. Following the rest offset
    /// straight up folds the knee over the back during the swing.
    static func sprawledPole(hip: D3, goal: D3, bend: D3, up reference: D3, length: Double) -> D3? {
        let axis = goal - hip
        let n = norm(axis)
        guard n > 1e-9 else { return nil }
        let a = axis / n
        var side = cross3(reference, a)
        let sn = norm(side)
        guard sn > 1e-6 else { return nil }
        side /= sn
        var up = cross3(side, a)
        let flatBend = bend - a * dotD(bend, a)
        if norm(flatBend) > 1e-6, dotD(up, flatBend) < 0 { side = -side; up = -up }
        let rise = 0.60, flat = (1 - rise * rise).squareRoot()
        return hip + (side * flat + up * rise) * length
    }

    /// Turn of the head towards where the body will face in half a second.
    func anticipation(_ k: Int) -> Double {
        let now = root.yaw[root.at(k)], later = root.yaw[root.at(k + 30)]
        return min(0.6, max(-0.6, 0.5 * (later - now)))
    }

    /// Lower the hips wherever a leg of `legs` could not reach its ankle goal.
    func dropForReach(_ rig: inout ClipRig, legs: [Int], states: [TravelFootState], model: (D3) -> D3) {
        let b = body.body
        var drop = 0.0
        for i in legs {
            let leg = body.legs[i]
            let thigh = rig.position(leg.thigh), goal = model(states[i].ankle)
            let horizontal = goal - thigh - b.up * dotD(goal - thigh, b.up)
            let reach = 0.985 * leg.length
            let room = reach * reach - dotD(horizontal, horizontal)
            // A four-legged body bobs, never collapses: a paw out of reach leaves its leg straight.
            if body.multi, room <= 0 { continue }
            drop = max(drop, dotD(thigh - goal, b.up) - max(0, room).squareRoot())
        }
        if body.multi { drop = min(drop, 0.2 * (legs.map { body.legs[$0].length }.max() ?? 0)) }
        if drop > 0 { rig.move(body.limbs.hips, by: b.up * -drop) }
    }

    func poseArms(_ rig: inout ClipRig, g: TravelGaitState, f0: Double, m: Double) {
        let b = body.body
        for (side, arm) in body.limbs.arms.enumerated() {
            guard let arm else { continue }
            rig.lowerArm(arm, body: b)
            let swing = (side == 0 ? 1.0 : -1.0) * g.armSwing * m * cos(2 * .pi * f0)
            rig.turnWorld(arm.arm, by: b.pitch(swing - 0.9 * load))
            rig.turnWorld(arm.forearm, by: b.pitch(-(g.elbow + 0.3 * max(0, -swing) + 1.2 * load)))
        }
    }
}
