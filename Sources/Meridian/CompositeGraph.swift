import Foundation

/// Connections point upstream by stable node ID. Array order is for authoring only.
public struct CompositeGraph: Codable, Equatable, Sendable {
    public static let maximumNodes = 64
    public var nodes: [CompositeNode]
    public var output: String

    public init(nodes: [CompositeNode] = [.init(id: "stack", kind: .stack)], output: String = "stack") {
        self.nodes = nodes
        self.output = output
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: AnyCodingKey.self)
        try fields.rejectUnknown(["nodes", "output"], context: "grade.graph")
        nodes = try fields.decode([CompositeNode].self, forKey: AnyCodingKey("nodes"))
        output = try fields.decode(String.self, forKey: AnyCodingKey("output"))
        try validate()
    }

    public func validate() throws {
        guard (1...Self.maximumNodes).contains(nodes.count) else {
            throw CompositeError("graph.nodes: expected 1...\(Self.maximumNodes) nodes")
        }
        var byID = [String: CompositeNode]()
        for (index, node) in nodes.enumerated() {
            guard !node.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, node.id.count <= 160 else {
                throw CompositeError("graph.nodes[\(index)].id: expected 1...160 nonblank characters")
            }
            guard byID.updateValue(node, forKey: node.id) == nil else {
                throw CompositeError("graph: duplicate node ID '\(node.id)'")
            }
            try node.validate(index: index)
        }
        // Validate disconnected drafts too, so switching output can never expose a cycle.
        var visited = Set<String>(), visiting = Set<String>()
        func visit(_ id: String, from: String) throws {
            guard !visited.contains(id) else { return }
            guard let node = byID[id] else { throw CompositeError("graph \(from): missing node '\(id)'") }
            guard visiting.insert(id).inserted else { throw CompositeError("graph: cycle at '\(id)'") }
            for input in node.inputs { try visit(input, from: id) }
            visiting.remove(id)
            visited.insert(id)
        }
        try visit(output, from: "output")
        for node in nodes { try visit(node.id, from: "nodes") }
    }

    /// Only connected nodes request passes, load assets or consume frame buffers.
    var activeNodes: [CompositeNode] {
        guard nodes.count <= Self.maximumNodes else { return [] }
        var order = [CompositeNode](), live = Set<String>()
        func append(_ id: String) {
            guard live.insert(id).inserted, let node = nodes.first(where: { $0.id == id }) else { return }
            for input in node.liveInputs { append(input) }
            order.append(node)
        }
        append(output)
        return order
    }
}

/// An HDR image socket accepts any node, including grayscale mattes. A blend's
/// optional factor socket takes clamped working-space luminance.
public struct CompositeNode: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case stack, beauty, image, pass, mask, layer, transform, blur, blend

        var fields: Set<String> {
            switch self {
            case .stack, .beauty: []
            case .image: ["path", "inputColor", "ocio"]
            case .pass: ["pass"]
            case .mask: ["mask"]
            case .layer: ["input", "layer"]
            case .transform: ["input", "x", "y", "scale", "angle"]
            case .blur: ["input", "radius"]
            case .blend: ["input", "foreground", "factor", "blend", "opacity"]
            }
        }
    }

    public var id: String
    public var kind: Kind
    public var input, foreground, factor: String?
    public var path: String?
    public var inputColor: InputColorSpace?
    public var ocio: OCIOBake?
    public var pass: RenderPass?
    public var mask: CompositeMask?
    public var layer: CompositeLayer?
    public var x, y, scale, angle, radius: Float?
    public var blend: CompositeBlend?
    public var opacity: Float?

    public init(id: String, kind: Kind, input: String? = nil, foreground: String? = nil, factor: String? = nil,
                path: String? = nil, pass: RenderPass? = nil, mask: CompositeMask? = nil, layer: CompositeLayer? = nil,
                x: Float? = nil, y: Float? = nil, scale: Float? = nil, angle: Float? = nil, radius: Float? = nil,
                blend: CompositeBlend? = nil, opacity: Float? = nil,
                inputColor: InputColorSpace? = nil, ocio: OCIOBake? = nil) {
        self.id = id
        self.kind = kind
        self.input = input
        self.foreground = foreground
        self.factor = factor
        self.path = path
        self.inputColor = inputColor
        self.ocio = ocio
        self.pass = pass
        self.mask = mask
        self.layer = layer
        self.x = x
        self.y = y
        self.scale = scale
        self.angle = angle
        self.radius = radius
        self.blend = blend
        self.opacity = opacity
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        let id = try c.decode(String.self, forKey: AnyCodingKey("id"))
        let kind = try c.decode(Kind.self, forKey: AnyCodingKey("kind"))
        try c.rejectUnknown(kind.fields.union(["id", "kind"]), context: "graph.\(id)")
        func field<T: Decodable>(_ name: String) throws -> T? {
            try c.decodeIfPresent(T.self, forKey: AnyCodingKey(name))
        }
        try self.init(id: id, kind: kind, input: field("input"), foreground: field("foreground"), factor: field("factor"),
                      path: field("path"), pass: field("pass"), mask: field("mask"), layer: field("layer"),
                      x: field("x"), y: field("y"), scale: field("scale"), angle: field("angle"), radius: field("radius"),
                      blend: field("blend"), opacity: field("opacity"), inputColor: field("inputColor"), ocio: field("ocio"))
    }

    public var inputs: [String] { [input, foreground, factor].compactMap { $0 } }

    /// A zero-opacity blend bypasses the foreground completely, including
    /// its passes and assets. All authored connections still undergo validation.
    var liveInputs: [String] {
        kind == .blend && opacity == 0 ? [input].compactMap { $0 } : inputs
    }

    var requiredPasses: Set<RenderPass> {
        if let pass { return [pass] }
        return layer?.requiredPasses ?? mask?.requiredPasses ?? []
    }

    func validate(index: Int) throws {
        let prefix = "graph.\(id)"
        let fields = kind.fields
        func check(_ key: String, _ present: Bool, optional: Bool = false) throws {
            if present && !fields.contains(key) { throw CompositeError("\(prefix).\(key): invalid for \(kind.rawValue)") }
            if !present && !optional && fields.contains(key) { throw CompositeError("\(prefix).\(key): missing required field") }
        }
        try check("input", input != nil)
        try check("foreground", foreground != nil)
        try check("factor", factor != nil, optional: true)
        try check("pass", pass != nil)
        try check("path", path != nil)
        try check("inputColor", inputColor != nil, optional: true)
        try check("ocio", ocio != nil, optional: true)
        if inputColor != nil && ocio != nil {
            throw CompositeError("\(prefix): choose inputColor or an OpenColorIO bake. Both would decode the image twice.")
        }
        try ocio?.validate()
        try check("mask", mask != nil)
        try check("layer", layer != nil)
        try check("blend", blend != nil, optional: true)
        if let path {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard path.lowercased().hasSuffix(".exr"), !path.utf8.contains(0), !path.contains("\\"),
                  !path.contains(":"), !parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) else {
                throw CompositeError("\(prefix).path: expected a workspace-relative .exr image")
            }
        }
        if pass == .object { throw CompositeError("\(prefix): use a mask node for object coverage") }
        try mask?.validate(prefix: prefix)
        try layer?.validate(index: index)
        let parameters: [(String, Float?, ClosedRange<Float>)] = [
            ("x", x, -32768...32768), ("y", y, -32768...32768),
            ("scale", scale, 0.01...100), ("angle", angle, -360...360),
            ("radius", radius, 0...128), ("opacity", opacity, 0...1)
        ]
        for (key, value, range) in parameters {
            try check(key, value != nil, optional: true)
            if let value { try CompositeValidation.finite(value, in: range, field: "\(prefix).\(key)") }
        }
    }
}
