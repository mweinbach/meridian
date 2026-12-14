import Foundation
import Meridian

extension Catalog {
    /// JSON schema of a generated-models parameter, or nil for any other operation.
    static func formParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard formCommands[operation] != nil else { return nil }
        if operation == "generateGrowth" { return growthParameter(name, description) }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        let point: [String: JSON] = ["type": .string("array"), "items": .object(["type": .string("number")]),
                                     "minItems": .integer(3), "maxItems": .integer(3)]
        func list(_ item: [String: JSON], _ low: Int, _ high: Int) -> [String: JSON] {
            ["type": .string("array"), "items": .object(item), "minItems": .integer(low), "maxItems": .integer(high)]
        }
        let pair = list(["type": .string("number")], 2, 2)
        var shape: [String: JSON]
        switch name {
        case "profile": shape = profileSchema
        case "profiles": shape = list(profileSchema, 2, 64)
        case "spine": shape = list(point, 2, 4096)
        case "at", "scales": shape = list(["type": .string("number")], 2, 4096)
        case "smooth": shape = number(0, 64, integer: true)
        case "twist", "offset": shape = ["type": .string("number")]
        case "up": shape = point
        case "color": shape = list(number(0, 1), 3, 3)
        case "metallic", "roughness", "align": shape = number(0, 1)
        case "sources": shape = list(["type": .string("string")], 1, 64)
        case "count": shape = number(1, Double(ScatterRecipe.maximumPlacements), integer: true)
        case "density", "spacing", "fillet": shape = ["type": .string("number"), "exclusiveMinimum": .integer(0)]
        case "slope", "height", "yaw", "scale": shape = pair
        case "tilt": shape = number(0, Double.pi)
        case "maskChannel": shape = ["type": .string("string"), "enum": .array(["r", "g", "b", "a"].map(JSON.string))]
        case "as": shape = ["type": .string("string"), "enum": .array(["instances", "mesh", "auto"].map(JSON.string))]
        case "caps", "replace", "spacingBySize", "exact": shape = ["type": .string("boolean")]
        case "form": shape = formNodeSchema(depth: 2)
        case "kind": shape = ["type": .string("string"), "enum": .array(FormNode.kinds.map(JSON.string))]
        case "detail": shape = ["type": .string("number"), "exclusiveMinimum": .integer(0)]
        case "resolution": shape = number(4, 16384, integer: true)
        case "triangleBudget": shape = number(1, Double(FormRecipe.maximumTriangles), integer: true)
        case "lower", "upper": shape = point
        case "sharpAngle": shape = number(0, 180)
        case "seed": shape = number(0, Double(UInt32.max), integer: true)
        case "minimumShell": shape = number(0, Double(FormRecipe.maximumTriangles), integer: true)
        case "threads": shape = number(1, 64, integer: true)
        case "unwrap", "previewOnly", "overwrite", "tidy", "thin": shape = ["type": .string("boolean")]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }

    /// A sweep profile: corners listed by hand, or a regular polygon or rectangle to generate.
    static var profileSchema: [String: JSON] {
        let corners: JSON = .object(["type": .string("array"), "minItems": .integer(3), "maxItems": .integer(SweepRecipe.maximumProfilePoints),
                                     "items": .object(["type": .string("array"), "items": .object(["type": .string("number")]),
                                                       "minItems": .integer(2), "maxItems": .integer(2)])])
        let generated: JSON = .object(["type": .string("object"), "properties": .object([
            "sides": .object(["type": .string("integer"), "minimum": .integer(3), "maximum": .integer(1024), "description": .string("corners of a regular polygon")]),
            "radius": .object(["type": .string("number"), "description": .string("polygon radius in metres, default 0.5")]),
            "radii": .object(["type": .string("array"), "description": .string("[rx, ry] for an ellipse instead of radius")]),
            "size": .object(["type": .string("array"), "description": .string("[width, height] of a rectangle, instead of sides")]),
            "round": .object(["type": .string("number"), "description": .string("corner radius of the rectangle")]),
            "angle": .object(["type": .string("number"), "description": .string("turn of the profile in radians")]),
        ])])
        return ["anyOf": .array([corners, generated])]
    }

    /// A form node as a JSON schema, with every field of every kind described.
    /// Children are spelt out to `depth` levels and left open below that.
    static func formNodeSchema(depth: Int) -> [String: JSON] {
        var text: [String: [String]] = [:]
        for kind in FormNode.reference {
            for (field, note) in kind.fields where field != "children" { text[field, default: []].append("\(kind.kind): \(note)") }
        }
        var properties: [String: JSON] = [:]
        for (field, note) in FormNode.commonReference { properties[field] = .object(["description": .string(note)]) }
        for (field, notes) in text { properties[field] = .object(["description": .string(notes.sorted().joined(separator: ". "))]) }
        properties["kind"] = .object(["type": .string("string"), "enum": .array(FormNode.kinds.map(JSON.string)),
                                      "description": .string(FormNode.reference.map { "\($0.kind): \($0.summary)" }.joined(separator: " "))])
        let child: JSON = depth > 0 ? .object(formNodeSchema(depth: depth - 1)) : .object(["type": .string("object")])
        properties["children"] = .object(["type": .string("array"), "items": child,
                                          "description": .string("the nodes a combination joins or a modifier reshapes")])
        return ["type": .string("object"), "properties": .object(properties), "required": .array([.string("kind")])]
    }
}
