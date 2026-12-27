import Foundation
import Meridian

extension Catalog {
    static let geometryInfo = Operation("Read a procedural shape's live geometry graph and final topology. Omit name for the node and socket reference.", [
        "name": "optional geometry shape key"
    ])

    static let geometryEdit = Operation("""
        Atomically edit a live geometry shape. Rebuilds its mesh, modifier stack, entity instances and dependent shapes.
        Read geometryInfo first. Supply any combination of complete changed nodes, group definitions and output.
        Save the previous graph to undo. To bake away the graph but keep the polygon stack, use shapeEdits action apply with upTo 0.
        """, required: ["name"], [
        "name": "geometry shape key", "nodes": "node name to replacement {kind,inputs?,values?,selector?,group?,position?} or null to remove",
        "groups": "group name to replacement {nodes,output} or null to remove. Calls share the top-level definitions",
        "output": "new mesh node name"
    ])

    static let geometryGuide = "geometry kind requires {nodes,output,groups?}. nodes maps names to {kind,inputs?,values?,selector?,group?,position?}. "
        + "inputs maps port names to source node names. values maps number ports to literals. output names one mesh node. "
        + "instance retains shared geometry. Connect realize before polygon edits or mesh export. "
        + "Use geometryInfo for types, defaults and per-shape storage, geometryEdit for changes and put.mesh to place the result. Kinds: "
        + GeometryKind.allCases.map(\.rawValue).joined(separator: ", ")

    static func geometryParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        let creation = operation == "shape" && name == "geometry"
        guard creation || (operation == "geometryEdit" && ["nodes", "groups"].contains(name)) else { return nil }
        let string: JSON = .object(["type": .string("string")])
        func dictionary(_ value: JSON) -> JSON { .object(["type": .string("object"), "additionalProperties": value]) }
        let node: JSON = .object(["type": .string("object"), "required": .array([.string("kind")]),
            "additionalProperties": .bool(false), "properties": .object([
                "kind": .object(["type": .string("string"), "enum": .array(GeometryKind.allCases.map { .string($0.rawValue) })]),
                "inputs": dictionary(string), "values": dictionary(.object(["type": .string("number")])),
                "group": string, "selector": .object(["type": .string("object")]),
                "position": .object(["type": .string("array"), "items": .object(["type": .string("number")]),
                                     "minItems": .integer(2), "maxItems": .integer(2)])
            ])])
        let fields = ["nodes": dictionary(node), "output": string]
        let network: JSON = .object(["type": .string("object"), "properties": .object(fields),
                                     "required": .array([.string("nodes"), .string("output")]), "additionalProperties": .bool(false)])
        if creation {
            var properties = fields
            properties["groups"] = dictionary(network)
            return .object(["type": .string("object"), "description": .string(description), "properties": .object(properties),
                            "required": .array([.string("nodes"), .string("output")]), "additionalProperties": .bool(false)])
        }
        let item = name == "nodes" ? node : network
        return .object(["type": .string("object"), "description": .string(description),
                        "additionalProperties": .object(["anyOf": .array([item, .object(["type": .string("null")])])])])
    }
}

extension AgentSession {
    func geometryInfo(_ a: Arguments) throws -> any Encodable {
        guard let name = try a.optionalString("name") else {
            struct Definition: Encodable {
                let kind, output: String
                let inputs: [String: String]
            }
            return GeometryKind.allCases.map { kind in
                let fields = kind.ports.map { port in
                    let info: String
                    if let value = port.defaultValue {
                        info = "\(port.integer ? "integer" : "number") \(port.range), default \(value)"
                    } else { info = port.type.rawValue + (port.required ? " required" : " optional") }
                    return (port.name, info)
                }
                return Definition(kind: kind.rawValue, output: kind.output.rawValue, inputs: Dictionary(uniqueKeysWithValues: fields))
            }
        }
        struct Report: Encodable {
            let geometry: GeometryGraph
            let topology: PolyStats?
            let storage: GeometryStorage?
            let users: [String]
        }
        guard let graph = try editedShape(name).geometry else { throw Fault("\(name) has no live geometry graph") }
        let storage = game.geometryStorage(name)
        let topology = storage == nil ? PolyStats(try game.shapePolygons(name)) : nil
        return Report(geometry: graph, topology: topology, storage: storage, users: game.meshUsers(of: name))
    }

    func geometryEdit(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        var recipe = try editedShape(name)
        guard var graph = recipe.geometry else { throw Fault("\(name) has no live geometry graph") }
        let nodes: [String: GeometryNode?] = try a.patch("nodes", nil) ?? [:]
        let groups: [String: GeometryGraph?] = try a.patch("groups", nil) ?? [:]
        let output = try a.optionalString("output")
        guard !nodes.isEmpty || !groups.isEmpty || output != nil else { throw Fault("Supply nodes, groups or output") }
        for (key, node) in nodes { graph.nodes[key] = node }
        if !groups.isEmpty {
            var definitions = graph.groups ?? [:]
            for (key, group) in groups { definitions[key] = group }
            graph.groups = definitions.isEmpty ? nil : definitions
        }
        if let output { graph.output = output }
        recipe.geometry = graph
        try game.modelShape(recipe, as: name)
        return changed(graph)
    }
}
