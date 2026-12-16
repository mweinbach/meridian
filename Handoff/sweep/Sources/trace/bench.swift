import Foundation
@testable import Meridian

func bench(_ scenes: [PhysicsBenchmark], capsule: Bool) {
    let newer: Set<PhysicsChange> = [.shared, .meshCorners]
    for scene in scenes {
        func sum(_ without: Set<PhysicsChange>) -> String { try! scene.run(ticks: 120, timed: false, capsuleLimbs: capsule, without: without).checksum }
        let before = sum(newer), now = sum([])
        var moved = [String]()
        if now != before {
            if sum([.shared]) != now { moved.append("shared") }
            if sum([.meshCorners]) != now { moved.append("meshCorners") }
        }
        let restBefore = try! scene.run(ticks: 3000, timed: false, capsuleLimbs: capsule, without: newer).restTick
        let restNow = try! scene.run(ticks: 3000, timed: false, capsuleLimbs: capsule).restTick
        var tb = Double.infinity, tn = Double.infinity
        for _ in 0..<5 {
            tb = min(tb, try! scene.run(ticks: 600, capsuleLimbs: capsule, without: newer).millisecondsPerTick ?? .nan)
            tn = min(tn, try! scene.run(ticks: 600, capsuleLimbs: capsule).millisecondsPerTick ?? .nan)
        }
        print("\(scene.rawValue)\(capsule ? " capsule" : "") | rest \(restBefore.map(String.init) ?? "never") -> \(restNow.map(String.init) ?? "never") | ms \(String(format: "%.3g", tb)) -> \(String(format: "%.3g", tn)) | \(before) -> \(now == before ? "same" : now) | \(moved.joined(separator: ", "))")
    }
}

func timing(_ scenes: [PhysicsBenchmark]) {
    let sets: [(String, Set<PhysicsChange>)] = [("before", [.shared, .meshCorners]), ("noMesh", [.meshCorners]), ("noShared", [.shared]), ("now", [])]
    for scene in scenes {
        var line = scene.rawValue
        for (name, w) in sets {
            var t = Double.infinity
            var r: PhysicsBenchmark.Result? = nil
            for _ in 0..<5 { let x = try! scene.run(ticks: 600, without: w); r = x; t = min(t, x.millisecondsPerTick ?? .nan) }
            line += " | \(name) \(String(format: "%.3g", t))ms rows \(String(format: "%.0f", r!.rows)) vit \(String(format: "%.1f", r!.velocityIterations)) awake \(String(format: "%.1f", r!.awakeBodies)) at \(r!.awakeTicks)"
        }
        print(line)
    }
}
