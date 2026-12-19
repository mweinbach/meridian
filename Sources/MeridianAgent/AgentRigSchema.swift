import Meridian

extension MCPServer {
    /// Input shapes for rigging operations and their nested skeleton, binding and weight-edit objects.
    func rigParameter(_ name: String, operation: String) -> [String: JSON]? {
        guard Catalog.rigCommands[operation] != nil || Catalog.rigSchemas[operation] != nil else { return nil }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func choices(_ values: [String]) -> [String: JSON] { ["type": .string("string"), "enum": .array(values.map(JSON.string))] }
        func vector(_ count: Int = 3, _ low: Double = -1e6, _ high: Double = 1e6) -> [String: JSON] {
            ["type": .string("array"), "items": .object(number(low, high)), "minItems": .integer(count), "maxItems": .integer(count)]
        }
        func object(_ schema: String, nullable: Bool = false) -> [String: JSON] {
            guard case .object(var shape) = filmSchema(Catalog.rigSchemas[schema]!, name: schema) else { return [:] }
            if nullable { shape["type"] = .array([.string("object"), .string("null")]) }
            return shape
        }
        func list(_ schema: String, max: Int) -> [String: JSON] {
            ["type": .string("array"), "items": .object(object(schema)), "maxItems": .integer(max)]
        }
        func nullable(_ shape: [String: JSON]) -> [String: JSON] {
            var shape = shape
            if case .string(let type) = shape["type"] { shape["type"] = .array([.string(type), .string("null")]) }
            return shape
        }
        let string: [String: JSON] = ["type": .string("string")]
        let strings: [String: JSON] = ["type": .string("array"), "items": .object(string)]
        let indices: [String: JSON] = ["type": .string("array"), "items": .object(["type": .string("integer"), "minimum": .integer(0)])]
        let selector: [String: JSON] = ["type": .string("object")]
        let limit = Double(ShapeKey.valueLimit)
        switch (operation, name) {
        case ("skeleton", "skeleton"): return object("skeletonValue", nullable: true)
        case ("skeletonValue", "joints"): return list("skeletonJoint", max: Skeleton.maximumJoints)
        case ("skeletonJoint", "limit"): return object("skeletonLimit")
        case ("editSkeleton", "limit"): return object("skeletonLimit", nullable: true)
        case ("skeletonLimit", _): return vector(3, -2 * .pi, 2 * .pi)
        case ("editSkeleton", "action"): return choices(["add", "insert", "remove", "rename", "reparent", "move", "mirror", "roll", "subdivide", "symmetrize"])
        case ("editSkeleton", "parent"): return nullable(string)
        case ("editSkeleton", "tail"): return nullable(vector())
        case (_, "rotation"): return vector(4, -1, 1)
        case ("editSkeleton", "turn"): return vector(3, -1000, 1000)
        case ("editSkeleton", "angle"): return number(-1000, 1000)
        case (_, "head"), (_, "position"), (_, "scale"), (_, "tail"), (_, "point"): return vector()
        case ("editSkeleton", "childrenFollow"), ("editSkeleton", "rewriteReferences"): return ["type": .string("boolean")]
        case (_, "axis"): return choices(["x", "y", "z"])
        case ("bind", "binding"): return object("skinBinding", nullable: true)
        case ("bind", "weights"): return choices(AutoWeights.Method.allCases.map(\.rawValue))
        case ("bind", "smoothing"): return number(0, 32, integer: true)
        case ("bind", "joints"): return strings
        case (_, "skinning"): return choices(SkinBinding.Skinning.allCases.map(\.rawValue))
        case ("skinBinding", "vertices"): return number(1, 1e7, integer: true)
        case ("skinBinding", "weights"): return list("jointWeights", max: Skeleton.maximumJoints)
        case ("skinBinding", "keys"): return list("shapeKeyValue", max: SkinBinding.maximumKeys)
        case ("jointWeights", "weights"): return ["type": .string("array"), "items": .object(["type": .string("number"), "exclusiveMinimum": .integer(0)])]
        case (_, "vertices"): return indices
        case (_, "offsets"): return ["type": .string("array"), "items": .object(vector())]
        case ("weights", "limit"): return number(0, 4096, integer: true)
        case ("weights", "expect"): return vector()
        case ("weights", "tolerance"): return number(0, 1000)
        case ("weights", "tick"): return number(0, 1e9, integer: true)
        case (_, "select"): return selector
        case ("editWeights", "edits"): return list("weightEdit", max: Catalog.maximumWeightEdits)
        case ("weightEdit", "kind"): return choices(WeightEdit.kinds)
        case ("weightEdit", "amount"): return number(0, 1)
        case ("weightEdit", "count"): return number(1, 32, integer: true)
        case ("weightEdit", "radius"): return number(0, 1e6)
        case ("weightEdit", "falloff"): return choices(WeightEdit.falloffs)
        case ("weightEdit", "side"), ("editSkeleton", "side"): return choices(["positive", "negative"])
        case ("weightEdit", "autoNormalize"): return ["type": .string("boolean")]
        case ("shapeKey", "action"): return choices(["list", "set", "duplicate", "remove", "rename", "move", "mirror", "value"])
        case ("shapeKey", "edits"):
            return ["type": .string("array"), "maxItems": .integer(PolyEdit.maximumStack), "items": .object([
                "type": .string("object"), "required": .array([.string("kind")]),
                "properties": .object(["kind": .object(choices(PolyEdit.kinds)), "select": .object(selector)])])]
        case ("shapeKey", "value"): return nullable(number(-limit, limit))
        case ("shapeKey", "relativeTo"): return nullable(string)
        case (_, "value"), (_, "minimum"), (_, "maximum"): return number(-limit, limit)
        case ("shapeKey", "index"): return number(0, Double(SkinBinding.maximumKeys - 1), integer: true)
        default: return string
        }
    }
}
