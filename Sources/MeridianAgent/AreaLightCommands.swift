import Foundation
import Meridian

extension Catalog {
    static let areaLightCommands: [String: Operation] = [
        "setAreaLight": Operation(
            "Attach or update an analytic area light on an entity. Uses the entity's world position and orientation; emits along local -Z for rectangle and disk, and around local X for tube. Standalone lights should set hidden: true on the entity so the placeholder mesh does not block emission; use enabled: false to turn the light off.",
            required: ["name"],
            [
                "name": "entity ID",
                "shape": "rectangle | disk | sphere | tube, default rectangle",
                "color": "linear RGB tint [r,g,b] with each channel in 0...65504, default [1,1,1]",
                "intensity": "emitted radiance in W/(sr*m^2) when normalize is false, or flux scale when normalize is true; 0...1e9, default 10",
                "width": "rectangle width or tube cylinder length in meters, 0.001...1e4, default 1.0",
                "height": "rectangle height in meters, 0.001...1e4, default 1.0",
                "radius": "disk, sphere, or tube capsule radius in meters, 0.001...1e4, default 0.5",
                "normalize": "divide intensity by surface area so total flux stays constant on resize, default false; null resets",
                "spread": "full beam spread angle in radians for rectangle and disk, 0.01...pi, default pi; null resets",
                "twoSided": "emit from both local -Z and +Z faces for rectangle and disk, default false; null resets",
                "visibleInCamera": "show the glowing light surface directly to primary path-tracer rays, default false; null resets",
                "range": "optional smooth cutoff radius in meters, 0.01...1e6; null is unclipped in path tracers and auto-estimated in raster",
                "castsShadow": "shadow toggle: null (default) is false in raster and true in path tracers; true enables shadows (rectangle/disk in raster up to 4 slots); false disables shadows",
                "shadowBias": "shadow normal/depth bias in meters, 0...0.1, default 0.002; null resets",
                "enabled": "enable the area light, default true; null resets",
                "includeCollections": "optional array of trimmed non-empty collection names restricting illumination; null resets (at most 32 linked lights per scene)",
                "excludeCollections": "optional array of trimmed non-empty collection names excluded from illumination; null resets (cannot overlap includeCollections)"
            ]
        ),
        "clearAreaLight": Operation(
            "Remove an entity's areaLight component.",
            required: ["name"],
            ["name": "entity ID"]
        ),
        "listAreaLights": Operation(
            "List all area lights in the scene sorted by entity ID, with world positions, basis axes, emission directions, and parameters.",
            required: [],
            [:]
        )
    ]

    static func areaLightParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard areaLightCommands[operation] != nil else { return nil }
        func num(_ low: Double, _ high: Double, nullable: Bool = false) -> [String: JSON] {
            let base: JSON = .object([
                "type": .string("number"),
                "minimum": .real(low),
                "maximum": .real(high)
            ])
            if nullable {
                return ["anyOf": .array([base, .object(["type": .string("null")])])]
            }
            return [
                "type": .string("number"),
                "minimum": .real(low),
                "maximum": .real(high)
            ]
        }
        let nullableBool: [String: JSON] = [
            "anyOf": .array([.object(["type": .string("boolean")]), .object(["type": .string("null")])])
        ]
        var shape: [String: JSON]
        switch name {
        case "shape":
            shape = ["type": .string("string"), "enum": .array(AreaLightShape.allCases.map { .string($0.rawValue) })]
        case "color":
            shape = [
                "type": .string("array"),
                "items": .object(["type": .string("number"), "minimum": .real(0), "maximum": .real(65504)]),
                "minItems": .integer(3),
                "maxItems": .integer(3)
            ]
        case "intensity": shape = num(0, 1e9)
        case "width", "height", "radius": shape = num(0.001, 1e4)
        case "spread": shape = num(0.01, Double.pi, nullable: true)
        case "range": shape = num(0.01, 1e6, nullable: true)
        case "shadowBias": shape = num(0, 0.1, nullable: true)
        case "normalize", "twoSided", "visibleInCamera", "castsShadow", "enabled": shape = nullableBool
        case "includeCollections", "excludeCollections":
            let list: JSON = .object([
                "type": .string("array"),
                "items": .object(["type": .string("string"), "pattern": .string(#"\S"#),
                                  "maxLength": .integer(SceneCollection.maximumNameLength)]),
                "uniqueItems": .bool(true)
            ])
            shape = ["anyOf": .array([list, .object(["type": .string("null")])])]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

extension AgentSession {
    func areaLightOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "setAreaLight":
            return try runSetAreaLight(a)
        case "clearAreaLight":
            let name = try a.string("name")
            guard var entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
            entity.areaLight = nil
            try game.upsert(entity)
            return changed(game.entities[name])
        case "listAreaLights":
            return game.listAreaLights()
        default:
            throw Fault("Unknown area light operation \(op)")
        }
    }

    private func runSetAreaLight(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        guard var entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
        var light = entity.areaLight ?? AreaLight()
        if a.fields["shape"] != nil {
            let raw = try a.string("shape")
            guard let parsed = AreaLightShape(rawValue: raw) else {
                throw Fault("shape must be one of " + AreaLightShape.allCases.map(\.rawValue).joined(separator: ", "))
            }
            light.shape = parsed
        }
        if a.fields["color"] != nil {
            light.color = try a.vector("color", default: light.color)
        }
        if a.fields["intensity"] != nil {
            light.intensity = try a.float("intensity", default: light.intensity)
        }
        if a.fields["width"] != nil {
            light.width = try a.float("width", default: light.width)
        }
        if a.fields["height"] != nil {
            light.height = try a.float("height", default: light.height)
        }
        if a.fields["radius"] != nil {
            light.radius = try a.float("radius", default: light.radius)
        }
        if let val = a.fields["normalize"] {
            light.normalize = val == .null ? nil : try a.bool("normalize", default: false)
        }
        if let val = a.fields["spread"] {
            light.spread = val == .null ? nil : try a.float("spread", default: Float.pi)
        }
        if let val = a.fields["twoSided"] {
            light.twoSided = val == .null ? nil : try a.bool("twoSided", default: false)
        }
        if let val = a.fields["visibleInCamera"] {
            light.visibleInCamera = val == .null ? nil : try a.bool("visibleInCamera", default: false)
        }
        if let val = a.fields["range"] {
            light.range = val == .null ? nil : try a.float("range", default: 20)
        }
        if let val = a.fields["castsShadow"] {
            light.castsShadow = val == .null ? nil : try a.bool("castsShadow", default: false)
        }
        if let val = a.fields["shadowBias"] {
            light.shadowBias = val == .null ? nil : try a.float("shadowBias", default: AreaLight.defaultShadowBias)
        }
        if let val = a.fields["enabled"] {
            light.enabled = val == .null ? nil : try a.bool("enabled", default: true)
        }
        if a.fields["includeCollections"] != nil {
            light.includeCollections = try a.optionalStringList("includeCollections")
        }
        if a.fields["excludeCollections"] != nil {
            light.excludeCollections = try a.optionalStringList("excludeCollections")
        }
        if let fault = light.fault { throw Fault(fault) }
        entity.areaLight = light
        try game.validateLightLinks(replacing: name, entity: entity)
        try game.upsert(entity)
        return changed(game.entities[name])
    }
}

extension Arguments {
    /// Decode an optional nullable array of strings (for `includeCollections` / `excludeCollections`).
    func optionalStringList(_ key: String) throws -> [String]? {
        guard let raw = fields[key], raw != .null else { return nil }
        guard case .array(let items) = raw else {
            throw Fault("\(key) must be an array of collection names or null")
        }
        var result = [String]()
        result.reserveCapacity(items.count)
        for item in items {
            guard case .string(let s) = item else {
                throw Fault("\(key) must contain only strings")
            }
            result.append(s)
        }
        return result
    }
}
