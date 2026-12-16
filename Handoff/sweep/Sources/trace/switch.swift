import Foundation
@testable import Meridian

/// Run to `at` with all, then switch to `later` and report the rest tick and drift of the bodies with prefix.
func switched(scene: PhysicsBenchmark, k: Int, capsule: Bool, at: Int, later: Set<PhysicsChange>, prefix: String) -> String {
    let (game, _) = try! scene.build(capsuleLimbs: capsule)
    var physics = WorldPhysics()
    physics.gravity = WorldPhysics.standardGravity * (1 + Double(k) * 1e-6)
    game.physics = physics
    var start = [String: D3]()
    for tick in 0..<3000 {
        if tick == at {
            game.physicsWorld.changes = PhysicsChanges(without: later)
            let env = ProcessInfo.processInfo.environment
            if let v = env["XVEL"] { game.physics.velocityIterations = Int(v)! }
            if let v = env["XPOS"] { game.physics.positionIterations = Int(v)! }
            if let v = env["XSUB"] { game.physics.substeps = Int(v)! }
            if env["XCOLD"] != nil { game.physicsWorld.warmStarts = false }
            for (id, e) in game.entities where id.hasPrefix(prefix) { start[id] = e.position }
        }
        game.step()
        if game.physicsSleeping {
            let drift = start.map { (game.entities[$0.key]!.position - $0.value).norm }.max() ?? 0
            return "rest \(tick + 1) drift \(String(format: "%.4f", drift))"
        }
        if tick == at + 600 {
            let drift = start.map { (game.entities[$0.key]!.position - $0.value).norm }.max() ?? 0
            return "awake at \(tick + 1), drift over 600 \(String(format: "%.4f", drift))"
        }
    }
    return "?"
}
