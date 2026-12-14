import Foundation

extension TravelSolver {
    /// A four-legged body: the hips carry the hind legs and pitch the spine so
    /// the shoulders ride over the forelegs. In a canter or gallop the spine
    /// gathers (arches) as the hind feet reach forward and stretches as they
    /// push off. The head counters the body's pitch and nods with the
    /// forelegs; the tail trails the body's motion.
    func poseQuadruped(_ rig: inout ClipRig, tick k: Int, states: [TravelFootState], g: TravelGaitState, phi: Double, m: Double,
                       slope: Double, model: (D3) -> D3) {
        let b = body.body
        let hind = body.legs.indices.filter { body.legs[$0].girdle == 0 }
        let front = body.legs.indices.filter { body.legs[$0].girdle == 1 }
        let tau = 2 * Double.pi
        func phase(_ i: Int) -> Double { let x = phi + g.offsets[i]; return x - x.rounded(.down) }
        func load(_ legs: [Int]) -> Double {
            legs.map { i in states[i].stance.map { sin(.pi * $0) } ?? 0 }.reduce(0, +) / Double(max(1, legs.count))
        }
        func support(_ legs: [Int]) -> Double { legs.map { states[$0].support }.reduce(0, +) / Double(max(1, legs.count)) }
        func thighs(_ legs: [Int]) -> D3 { legs.map { rig.position(body.legs[$0].thigh) }.reduce(D3(0, 0, 0), +) / Double(legs.count) }
        let meanLoad = g.duty * 2 / .pi
        let rest = body.body.rest
        let restFront = legsMean(front.map { rest[body.legs[$0].thigh].t }).y
        // Shoulder height target relative to the hips': the forelegs' ground and their own bounce.
        let frontRise = g.bounce * g.vault * (load(front) - meanLoad) * m - g.bounce * g.vault * (load(hind) - meanLoad) * m
        // A canter rocks: the shoulders rise while the hind feet carry the body and sink onto the leading foreleg.
        let rock = g.rock * m * (load(hind) - load(front)) * body.girdleSpan
        let frontShift = (support(front) - support(hind)) / scale + frontRise + rock
        // Spine gathers when the hind feet land and stretches as they push off.
        let flex = g.spineFlex * m * cos(tau * phase(hind[0]))
        let spine = body.limbs.spine
        if let first = spine.first { rig.turnWorld(first, by: b.pitch(-flex)) }
        // The chest bends back down twice as far, so the back arches (gathered) and sags (extended) rather than stepping.
        if spine.count > 1, let last = spine.last { rig.turnWorld(last, by: b.pitch(2 * flex)) }
        // Pitch the body so the shoulders sit where the forelegs want them; then drop either end that cannot reach.
        for pass in 0..<3 {
            let hipsNow = thighs(hind), shouldersNow = thighs(front)
            let want = restFront + (hipsNow.y - legsMean(hind.map { rest[body.legs[$0].thigh].t }).y) + frontShift
            var error = want - shouldersNow.y
            if pass == 2 {
                // Forelegs that cannot reach pull the shoulders down.
                for i in front {
                    let leg = body.legs[i], goal = model(states[i].ankle), top = rig.position(leg.thigh)
                    let flat = goal - top - b.up * dotD(goal - top, b.up), reach = 0.985 * leg.length
                    // Out of reach sideways or along: lowering the shoulders cannot help.
                    let room = reach * reach - dotD(flat, flat)
                    guard room > 0 else { continue }
                    error = min(error, max(-0.2 * leg.length, -(dotD(top - goal, b.up) - room.squareRoot())))
                }
                if error >= 0 { break }
            }
            let span = max(0.05, dotD(shouldersNow - hipsNow, b.forward))
            rig.turnWorld(body.limbs.hips, by: b.pitch(-asin(min(0.9, max(-0.9, error / span)))))
            if pass == 1 { dropForReach(&rig, legs: hind, states: states, model: model) }
        }
        // The girdles roll toward the side bearing weight and the hips yaw with the hind stride.
        func side(_ legs: [Int]) -> Double {
            legs.map { i in (states[i].stance.map { sin(.pi * $0) } ?? 0) * body.legs[i].side }.reduce(0, +)
        }
        rig.turnWorld(body.limbs.hips, by: b.yaw(g.twist * m * side(hind)) * b.roll(-g.sway / max(1e-6, body.legLength) * 1.5 * m * side(hind + front) / 2))
        // Head: hold its rest pitch against the body's, nod with the forelegs, look into turns.
        let nod = 0.06 * m * sin(tau * 2 * phase(front[0])) + 0.5 * flex + g.headPitch
        if let neck = body.limbs.neck { rig.turnWorld(neck, by: b.pitch(0.3 * slope * -1)) }
        if let head = body.limbs.head {
            rig.orient(head, to: b.yaw(-anticipation(k)) * b.pitch(nod - 0.4 * slope) * rest[head].q)
        }
        // Tail: trails the body's sway and pitch, lifts with the gait and the mood, and droops when tired or sad.
        let lift = g.tail * max(m, 0.3)
        for (n, joint) in body.tail.enumerated() {
            let lag = Double(n + 1) * 0.08
            let swing = 0.12 * m * sin(tau * (phase(hind[0]) - lag)), dip = 0.08 * m * cos(tau * 2 * (phase(hind[0]) - lag))
            rig.turnWorld(joint, by: b.yaw(swing) * b.pitch(dip + lift / Double(body.tail.count)))
        }
    }

    private func legsMean(_ points: [D3]) -> D3 { points.reduce(D3(0, 0, 0), +) / Double(max(1, points.count)) }
}
