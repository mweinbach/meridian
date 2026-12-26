import Foundation

/// An immutable, checked surface program. Only the editable nodes and links
/// are serialized. No image files, compiled code or device handles in a scene.
public struct ShaderGraph: Codable, Sendable, Equatable {
    public enum Socket: String, Sendable { case scalar, color, uv }
    public typealias Port = (name: String, type: Socket)
    public static let surface: [Port] = [("color", .color), ("roughness", .scalar), ("metallic", .scalar)]
    // Bound the per-fragment register file on all four backends.
    public static let maxNodes = 18
    public static let maxTextures = 4

    public enum Kind: String, CaseIterable, Sendable {
        case scalar, color, uv, mapping, u, v, facing, image, checker, wave
        case add, multiply, invert, luminance, mix, tint, scaleColor, blend

        public var type: Socket {
            switch self {
            case .uv, .mapping: .uv
            case .color, .image, .mix, .tint, .scaleColor: .color
            default: .scalar
            }
        }

        public var ports: [Port] {
            switch self {
            case .scalar, .color, .uv, .facing: []
            case .image, .mapping, .u, .v, .checker, .wave: [("uv", .uv)]
            case .invert: [("x", .scalar)]
            case .luminance: [("color", .color)]
            case .add, .multiply: [("a", .scalar), ("b", .scalar)]
            case .tint: [("a", .color), ("b", .color)]
            case .scaleColor: [("color", .color), ("strength", .scalar)]
            case .mix: [("a", .color), ("b", .color), ("factor", .scalar)]
            case .blend: [("a", .scalar), ("b", .scalar), ("factor", .scalar)]
            }
        }

        /// Literal parameters. The other inputs are typed links.
        public var defaults: [String: TextureValue] {
            switch self {
            case .scalar: ["value": 0.5]
            case .color: ["value": .list([1, 1, 1])]
            case .mapping: ["scale": .list([1, 1]), "offset": .list([0, 0])]
            case .checker, .wave: ["frequency": 8]
            case .image: ["texture": ""]
            default: [:]
            }
        }

        var opcode: Int { Self.allCases.firstIndex(of: self)! }
    }

    public let nodes: [String: TextureNode]
    public let outputs: [String: String]
    public let textureKeys: [String]
    let code: [V4]

    /// Resolve either accepted RGB literal syntax for parameter controls.
    public func colorValue(_ id: String) -> V3 {
        nodes[id]?.inputs["value"]?.colour ?? V3(repeating: 1)
    }

    /// One register per reachable node in dependency order. Word 0 is
    /// (count, color, roughness, metallic). Each pair thereafter is
    /// (operation, source A, B, C) and its literal parameters. Slot 0 is zero.
    public init(nodes: [String: TextureNode], outputs: [String: String]) throws {
        guard nodes.count <= Self.maxNodes else { throw TextureGraphError("Shader graph exceeds \(Self.maxNodes) nodes") }
        var visiting = Set<String>(), slots = [String: Int](), images = [String]()
        var words = [V4.zero]
        func visit(_ id: String, _ type: Socket, _ port: String) throws -> Float {
            guard let node = nodes[id] else { throw TextureGraphError("\(port) refers to missing shader node '\(id)'") }
            guard !id.isEmpty, id.count <= 64, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
                throw TextureGraphError("Use 1–64 letters, digits, underscores or hyphens for shader node IDs")
            }
            guard let kind = Kind(rawValue: node.kind) else { throw TextureGraphError("Unknown shader node kind '\(node.kind)' at \(id)") }
            guard kind.type == type else {
                throw TextureGraphError("\(port) needs \(type.rawValue), '\(id)' supplies \(kind.type.rawValue)")
            }
            if let slot = slots[id] { return Float(slot) }
            guard visiting.insert(id).inserted else { throw TextureGraphError("Shader graph cycle at '\(id)'") }
            var instruction = V4(Float(kind.opcode), 0, 0, 0)
            let ports = kind.ports, defaults = kind.defaults
            for key in node.inputs.keys where defaults[key] == nil && !ports.contains(where: { $0.name == key }) {
                throw TextureGraphError("Unknown shader input \(id).\(key)")
            }
            for (i, input) in ports.enumerated() {
                guard let link = node.inputs[input.name] else { continue }
                let path = "\(id).\(input.name)"
                guard case .text(let source) = link else { throw TextureGraphError("\(path) needs a node ID") }
                instruction[i + 1] = try visit(source, input.type, path)
            }
            func parameter(_ key: String) -> TextureValue { node.inputs[key] ?? defaults[key]! }
            var data = V4.zero
            switch kind {
            case .color:
                guard let c = parameter("value").colour, VisualMaterial.validUnitColor(c) else {
                    throw TextureGraphError("\(id).value needs linear RGB in 0...1 or #rrggbb")
                }
                data = V4(c, 0)
            case .scalar, .checker, .wave:
                let key = kind == .scalar ? "value" : "frequency"
                guard case .number(let x) = parameter(key), x >= (kind == .scalar ? -1024 : 0), x <= 1024 else {
                    throw TextureGraphError("\(id).\(key) needs a finite number up to 1024\(kind == .scalar ? " in magnitude" : " and at least zero")")
                }
                data.x = Float(x)
            case .mapping:
                guard let s = parameter("scale").numbers, s.count == 2,
                      let o = parameter("offset").numbers, o.count == 2,
                      (s + o).allSatisfy({ abs($0) <= 1024 }) else {
                    throw TextureGraphError("\(id) scale and offset need pairs in -1024...1024")
                }
                data = V4(s[0], s[1], o[0], o[1])
            case .image:
                guard case .text(let key) = parameter("texture"), VisualMaterial.validKey(key) else {
                    throw TextureGraphError("\(id).texture needs a color texture key")
                }
                if !images.contains(key) { images.append(key) }
                guard images.count <= Self.maxTextures else { throw TextureGraphError("Shader graph exceeds \(Self.maxTextures) textures") }
                data.x = Float(images.firstIndex(of: key)!)
            default: break
            }
            visiting.remove(id)
            words += [instruction, data]
            slots[id] = slots.count + 1
            return Float(slots.count)
        }
        for key in outputs.keys where !Self.surface.contains(where: { $0.name == key }) {
            throw TextureGraphError("Unknown surface input '\(key)'")
        }
        for (index, port) in Self.surface.enumerated() {
            if let source = outputs[port.name] {
                let slot = try visit(source, port.type, "surface.\(port.name)")
                words[0][index + 1] = slot
            }
        }
        words[0].x = Float(slots.count)
        let liveWords = words
        // Validate even the disconnected parts that the editor saves for later.
        for id in nodes.keys.sorted() where slots[id] == nil {
            _ = try visit(id, Kind(rawValue: nodes[id]!.kind)?.type ?? .scalar, id)
        }
        self.nodes = nodes
        self.outputs = outputs
        self.textureKeys = images
        self.code = liveWords
    }

    private enum CodingKeys: String, CodingKey { case nodes, outputs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(nodes: c.decode([String: TextureNode].self, forKey: .nodes),
                      outputs: c.decode([String: String].self, forKey: .outputs))
    }
}
