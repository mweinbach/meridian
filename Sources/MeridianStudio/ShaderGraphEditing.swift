#if os(macOS)
import Meridian

/// A single edit, never a second source of truth. The canvas reads the library
/// again after each commit, scene load, undo, redo or agent edit.
struct ShaderWiring {
    var nodes: [String: TextureNode]
    var outputs: [String: String]
    var bakeSize: Int

    init(_ graph: ShaderGraph?) {
        nodes = graph?.nodes ?? [:]
        outputs = graph?.outputs ?? [:]
        bakeSize = graph?.bakeSize ?? 256
    }

    static let example: Self = {
        var graph = Self(nil)
        graph.nodes = [
            "tiles": TextureNode("checker", ["frequency": 6]),
            "blue": TextureNode("color", ["value": "#2369c4"]),
            "white": TextureNode("color", ["value": "#faf2d9"]),
            "paint": TextureNode("mix", ["a": "blue", "b": "white", "factor": "tiles"]),
            "finish": TextureNode("scalar", ["value": 0.35])
        ]
        graph.outputs = ["color": "paint", "roughness": "finish"]
        return graph
    }()

    mutating func add(_ kind: ShaderGraph.Kind, texture: String? = nil) {
        var id = kind.rawValue, suffix = 1
        while nodes[id] != nil { suffix += 1; id = kind.rawValue + String(suffix) }
        var node = TextureNode(kind.rawValue, kind.defaults)
        if let texture { node.inputs["texture"] = .text(texture) }
        nodes[id] = node
    }

    /// A nil destination is the surface, a nil source disconnects a socket.
    mutating func link(_ source: String?, to destination: String?, port: String) {
        if let destination { nodes[destination]?.inputs[port] = source.map(TextureValue.text) }
        else { outputs[port] = source }
    }

    mutating func remove(_ id: String) {
        nodes.removeValue(forKey: id)
        for (name, node) in nodes {
            for port in ShaderGraph.Kind(rawValue: node.kind)?.ports ?? [] where node.inputs[port.name] == .text(id) {
                nodes[name]?.inputs[port.name] = nil
            }
        }
        outputs = outputs.filter { $0.value != id }
    }
}

extension Editor {
    @discardableResult func editShader(_ name: String, field: String? = nil, _ change: (inout ShaderWiring) -> Void) -> String? {
        guard !playing, var look = game.visualMaterials[name] else { return nil }
        var next = ShaderWiring(look.shaderGraph)
        change(&next)
        do {
            let graph = next.nodes.isEmpty && next.outputs.isEmpty ? nil
                : try ShaderGraph(nodes: next.nodes, outputs: next.outputs, bakeSize: next.bakeSize)
            guard graph != look.shaderGraph else { return nil }
            look.shaderGraph = graph
            edit("Edit \(name) shader", coalesce: field.map { "graph:\(name):\($0)" }) {
                try $0.setVisualMaterial(look, named: name)
            }
            return nil
        } catch {
            message = error.localizedDescription
            return message
        }
    }
}
#endif
