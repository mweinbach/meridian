import Foundation
import Meridian

extension Catalog {
    private static let query = [
        "shape": QueryShape.Kind.allCases.map(\.rawValue).joined(separator: " | "),
        "size": "[x,y,z] full dimensions in metres, read as an entity's scale: a sphere's diameter is the smallest, a capsule or cylinder runs along its axis",
        "axis": "x | y | z long axis of a capsule or cylinder, default y",
        "orientation": "[x,y,z,w] rotation of the shape, default none",
        "excluding": "entity ID to ignore", "includeTriggers": "boolean, default false"
    ]

    static let colliderCommands: [String: Operation] = [
        "colliderReport": Operation("Read a mesh-built collider's source vertex and triangle counts, convex parts and volumes, active edges, volume excess, vertex error, centre of mass, principal moments per kilogram and bounds in metres. For concave solids, fit gives the quality, budgets, sampled fill depth and limits. Mass uses sourceVolume. Null for a shape that follows from scale alone.", required: ["name"], ["name": "entity ID"]),
        "castRay": Operation("Cast a segment against every collider: boxes, spheres, capsules, cylinders, hulls, decompositions, triangle meshes and the openings of fractured walls. Returns the nearest hit with id, point, normal, distance, surface, and the triangle of a mesh or the part of a decomposition, or null. Terrain is not a collider.", required: ["from", "to"], [
            "from": "[x,y,z] start", "to": "[x,y,z] end", "excluding": "entity ID to ignore", "includeTriggers": "boolean, default false"
        ]),
        "castShape": Operation("Sweep a box, sphere, capsule or cylinder from one point to another without turning it and return the first collider it touches: id, point on that collider, normal facing the shape, distance travelled by the shape's centre, surface, triangle or part. Null when the path is clear. A one-sided mesh is only met from its front.", required: ["shape", "size", "from", "to"], query.merging(["from": "[x,y,z] centre at the start", "to": "[x,y,z] centre at the end"]) { a, _ in a }),
        "overlapShape": Operation("List every collider that a box, sphere, capsule or cylinder placed at a point overlaps, by name, each with the deepest point of the overlap, the normal that leads out of it, the depth in metres, and the triangle or part.", required: ["shape", "size", "at"], query.merging(["at": "[x,y,z] centre"]) { a, _ in a })
    ]

    static let colliderFields = [
        "colliderAxis": "long axis of a capsule or cylinder collider: x | y | z, default y. Null clears.",
        "hullVertices": "most vertices per convex part: 4...64, default 32 for hull and decomposed, 64 for concave. Null clears.",
        "colliderParts": "convex part budget: 1...32, default 8 for decomposed, 16 for concave. Null clears.",
        "colliderQuality": "concave fit: coarse (20%), balanced (8%, default), fine (2%). Limits volume mismatch and surface deviations. Refuses a missed target. Null clears.",
        "twoSided": "boolean; a body's mesh collider also collides from behind its faces. Does not change how it is drawn. Null clears."
    ]

    static func colliderParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        var shape: [String: JSON]
        let number: JSON = .object(["type": .string("number")])
        func choices(_ values: [String], nullable: Bool = false) -> [String: JSON] {
            ["type": nullable ? .array([.string("string"), .string("null")]) : .string("string"),
             "enum": .array(values.map(JSON.string) + (nullable ? [.null] : []))]
        }
        func integer(_ range: ClosedRange<Int>) -> [String: JSON] {
            ["type": .array([.string("integer"), .string("null")]), "minimum": .integer(range.lowerBound),
             "maximum": .integer(range.upperBound)]
        }
        switch name {
        case "colliderAxis" where operation == "put": shape = choices(ColliderSettings.Axis.allCases.map(\.rawValue), nullable: true)
        case "hullVertices" where operation == "put": shape = integer(ColliderSettings.vertexBudget)
        case "colliderParts" where operation == "put": shape = integer(ColliderSettings.partBudget)
        case "colliderQuality" where operation == "put": shape = choices(ColliderSettings.Quality.allCases.map(\.rawValue), nullable: true)
        case "twoSided" where operation == "put": shape = ["type": .array([.string("boolean"), .string("null")])]
        case _ where colliderCommands[operation] == nil: return nil
        case "shape": shape = choices(QueryShape.Kind.allCases.map(\.rawValue))
        case "axis": shape = choices(ColliderSettings.Axis.allCases.map(\.rawValue))
        case "from", "to", "at":
            shape = ["type": .string("array"), "items": number, "minItems": .integer(3), "maxItems": .integer(3)]
        case "size":
            shape = ["type": .string("array"), "minItems": .integer(3), "maxItems": .integer(3),
                     "items": .object(["type": .string("number"), "exclusiveMinimum": .integer(0)])]
        case "orientation":
            shape = ["type": .string("array"), "items": number, "minItems": .integer(4), "maxItems": .integer(4)]
        case "includeTriggers": shape = ["type": .string("boolean")]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

extension AgentSession {
    func colliderOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        let excluding = try a.fields["excluding"].map { _ in try a.string("excluding") }
        let triggers = try a.bool("includeTriggers", default: false)
        func point(_ key: String) throws -> D3 {
            guard let value = a.fields[key] else { throw Fault("Missing field: \(key)") }
            let p: D3 = try value.vector(key)
            guard (0..<3).allSatisfy({ abs(p[$0]) <= 1e13 }) else { throw Fault("\(key) must be a finite point within 1e13 metres") }
            return p
        }
        func shape() throws -> QueryShape {
            guard let kind = try QueryShape.Kind(rawValue: a.string("shape")) else {
                throw Fault("shape must be one of " + QueryShape.Kind.allCases.map(\.rawValue).joined(separator: ", "))
            }
            guard let value = a.fields["size"] else { throw Fault("Missing field: size") }
            let size: V3 = try value.vector("size")
            var query = QueryShape(kind, size: size)
            if a.fields["axis"] != nil {
                guard kind == .capsule || kind == .cylinder else { throw Fault("axis applies to a capsule or a cylinder") }
                guard let axis = try ColliderSettings.Axis(rawValue: a.string("axis")) else { throw Fault("axis must be x, y or z") }
                query.axis = axis
            }
            if let value = a.fields["orientation"] {
                let v: SIMD4<Double> = try value.vector("orientation")
                let q = Quaternion(x: v.x, y: v.y, z: v.z, w: v.w)
                guard (1e-6...1e6).contains(q.lengthSquared), let unit = q.normalized else {
                    throw Fault("orientation must be a nonzero quaternion [x,y,z,w]")
                }
                query.orientation = unit
            }
            guard query.isValid else { throw Fault("size must be three positive lengths up to 1e9 metres") }
            return query
        }
        switch op {
        case "colliderReport":
            let name = try a.string("name")
            guard let entity = game.entities[name] else { throw Fault("No entity named \(name)") }
            guard entity.body?.shape?.needsMesh == true else { return JSON.null }
            guard let report = game.colliderReport(name) else { throw Fault("The collider of \(name) could not be built from its mesh") }
            return report
        case "castRay":
            let from = try point("from"), to = try point("to")
            guard from != to else { throw Fault("from and to must differ") }
            return game.castSegment(from: from, to: to, excluding: excluding, includeTriggers: triggers) as ColliderHit?
        case "castShape":
            let query = try shape(), from = try point("from"), to = try point("to")
            guard from != to else { throw Fault("from and to must differ. Use overlapShape to test one place.") }
            return game.castShape(query, from: from, to: to, excluding: excluding, includeTriggers: triggers) as ColliderHit?
        default:
            return try game.overlaps(shape(), at: point("at"), excluding: excluding, includeTriggers: triggers)
        }
    }

    /// The `put` fields that choose a collider and its options. A shape that
    /// no longer takes an option drops it; an option given for a shape that
    /// does not take it is an error, so a typo cannot silently do nothing.
    func editCollider(_ body: inout Body, _ a: Arguments) throws {
        if a.fields["collider"] != nil {
            guard let shape = try Body.Shape(rawValue: a.string("collider")) else {
                throw Fault("collider must be one of " + Body.Shape.allCases.map(\.rawValue).joined(separator: ", "))
            }
            body.shape = shape
        }
        let shape = body.shape ?? .box
        var settings = body.collider ?? ColliderSettings()
        let round = shape == .capsule || shape == .cylinder
        let pieces = shape == .decomposed || shape == .concave
        let convex = shape == .hull || pieces
        if !round { settings.axis = nil }
        if !convex { settings.vertices = nil }
        if !pieces { settings.parts = nil }
        if shape != .concave { settings.quality = nil }
        if shape != .mesh { settings.twoSided = nil }
        if let value = a.fields["colliderAxis"] {
            if value == .null { settings.axis = nil } else {
                guard round else { throw Fault("colliderAxis applies to a capsule or cylinder collider") }
                guard let axis = try ColliderSettings.Axis(rawValue: a.string("colliderAxis")) else {
                    throw Fault("colliderAxis must be x, y or z")
                }
                settings.axis = axis
            }
        }
        if let value = a.fields["hullVertices"] {
            if value == .null { settings.vertices = nil } else {
                guard convex else { throw Fault("hullVertices applies to a hull or decomposed or concave collider") }
                let count = try a.integer("hullVertices", default: 0)
                guard ColliderSettings.vertexBudget.contains(count) else { throw Fault("hullVertices must be 4...64") }
                settings.vertices = count
            }
        }
        if let value = a.fields["colliderParts"] {
            if value == .null { settings.parts = nil } else {
                guard pieces else { throw Fault("colliderParts applies to a decomposed or concave collider") }
                let count = try a.integer("colliderParts", default: 0)
                guard ColliderSettings.partBudget.contains(count) else { throw Fault("colliderParts must be 1...32") }
                settings.parts = count
            }
        }
        if let value = a.fields["colliderQuality"] {
            if value == .null { settings.quality = nil } else {
                guard shape == .concave else { throw Fault("colliderQuality applies to a concave collider") }
                guard let quality = try ColliderSettings.Quality(rawValue: a.string("colliderQuality")) else {
                    throw Fault("colliderQuality must be coarse, balanced or fine")
                }
                settings.quality = quality
            }
        }
        if let value = a.fields["twoSided"] {
            if value == .null { settings.twoSided = nil } else {
                guard shape == .mesh else { throw Fault("twoSided applies to a mesh collider") }
                settings.twoSided = try a.bool("twoSided", default: false)
            }
        }
        body.collider = settings.isEmpty ? nil : settings
        if shape == .mesh && body.kind != .kinematic {
            throw Fault("A mesh collider needs a kinematic body. Use collider \"concave\" for a closed moving solid or \"decomposed\" for a looser fit.")
        }
    }
}
