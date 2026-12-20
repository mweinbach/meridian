import Foundation
import Meridian

extension Catalog {
    static let driverTarget = Operation("Property channel, shape key or rig joint channel written by a driver.", [
        "kind": "property | shapeKey | joint (inferred from fields when omitted)",
        "target": "for property: entity:<id> | light:<index> | material:<name> | environment | camera",
        "path": "for property: animatable property path",
        "channel": "for property: 0-based channel index, default 0; for joint: rotX | rotY | rotZ | posX | posY | posZ",
        "entity": "for shapeKey or joint: entity ID",
        "shapeKey": "for shapeKey: shape key name on the entity's model",
        "joint": "for joint: rig joint name on the entity's bound skeleton"
    ])

    static let driverVariable = Operation("One named scalar input to a property driver.", required: ["name", "kind"], [
        "name": "unique identifier matching [a-zA-Z_][a-zA-Z0-9_]*, not a reserved constant or function",
        "kind": "property | shapeKey | jointAngle | distance | angleBetween",
        "target": "for property: entity:<id> | light:<index> | material:<name> | environment | camera",
        "path": "for property: animatable property path",
        "channel": "for property: 0-based channel index, default 0",
        "entity": "for shapeKey or jointAngle: entity ID",
        "shapeKey": "for shapeKey: shape key name",
        "joint": "for jointAngle: rig joint name",
        "axis": "for jointAngle: x | y | z | yaw | pitch | roll | angle (default angle)",
        "a": "for distance or angleBetween: poseTarget (entity, joint, camera or offset)",
        "b": "for distance or angleBetween: poseTarget (entity, joint, camera or offset)",
        "axisA": "for angleBetween: local axis vector on a, default [0,0,1]",
        "axisB": "for angleBetween: local axis vector on b, default [0,0,1]",
        "orientation": "for angleBetween: true to measure full shortest-arc rotational angle instead of axis angle"
    ])

    static let driverCommands: [String: Operation] = [
        "setDriver": Operation("Create or replace a property driver by name. Validates syntax, references, duplicate targets and cycles atomically.",
                               required: ["name", "target", "variables"], [
            "name": "unique non-blank driver name, 1...160 characters",
            "enabled": "default true; false disables evaluation while keeping the driver saved",
            "target": "driverTarget object (property channel or shapeKey)",
            "variables": "1...16 driverVariable objects",
            "expression": "safe deterministic math expression (max 1024 chars, depth 32)",
            "curve": "optional curve mapping the expression result (or sole variable) to the output",
            "clampMin": "optional inclusive lower bound on the evaluated output",
            "clampMax": "optional inclusive upper bound on the evaluated output (≥ clampMin)"
        ]),
        "removeDriver": Operation("Remove a property driver by name.", required: ["name"], [
            "name": "driver name to remove",
            "ifExists": "default false; when true, removing a missing driver succeeds without error"
        ]),
        "listDrivers": Operation("Return sorted property driver definitions with their current evaluated values.", [
            "entity": "optional entity ID filter (matches drivers targeting or reading the entity)"
        ]),
        "evaluateDrivers": Operation("Evaluate all or named property drivers at the current state or an optional sequence and tick, without mutating the scene.", [
            "names": "optional list of driver names to include; default all",
            "sequence": "optional cutscene name to evaluate at",
            "tick": "optional sequence or world tick, default now"
        ])
    ]

    static let driverSchemas: [String: Operation] = [
        "driverTarget": driverTarget,
        "driverVariable": driverVariable
    ]

    static func checkDriverTarget(_ value: JSON, at path: String) throws {
        try driverTarget.decode(value, at: path) { _ in }
    }

    static func checkDriverVariable(_ value: JSON, at path: String) throws {
        try driverVariable.decode(value, at: path) { args in
            if let a = args.fields["a"] { try checkPose(a, "poseTarget", at: path + ".a") }
            if let b = args.fields["b"] { try checkPose(b, "poseTarget", at: path + ".b") }
        }
    }
}

struct DriverSetResult: Encodable {
    let name: String
    let enabled: Bool
    let target: DriverTarget
    let variables: [String]
    let readings: [String: Double]
    let value: Double
    let driver: PropertyDriver
}

struct DriverRemovedResult: Encodable {
    let name: String
    let removed: Bool
}

struct DriverListEntry: Encodable {
    let driver: PropertyDriver
    let variables: [String: Double]
    let value: Double
}

extension AgentSession {
    func driverOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "setDriver":
            guard let targetJSON = a.fields["target"] else { throw Fault("target is required") }
            try Catalog.checkDriverTarget(targetJSON, at: "target")
            let rawVars = try a.array("variables")
            for (i, entry) in rawVars.enumerated() {
                try Catalog.checkDriverVariable(entry, at: "variables[\(i)]")
            }
            if let curveJSON = a.fields["curve"], curveJSON != .null {
                _ = try Catalog.decodeChannels(.array([curveJSON]), at: "curve")
            }
            let payload: JSON = .object(a.fields)
            let driver: PropertyDriver
            do {
                driver = try JSONDecoder().decode(PropertyDriver.self, from: JSONEncoder().encode(payload))
            } catch {
                throw Fault("Invalid driver: \(error)")
            }
            let parsedVariables: [String]
            if let expr = driver.expression {
                parsedVariables = try PropertyDriverExpression.parse(expr).variableNames
            } else {
                parsedVariables = driver.variables.map(\.name).sorted()
            }
            try game.setDriver(driver)
            let eval = try game.evaluateDrivers(names: [driver.name]).first
            return changed(DriverSetResult(
                name: driver.name,
                enabled: driver.isEnabled,
                target: driver.target,
                variables: parsedVariables,
                readings: eval?.variables ?? [:],
                value: eval?.value ?? 0,
                driver: driver
            ))
        case "removeDriver":
            let name = try a.string("name")
            let ifExists = try a.bool("ifExists", default: false)
            if game.drivers?.contains(where: { $0.name == name }) != true {
                if ifExists { return DriverRemovedResult(name: name, removed: false) }
                throw Fault("No property driver named '\(name)'", code: "notFound")
            }
            try game.removeDriver(name)
            return changed(DriverRemovedResult(name: name, removed: true))
        case "listDrivers":
            let entityFilter = try a.optionalString("entity")
            let all = (game.drivers ?? []).sorted { $0.name < $1.name }
            let filtered = entityFilter.map { id in all.filter { $0.references(anyOf: [id]) } } ?? all
            let evals = try game.evaluateDrivers()
            let byName = Dictionary(uniqueKeysWithValues: evals.map { ($0.name, $0) })
            return filtered.map { d in
                let ev = byName[d.name]
                return DriverListEntry(driver: d, variables: ev?.variables ?? [:], value: ev?.value ?? 0)
            }
        case "evaluateDrivers":
            let names = a.fields["names"] == nil ? nil : try a.strings("names")
            let sequence = try a.optionalString("sequence")
            let tick = a.fields["tick"] == nil ? nil : try a.integer("tick", default: 0)
            return try game.evaluateDrivers(names: names, sequence: sequence, tick: tick)
        default:
            throw Fault("Unknown driver operation \(op)")
        }
    }
}

extension MCPServer {
    func driverParameter(_ name: String, operation: String) -> [String: JSON]? {
        guard Catalog.driverCommands[operation] != nil || Catalog.driverSchemas[operation] != nil else { return nil }
        func choices(_ values: [String]) -> [String: JSON] {
            ["type": .string("string"), "enum": .array(values.map(JSON.string))]
        }
        func vector(_ low: Double = -1e9, _ high: Double = 1e9) -> [String: JSON] {
            ["type": .string("array"),
             "items": .object(["type": .string("number"), "minimum": .real(low), "maximum": .real(high)]),
             "minItems": .integer(3), "maxItems": .integer(3)]
        }
        func object(_ schema: String) -> [String: JSON] {
            if let op = Catalog.driverSchemas[schema], case .object(let shape) = filmSchema(op, name: schema) { return shape }
            if let op = Catalog.poseSchemas[schema], case .object(let shape) = filmSchema(op, name: schema) { return shape }
            return [:]
        }
        switch (operation, name) {
        case ("setDriver", "target"):
            return object("driverTarget")
        case ("setDriver", "variables"):
            return ["type": .string("array"), "items": .object(object("driverVariable")),
                    "minItems": .integer(1), "maxItems": .integer(PropertyDriver.maximumVariables)]
        case ("setDriver", "curve"):
            if case .object(let shape) = filmSchema(Catalog.curve, name: "curve") { return shape }
            return nil
        case ("setDriver", "enabled"), ("removeDriver", "ifExists"), ("driverVariable", "orientation"):
            return ["type": .string("boolean")]
        case ("setDriver", "clampMin"), ("setDriver", "clampMax"):
            return ["type": .string("number")]
        case ("driverTarget", "kind"):
            return choices(["property", "shapeKey", "joint"])
        case ("driverTarget", "channel"):
            return ["anyOf": .array([
                .object(["type": .string("integer"), "minimum": .integer(0), "maximum": .integer(2)]),
                .object(choices(DriverJointChannel.allCases.map(\.rawValue)))
            ])]
        case ("driverVariable", "channel"):
            return ["type": .string("integer"), "minimum": .integer(0), "maximum": .integer(2)]
        case ("driverVariable", "kind"):
            return choices(DriverVariableKind.allCases.map(\.rawValue))
        case ("driverVariable", "axis"):
            return choices(DriverJointAxis.allCases.map(\.rawValue))
        case ("driverVariable", "a"), ("driverVariable", "b"):
            return object("poseTarget")
        case ("driverVariable", "axisA"), ("driverVariable", "axisB"):
            return vector()
        case ("evaluateDrivers", "names"):
            return ["type": .string("array"), "items": .object(["type": .string("string")])]
        case ("evaluateDrivers", "tick"):
            return ["type": .string("integer"), "minimum": .integer(0), "maximum": .integer(1_000_000_000)]
        case ("setDriver", "name"):
            return ["type": .string("string"), "minLength": .integer(1), "maxLength": .integer(PropertyDriver.maximumNameLength)]
        case ("setDriver", "expression"):
            return ["type": .string("string"), "minLength": .integer(1), "maxLength": .integer(PropertyDriverExpression.maximumLength)]
        case (_, "name"), (_, "target"), (_, "path"), (_, "entity"), (_, "shapeKey"), (_, "joint"), (_, "sequence"):
            return ["type": .string("string")]
        default:
            return nil
        }
    }
}
