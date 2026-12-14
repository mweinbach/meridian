import Foundation
import Meridian

extension Catalog {
    /// JSON schema of a generated-models parameter, or nil for any other operation.
    static func formParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard formCommands[operation] != nil else { return nil }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        let point: [String: JSON] = ["type": .string("array"), "items": .object(["type": .string("number")]),
                                     "minItems": .integer(3), "maxItems": .integer(3)]
        var shape: [String: JSON]
        switch name {
        case "form": shape = formNodeSchema(depth: 2)
        case "kind": shape = ["type": .string("string"), "enum": .array(FormNode.kinds.map(JSON.string))]
        case "detail": shape = ["type": .string("number"), "exclusiveMinimum": .integer(0)]
        case "resolution": shape = number(4, 16384, integer: true)
        case "triangleBudget": shape = number(1, Double(FormRecipe.maximumTriangles), integer: true)
        case "lower", "upper": shape = point
        case "sharpAngle": shape = number(0, 180)
        case "seed": shape = number(0, Double(UInt32.max), integer: true)
        case "threads": shape = number(1, 64, integer: true)
        case "unwrap", "previewOnly", "overwrite": shape = ["type": .string("boolean")]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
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
