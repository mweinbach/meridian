import Foundation

/// The footstep plan and the gait clock behind it: every leg's footfalls,
/// the cycle phase per tick, the gait in use per tick and how much the body
/// is moving (0 standing, 1 at the gait's own speed).
struct TravelPlan {
    var steps: [[TravelFootstep]]
    var phase: [Double] = []
    var gait: [TravelGaitState] = []
    var motion: [Double] = []
    var duration = 0
}

/// Plans footsteps over a root trajectory. Each leg cycles through stance
/// and swing on a shared phase that advances at the gait's rate. When a leg
/// lifts, it aims for where its rest footprint will be under the moving
/// body halfway through its next stance, so curves give shorter inside and
/// longer outside steps, and turning on the spot steps the feet round.
/// Each landing is moved to the real ground and off stair edges.
struct TravelPlanner {
    let body: TravelBody
    let gaits: TravelGaits
    let ground: TravelGround
    let recipe: TravelRecipe
    let scale: Double

    var footRadius: Double {
        body.legs.map { norm($0.contact * D3(1, 0, 1)) }.reduce(0, +) / Double(max(1, body.legs.count)) * scale
    }

    /// Where leg `i` stands under the root at tick `k`, on the route's height.
    func neutral(_ i: Int, _ root: TravelRoot, _ k: Int) -> D3 {
        let k = root.at(k)
        let c = body.legs[i].contact
        let local = TravelRoot.turn(root.yaw[k]).rotate(D3(c.x, 0, c.z) * scale)
        return root.position[k] + local
    }

    /// The gait at a moment, with limp and load applied.
    func gait(speed: Double) -> TravelGaitState {
        var g = gaits.state(at: speed)
        // A short-legged animal quickens its cadence rather than overreach.
        let reach = body.stanceReach(crouching: g.crouch) * scale
        if body.multi, reach > 0 { g.rate = max(g.rate, speed * g.duty / (1.7 * reach)) }
        if let load = recipe.load, load > 0 {
            g.rate *= 1 + 0.08 * load; g.crouch += 0.04 * load * body.legLength; g.bounce *= 1 - 0.5 * load
            g.armSwing *= 1 - 0.85 * load; g.lean -= 0.05 * load
        }
        return g
    }

    func duty(_ g: TravelGaitState, leg i: Int) -> Double {
        let limp = recipe.limp.flatMap { i < $0.count ? $0[i] : nil } ?? 0
        return g.duty * (1 - 0.3 * min(1, max(0, limp)))
    }

    func plan(_ root: inout TravelRoot) -> TravelPlan {
        let legs = body.legs.count
        let tol = 0.03 * scale * body.legLength / 0.9
        let variation = min(1, max(0, recipe.variation ?? 0)), seed = recipe.seed ?? 1
        var plan = TravelPlan(steps: (0..<legs).map { i in
            let p = neutral(i, root, 0)
            let spot = ground.probe(p.x, p.z, near: p.y)
            return [TravelFootstep(leg: i, foot: body.legs[i].label, lift: 0, land: 0, position: [p.x, spot.height, p.z],
                                   yaw: root.yaw[0], normal: nil, support: spot.support)]
        })
        let radius = footRadius
        func effective(_ k: Int) -> Double {
            let k = root.at(k)
            return (root.speed[k] * root.speed[k] + root.spin[k] * radius * root.spin[k] * radius).squareRoot()
        }
        // Start with the lead pattern that lifts the fewest legs at once.
        let g0 = gait(speed: max(effective(0), effective(20)))
        var phi = 0.0, fewest = Int.max
        for j in 0..<legs {
            let candidate = duty(g0, leg: j) - g0.offsets[j] - 1e-6
            let lifting = (0..<legs).filter { i in
                let f = (candidate + 1e-5 + g0.offsets[i]).truncatingRemainder(dividingBy: 1)
                return (f + 1).truncatingRemainder(dividingBy: 1) >= duty(g0, leg: i)
            }.count
            if lifting < fewest { fewest = lifting; phi = candidate }
        }
        var swinging = Array(repeating: false, count: legs), early = swinging
        var lastCycle = Array(repeating: Int.min, count: legs)
        var offsets = g0.offsets
        // Where each leg last aimed, before its footprint was moved onto the ground.
        var aimed = (0..<legs).map { neutral($0, root, 0) }
        var k = 0
        let cap = root.stop + 600
        while true {
            if k + 2 >= root.count { root.extend(to: k + 3) }
            let veff = effective(k)
            var g = gait(speed: veff)
            // Offsets stay continuous, so a blend that wraps past a whole cycle never skips or repeats a step.
            for i in 0..<legs {
                let turn = g.offsets[i] - offsets[i]
                g.offsets[i] = offsets[i] + turn - turn.rounded()
            }
            if variation > 0 { g.rate *= 1 + 0.05 * variation * GeneratorSignal.fbm(Double(k) / 60 * 0.8, seed: seed &+ 77, octaves: 2, lacunarity: 2, gain: 0.5) }
            let moving = veff > 0.02 && k < root.stop
            let settled = (0..<legs).map { i -> Bool in
                let last = plan.steps[i].last!, n = neutral(i, root, k)
                // A step aimed after the root stopped already went to the final place.
                if root.stop > 0, last.lift >= Double(root.stop) - 0.5 { return true }
                return norm((aimed[i] - n) * D3(1, 0, 1)) < tol
                    && abs(wrapAngle(last.yaw - root.yaw[root.at(k)])) < 0.2
            }
            let advance = moving || swinging.contains(true) || settled.contains(false)
            plan.phase.append(phi)
            plan.gait.append(g)
            plan.motion.append(advance ? min(1, max(0.25, veff / max(1e-6, gaits.presets[0].natural))) : 0)
            if !advance && k >= root.stop { break }
            if k > cap { break }
            let next = advance ? phi + g.rate / 60 : phi
            for i in 0..<legs {
                let d = duty(g, leg: i)
                let a = phi + offsets[i], b = next + g.offsets[i]
                let f1 = b - b.rounded(.down), cycle = Int(b.rounded(.down))
                if swinging[i] {
                    let last = plan.steps[i].count - 1
                    let liftAt = plan.steps[i][last].lift, minimum = 0.7 * (1 - d) / g.rate * 60
                    if early[i] {
                        // An early lift lands after an ordinary swing, whatever the phase says.
                        if Double(k + 1) >= liftAt + 0.8 * (1 - d) / g.rate * 60 { plan.steps[i][last].land = Double(k + 1); early[i] = false }
                    } else if cycle > Int(a.rounded(.down)) || f1 < 1e-9 {
                        let wrap = Double(k) + (a.rounded(.down) + 1 - a) / max(1e-9, b - a)
                        plan.steps[i][last].land = max(wrap, liftAt + minimum)
                    }
                    if plan.steps[i][last].land > 0, plan.steps[i][last].land <= Double(k + 1) { swinging[i] = false }
                    continue
                }
                // A paw the body has outrun lifts early rather than drag.
                let planted = plan.steps[i].last!.position, now = neutral(i, root, k + 1)
                let behind = body.multi && moving && f1 < d
                    && norm((D3(planted[0], planted[1], planted[2]) - now) * D3(1, 0, 1)) > body.stanceReach(crouching: g.crouch) * scale
                // A paw that landed late in its cycle lifts once it has stood a whole stance.
                let overdue = body.multi && moving && f1 >= d && cycle == lastCycle[i]
                    && Double(k + 1) - plan.steps[i].last!.land >= d / g.rate * 60
                guard f1 >= d || behind, cycle != lastCycle[i] || overdue, advance, moving || !settled[i] else { continue }
                let f0 = a - a.rounded(.down)
                let crossing = f0 < d && b > a && !behind && !overdue ? Double(k) + (d - f0) / (b - a) : Double(k)
                // Six legs keep a tripod down: a leg waits while lifting it would leave fewer than three
                // others standing at the first whole tick of its swing.
                if body.hexapod {
                    let tick = crossing.rounded(.up)
                    let standing = (0..<legs).filter { $0 != i && !swinging[$0] && plan.steps[$0].last!.land <= tick }.count
                    if standing < 3 { continue }
                }
                lastCycle[i] = cycle
                early[i] = behind || overdue
                let swing = behind || overdue ? 0.8 * (1 - d) / g.rate * 60 : (1 - f1) / g.rate * 60 + Double(k + 1) - crossing
                let landGuess = crossing + max(swing, 0.7 * (1 - d) / g.rate * 60)
                let mid = Int((landGuess + d / g.rate * 30).rounded())
                if mid + 2 >= root.count { root.extend(to: mid + 3) }
                var target = neutral(i, root, mid)
                // Never land further ahead of the body than the gait's own reach.
                let under = neutral(i, root, Int(landGuess.rounded()))
                let ahead = (target - under) * D3(1, 0, 1), limit = 1.1 * g.reach * scale
                if norm(ahead) > limit { target = under + ahead * (limit / norm(ahead)) }
                let yaw = root.yaw[root.at(mid)]
                target = uncrossed(target, leg: i, yaw: yaw, plan: plan)
                let index = plan.steps[i].count
                if variation > 0 {
                    let u = GeneratorSignal.unit(seed, i * 100_003 + index) - 0.5, w = GeneratorSignal.unit(seed &+ 9, i * 100_003 + index) - 0.5
                    let ahead = headingDirection(yaw + bodyYaw), side = D3(ahead.z, 0, -ahead.x)
                    let size: Double = body.legLength * scale * variation
                    let along: Double = u * 0.1 * size, across: Double = w * 0.05 * size
                    target += ahead * along
                    target += side * across
                }
                aimed[i] = target
                let placed = footprint(target, yaw: yaw, near: plan.steps[i].last!.position[1])
                plan.steps[i].append(TravelFootstep(leg: i, foot: body.legs[i].label, lift: crossing, land: -1,
                                                    position: [placed.point.x, placed.point.y, placed.point.z], yaw: yaw,
                                                    normal: placed.normal, support: placed.support))
                swinging[i] = true
            }
            offsets = g.offsets
            phi = next
            k += 1
        }
        // Close any swing the cap cut short.
        for i in 0..<legs where swinging[i] {
            let last = plan.steps[i].count - 1
            plan.steps[i][last].land = max(plan.steps[i][last].lift + 4, Double(k))
        }
        let lastLand = plan.steps.flatMap { $0.map(\.land) }.max() ?? 0
        let settle = recipe.settle ?? 24
        plan.duration = max(k, Int(lastLand.rounded(.up))) + Int(max(0, settle).rounded())
        root.extend(to: plan.duration + 1)
        while plan.phase.count <= plan.duration {
            plan.phase.append(plan.phase.last!)
            plan.gait.append(plan.gait.last!)
            plan.motion.append(0)
        }
        return plan
    }

    /// Facing yaw of the model's forward axis.
    var bodyYaw: Double { headingYaw(body.body.forward) }

    /// Keep a foot on its own side of its twin, so stepping sideways never crosses the legs.
    func uncrossed(_ target: D3, leg i: Int, yaw: Double, plan: TravelPlan) -> D3 {
        let leg = body.legs[i]
        guard let j = body.legs.indices.first(where: { $0 != i && body.legs[$0].girdle == leg.girdle }),
              let twin = plan.steps[j].last else { return target }
        let ahead = headingDirection(yaw + bodyYaw), left = D3(ahead.z, 0, -ahead.x)
        let rest = abs(dotD(leg.contact - body.legs[j].contact, body.body.left)) * scale
        let other = D3(twin.position[0], twin.position[1], twin.position[2])
        let apart = leg.side * dotD(target - other, left), gap = 0.6 * rest
        return apart < gap ? target + left * (leg.side * (gap - apart)) : target
    }

    /// Put a footprint on the ground: probe heel, middle and toe, slide it
    /// along the foot off any edge it straddles, and stand it on the highest
    /// point so it never sinks in. Tilt follows a ramp within the ankle's range.
    func footprint(_ p: D3, yaw: Double, near y: Double) -> (point: D3, normal: [Double]?, support: String?) {
        let ahead = headingDirection(yaw + bodyYaw)
        let back = body.multi ? 0.02 * scale : body.body.heelBack * scale, front = body.multi ? 0.02 * scale : body.body.toeFront * scale
        func fits(_ q: D3) -> (Bool, [Double], TravelGround.Spot) {
            let h = ground.probe(q.x - ahead.x * back, q.z - ahead.z * back, near: y)
            let m = ground.probe(q.x, q.z, near: y)
            let t = ground.probe(q.x + ahead.x * front, q.z + ahead.z * front, near: y)
            let top = max(h.height, m.height, t.height)
            let flat = top - min(h.height, m.height, t.height) < 0.012
            let ramp = abs((h.height + t.height) / 2 - m.height) < 0.008 && abs(t.height - h.height) / (back + front) < 0.5
            return (flat || ramp, [h.height, m.height, t.height], m)
        }
        var chosen = p, result = fits(p)
        if !result.0 {
            let reach = 0.7 * (back + front)
            var shift = 0.02
            search: while shift <= reach {
                for sign in [1.0, -1.0] {
                    let q = p + ahead * (sign * shift)
                    let attempt = fits(q)
                    if attempt.0 { chosen = q; result = attempt; break search }
                }
                shift += 0.02
            }
        }
        var normal = result.2.normal
        let tilt = acos(min(1, max(-1, normal.y)))
        if tilt > 0.45 { normal = TrackRotation.arc(D3(0, 1, 0), normal).slerp(.identity, 1 - 0.45 / tilt).rotate(D3(0, 1, 0)) }
        let tilted = normal.y < 1 - 1e-9
        // Stand the tilted sole as low as it goes with heel, middle and toe
        // all on or above the ground under them: on an even ramp that is the
        // middle's height, and it lifts the foot clear where the slope changes.
        let rise = tilted ? -dotD(normal, ahead) / normal.y : 0
        let heights = result.1
        let height = max(heights[0] + back * rise, heights[1], heights[2] - front * rise)
        return (D3(chosen.x, height, chosen.z), tilted ? [normal.x, normal.y, normal.z] : nil, result.2.support)
    }
}
