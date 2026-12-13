import Meridian

extension MCPServer {
    /// Input shapes for renderMovie's film options and the renderJob item schema.
    func filmParameter(_ name: String, operation: String) -> [String: JSON]? {
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func choices(_ values: [String]) -> [String: JSON] { ["type": .string("string"), "enum": .array(values.map(JSON.string))] }
        let item = operation == "renderJobItem"
        switch name {
        case "job" where operation == "renderJob":
            return ["type": .string("object"), "required": .array([.string("items")]), "additionalProperties": .bool(false),
                    "properties": .object(["items": .object([
                        "type": .string("array"), "minItems": .integer(1), "maxItems": .integer(RenderJob.maximumItems),
                        "items": filmSchema(Catalog.renderJobItem, name: "renderJobItem")
                    ])])]
        case "renderer" where operation == "renderMovie": return choices(["metal", "metalPath", "cpuPath"])
        case "renderer" where item: return choices(RenderJobRenderer.allCases.map(\.rawValue))
        case "codec" where item || operation == "renderMovie": return choices(MovieCodec.allCases.map(\.rawValue))
        case "transform" where item || operation == "renderMovie": return choices(DisplayTransform.allCases.map(\.rawValue))
        case "compression" where item: return choices(EXRCompression.allCases.map(\.rawValue))
        case "passes" where item:
            return ["type": .string("array"), "uniqueItems": .bool(true),
                    "items": .object(choices(RenderPass.allCases.map(\.rawValue)))]
        case "width" where item, "height" where item: return number(1, 16384, integer: true)
        case "scale" where item: return number(0.1, 4)
        case "shutter" where item: return number(0, 360)
        case "ticks" where item: return number(1, 216_000, integer: true)
        case "startTick" where item: return number(0, 216_000, integer: true)
        case "matteSamples" where item: return number(1, 8, integer: true)
        case "firstFrame" where item: return number(0, 9_999_999, integer: true)
        case "passFiles" where item, "resume" where item, "audio" where item: return ["type": .string("boolean")]
        default: return nil
        }
    }
}
