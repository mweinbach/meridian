import Foundation
@testable import Meridian
// trace scene runs from without capsule(0|1)
// For each run: the rest tick and, over the last 60 awake ticks, how many ticks each figure/body was not ready.
let args = CommandLine.arguments
if args[1] == "timing" { timing(args[2].split(separator: ",").map { PhysicsBenchmark(rawValue: String($0))! }); exit(0) }
if args[1] == "bench" { bench(args[2] == "all" ? PhysicsBenchmark.allCases : args[2].split(separator: ",").map { PhysicsBenchmark(rawValue: String($0))! }, capsule: args.count > 3); exit(0) }
let scene = PhysicsBenchmark(rawValue: args[1])!
let runs = Int(args[2])!, from = Int(args[3])!
var without = Set<PhysicsChange>()
if args[4] != "-" { for n in args[4].split(separator: ",") { if n == "all" { without = Set(PhysicsChange.allCases) } else { without.insert(PhysicsChange(rawValue: String(n))!) } } }
let capsule = args.count > 5 && args[5] == "1"
if args.count > 6 && args[6] == "branch" { print("k=\(from) at=\(args[7]) mode=\(args[8]) rest=\(branch(scene: scene, k: from, at: Int(args[7])!, mode: Int(args[8])!))"); exit(0) }
if args.count > 6 && args[6] == "fast" { fastSweep(scene: scene, runs: runs, from: from, without: without, capsule: capsule); exit(0) }
if args.count > 6 && args[6] == "switch" { print(switched(scene: scene, k: from, capsule: capsule, at: Int(args[7])!, later: without, prefix: args[8])); exit(0) }
if args.count > 6 { detail(scene: scene, k: from, without: without, capsule: capsule, prefix: args[6], from: Int(args[7])!, to: Int(args[8])!, every: Int(args[9])!); exit(0) }
var out = [String](repeating: "", count: runs)
let lock = NSLock()
DispatchQueue.concurrentPerform(iterations: runs) { i in
    let k = from + i
    let (game, _) = try! scene.build(capsuleLimbs: capsule)
    var physics = WorldPhysics()
    physics.gravity = WorldPhysics.standardGravity * (1 + Double(k) * 1e-6)
    game.physics = physics
    game.physicsWorld.changes = PhysicsChanges(without: without)
    var history = [[String]]()
    var rest = 3000
    for tick in 0..<3000 {
        game.step()
        if game.physicsSleeping { rest = tick + 1; break }
        let w = game.physicsWorld
        var blocking = [String]()
        for (slot, body) in w.bodies.enumerated() where slot > 0 && !body.sleeping && body.inverseMass > 0 {
            let ticks = game.physicsRest.samples[body.id]?.ticks ?? 0
            var dv = 0.0
            if slot < w.started.count {
                dv = max((body.motion.linear - w.started[slot].linear).norm, (body.motion.angular - w.started[slot].angular).norm * body.half.norm)
            }
            if ticks >= PhysicsRest.interval - 1 && dv < PhysicsRest.steady { continue }
            let speed = max(body.motion.linear.norm, body.motion.angular.norm * body.half.norm)
            let why = ticks >= PhysicsRest.interval - 1 ? "unsteady" : speed > 0.04 ? "fast" : "creep"
            blocking.append(body.id + ":" + why)
        }
        history.append(blocking)
    }
    var tally = [String: Int]()
    for h in history.suffix(60) { for b in h { tally[b, default: 0] += 1 } }
    let top = tally.sorted { $0.value > $1.value }.prefix(6).map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    lock.lock(); out[i] = "k=\(k) rest=\(rest) \(top)"; lock.unlock()
}
for o in out { print(o) }
