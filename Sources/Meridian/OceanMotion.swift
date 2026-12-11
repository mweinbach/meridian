import Foundation

extension Game {
    /// Contacts follow the displayed transform. Prescribed sweeps are reset
    /// after physics and visual actor tracks never write to the rigid body.
    func oceanMotion(of world: Entity, clock: PoseClock) -> RigidMotion {
        guard let actors = clock.shot?.actors, let time = clock.playback?.tick,
              world.hasStagedAncestor(in: entities, actors: actors) else {
            var motion = Physics.inheritedMotion(world, in: entities)
            if !slides.isEmpty {
                // Slide targets are roots, so add the carrier's world
                // translation exactly once, never scaled by a child.
                var root = world
                while let id = root.parent, let parent = entities[id] { root = parent }
                if let slide = slides[root.id] { motion.linear += slide.surfaceVelocity - root.velocity }
            }
            return motion
        }

        // Staging may override just one link in a moving hierarchy. Compose
        // local motion in each posed carrier's frame, including its lever arm.
        var result = RigidMotion()
        var node = world
        while true {
            let parent = node.parent.flatMap { entities[$0]?.resolved(in: entities, models: assets.models, clock: clock) }
            var local = RigidMotion(linear: slides[node.id]?.surfaceVelocity ?? node.velocity,
                                    angular: D3(0, -Double(node.spin), 0))
            if let keys = actors[node.id], let source = entities[node.id] {
                local = actorMotion(source, keys: keys, at: time)
            }
            if let parent {
                let basis = Basis(parent)
                local.linear = basis.rotate(local.linear * D3(parent.scale))
                local.angular = basis.rotate(local.angular)
            }
            local.angular += D3(node.body?.angularVelocity ?? .zero)
            result.linear += local.velocity(at: world.position - node.position)
            result.angular += local.angular
            guard let parent else { break }
            node = parent
        }
        return result
    }

    /// Compare adjacent samples of the track, never the most recently
    /// rendered pose. Seeking, loading, reveals and cuts cannot launch waves.
    private func actorMotion(_ source: Entity, keys: [ActorKey], at tick: Int) -> RigidMotion {
        let current = keys.segment(at: tick)
        // A held position may still inherit the entity's authored yaw.
        let freeSpin = current.0.yaw == nil && current.1.yaw == nil ? -Double(source.spin) : 0
        let hold = RigidMotion(angular: D3(0, freeSpin, 0))
        guard tick > 0 else { return hold }
        let prior = keys.segment(at: tick - 1)
        if prior.0.interpolation == .cut && current.0.tick == tick { return hold }
        var a = source, b = source
        a.yaw -= source.spin / 60
        ActorKey.apply(prior, to: &a)
        ActorKey.apply(current, to: &b)
        guard a.hidden != true, b.hidden != true else { return hold }
        let u = Basis(a), v = Basis(b)
        // The skew and trace of the relative rotation give 2 sin and
        // 2 cos of the shortest angle, including a wrapped yaw.
        let axis = u.x.crossed(with: v.x) + u.y.crossed(with: v.y) + u.z.crossed(with: v.z)
        let sine = axis.norm
        let cosine = u.x.projected(on: v.x) + u.y.projected(on: v.y) + u.z.projected(on: v.z) - 1
        let angle = atan2(sine, cosine)
        return RigidMotion(linear: (b.position - a.position) / Game.timeStep,
                           angular: sine > 0 ? axis * (angle / sine / Game.timeStep) : .zero)
    }
}
