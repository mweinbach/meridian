import Meridian

extension MCPServer {
    /// Input shapes for pose operations and their nested clip, stack and constraint objects.
    func poseParameter(_ name: String, operation: String) -> [String: JSON]? {
        guard Catalog.poseCommands[operation] != nil || Catalog.poseSchemas[operation] != nil else { return nil }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func choices(_ values: [String]) -> [String: JSON] { ["type": .string("string"), "enum": .array(values.map(JSON.string))] }
        func vector(_ low: Double = -1e9, _ high: Double = 1e9) -> [String: JSON] {
            ["type": .string("array"), "items": .object(number(low, high)), "minItems": .integer(3), "maxItems": .integer(3)]
        }
        func object(_ schema: String, nullable: Bool = false) -> [String: JSON] {
            guard case .object(var shape) = filmSchema(Catalog.poseSchemas[schema]!, name: schema) else { return [:] }
            if nullable { shape["type"] = .array([.string("object"), .string("null")]) }
            return shape
        }
        func list(_ schema: String, max: Int) -> [String: JSON] {
            ["type": .string("array"), "items": .object(object(schema)), "maxItems": .integer(max)]
        }
        let strings: [String: JSON] = ["type": .string("array"), "items": .object(["type": .string("string")])]
        let channels: [String: JSON] = ["type": .string("array"), "items": filmSchema(Catalog.curve, name: "curve"),
                                        "minItems": .integer(3), "maxItems": .integer(3)]
        let curve = filmSchema(Catalog.curve, name: "curve")
        let boolean: [String: JSON] = ["type": .string("boolean")]
        switch (operation, name) {
        case ("poseClip", "clip"): return object("poseClip", nullable: true)
        case ("poseStack", "stack"): return object("poseStack", nullable: true)
        case ("poseStack", "controlRig"): return object("actorControls")
        case ("actorControls", "groups"): return list("controlGroup", max: CharacterPart.allCases.count)
        case ("controlRig", "action"): return choices(["inspect", "suggest", "setup", "remove"])
        case ("controlRig", "groups"): return list("controlMap", max: CharacterPart.allCases.count)
        case ("controlMap", "joints"), ("controlGroup", "joints"): return strings
        case ("controlMap", "visible"), ("controlMap", "selectable"), ("controlGroup", "visible"), ("controlGroup", "selectable"):
            return boolean
        case (_, "part"): return choices(CharacterPart.allCases.map(\.rawValue))
        case ("controlKey", "mode"): return choices(["ik", "fk"])
        case ("controlKey", "target"), ("controlKey", "pole"), ("controlGoal", "target"), ("controlGoal", "pole"),
             ("controlLocal", _): return vector()
        case ("controlKey", "rotation"): return vector(-PoseClip.rotationLimit, PoseClip.rotationLimit)
        case ("controlKey", "translation"): return vector(-PoseClip.translationLimit, PoseClip.translationLimit)
        case ("controlGroup", "keys"): return list("controlFrame", max: Int(PoseClip.maximumTicks) + 1)
        case ("controlFrame", "local"): return list("controlLocal", max: 3)
        case ("controlFrame", "goal"): return object("controlGoal")
        case ("controlKey", "tick"), ("removeControlKey", "tick"), ("controlRig", "tick"), ("controlFrame", "tick"):
            return number(0, Curve.tickLimit, integer: true)
        case ("controlGoal", "rotation"):
            return ["type": .string("array"), "items": .object(number(-1, 1)), "minItems": .integer(4), "maxItems": .integer(4)]
        case (_, "tolerance"): return object("poseTolerance")
        case ("poseClip", "duration"): return number(1, PoseClip.maximumTicks)
        case ("poseClip", "joints"): return list("jointCurves", max: PoseClip.maximumJoints)
        case ("poseClip", "morphs"): return list("morphCurve", max: PoseClip.maximumMorphs)
        case ("poseClip", "rootMotion"): return object("rootMotion")
        case ("poseStack", "layers"): return list("poseLayer", max: PoseStack.maximumLayers)
        case ("poseStack", "bake"): return object("poseBake")
        case ("poseStack", "joints"), ("poseBake", "joints"): return list("jointTrack", max: PoseStack.maximumJointTracks)
        case ("poseStack", "constraints"): return list("poseConstraint", max: PoseStack.maximumConstraints)
        case ("poseConstraint", "limits"): return list("jointLimit", max: PoseClip.maximumJoints)
        case ("poseLayer", "mask"): return object("poseMask")
        case ("poseConstraint", "target"), ("poseConstraint", "pole"): return object("poseTarget")
        case ("poseConstraint", "inverse"): return object("constraintTransform")
        case ("jointCurves", "rotation"), ("jointCurves", "translation"), ("jointCurves", "scale"),
             ("jointTrack", "rotation"), ("jointTrack", "translation"), ("jointTrack", "scale"): return channels
        case ("poseLayer", "weight"), ("jointTrack", "weight"), ("poseConstraint", "influence"),
             ("poseConstraint", "offset"), ("morphCurve", "curve"):
            if case .object(let shape) = curve { return shape }
            return nil
        case ("poseConstraint", "curve"): return ["type": .string("string")]
        case ("poseConstraint", "axes"):
            return ["type": .string("array"), "items": .object(boolean), "minItems": .integer(3), "maxItems": .integer(3)]
        case ("poseConstraint", "min"), ("poseConstraint", "max"): return vector(-1e13, 1e13)
        case ("poseConstraint", "floorOffset"): return number(-1e13, 1e13)
        case ("poseConstraint", "scale"), ("poseConstraint", "followCurve"), (_, "keyInfluence"),
             ("poseConstraint", "useX"), ("poseConstraint", "useY"), ("poseConstraint", "useZ"),
             ("poseConstraint", "invertX"), ("poseConstraint", "invertY"), ("poseConstraint", "invertZ"),
             ("poseConstraint", "useOffset"), ("poseConstraint", "evenDivisions"): return boolean
        case ("poseConstraint", "ownerSpace"), ("poseConstraint", "targetSpace"):
            return choices(ConstraintSpace.allCases.map(\.rawValue))
        case ("poseConstraint", "limitMode"):
            return choices(LimitDistanceMode.allCases.map(\.rawValue))
        case ("poseConstraint", "volumeMode"):
            return choices(StretchVolumeMode.allCases.map(\.rawValue))
        case ("poseConstraint", "yScaleMode"):
            return choices(SplineYScaleMode.allCases.map(\.rawValue))
        case ("poseConstraint", "trackAxis"):
            return choices(PoseConstraint.cardinalAxisLabels)
        case ("poseConstraint", "distance"): return number(0, 1e13)
        case ("poseConstraint", "restLength"): return ["type": .string("number"), "exclusiveMinimum": .real(0), "maximum": .real(1e13)]
        case ("poseConstraint", "volumeVariation"): return number(0, 100)
        case ("poseConstraint", "bulgeMin"), ("poseConstraint", "bulgeMax"):
            return ["type": .string("number"), "exclusiveMinimum": .real(0), "maximum": .real(1e4)]
        case ("poseConstraint", "chainLength"): return number(1, Double(PoseConstraint.maximumSplineChain), integer: true)
        case ("constraintTransform", "offset"): return vector(-1e13, 1e13)
        case ("constraintTransform", "turn"): return vector(-1000, 1000)
        case ("constraintTransform", "scale"): return vector(-1e9, 1e9)
        case ("setConstraintInverse", "index"): return number(0, Double(PoseStack.maximumConstraints - 1), integer: true)
        case ("switchSpace", "index"):
            return ["type": .array([.string("integer"), .string("null")]),
                    "minimum": .integer(0), "maximum": .integer(PoseStack.maximumConstraints - 1)]
        case ("morphCurve", "target"): return number(0, 255, integer: true)
        case ("rootMotion", "mode"): return choices(PoseRootMotion.Mode.allCases.map(\.rawValue))
        case ("poseConstraint", "kind"): return choices(PoseConstraintKind.allCases.map(\.rawValue))
        case (_, "blend"): return choices(PoseBlend.allCases.map(\.rawValue))
        case ("poseConstraint", "position"), ("poseConstraint", "rotation"), ("poseTarget", "camera"), (_, "mirror"), (_, "delete"),
             (_, "overwrite"), (_, "loop"): return boolean
        case ("poseConstraint", "iterations"): return number(1, 64, integer: true)
        case ("poseConstraint", "axis"):
            return ["anyOf": .array([.object(vector()), .object(choices(["+X", "-X", "+Y", "-Y", "+Z", "-Z"]))])]
        case ("poseConstraint", "up"), ("poseTarget", "offset"): return vector()
        case ("poseTarget", "turn"): return vector(-1000, 1000)
        case ("jointLimit", "min"), ("jointLimit", "max"): return vector(-2 * .pi, 2 * .pi)
        case ("poseMask", "include"), ("poseMask", "exclude"), ("capturePose", "joints"), ("exportAnimatedModel", "clips"): return strings
        case ("poseMask", "weights"): return ["type": .string("object"), "additionalProperties": .object(number(0, 1))]
        case ("poseLayer", "speed"): return number(-16, 16)
        case ("poseLayer", "offset"): return number(-1e6, 1e6)
        case ("poseLayer", "start"), ("poseLayer", "inTick"), ("poseLayer", "outTick"): return number(-1e9, 1e9, integer: true)
        case ("poseLayer", "trimFrom"), ("poseLayer", "trimTo"): return number(0, 1e9)
        case ("poseLayer", "blendIn"), ("poseLayer", "blendOut"): return number(0, 2e9, integer: true)
        case ("poseLayer", "muted"): return boolean
        case ("poseTolerance", _): return number(0, 1)
        case ("jointKey", "rotation"): return vector(-PoseClip.rotationLimit, PoseClip.rotationLimit)
        case ("jointKey", "translation"): return vector(-PoseClip.translationLimit, PoseClip.translationLimit)
        case ("jointKey", "scale"): return vector(PoseClip.scaleRange.lowerBound, PoseClip.scaleRange.upperBound)
        case ("jointKey", "tick"), (_, "at"): return number(0, Curve.tickLimit)
        case (_, "tick"), (_, "from"), (_, "to"): return number(0, 1e9, integer: true)
        case (_, "interpolation"): return choices(CurveInterpolation.allCases.map(\.rawValue))
        case ("editClip", "trimFrom"), ("editClip", "trimTo"), ("editClip", "loopMatch"): return number(0, PoseClip.maximumTicks)
        case ("editClip", "retime"): return number(1e-3, 1e3)
        case ("capturePose", "into"): return ["type": .string("string"), "pattern": .string("^(world|clip:.+|sequence:.+)$")]
        case (_, "joint"), (_, "entity"), (_, "model"), (_, "clip"), (_, "sequence"), (_, "name"), (_, "node"), (_, "path"):
            return ["type": .string("string")]
        default: return nil
        }
    }
}
