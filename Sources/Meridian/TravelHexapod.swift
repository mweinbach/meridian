import Foundation

extension TravelSolver {
    /// A six-legged body stays low and nearly level. It rolls a little
    /// toward the side bearing more weight and yaws a little toward the
    /// supporting tripod, pitches to the slope between its hind and front
    /// feet, and drops only where a leg cannot reach. No spine flexes.
    func poseHexapod(_ rig: inout ClipRig, tick k: Int, states: [TravelFootState], g: TravelGaitState, m: Double,
                     model: (D3) -> D3) {
        let b = body.body
        func load(_ i: Int) -> Double { states[i].stance.map { sin(.pi * $0) } ?? 0 }
        func legs(_ where: (TravelLeg) -> Bool) -> [Int] { body.legs.indices.filter { `where`(body.legs[$0]) } }
        let left = legs { $0.side > 0 }.map(load).reduce(0, +), right = legs { $0.side < 0 }.map(load).reduce(0, +)
        let roll = -g.sway * m * (left - right) / max(1, left + right)
        // The front legs pull the head toward the planted side; the hind legs push the tail the other way.
        func pair(_ girdle: Int) -> Double {
            let l = legs { $0.girdle == girdle && $0.side > 0 }.map(load).reduce(0, +)
            let r = legs { $0.girdle == girdle && $0.side < 0 }.map(load).reduce(0, +)
            return l - r
        }
        let yaw = g.twist * m * 0.5 * (pair(1) - pair(0))
        func support(_ girdle: Int) -> Double {
            let list = legs { $0.girdle == girdle }
            return list.map { states[$0].support }.reduce(0, +) / Double(max(1, list.count))
        }
        let pitch = atan((support(1) - support(0)) / scale / max(0.05, body.girdleSpan))
        rig.turnWorld(body.limbs.hips, by: b.yaw(yaw) * b.roll(roll) * b.pitch(-min(0.5, max(-0.5, pitch))))
        dropForReach(&rig, legs: Array(body.legs.indices), states: states, model: model)
        if let head = body.limbs.head {
            rig.orient(head, to: b.yaw(-0.5 * anticipation(k)) * b.pitch(g.headPitch + 0.5 * pitch) * b.rest[head].q)
        }
    }
}
