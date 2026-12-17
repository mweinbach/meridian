import Foundation
import Meridian

extension Catalog {
    static let travelRecipe = Operation("""
        How generateTravel moves a rigged character. Lengths meters, angles radians, speeds m/s, times 60 Hz ticks. Give a route \
        (points, or to for the engine's navigation); everything else has defaults that scale with the rig's leg length.
        """, [
        "points": "route: [x,y,z] world points to pass through; the entity's position is prepended when it is not the first",
        "spline": "catmullRom (default) through the points, or linear",
        "to": "route: [x,y,z] goal reached by findPath around obstacles from the entity's position",
        "facing": "path (default): face the travel direction; target: face lookAt or lookAtEntity; fixed: hold yaw",
        "lookAt": "facing target: [x,y,z] point", "lookAtEntity": "facing target: entity to face",
        "yaw": "facing fixed: entity yaw to hold, default its current yaw",
        "facingOffset": "added to the travel direction: π walks backward, π/2 or -π/2 strafes; default 0",
        "turnRate": "largest turn rate in rad/s, default 2.6 (four or six legs 2.2); corners round off and sharp reversals turn on the spot",
        "speed": "cruise speed, default the first gait's natural speed",
        "speeds": "[[distance, speed], …] along the route, interpolated; overrides speed",
        "acceleration": "m/s² from rest, default 1.6 (four or six legs 2.5)", "deceleration": "m/s² to stop, default 2 (four or six legs 3)",
        "startFromRest": "default true", "stopAtEnd": "default true: brake, take settling steps and stand",
        "gait": "auto (default: walk, jog, run for bipeds; walk, trot, canter, gallop for quadrupeds; wave, ripple, tripod for hexapods, changing with speed) | walk | jog | run | sneak | trot | pace | canter | gallop | wave | ripple | tripod",
        "legs": "auto (default: six legs when a middle pair is found, four when forelegs are found) | biped | quadruped | hexapod",
        "jogAbove": "biped walk-to-jog speed, default 1.9 m/s at a 0.9 m leg", "runAbove": "biped jog-to-run speed, default 2.9",
        "trotAbove": "quadruped walk-to-trot speed, default 1.6 m/s at a 0.5 m leg", "canterAbove": "default 2.9", "gallopAbove": "default 4.1",
        "rippleAbove": "hexapod wave-to-ripple speed, default 0.33 m/s at a 0.5 m leg", "tripodAbove": "hexapod ripple-to-tripod speed, default 0.72",
        "joints": "role to joint name: the biped roles of generateClip, plus hindLeftThigh, hindLeftShin, hindLeftFoot, hindLeftToe, midLeftThigh…, frontLeftThigh… and the Right twins; leg joints named like midThigh.L or hind_femur_R are found without it",
        "bend": "[x,y,z] model-space direction the left legs' middle joints bend toward (the right legs mirror it); default from each leg's rest pose, which sprawled legs need",
        "forward": "[x,y,z] model-space facing, default from the toes or +Z",
        "mood": "neutral | tired | proud | happy | sad: stride, cadence, head and (four legs) tail; six legs change cadence, stride and head", "stepHeight": "meters the swing foot lifts, default per gait",
        "lean": "forward lean in radians, default per gait", "bank": "lean into turns and acceleration, 0...4, default 1",
        "spineFlex": "quadruped spine flexion in a canter or gallop, radians, default 0.12 canter, 0.22 gallop",
        "ground": "default true: feet land on terrain and static colliders under them; false keeps the route's height",
        "variation": "0...1 seeded per-step variation in placement, lift and timing, default 0",
        "seed": "integer seed for variation, default 1", "limp": "[0...1 per leg]: a limping leg is planted for a shorter share",
        "load": "0...1 weight carried in the arms", "settle": "ticks to stand still after the last step, default 24",
        "footsteps": "a footstep plan from a previous result to use instead of planning: [{leg, lift, land, position, yaw, normal?}]",
        "stepSound": "sound asset cued at every footfall in the sequence"
    ])
    static let generatorTravelCommands: [String: Operation] = [
        "generateTravel": Operation("""
            Move a rigged character along a route as keys: plan its footsteps (turning, stairs and ramps, speed changes and gait \
            changes, two, four or six legs), solve the body over them, and write the entity's position and rotation tracks and a pose clip \
            keyed in the sequence. Returns the footstep plan and measurements: foot slide, ground penetration and float, backward \
            knees, limit violations, distance and time.
            """, required: ["entity", "sequence", "recipe"], [
            "entity": "skinned entity to move", "sequence": "cutscene to write into", "at": "sequence tick where the take starts, default 0",
            "clip": "pose clip name, default <entity>.travel", "recipe": "travelRecipe",
            "tolerance": "poseTolerance for key reduction, default rotation 0.0005, translation 0.0002",
            "fit": "keyFit for the root tracks, default bezier within 0.0002"
        ])
    ]
}

extension AgentSession {
    func generateTravel(_ a: Arguments) throws -> GeneratedTravel {
        guard let raw = a.fields["recipe"] else { throw Fault("Missing field: recipe") }
        let recipe: TravelRecipe = try Catalog.decodeGenerator(raw, "travelRecipe", at: "recipe")
        var request = TravelRequest(entity: try a.string("entity"), sequence: try a.string("sequence"),
                                    at: try a.integer("at", default: 0), clip: try a.optionalString("clip"), recipe: recipe)
        if a.fields["tolerance"] != nil {
            var tolerance = try generatorTolerance(a)
            if case .object(let given)? = a.fields["tolerance"] {
                if given["rotation"] == nil { tolerance.rotation = request.tolerance.rotation }
                if given["translation"] == nil { tolerance.translation = request.tolerance.translation }
            }
            request.tolerance = tolerance
        }
        if let fit = a.fields["fit"] {
            var decoded: KeyFit = try Catalog.decodeGenerator(fit, "keyFit", at: "fit")
            if decoded.tolerance == nil { decoded.tolerance = request.fit.tolerance }
            request.fit = decoded
        }
        do { return try game.generateTravel(request) } catch let error as TrackError { throw Fault(error.message) }
    }
}

extension Catalog {
    /// MCP input shapes for travelRecipe fields that are not plain numbers.
    static func travelShape(_ name: String) -> [String: JSON]? {
        func choices(_ values: [String]) -> [String: JSON] { ["type": .string("string"), "enum": .array(values.map(JSON.string))] }
        func numbers(_ min: Int, _ max: Int) -> [String: JSON] {
            ["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .integer(min), "maxItems": .integer(max)]
        }
        func list(_ item: [String: JSON], max: Int) -> [String: JSON] {
            ["type": .string("array"), "items": .object(item), "maxItems": .integer(max)]
        }
        switch name {
        case "points": return list(numbers(3, 3), max: 4096)
        case "to", "lookAt", "forward", "bend": return numbers(3, 3)
        case "speeds": return list(numbers(2, 2), max: 1024)
        case "limp": return list(["type": .string("number"), "minimum": .real(0), "maximum": .real(1)], max: 8)
        case "spline": return choices(["catmullRom", "linear"])
        case "facing": return choices(TravelRecipe.Facing.allCases.map(\.rawValue))
        case "gait": return choices(TravelRecipe.GaitName.allCases.map(\.rawValue))
        case "legs": return choices(TravelRecipe.Legs.allCases.map(\.rawValue))
        case "mood": return choices(ClipRecipe.Mood.allCases.map(\.rawValue))
        case "startFromRest", "stopAtEnd", "ground": return ["type": .string("boolean")]
        case "lookAtEntity", "stepSound": return ["type": .string("string")]
        case "seed": return ["type": .string("integer"), "minimum": .real(0), "maximum": .real(9.0e15)]
        case "joints": return ["type": .string("object"), "additionalProperties": .object(["type": .string("string")])]
        case "footsteps":
            let step: [String: JSON] = ["type": .string("object"), "required": .array(["leg", "lift", "land", "position", "yaw"].map(JSON.string)),
                                        "properties": .object([
                                            "leg": .object(["type": .string("integer")]), "foot": .object(["type": .string("string")]),
                                            "lift": .object(["type": .string("number")]), "land": .object(["type": .string("number")]),
                                            "position": .object(numbers(3, 3)), "yaw": .object(["type": .string("number")]),
                                            "normal": .object(numbers(3, 3)), "support": .object(["type": .string("string")])])]
            return list(step, max: 65_536)
        default: return nil
        }
    }
}
