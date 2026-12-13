import Foundation
import Meridian

extension Catalog {
    static let benchmarkCommands: [String: Operation] = [
        "physicsBenchmark": Operation("Measure the rigid-body solver on fixed workloads: a 10-box stack, a 5-level pyramid of 55 boxes, a 20-link rod chain, 200 mixed boxes and spheres penned on terrain (pile), the same pile of boxes, balls, capsules, cylinders and hulls (shapes), the same on a triangle-mesh dish (landscape) and 2,500 scattered over a flat mesh among posts (scatter). Reports rest tick, residual penetration, drift and energy in SI units, solver work per slice and wall milliseconds per solved tick. Everything but the time is identical on every run. Does not touch the open scene.", [
            "scene": PhysicsBenchmark.allCases.map(\.rawValue).joined(separator: " | ") + ". Default runs all",
            "ticks": "ticks per scene, default \(PhysicsBenchmark.defaultTicks)",
            "start": "warm (default) resumes kept contact and joint loads | cold solves every slice from zero | both",
            "broadphase": "automatic (default) sweeps one axis and turns to the bounds tree when too many boxes overlap along it | sweep | tree. Same pairs, same result; only the time differs",
            "substeps": "1...16, default from the open scene",
            "velocityIterations": "1...64, default from the open scene",
            "positionIterations": "1...48, default from the open scene"
        ])
    ]
}

struct PhysicsBenchmarkReport: Encodable {
    let substeps, velocityIterations, positionIterations: Int
    var warm, cold: [PhysicsBenchmark.Result]?
}

extension AgentSession {
    func physicsBenchmark(_ a: Arguments) throws -> any Encodable {
        var physics = game.physics
        physics.substeps = try a.integer("substeps", default: physics.substeps)
        physics.velocityIterations = try a.integer("velocityIterations", default: physics.velocityIterations)
        physics.positionIterations = try a.integer("positionIterations", default: physics.positionIterations)
        guard physics.isValid else { throw Fault("Use 1...16 substeps, 1...64 velocity and 1...48 position iterations") }
        let ticks = try a.integer("ticks", default: PhysicsBenchmark.defaultTicks)
        guard PhysicsBenchmark.ticks.contains(ticks) else { throw Fault("Use 1...3600 ticks") }
        let scenes: [PhysicsBenchmark]
        if let name = try a.optionalString("scene") {
            guard let scene = PhysicsBenchmark(rawValue: name) else {
                throw Fault("scene must be one of " + PhysicsBenchmark.allCases.map(\.rawValue).joined(separator: ", "))
            }
            scenes = [scene]
        } else { scenes = PhysicsBenchmark.allCases }
        let start = try a.optionalString("start") ?? "warm"
        guard ["warm", "cold", "both"].contains(start) else { throw Fault("start must be warm, cold or both") }
        var report = PhysicsBenchmarkReport(substeps: physics.substeps, velocityIterations: physics.velocityIterations,
                                            positionIterations: physics.positionIterations)
        guard let pairs = try PhysicsBenchmark.PairSearch(rawValue: a.optionalString("broadphase") ?? "automatic") else {
            throw Fault("broadphase must be automatic, sweep or tree")
        }
        if start != "cold" { report.warm = try scenes.map { try $0.run(physics: physics, ticks: ticks, pairs: pairs) } }
        if start != "warm" { report.cold = try scenes.map { try $0.run(physics: physics, ticks: ticks, warm: false, pairs: pairs) } }
        return report
    }
}
