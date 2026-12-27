import Foundation
import Meridian

extension Catalog {
    static let locomotionCommands: [String: Operation] = [
        "locomotion": Operation("Read or replace the avatar gameplay graph. Omit graph to inspect the current state, transition and motion match. Set graph to null to remove it.", [
            "graph": "locomotionGraph or null"
        ]),
        "locomotionPreview": Operation("Evaluate 1...32 input segments at 60 Hz on a copy. Returns one decision report per segment. Never advances or edits the scene.", required: ["inputs"], [
            "inputs": "array of locomotionInput, up to 3600 ticks total", "restart": "start at the initial state, default false"
        ])
    ]

    static let motionSchemas: [String: Operation] = [
        "locomotionGraph": Operation("Avatar gameplay state machine.", required: ["root", "initial", "states", "transitions"], [
            "root": "common ancestor of both feet, e.g. mixamorig:Hips", "initial": "starting state name",
            "rootPolicy": "inPlace (default) strips planar travel, removeTravel retains residual sway",
            "states": "1...32 locomotionState", "transitions": "ordered locomotionTransition array. First satisfied edge wins"
        ]),
        "locomotionState": Operation("A named motion set.", required: ["name", "motions"], [
            "name": "unique state name", "mode": "blend (default) or match on entry", "motions": "1...16 locomotionMotion"
        ]),
        "locomotionMotion": Operation("Clip and nominal velocity. Indicate stride for distance playback.", required: ["clip"], [
            "clip": "authored or imported clip on the avatar model", "forward": "m/s", "lateral": "right m/s",
            "turn": "signed rad/s", "stride": "metres per two steps, 0.1...20",
            "rightPlant": "normalized right contact, default 0", "leftPlant": "normalized left contact, default 0.5",
            "loop": "false to hold the last frame of a timed take"
        ]),
        "locomotionTransition": Operation("All conditions must pass.", required: ["from", "to", "conditions", "fadeTicks"], [
            "from": "source state", "to": "destination state", "fadeTicks": "crossfade in 60 Hz ticks, 0...600",
            "conditions": "array of locomotionCondition, [] is unconditional"
        ]),
        "locomotionCondition": Operation("Inclusive test, supply at least one bound.", required: ["parameter"], [
            "parameter": "speed, forward, lateral, turn, turnMagnitude, grounded, swimming, ticks or finished",
            "minimum": "inclusive lower bound", "maximum": "inclusive upper bound"
        ]),
        "locomotionInput": Operation("One constant velocity segment.", required: ["forward"], [
            "forward": "m/s", "lateral": "right m/s", "turn": "signed rad/s", "grounded": "default true",
            "swimming": "default false", "ticks": "1...3600, default 1"
        ])
    ]

    static func checkMotion(_ value: JSON, schema: String, path: String) throws {
        try motionSchemas[schema]!.decode(value, at: path) { args in
            func children(_ field: String, _ type: String) throws {
                for (i, item) in try args.array(field).enumerated() {
                    try checkMotion(item, schema: type, path: "\(path).\(field)[\(i)]")
                }
            }
            switch schema {
            case "locomotionGraph":
                try children("states", "locomotionState")
                try children("transitions", "locomotionTransition")
            case "locomotionState": try children("motions", "locomotionMotion")
            case "locomotionTransition": try children("conditions", "locomotionCondition")
            default: break
            }
        }
    }
}

extension AgentSession {
    func locomotionOperation(_ op: String, _ args: Arguments) throws -> any Encodable {
        struct Status: Encodable {
            let graph: LocomotionGraph?
            let report: LocomotionReport?
        }
        if op == "locomotion" {
            if let raw = args.fields["graph"] {
                var graph: LocomotionGraph?
                if raw != .null {
                    try Catalog.checkMotion(raw, schema: "locomotionGraph", path: "graph")
                    graph = try JSONDecoder().decode(LocomotionGraph.self, from: JSONEncoder().encode(raw))
                }
                try game.setLocomotion(graph)
                return changed(Status(graph: graph, report: game.locomotionReport))
            }
            return Status(graph: game.avatar?.locomotion, report: game.locomotionReport)
        }
        guard var player = game.locomotionPlayer else { throw Fault("Bind an avatar and set locomotion.graph first") }
        if try args.bool("restart", default: false) { player.restart() }
        let inputs = try args.array("inputs")
        guard (1...32).contains(inputs.count) else { throw Fault("Use 1...32 locomotion input segments") }
        var ticks = 0, reports: [LocomotionReport] = []
        for (i, segment) in inputs.enumerated() {
            try Catalog.checkMotion(segment, schema: "locomotionInput", path: "inputs[\(i)]")
            guard case .object(let fields) = segment else { throw Fault("inputs[\(i)] must be an object") }
            let a = Arguments(fields: fields)
            let count = try a.integer("ticks", default: 1)
            guard count > 0, count <= 3600 - ticks else { throw Fault("Use 1...3600 ticks total") }
            ticks += count
            let input = try LocomotionInput(forward: a.float("forward", default: 0), lateral: a.float("lateral", default: 0),
                                             turn: a.float("turn", default: 0), grounded: a.bool("grounded", default: true),
                                             swimming: a.bool("swimming", default: false))
            try player.play(input, ticks: count)
            reports.append(player.report)
        }
        return reports
    }
}

extension MCPServer {
    func locomotionParameter(_ field: String, operation: String) -> [String: JSON]? {
        guard Catalog.locomotionCommands[operation] != nil || Catalog.motionSchemas[operation] != nil else { return nil }
        func object(_ name: String) -> JSON { filmSchema(Catalog.motionSchemas[name]!, name: name) }
        func list(_ name: String, _ maximum: Int) -> [String: JSON] {
            ["type": .string("array"), "items": object(name), "maxItems": .integer(maximum)]
        }
        func choices(_ names: [String]) -> [String: JSON] {
            ["type": .string("string"), "enum": .array(names.map(JSON.string))]
        }
        switch field {
        case "graph":
            guard case .object(var schema) = object("locomotionGraph") else { return nil }
            schema["type"] = .array([.string("object"), .string("null")])
            return schema
        case "inputs": return list("locomotionInput", 32)
        case "states": return list("locomotionState", 32)
        case "motions": return list("locomotionMotion", 16)
        case "transitions": return list("locomotionTransition", 256)
        case "conditions": return list("locomotionCondition", 16)
        case "loop", "restart", "grounded", "swimming": return ["type": .string("boolean")]
        case "rootPolicy": return choices(["inPlace", "removeTravel"])
        case "mode": return choices(["blend", "match"])
        case "parameter": return choices(["speed", "forward", "lateral", "turn", "turnMagnitude", "grounded", "swimming", "ticks", "finished"])
        case "ticks", "fadeTicks": return ["type": .string("integer")]
        case "forward", "lateral", "turn", "stride", "rightPlant", "leftPlant", "minimum", "maximum": return ["type": .string("number")]
        default: return ["type": .string("string")]
        }
    }
}
