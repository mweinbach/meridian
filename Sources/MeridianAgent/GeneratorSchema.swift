import Foundation
import Meridian

extension Catalog {
    /// MCP input shapes for the generator operations and their nested recipes.
    static func generatorParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard generatorCommands[operation] != nil || generatorSchemas[operation] != nil else { return nil }
        var shape = generatorShape(name, operation: operation)
        shape["description"] = .string(description)
        return .object(shape)
    }

    private static func generatorObject(_ schema: String) -> [String: JSON] {
        let operation = generatorSchemas[schema]!
        var properties: [String: JSON] = [:]
        for (field, text) in operation.fields { properties[field] = generatorParameter(field, text, operation: schema) }
        return ["type": .string("object"), "properties": .object(properties),
                "required": .array(operation.required.map(JSON.string)), "additionalProperties": .bool(false)]
    }

    private static func generatorShape(_ name: String, operation: String) -> [String: JSON] {
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func choices(_ values: [String]) -> [String: JSON] { ["type": .string("string"), "enum": .array(values.map(JSON.string))] }
        func numbers(_ min: Int, _ max: Int) -> [String: JSON] {
            ["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .integer(min), "maxItems": .integer(max)]
        }
        let values: [String: JSON] = ["type": .array([.string("number"), .string("array")]), "items": .object(["type": .string("number")]),
                                      "maxItems": .integer(3)]
        let curve: [String: JSON] = ["type": .string("object"), "required": .array([.string("keys")]),
                                     "properties": .object(["keys": .object(["type": .string("array")]),
                                                            "before": .object(choices(Extrapolation.allCases.map(\.rawValue))),
                                                            "after": .object(choices(Extrapolation.allCases.map(\.rawValue)))])]
        let boolean: [String: JSON] = ["type": .string("boolean")]
        switch (operation, name) {
        case ("generateClip", "recipe"): return generatorObject("clipRecipe")
        case ("generateTravel", "recipe"): return generatorObject("travelRecipe")
        case ("generateTravel", "at"): return number(0, 5_184_000, integer: true)
        case ("travelRecipe", _) where travelShape(name) != nil: return travelShape(name)!
        case (_, "recipe"): return generatorObject("trackRecipe")
        case ("generateClip", "tolerance"), ("bakeMotion", "tolerance"), ("generateTravel", "tolerance"):
            let bound = JSON.object(number(0, 1))
            return ["type": .string("object"), "additionalProperties": .bool(false), "properties": .object(
                ["rotation": bound, "translation": bound, "scale": bound, "weight": bound])]
        case ("bakeMotion", "at"): return number(0, 5_184_000, integer: true)
        case ("bakeMotion", "ticks"): return number(1, 36_000, integer: true)
        case ("clipRecipe", "kind"): return choices(ClipRecipe.Kind.allCases.map(\.rawValue))
        case ("clipRecipe", "mood"): return choices(ClipRecipe.Mood.allCases.map(\.rawValue))
        case ("clipRecipe", "side"): return choices(["left", "right"])
        case ("clipRecipe", "legs"): return choices(TravelRecipe.Legs.allCases.map(\.rawValue))
        case ("clipRecipe", "joints"):
            return ["type": .string("object"), "additionalProperties": .object(["type": .string("string")])]
        case ("clipRecipe", "forward"), ("clipRecipe", "at"): return numbers(3, 3)
        case ("clipRecipe", "clip"), ("clipRecipe", "to"): return ["type": .string("string")]
        case ("clipRecipe", "seed"), ("clipRecipe", "count"): return number(0, 9.0e15, integer: true)
        case (_, "recipes"): return ["type": .string("array"), "items": .object(generatorObject("trackRecipe")), "minItems": .integer(1), "maxItems": .integer(32)]
        case (_, "fit"): return generatorObject("keyFit")
        case (_, "stagger"): return generatorObject("recipeStagger")
        case (_, "targets"), (_, "bodies"), (_, "chain"):
            return ["type": .string("array"), "items": .object(["type": .string("string")]), "maxItems": .integer(256)]
        case ("trackRecipe", "kind"): return choices(RecipeKind.allCases.map(\.rawValue))
        case ("trackRecipe", "blend"): return choices(RecipeBlend.allCases.map(\.rawValue))
        case ("trackRecipe", "shape"): return choices(WaveShape.allCases.map(\.rawValue))
        case ("trackRecipe", "easing"): return choices(["linear"] + CurveEasing.allCases.map(\.rawValue))
        case ("trackRecipe", "spline"): return choices(["catmullRom", "linear"])
        case ("trackRecipe", "face"): return choices(["center", "tangent"])
        case ("trackRecipe", "amplitude"), ("trackRecipe", "offset"), ("trackRecipe", "from"), ("trackRecipe", "to"),
             ("trackRecipe", "target"), ("trackRecipe", "velocity"): return values
        case ("trackRecipe", "amplitudeEnvelope"), ("trackRecipe", "frequencyEnvelope"): return curve
        case ("trackRecipe", "points"):
            return ["type": .string("array"), "items": .object(numbers(3, 3)), "minItems": .integer(2), "maxItems": .integer(4096)]
        case ("trackRecipe", "center"), ("trackRecipe", "at"): return numbers(3, 3)
        case ("trackRecipe", "screen"): return numbers(2, 2)
        case ("trackRecipe", "source"):
            return ["type": .string("object"), "required": .array([.string("target"), .string("path")]),
                    "properties": .object(["target": .object(["type": .string("string")]), "path": .object(["type": .string("string")])]),
                    "additionalProperties": .bool(false)]
        case ("trackRecipe", "subjects"):
            return ["type": .string("array"), "minItems": .integer(1), "items": .object([
                "type": .string("object"), "required": .array([.string("entity"), .string("tick")]),
                "properties": .object(["entity": .object(["type": .string("string")]), "tick": .object(["type": .string("number")])]),
                "additionalProperties": .bool(false)])]
        case ("trackRecipe", "seed"), ("recipeStagger", "seed"), (_, "seed"): return number(0, 9.0e15, integer: true)
        case ("trackRecipe", "octaves"): return number(1, 8, integer: true)
        case ("trackRecipe", "channel"): return number(0, 2, integer: true)
        case ("trackRecipe", "correlation"), ("trackRecipe", "weight"), ("trackRecipe", "duty"), ("recipeStagger", "variation"),
             ("trackRecipe", "squash"): return number(0, 1)
        case ("trackRecipe", "restitution"): return number(0, 0.99)
        case ("trackRecipe", "closed"), ("trackRecipe", "ground"), ("trackRecipe", "mirror"), (_, "fresh"), (_, "release"),
             (_, "rootMotion"): return boolean
        case ("keyFit", "mode"): return choices(KeyFit.Mode.allCases.map(\.rawValue))
        case ("keyFit", "tolerance"): return number(0, 1e6)
        case ("keyFit", "step"): return number(1e-3, 1e6)
        case (_, "duration") where generatorCommands[operation] != nil: return number(1, 5_184_000, integer: true)
        default:
            if operation == "trackRecipe" || operation == "recipeStagger" || operation == "clipRecipe" || operation == "travelRecipe" || name == "from" || name == "to" {
                return ["type": .string("number")]
            }
            return ["type": .string("string")]
        }
    }
}
