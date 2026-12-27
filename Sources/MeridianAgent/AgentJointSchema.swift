import Meridian

extension MCPServer {
    /// Input shapes for joint, coupling and ragdoll operations and their nested axis objects.
    func jointParameter(_ name: String, operation: String) -> [String: JSON]? {
        let cellGlue = name == "bondMaterial" && (operation == "fractureEntity" || operation == "setCellFracture")
        guard cellGlue || Catalog.jointCommands[operation] != nil || Catalog.jointSchemas[operation] != nil else { return nil }
        func number(_ low: Double, _ high: Double, nullable: Bool = false) -> [String: JSON] {
            ["type": nullable ? .array([.string("number"), .string("null")]) : .string("number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func choices(_ values: [String]) -> [String: JSON] { ["type": .string("string"), "enum": .array(values.map(JSON.string))] }
        func vector(_ count: Int, _ low: Double = -1e9, _ high: Double = 1e9) -> [String: JSON] {
            ["type": .string("array"), "items": .object(number(low, high)), "minItems": .integer(count), "maxItems": .integer(count)]
        }
        func object(_ schema: String, nullable: Bool = false) -> [String: JSON] {
            guard case .object(var shape) = filmSchema(Catalog.jointSchemas[schema]!, name: schema) else { return [:] }
            if nullable { shape["type"] = .array([.string("object"), .string("null")]) }
            return shape
        }
        let modes = Ragdoll.Mode.allCases.map(\.rawValue)
        if cellGlue { return object("bondMaterial", nullable: true) }
        if let child = Catalog.jointNesting[operation]?[name] {
            if child == "ragdollBone" {
                return ["type": .string("array"), "items": .object(object(child)), "minItems": .integer(1), "maxItems": .integer(256)]
            }
            return object(child, nullable: operation == "jointAxis" || (operation == "bodyJoint" && (name == "drive" || name == "bond"))
                          || child == "ragdollBalance" || child == "ragdollHit")
        }
        switch (operation, name) {
        case ("ragdollHit", "impulse"): return vector(3)
        case ("ragdollBalance", "feet"):
            return ["type": .string("array"), "items": .object(["type": .string("string")]), "minItems": .integer(1), "maxItems": .integer(4)]
        case ("ragdollBalance", "recovery"): return choices(Ragdoll.Balance.Recovery.allCases.map(\.rawValue))
        case ("ragdollBalance", "fallSpeed"): return number(0.2, 10)
        case ("ragdollBalance", "settleTicks"), ("ragdollBalance", "riseTicks"):
            return ["type": .string("integer"), "minimum": .integer(name == "settleTicks" ? 1 : 30), "maximum": .integer(600)]
        case ("bondMaterial", "yieldPoint"), ("bondMaterial", "endurance"), ("bondMaterial", "yieldTravel"): return number(0, 1)
        case ("bondMaterial", "impactEnergy"): return number(0.0001, 1e15)
        case ("bondMaterial", _): return number(0, 60)
        case (_, "cutBond"), (_, "resetBond"): return ["type": .string("boolean")]
        case ("bodyJoint", "kind"): return choices(Joint.Kind.allCases.map(\.rawValue))
        case ("ragdollBone", "kind"): return choices(["coneTwist", "hinge", "ball", "fixed"])
        case ("coupling", "kind"): return choices(JointCoupling.Kind.allCases.map(\.rawValue))
        case ("jointAxis", "motion"): return choices(Joint.Motion.allCases.map(\.rawValue))
        case ("coupling", "axisA"), ("coupling", "axisB"): return choices(Joint.axisNames)
        case ("ragdollBone", "shape"): return choices(RagdollDescription.Shape.allCases.map(\.rawValue))
        case (_, "mode"): return choices(modes)
        case (_, "preset"): return choices(["humanoid"])
        case ("ragdoll", "modes"):
            return ["type": .string("object"), "additionalProperties": .object([
                "type": .array([.string("string"), .string("null")]), "enum": .array(modes.map(JSON.string) + [.null])])]
        case ("ragdoll", "weightKeys"), ("ragdoll", "powerKeys"):
            guard case .object(var shape) = filmSchema(Catalog.curve, name: "curve") else { return nil }
            shape["type"] = .array([.string("object"), .string("null")])
            return shape
        case (_, "anchor"), (_, "axis"), (_, "up"), (_, "position"), (_, "bend"): return vector(3)
        case (_, "rotation"), ("orientationDrive", "target"): return vector(4, -1, 1)
        case ("ragdollBone", "swing"): return vector(2, 0, 3.1)
        case ("ragdollBone", "range"): return vector(2, -Double.pi, Double.pi)
        case (_, "remove"), (_, "collideConnected"), (_, "follow"): return ["type": .string("boolean")]
        case ("bodyJoint", "b"): return ["type": .array([.string("string"), .string("null")])]
        case ("ragdoll", "weight"), ("ragdoll", "power"), (_, "restitution"): return number(0, 1)
        case ("bodyJoint", "breakForce"), ("bodyJoint", "breakTorque"): return number(0.0001, 1e15, nullable: true)
        case ("jointAxis", "friction"): return number(0, 1e15, nullable: true)
        case ("ragdollDescription", "friction"): return number(0, 10)
        case ("coupling", "ratio"): return number(-1e6, 1e6)
        case ("coupling", "length"): return number(-1e9, 1e9, nullable: true)
        case ("axisLimit", "lower"), ("axisLimit", "upper"), ("axisSpring", "target"): return number(-1e9, 1e9)
        case ("axisMotor", "velocity"): return number(-1e6, 1e6)
        case ("axisSpring", "frequency"): return number(0.01, 1e4)
        case ("axisSpring", "dampingRatio"): return number(0, 100)
        case (_, "stiffness"), (_, "damping"), (_, "maxForce"), (_, "jointFriction"): return number(0, 1e15)
        case ("ragdollBone", "twist"): return number(0, Double.pi)
        case (_, "mass"): return number(operation == "ragdollBone" ? 0 : 0.001, 1e9)
        default: return ["type": .string("string")]
        }
    }
}
