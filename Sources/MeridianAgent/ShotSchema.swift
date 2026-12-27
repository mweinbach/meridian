import Meridian

extension MCPServer {
    /// Input shapes for camera entities, shots, edits, camera moves and their render-job fields.
    func shotParameter(_ name: String, operation: String) -> [String: JSON]? {
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func object(_ action: Operation, _ label: String, nullable: Bool = false) -> [String: JSON] {
            guard case .object(var shape) = filmSchema(action, name: label) else { return [:] }
            if nullable { shape["type"] = .array([.string("object"), .string("null")]) }
            return shape
        }
        func strings(_ max: Int) -> [String: JSON] {
            ["type": .string("array"), "items": .object(["type": .string("string")]), "maxItems": .integer(max), "uniqueItems": .bool(true)]
        }
        func vector() -> [String: JSON] {
            ["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .integer(3), "maxItems": .integer(3)]
        }
        let item = operation == "renderJobItem", move = operation == "cameraMove"
        switch name {
        case "camera" where operation == "put": return object(Catalog.cameraRig, "cameraRig", nullable: true)
        case "shots" where operation == "timeline":
            return ["type": .string("array"), "items": .object(object(Catalog.shot, "shotEntry")), "maxItems": .integer(1024)]
        case "shot" where operation == "shot": return object(Catalog.shot, "shotEntry", nullable: true)
        case "world" where operation == "solveCamera", "pixels" where operation == "solveCamera":
            var element = vector()
            if name == "pixels" { element["minItems"] = .integer(2); element["maxItems"] = .integer(2) }
            return ["type": .string("array"), "items": .object(element), "minItems": .integer(6), "maxItems": .integer(4096)]
        case "width" where operation == "solveCamera", "height" where operation == "solveCamera":
            return number(1, 65536, integer: true)
        case "apply" where operation == "solveCamera": return ["type": .string("boolean")]
        case "maximumError" where operation == "solveCamera": return number(0, 65536)
        case "tick" where operation == "solveCamera": return number(0, 5_184_000, integer: true)
        case "edit" where operation == "edit": return object(Catalog.sceneEdit, "editEntry", nullable: true)
        case "clips" where operation == "editEntry":
            return ["type": .string("array"), "items": .object(object(Catalog.editClip, "editClip")), "minItems": .integer(1),
                    "maxItems": .integer(1024)]
        case "videoTracks" where operation == "editEntry":
            return ["type": .string("array"), "items": .object(object(Catalog.editVideoClip, "editVideoClip")),
                    "maxItems": .integer(Edit.maximumClips - 1)]
        case "clip" where operation == "editVideoClip": return object(Catalog.editClip, "editClip")
        case "track" where operation == "editVideoClip": return number(1, 63, integer: true)
        case "at" where operation == "editVideoClip": return number(0, 5_184_000, integer: true)
        case "opacity" where operation == "editVideoClip": return number(0, 1)
        case "scale" where operation == "editVideoClip": return number(0.01, 4)
        case "gain" where operation == "editClip": return number(0, 4)
        case "video" where operation == "editClip": return ["type": .string("string"), "minLength": .integer(1)]
        case "sequence" where operation == "editClip": return ["type": .string("string"), "minLength": .integer(1)]
        case "overlays" where operation == "editEntry":
            return ["type": .string("array"), "items": .object(object(Catalog.editOverlay, "editOverlay")),
                    "maxItems": .integer(EditOverlay.maximumCount)]
        case "audioTracks" where operation == "editEntry":
            return ["type": .string("array"), "items": .object(object(Catalog.editAudioClip, "editAudioClip")),
                    "maxItems": .integer(EditAudioClip.maximumCount)]
        case "grade" where operation == "editClip" || operation == "editEntry" || operation == "renderJobItem" || operation == "shotEntry":
            if case .object(let grade) = Catalog.compositeParameter("grade", "Optional stack and compositor graph", operation: "setGrade") {
                return grade
            }
            return ["type": .string("object")]
        case "speed" where operation == "editClip": return number(0.1, 16)
        case "speedCurve" where operation == "editClip":
            if case .object(let shape) = filmSchema(Catalog.curve, name: "curve") { return shape }
            return ["type": .string("object")]
        case "track" where operation == "editOverlay": return number(0, 63, integer: true)
        case "kind" where operation == "editOverlay":
            return ["type": .string("string"), "enum": .array(EditOverlayKind.allCases.map { .string($0.rawValue) })]
        case "anchor" where operation == "editOverlay":
            return ["type": .string("string"), "enum": .array(EditOverlayAnchor.allCases.map { .string($0.rawValue) })]
        case "start" where operation == "editOverlay" || operation == "editAudioClip",
             "fadeIn" where operation == "editOverlay" || operation == "editAudioClip",
             "fadeOut" where operation == "editOverlay" || operation == "editAudioClip":
            return number(0, 5_184_000, integer: true)
        case "duration" where operation == "editOverlay" || operation == "editAudioClip":
            return number(1, 5_184_000, integer: true)
        case "opacity" where operation == "editOverlay", "backgroundOpacity" where operation == "editOverlay":
            return number(0, 1)
        case "position" where operation == "editOverlay" || operation == "editVideoClip":
            return ["type": .string("array"), "items": .object(number(0, 1)), "minItems": .integer(2), "maxItems": .integer(2)]
        case "color" where operation == "editOverlay", "background" where operation == "editOverlay":
            return ["type": .string("array"), "items": .object(number(0, 1)), "minItems": .integer(3), "maxItems": .integer(3)]
        case "fontSize" where operation == "editOverlay": return number(8, 256)
        case "padding" where operation == "editOverlay": return number(0, 64)
        case "scale" where operation == "editOverlay": return number(0.01, 4)
        case "text" where operation == "editOverlay":
            return ["type": .string("string"), "minLength": .integer(1), "maxLength": .integer(EditOverlay.maximumTextLength)]
        case "trimStart" where operation == "editAudioClip": return number(0, 86_400)
        case "gain" where operation == "editAudioClip": return number(0, 4)
        case "gainCurve" where operation == "editAudioClip":
            if case .object(let shape) = filmSchema(Catalog.curve, name: "curve") { return shape }
            return ["type": .string("object")]
        case "loop" where operation == "editAudioClip": return ["type": .string("boolean")]
        case "fps" where operation == "editEntry" || operation == "exportEdit" || operation == "renderMovie" || item:
            return ["type": .string("integer"), "enum": .array(PictureRate.choices.map { .integer($0.numerator) })]
        case "fpsDenominator":
            return ["type": .string("integer"), "enum": .array([.integer(1), .integer(1001)])]
        case "handles" where operation == "editEntry" || operation == "exportEdit" || item: return number(0, 216_000, integer: true)
        case _ where (operation == "editClip" || operation == "shotEntry")
                && ["start", "end", "trimStart", "trimEnd", "dissolve", "fadeIn", "fadeOut"].contains(name):
            return number(0, 5_184_000, integer: true)
        case "orthographicHeight":
            var span = number(1e-5, 1e9)
            if operation == "camera" { span["type"] = .array([.string("number"), .string("null")]) }
            return span
        case "fovY" where operation == "cameraRig": return number(0.01, 3.13)
        case "focalLength" where operation == "cameraRig": return number(1, 5000)
        case "fStop" where operation == "cameraRig": return number(0.7, 64)
        case "sensorHeightMM" where operation == "cameraRig": return number(1, 70)
        case "focusDistance" where operation == "cameraRig": return number(0.01, 1e9)
        case "near" where operation == "cameraRig", "far" where operation == "cameraRig": return number(1e-4, 1e9)
        case "focusOffset" where operation == "cameraRig", "offset" where move, "direction" where operation == "frameShot": return vector()
        case "pinholeSensorHeightMM" where operation == "cameraKey": return number(1, 70)
        case "cameraOffset" where operation == "shotEntry": return vector()
        case "rollOffset" where operation == "shotEntry": return number(-1e6, 1e6)
        case "exposure" where operation == "shotEntry": return number(-24, 24)
        case "transform" where operation == "shotEntry":
            return ["type": .string("string"), "enum": .array(["filmic", "filmicRec709", "agx", "agxPunchy", "pq", "hlg"].map(JSON.string))]
        case "shadowRadius" where operation == "shotEntry": return number(0.1, 1000)
        case "hide" where operation == "shotEntry", "show" where operation == "shotEntry": return strings(256)
        case "kind" where move: return ["type": .string("string"), "enum": .array(CameraMove.Kind.allCases.map { .string($0.rawValue) })]
        case "easing" where move: return ["type": .string("string"), "enum": .array([.string("smooth"), .string("linear")])]
        case "from" where move, "to" where move, "step" where move: return number(0, 216_000, integer: true)
        case "distance" where move, "height" where move: return number(-1e5, 1e5)
        case "degrees" where move: return number(-3600, 3600)
        case "damping" where move: return number(0, 10)
        case "rail" where move:
            return ["type": .string("array"), "items": .object(vector()), "minItems": .integer(3), "maxItems": .integer(3)]
        case "amplitude" where move, "rollAmplitude" where move: return number(0, 45)
        case "frequency" where move: return number(0.05, 30)
        case "seed" where move: return number(0, 9_007_199_254_740_991, integer: true)
        case "entities" where operation == "frameShot", "subjects" where operation == "shotReport": return strings(1024)
        case "fill" where operation == "frameShot": return number(0.01, 1)
        case "aspect" where operation == "frameShot" || operation == "shotReport": return number(0.1, 10)
        case "apply" where operation == "frameShot", "animatic" where item, "contactSheet" where item: return ["type": .string("boolean")]
        case "tick" where ["frameShot", "shotReport", "sampleEdit"].contains(operation): return number(0, 5_184_000, integer: true)
        case "acceptableMM" where operation == "shotReport": return number(1e-4, 10)
        case "minimum" where operation == "shotReport": return number(0, 1)
        case "firstFrame" where operation == "exportEdit": return number(0, 9_999_999, integer: true)
        case "replace" where operation == "importEdit": return ["type": .string("boolean")]
        default: return nil
        }
    }
}
