import Foundation
@testable import Meridian

/// Rest ticks over gravities g(1 + k 1e-6), each run stopped at its rest tick.
func fastSweep(scene: PhysicsBenchmark, runs: Int, from: Int, without: Set<PhysicsChange>, capsule: Bool) {
    var ticks = [Int](repeating: 0, count: runs)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: runs) { i in
        let (game, _) = try! scene.build(capsuleLimbs: capsule)
        var physics = WorldPhysics()
        physics.gravity = WorldPhysics.standardGravity * (1 + Double(from + i) * 1e-6)
        game.physics = physics
        game.physicsWorld.changes = PhysicsChanges(without: without)
        var rest = 3000
        for tick in 0..<3000 {
            game.step()
            if game.physicsSleeping { rest = tick + 1; break }
        }
        lock.lock(); ticks[i] = rest; lock.unlock()
    }
    let s = ticks.sorted()
    let median = runs % 2 == 1 ? Double(s[runs / 2]) : Double(s[runs / 2 - 1] + s[runs / 2]) / 2
    let mean = Double(ticks.reduce(0, +)) / Double(runs)
    let tag = without.isEmpty ? "-" : without.map(\.rawValue).sorted().joined(separator: ",")
    print("\(scene.rawValue)\(capsule ? "-capsule" : "") without=\(tag) env=\(ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("X") }.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ",")) runs=\(runs) from=\(from) median=\(median) mean=\(String(format: "%.1f", mean)) never=\(ticks.filter { $0 >= 3000 }.count)")
    print("ticks: " + ticks.map(String.init).joined(separator: " "))
}
