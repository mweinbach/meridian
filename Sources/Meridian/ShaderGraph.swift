import Foundation

/// An immutable, checked surface program. Only the editable nodes and links
/// are serialized. No image files, compiled code or device handles in a scene.
public struct ShaderGraph: Codable, Sendable, Equatable {
    public enum Socket: String, Sendable { case scalar, color, uv, normal }
    public typealias Port = (name: String, type: Socket)
    public static let surface: [Port] = [
        ("color", .color), ("roughness", .scalar), ("metallic", .scalar),
        ("normal", .normal), ("bump", .scalar), ("emission", .color),
        ("opacity", .scalar), ("transmission", .scalar), ("displacement", .scalar)
    ]
    // Authoring and CPU baking are independent of the device register/sampler budget.
    public static let maxNodes = 128
    public static let maxImages = 16
    public static let liveNodes = 18
    public static let maxTextures = 4

    public enum Kind: String, CaseIterable, Sendable {
        case scalar, color, uv, mapping, u, v, facing, image, checker, wave
        case add, multiply, invert, luminance, mix, tint, scaleColor, blend
        case subtract, divide, minimum, maximum, power, clamp, smoothstep, noise
        case rotate, combineUV, rgb, normalMap, normalImage

        public var type: Socket {
            switch self {
            case .uv, .mapping, .rotate, .combineUV: .uv
            case .color, .image, .mix, .tint, .scaleColor, .rgb: .color
            case .normalMap, .normalImage: .normal
            default: .scalar
            }
        }

        public var ports: [Port] {
            switch self {
            case .scalar, .color, .uv, .facing: []
            case .image, .normalImage, .mapping, .u, .v, .checker, .wave, .noise: [("uv", .uv)]
            case .rotate: [("uv", .uv), ("turns", .scalar)]
            case .combineUV: [("u", .scalar), ("v", .scalar)]
            case .rgb: [("r", .scalar), ("g", .scalar), ("b", .scalar)]
            case .invert, .clamp: [("x", .scalar)]
            case .luminance, .normalMap: [("color", .color)]
            case .add, .multiply, .subtract, .divide, .minimum, .maximum, .power: [("a", .scalar), ("b", .scalar)]
            case .smoothstep: [("low", .scalar), ("high", .scalar), ("x", .scalar)]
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
            case .checker, .wave, .noise: ["frequency": 8]
            case .image, .normalImage: ["texture": ""]
            default: [:]
            }
        }

        var opcode: Int { Self.allCases.firstIndex(of: self)! }
    }

    public let nodes: [String: TextureNode]
    public let outputs: [String: String]
    public let textureKeys: [String]
    public let bakeSize: Int
    public let normalKeys: Set<String>
    public let usesFacing: Bool
    public let liveCount: Int
    let liveImages: Int
    let layers: Layers
    let code: [V4]
    let cache = ShaderBakeCache()

    // Slot zero is the unconnected default. Layer indices are CPU-only.
    struct Layers: Sendable, Equatable {
        var normal = 0, bump = 0, emission = 0, opacity = 0, transmission = 0, displacement = 0
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.bakeSize == rhs.bakeSize && lhs.nodes == rhs.nodes && lhs.outputs == rhs.outputs
    }

    /// Resolve either accepted RGB literal syntax for parameter controls.
    public func colorValue(_ id: String) -> V3 {
        nodes[id]?.inputs["value"]?.colour ?? V3(repeating: 1)
    }

    /// One register per reachable node in dependency order. Word 0 is
    /// (count, color, roughness, metallic). Each pair thereafter is
    /// (operation, source A, B, C) and its literal parameters. Slot 0 is zero.
    public init(nodes: [String: TextureNode], outputs: [String: String], bakeSize: Int = 256) throws {
        guard Self.resolutions.contains(bakeSize) else {
            throw TextureGraphError("Shader bakeSize must be 64, 128, 256 or 512 texels per UV repeat")
        }
        self.bakeSize = bakeSize
        guard nodes.count <= Self.maxNodes else { throw TextureGraphError("Shader graph exceeds \(Self.maxNodes) nodes") }
        var visiting = Set<String>(), slots = [String: Int](), images = [String]()
        var words = [V4.zero], dependent = [false], normals = Set<String>()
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
            case .scalar, .checker, .wave, .noise:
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
            case .image, .normalImage:
                guard case .text(let key) = parameter("texture"), VisualMaterial.validKey(key) else {
                    throw TextureGraphError("\(id).texture needs a valid texture key")
                }
                if images.contains(key), normals.contains(key) != (kind == .normalImage) {
                    throw TextureGraphError("Texture '\(key)' cannot be both color and tangent normal data")
                }
                if kind == .normalImage { normals.insert(key) }
                if !images.contains(key) { images.append(key) }
                guard images.count <= Self.maxImages else { throw TextureGraphError("Shader graph exceeds \(Self.maxImages) distinct images") }
                data.x = Float(images.firstIndex(of: key)!)
            default: break
            }
            visiting.remove(id)
            dependent.append(kind == .facing || dependent[Int(instruction.y)]
                             || dependent[Int(instruction.z)] || dependent[Int(instruction.w)])
            words += [instruction, data]
            slots[id] = slots.count + 1
            return Float(slots.count)
        }
        for key in outputs.keys where !Self.surface.contains(where: { $0.name == key }) {
            throw TextureGraphError("Unknown surface input '\(key)'")
        }
        // Keep a prefix suitable for per-hit evaluation, even when a large
        // emission or normal branch follows it. A view angle has no UV bake.
        for (index, port) in Self.surface.prefix(3).enumerated() {
            if let source = outputs[port.name] {
                let slot = try visit(source, port.type, "surface.\(port.name)")
                words[0][index + 1] = slot
            }
        }
        let facing = dependent.contains(true)
        let fits = slots.count <= Self.liveNodes && images.count <= Self.maxTextures
        if !fits && facing {
            throw TextureGraphError("View-dependent color/roughness/metallic need at most \(Self.liveNodes) reachable nodes and \(Self.maxTextures) images on CPU, Metal and GL. Move UV-only detail to a layer or an image.")
        }
        liveCount = fits ? slots.count : 0
        liveImages = fits ? images.count : 0
        usesFacing = facing
        var layers = Layers()
        func layer(_ name: String, _ type: Socket) throws -> Int {
            guard let source = outputs[name] else { return 0 }
            let slot = Int(try visit(source, type, "surface.\(name)"))
            guard !dependent[slot] else {
                throw TextureGraphError("surface.\(name) needs a view-independent UV field for portable baking. Disconnect facing from this branch.")
            }
            return slot
        }
        layers.normal = try layer("normal", .normal)
        layers.bump = try layer("bump", .scalar)
        layers.emission = try layer("emission", .color)
        layers.opacity = try layer("opacity", .scalar)
        layers.transmission = try layer("transmission", .scalar)
        layers.displacement = try layer("displacement", .scalar)
        self.layers = layers
        words[0].x = Float(slots.count)
        let liveWords = words
        // Validate even the disconnected parts that the editor saves for later.
        for id in nodes.keys.sorted() where slots[id] == nil {
            _ = try visit(id, Kind(rawValue: nodes[id]!.kind)?.type ?? .scalar, id)
        }
        self.nodes = nodes
        self.outputs = outputs
        self.textureKeys = images
        self.normalKeys = normals
        self.code = liveWords
    }

    public static let resolutions = [64, 128, 256, 512]
    public var delivery: String {
        let hasLayers = self.layers != Layers()
        let mode = liveCount > 0
            ? (hasLayers ? "Live surface + \(bakeSize)² UV layers" : "Live surface")
            : (outputs.isEmpty ? "Unconnected" : "\(bakeSize)² portable UV bake")
        return usesFacing ? mode + " · export freezes facing at 1" : mode
    }

    public func diagnostics(alphaCutoff: Float = 0) -> [String] {
        var notes = [delivery]
        if liveCount == 0, code[0].y + code[0].z + code[0].w > 0 {
            notes.append("Live budget exceeded (\(Self.liveNodes) nodes, \(Self.maxTextures) images). CPU, Metal and GL use the same UV bake.")
        }
        if layers.transmission != 0 || (layers.opacity != 0 && alphaCutoff == 0) {
            notes.append("Smooth opacity and dielectric transmission need the principled CPU or Metal pipeline. Standard GL/GLES uses an opaque preview. For a binary mask set alphaCutoff.")
        }
        if layers.displacement != 0 {
            notes.append("Displacement moves existing render vertices. Use a subdivided UV mesh. Collision shapes stay unchanged.")
        }
        return notes
    }

    private enum CodingKeys: String, CodingKey { case nodes, outputs, bakeSize }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(nodes: c.decode([String: TextureNode].self, forKey: .nodes),
                      outputs: c.decode([String: String].self, forKey: .outputs),
                      bakeSize: c.decodeIfPresent(Int.self, forKey: .bakeSize) ?? 256)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(nodes, forKey: .nodes)
        try c.encode(outputs, forKey: .outputs)
        if bakeSize != 256 { try c.encode(bakeSize, forKey: .bakeSize) }
    }
}
