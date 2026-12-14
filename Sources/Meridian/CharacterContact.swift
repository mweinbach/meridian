import Foundation

extension Game {
    /// A walking character can transfer a bounded amount of horizontal
    /// momentum per tick. The normal comes from the standing cylinder, so
    /// pushing sideways against a crate cannot drag it along its surface.
    func pushBodies(_ nearby: [Entity], from player: CharacterController, input: Input) {
        let right = D3(camera.right), forward = D3(right.z, 0, -right.x)
        let requested = right * Double(input.move.x) + forward * Double(input.move.z)
        let speed = min(40, requested.norm)
        guard speed.isFinite, speed > 0 else { return }
        let velocity = requested * (speed / requested.norm)
        let mass = 75.0
        var pushes = [(id: String, point: D3, impulse: D3)]()
        var total = 0.0
        for entity in nearby where entity.id != player.supportID {
            let radius = 0.33
            var shapes = [CharacterObstacle]()
            if let collider = colliderSource.collider(of: entity) {
                CharacterObstacle.gather(entity, collider, near: player.feet, range: 4, into: &shapes)
            } else { shapes.append(CharacterObstacle(entity)) }
            // Of a decomposition, the first part that stands in the way.
            guard let shape = shapes.first(where: {
                guard let span = $0.span(player.feet, radius) else { return false }
                return span.top > player.feet.y && span.clearance < player.feet.y
            }) else { continue }
            let offset = -shape.separation(player.feet, radius)
            guard offset.norm > 1e-8 else { continue }
            let n = offset / offset.norm
            guard n.projected(on: velocity) > 0 else { continue }
            let y = min(player.feet.y + 1.4, max(player.feet.y + 0.08, entity.position.y))
            let point = D3(player.feet.x, y, player.feet.z) + n * 0.31
            let body = rigidBody(entity), arm = point - body.position
            let closing = (velocity - body.motion.velocity(at: arm)).projected(on: n)
            guard closing > 0 else { continue }
            let torque = arm.crossed(with: n)
            let effective = 1 / mass + body.inverseMass + torque.projected(on: body.inverseInertia(torque))
            let amount = closing / effective
            pushes.append((entity.id, point, n * amount))
            total += amount
        }
        guard total > 0 else { return }
        // Share one stride's impulse across the pile, independent of how
        // finely the wall was fractured or the order of broad-phase visits.
        let budget = mass * min(speed, physics.gravity * Game.timeStep + 0.12 * speed)
        let share = min(1, budget / total)
        for push in pushes { try? applyImpulse(push.impulse * share, to: push.id, at: push.point) }
    }
}
