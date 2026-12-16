import Foundation
@testable import Meridian

func detail(scene: PhysicsBenchmark, k: Int, without: Set<PhysicsChange>, capsule: Bool, prefix: String, from: Int, to: Int, every: Int) {
    let (game, _) = try! scene.build(capsuleLimbs: capsule)
    var physics = WorldPhysics()
    physics.gravity = WorldPhysics.standardGravity * (1 + Double(k) * 1e-6)
    game.physics = physics
    game.physicsWorld.changes = PhysicsChanges(without: without)
    let f = { (v: D3) in String(format: "(%.4f,%.4f,%.4f)", v.x, v.y, v.z) }
    for tick in 0..<to {
        game.step()
        if game.physicsSleeping { print("rest \(tick + 1)"); return }
        guard tick + 1 >= from, (tick + 1 - from) % every == 0 else { continue }
        let w = game.physicsWorld
        print("t\(tick + 1)")
        for (slot, body) in w.bodies.enumerated() where slot > 0 && body.id.hasPrefix(prefix) && !body.sleeping {
            var dv = 0.0, dw = 0.0
            if slot < w.started.count {
                dv = (body.motion.linear - w.started[slot].linear).norm
                dw = (body.motion.angular - w.started[slot].angular).norm * body.half.norm
            }
            let s = game.physicsRest.samples[body.id]
            print("  \(body.id) n\(s?.ticks ?? 0) p\(f(body.position)) v\(f(body.motion.linear)) w\(f(body.motion.angular)) dv\(String(format: "%.5f", dv)) dw\(String(format: "%.5f", dw))")
            for (i, c) in w.contacts.enumerated() where !c.trigger {
                let (a, b) = w.touching[i]
                guard a == slot || b == slot else { continue }
                let other = a == slot ? (b == 0 ? "ground" : w.bodies[b].id) : (a == 0 ? "ground" : w.bodies[a].id)
                var line = "     -> \(other) pt\(f(c.point)) n\(f(D3(c.normal) * (a == slot ? 1 : -1))) J\(String(format: "%.3f", c.impulse)) slide\(String(format: "%.4f", c.tangentSpeed))"
                if i < w.thrusts.count { line += " thrust\(f(w.thrusts[i] * (a == slot ? 1 : -1)))" }
                print(line)
            }
        }
    }
}
