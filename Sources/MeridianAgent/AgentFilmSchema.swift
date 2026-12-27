import Meridian

extension MCPServer {
    /// Input shapes for renderMovie's film options and the renderJob item schema.
    func filmParameter(_ name: String, operation: String) -> [String: JSON]? {
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func choices(_ values: [String]) -> [String: JSON] { ["type": .string("string"), "enum": .array(values.map(JSON.string))] }
        let item = operation == "renderJobItem"
        if operation == "writeDeepEXR" {
            switch name {
            case "width", "height": return number(1, 16384, integer: true)
            case "sampleCounts":
                return ["type": .string("array"), "items": .object(number(0, Double(Int32.max), integer: true))]
            case "channels":
                return ["type": .string("object"), "minProperties": .integer(1), "additionalProperties": .object([
                    "type": .string("array"), "items": .object(["type": .string("number")])
                ])]
            case "half": return ["type": .string("array"), "items": .object(["type": .string("string")])]
            case "tiled", "overwrite": return ["type": .string("boolean")]
            default: return nil
            }
        }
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
        case "grade" where item: return ["type": .string("object")]
        case "compression" where item: return choices(EXRCompression.allCases.map(\.rawValue))
        case "exrLayout" where item: return choices(EXRLayout.allCases.map(\.rawValue))
        case "pixelType" where item: return choices(EXRPixelType.allCases.map(\.rawValue))
        case "passes" where item:
            return ["type": .string("array"), "uniqueItems": .bool(true),
                    "items": .object(choices(RenderPass.allCases.map(\.rawValue)))]
        case "width" where item, "height" where item: return number(1, 16384, integer: true)
        case "scale" where item: return number(0.1, 4)
        case "clamp" where item || operation == "render":
            return ["type": .string("number"), "exclusiveMinimum": .integer(0), "maximum": .integer(65504)]
        case "noiseThreshold" where item || operation == "render" || operation == "previewAsset":
            return number(Double(AdaptiveSampling.thresholdRange.lowerBound),
                          Double(AdaptiveSampling.thresholdRange.upperBound))
        case "minSamples" where item || operation == "render" || operation == "previewAsset":
            return number(Double(RayRenderer.sampleRange.lowerBound),
                          Double(RayRenderer.sampleRange.upperBound), integer: true)
        case "includeCollections" where operation == "pointLight" || operation == "light",
             "excludeCollections" where operation == "pointLight" || operation == "light":
            let list: JSON = .object([
                "type": .string("array"),
                "items": .object(["type": .string("string"), "pattern": .string(#"\S"#),
                                  "maxLength": .integer(SceneCollection.maximumNameLength)]),
                "uniqueItems": .bool(true)
            ])
            return ["anyOf": .array([list, .object(["type": .string("null")])])]
        case "shutter" where item: return number(0, 360)
        case "ticks" where item: return number(1, 216_000, integer: true)
        case "startTick" where item: return number(0, 216_000, integer: true)
        case "matteSamples" where item: return number(1, 8, integer: true)
        case "passSamples" where item: return number(1, 256, integer: true)
        case "passPolicy" where item: return choices(PassPolicy.allCases.map(\.rawValue))
        case "firstFrame" where item: return number(0, 9_999_999, integer: true)
        case "passFiles" where item, "resume" where item, "audio" where item: return ["type": .string("boolean")]
        case "bake" where item, "replace" where operation == "bakeCache": return ["type": .string("boolean")]
        case "subTick" where item: return choices(SubTickMode.allCases.map(\.rawValue))
        case "subTick" where operation == "cacheSample": return choices(["blend", "velocity"])
        case "entities" where operation == "cacheSample":
            return ["type": .string("array"), "maxItems": .integer(256), "items": .object(["type": .string("string")])]
        case "shutterCurve" where item: return choices(ShutterCurve.allCases.map(\.rawValue))
        case "shutterSamples" where item: return number(1, 64, integer: true)
        case "frameRange" where item:
            return ["type": .string("array"), "minItems": .integer(2), "maxItems": .integer(2),
                    "items": .object(number(0, 9_999_999, integer: true))]
        case "cache" where item: return ["type": .string("string"), "pattern": .string(#"\.mcache$"#)]
        case "masteringPrimaries" where item: return choices(MasteringPrimaries.allCases.map(\.rawValue))
        case "masteringChromaticities" where item:
            return ["type": .string("array"), "minItems": .integer(8), "maxItems": .integer(8), "items": .object(number(0, 1))]
        case "masteringLuminance" where item:
            return ["type": .string("array"), "minItems": .integer(2), "maxItems": .integer(2), "items": .object(number(0, 10000))]
        case "maxCLL" where item, "maxFALL" where item: return number(1, 65535, integer: true)
        case "measureLightLevel" where item: return ["type": .string("boolean")]
        case "frames" where operation == "bakeCache": return number(1, 216_001, integer: true)
        case "seconds" where operation == "bakeCache": return number(1.0 / 60, 3600)
        case "floatBits" where operation == "bakeCache": return number(4, 22, integer: true)
        case "keyInterval" where operation == "bakeCache": return number(1, 600, integer: true)
        case "time" where operation == "cacheSample": return number(0, 216_000)
        case "quality" where operation == "bakeCache":
            let knob: [String: JSON] = ["type": .string("integer"), "minimum": .integer(1), "maximum": .integer(64)]
            return ["type": .string("object"), "additionalProperties": .bool(false), "properties": .object([
                "rate": .object(number(1, 16, integer: true)), "substeps": .object(number(1, 16, integer: true)),
                "velocityIterations": .object(number(1, 64, integer: true)), "positionIterations": .object(number(1, 48, integer: true)),
                "liquidIterations": .object(knob), "fabricSubsteps": .object(knob),
                "deformableSubsteps": .object(number(1, 64, integer: true)),
                "deformableBudget": .object(number(1, 6400, integer: true))])]
        default: return nil
        }
    }
}
