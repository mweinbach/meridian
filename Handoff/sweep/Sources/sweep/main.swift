import Foundation
import Meridian
// usage: sweep scene runs kFrom without(comma|-) [capsule]
let args = CommandLine.arguments
let scene = PhysicsBenchmark(rawValue: args[1])!
let runs = Int(args[2])!, from = Int(args[3])!
var without = Set<PhysicsChange>()
if args[4] != "-" { for n in args[4].split(separator: ",") { if n == "all" { without = Set(PhysicsChange.allCases) } else { without.insert(PhysicsChange(rawValue: String(n))!) } } }
let capsule = args.count > 5 && args[5] == "capsule"
var ticks = [Int](repeating: 0, count: runs)
let lock = NSLock()
DispatchQueue.concurrentPerform(iterations: runs) { i in
    let k = from + i
    var physics = WorldPhysics()
    physics.gravity = WorldPhysics.standardGravity * (1 + Double(k) * 1e-6)
    let r = try! scene.run(physics: physics, ticks: 3000, timed: false, capsuleLimbs: capsule, without: without)
    lock.lock(); ticks[i] = r.restTick ?? 3000; lock.unlock()
}
let s = ticks.sorted()
let median = runs % 2 == 1 ? Double(s[runs/2]) : Double(s[runs/2-1] + s[runs/2]) / 2
let mean = Double(ticks.reduce(0,+)) / Double(runs)
print("\(args[1])\(capsule ? "-capsule" : "") without=\(args[4]) runs=\(runs) from=\(from) median=\(median) mean=\(String(format: "%.1f", mean)) never=\(ticks.filter{$0>=3000}.count)")
print("ticks: " + ticks.map(String.init).joined(separator: " "))
