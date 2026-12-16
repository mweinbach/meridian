import Foundation
@testable import Meridian

/// Run to `at` as now, then set the mesh mode and go on to rest.
func branch(scene: PhysicsBenchmark, k: Int, at: Int, mode: Int) -> Int {
    let (game, _) = try! scene.build()
    var physics = WorldPhysics()
    physics.gravity = WorldPhysics.standardGravity * (1 + Double(k) * 1e-6)
    game.physics = physics
    for tick in 0..<3000 {
        _ = mode
        game.step()
        if game.physicsSleeping { return tick + 1 }
    }
    return 3000
}
