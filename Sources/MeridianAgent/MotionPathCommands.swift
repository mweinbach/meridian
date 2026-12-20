import Foundation
import Meridian

extension Catalog {
    static let motionPathCommands: [String: Operation] = [
        "sampleMotionPath": Operation(
            "Sample the world-space motion path (tick, time, position, velocity, isKeyframe) of an entity or rig joint over a tick range without mutating the scene. At most 4096 samples.",
            required: ["entity", "startTick", "endTick"],
            [
                "entity": "entity ID to sample",
                "joint": "optional rig joint name; omit to sample the whole entity's world position",
                "startTick": "first tick (>= 0)",
                "endTick": "last tick (>= startTick)",
                "step": "tick stride (>= 1, default 1)",
                "sequence": "optional cutscene name whose clock to sample; default the world clock"
            ]
        )
    ]
}

extension AgentSession {
    func motionPathOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "sampleMotionPath":
            let entity = try a.string("entity")
            let joint = try a.optionalString("joint")
            let startTick = try a.integer("startTick", default: -1)
            let endTick = try a.integer("endTick", default: -1)
            let step = try a.integer("step", default: 1)
            let sequence = try a.optionalString("sequence")
            return try game.sampleMotionPath(entity: entity, joint: joint, startTick: startTick,
                                             endTick: endTick, step: step, sequence: sequence)
        default:
            throw Fault("Unknown motion path operation \(op)")
        }
    }
}

extension MCPServer {
    func motionPathParameter(_ name: String, operation: String) -> [String: JSON]? {
        guard operation == "sampleMotionPath" else { return nil }
        switch name {
        case "entity", "joint", "sequence":
            return ["type": .string("string")]
        case "startTick", "endTick":
            return ["type": .string("integer"), "minimum": .integer(0), "maximum": .integer(1_000_000_000)]
        case "step":
            return ["type": .string("integer"), "minimum": .integer(1), "maximum": .integer(1_000_000_000)]
        default:
            return nil
        }
    }
}
