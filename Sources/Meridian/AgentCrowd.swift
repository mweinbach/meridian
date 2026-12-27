import Foundation

/// Rebuilt from saved poses every tick. Reservations move in the same ID order
/// as the route follower, so two walkers never claim the same free space.
struct AgentCrowd {
    let ids: [String]
    private var positions: [String: D3] = [:]
    private var buckets: [SIMD2<Int>: [String]] = [:]

    init(ids: [String]) { self.ids = ids }

    private func cell(_ point: D3) -> SIMD2<Int> {
        SIMD2(Int(floor(point.x / 2)), Int(floor(point.z / 2)))
    }

    mutating func move(_ id: String, to point: D3) {
        let key = cell(point)
        if let old = positions.updateValue(point, forKey: id) {
            let previous = cell(old)
            if previous == key { return }
            buckets[previous]?.removeAll { $0 == id }
        }
        buckets[key, default: []].append(id)
    }

    /// Turn to the traveler's right when closing on a neighbour. If the pier
    /// edge or a solid denies a sidestep, try the other shoulder, then queue.
    /// The follower checks the selected step again for support and footsteps.
    func steer(_ id: String, from foot: D3, toward request: D3, passingLeft: inout Bool, in game: Game) -> D3 {
        let key = cell(foot), delta = request - foot
        let length = hypot(delta.x, delta.z)
        let forward = D3(delta.x, 0, delta.z) / length, right = D3(-forward.z, 0, forward.x)
        var nearby = [D3]()
        var approaching = false
        func consider(_ point: D3) {
            guard abs(point.y - foot.y) < CharacterController.height else { return }
            let gap = D3(point.x - foot.x, 0, point.z - foot.z)
            guard gap.norm < 1.45 else { return }
            nearby.append(gap)
            let along = gap.projected(on: forward)
            if along >= 0 && abs(gap.projected(on: right)) < 0.67 { approaching = true }
        }
        // The controller moves after routes. Yield to its last accepted pose.
        if let player = game.player { consider(player.feet) }
        for x in -1...1 {
            for z in -1...1 {
                guard let occupants = buckets[key &+ SIMD2(x, z)] else { continue }
                for name in occupants where name != id {
                    if let p = positions[name] { consider(p) }
                }
            }
        }
        guard approaching else { passingLeft = false; return request }
        func clear(_ direction: D3, ahead: Double) -> Bool {
            for gap in nearby {
                let closest = min(ahead, max(0, gap.projected(on: direction)))
                if (gap - direction * closest).norm < min(0.64, gap.norm) { return false }
            }
            return true
        }
        if clear(forward, ahead: max(length, 0.4)) { return request }
        let side = passingLeft ? -1.0 : 1.0
        for turn in [side * 0.25, -side * 0.25, side * 0.5, -side * 0.5] {
            let direction = forward * cos(turn * .pi) + right * sin(turn * .pi)
            guard clear(direction, ahead: max(length, 0.35)),
                  game.walkSegment(from: foot, toward: foot + direction * max(length, 0.28)) != nil else { continue }
            passingLeft = turn < 0
            return foot + direction * length
        }
        return clear(forward, ahead: length) ? request : foot
    }
}
