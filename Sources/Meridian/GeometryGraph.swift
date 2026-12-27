import Foundation

/// A scene-local geometry program. A wire names a node in the same network.
/// Group definitions are shared by every call in this recipe.
public struct GeometryGraph: Codable, Equatable, Sendable {
    public var nodes: [String: GeometryNode]
    public var output: String
    public var groups: [String: GeometryGraph]?

    public init(nodes: [String: GeometryNode], output: String, groups: [String: GeometryGraph]? = nil) {
        self.nodes = nodes
        self.output = output
        self.groups = groups
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, ["nodes", "output", "groups"], in: "geometry graph")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(nodes: try c.decode([String: GeometryNode].self, forKey: .nodes),
                  output: try c.decode(String.self, forKey: .output),
                  groups: try c.decodeIfPresent([String: GeometryGraph].self, forKey: .groups))
    }

    public static let maximumNodes = 128
    public static let maximumTriangles = 65_536
    public static let maximumDrawnTriangles = 4_194_304
    public static let maximumPoints = 4096
}

public struct GeometryNode: Codable, Equatable, Sendable {
    public var kind: GeometryKind
    public var inputs: [String: String]
    public var values: [String: Float]
    /// The selection node resolves this query against each consuming mesh.
    public var selector: PolySelector?
    public var group: String?
    /// Canvas coordinates only. Evaluation never depends on layout.
    public var position: V2?

    public init(_ kind: GeometryKind, inputs: [String: String] = [:], values: [String: Float] = [:],
                selector: PolySelector? = nil, group: String? = nil, position: V2? = nil) {
        self.kind = kind
        self.inputs = inputs
        self.values = values
        self.selector = selector
        self.group = group
        self.position = position
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, ["kind", "inputs", "values", "selector", "group", "position"], in: "geometry node")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(GeometryKind.self, forKey: .kind),
                  inputs: try c.decodeIfPresent([String: String].self, forKey: .inputs) ?? [:],
                  values: try c.decodeIfPresent([String: Float].self, forKey: .values) ?? [:],
                  selector: try c.decodeIfPresent(PolySelector.self, forKey: .selector),
                  group: try c.decodeIfPresent(String.self, forKey: .group),
                  position: try c.decodeIfPresent(V2.self, forKey: .position))
    }
}

public enum GeometrySocket: String, Sendable {
    case mesh, points, selection, number, field, color, mask, motion
}

/// Shared by the evaluator, Studio's connection menus and agent help.
public struct GeometryPort: Sendable {
    public let name: String
    public let type: GeometrySocket
    public let defaultValue: Float?
    public let range: ClosedRange<Float>
    public let integer: Bool
    public let required: Bool

    init(_ name: String, _ type: GeometrySocket, optional: Bool = false) {
        self.name = name
        self.type = type
        defaultValue = nil
        range = 0...0
        integer = false
        required = !optional
    }

    init(_ name: String, _ value: Float, _ range: ClosedRange<Float> = -1e6...1e6, integer: Bool = false) {
        self.name = name
        type = .number
        defaultValue = value
        self.range = range
        self.integer = integer
        required = false
    }

    func check(_ value: Float) throws {
        guard range.contains(value), !integer || value.rounded() == value else {
            throw ModelingError("\(name) needs \(integer ? "an integer" : "a number") in \(range)")
        }
    }
}

public enum GeometryKind: String, CaseIterable, Codable, Sendable {
    case box, plane, sphere, cylinder, cone, torus
    case number, add, multiply, selection, normal, partSelection
    case transform, extrude, inset, delete, setPart, subdivide, solidify, join
    case grid, scatter, curvePoints, instance, realize
    case ramp, randomField, tint, interval, wave
    case group, input, parameter

    public var output: GeometrySocket {
        switch self {
        case .number, .add, .multiply, .parameter: .number
        case .grid, .scatter, .curvePoints: .points
        case .ramp, .randomField: .field
        case .tint: .color
        case .interval: .mask
        case .wave: .motion
        case .selection, .normal, .partSelection: .selection
        default: .mesh
        }
    }

    public var ports: [GeometryPort] {
        let mesh = GeometryPort("mesh", .mesh)
        let selection = GeometryPort("selection", .selection, optional: true)
        let radius = GeometryPort("radius", 0.5, 0.0001...1e6)
        let height = GeometryPort("height", 1, 0.0001...1e6)
        let segments = GeometryPort("segments", 12, 3...64, integer: true)
        let part = GeometryPort("part", 1, 0...65535, integer: true)
        let seed = GeometryPort("seed", 1, 0...16_777_215, integer: true)
        let turn = (-2 * Float.pi)...(2 * Float.pi)
        switch self {
        case .box: return [radius, height]
        case .plane, .cylinder, .cone: return [radius, height, segments]
        case .sphere: return [radius, segments]
        case .torus: return [radius, GeometryPort("thickness", 0.1, 0.0001...1e6), segments]
        case .number: return [GeometryPort("value", 1)]
        case .add, .multiply: return [GeometryPort("a", 1), GeometryPort("b", 1)]
        case .normal: return [GeometryPort("x", 0), GeometryPort("y", 1), GeometryPort("z", 0), GeometryPort("angle", 0.02, 0...Float.pi)]
        case .partSelection: return [part]
        case .transform:
            return [mesh, selection, GeometryPort("x", 0), GeometryPort("y", 0), GeometryPort("z", 0),
                    GeometryPort("rx", 0, turn), GeometryPort("ry", 0, turn), GeometryPort("rz", 0, turn),
                    GeometryPort("sx", 1), GeometryPort("sy", 1), GeometryPort("sz", 1)]
        case .extrude, .inset: return [mesh, selection, GeometryPort("amount", 0.1)]
        case .solidify: return [mesh, GeometryPort("amount", 0.1)]
        case .setPart: return [mesh, selection, part]
        case .delete: return [mesh, GeometryPort("selection", .selection)]
        case .subdivide: return [mesh, GeometryPort("levels", 1, 1...4, integer: true)]
        case .join: return [GeometryPort("a", .mesh), GeometryPort("b", .mesh)]
        case .grid:
            return [GeometryPort("columns", 3, 1...4096, integer: true), GeometryPort("rows", 2, 1...4096, integer: true),
                    GeometryPort("spacing", 1.5, 0.0001...1e6)]
        case .scatter: return [mesh, selection, GeometryPort("count", 16, 1...4096, integer: true), seed]
        case .curvePoints:
            return [GeometryPort("count", 12, 2...4096, integer: true),
                    GeometryPort("ax", -3), GeometryPort("ay", 0), GeometryPort("az", 0),
                    GeometryPort("bx", -1), GeometryPort("by", 0), GeometryPort("bz", 2),
                    GeometryPort("cx", 1), GeometryPort("cy", 0), GeometryPort("cz", 2),
                    GeometryPort("dx", 3), GeometryPort("dy", 0), GeometryPort("dz", 0)]
        case .ramp: return [GeometryPort("start", 0), GeometryPort("end", 1)]
        case .randomField: return [GeometryPort("low", 0), GeometryPort("high", 1), seed]
        case .tint:
            return [GeometryPort("factor", .field, optional: true),
                    GeometryPort("r", 1, 0...1), GeometryPort("g", 1, 0...1), GeometryPort("b", 1, 0...1),
                    GeometryPort("endR", 1, 0...1), GeometryPort("endG", 1, 0...1), GeometryPort("endB", 1, 0...1)]
        case .interval:
            return [GeometryPort("factor", .field, optional: true), GeometryPort("low", 0), GeometryPort("high", 1)]
        case .wave:
            return [GeometryPort("amplitude", 0.25, -1000...1000), GeometryPort("hz", 1, 0...30),
                    GeometryPort("cycles", 1, -4096...4096), GeometryPort("phase", 0, turn)]
        case .instance:
            return [mesh, GeometryPort("points", .points), GeometryPort("scale", 1, 0.0001...1e6),
                    GeometryPort("variation", 0, 0...0.99), GeometryPort("yaw", 0, 0...Float.pi), seed,
                    GeometryPort("size", .field, optional: true), GeometryPort("rotation", .field, optional: true),
                    GeometryPort("color", .color, optional: true), GeometryPort("mask", .mask, optional: true),
                    GeometryPort("motion", .motion, optional: true)]
        case .realize: return [mesh, GeometryPort("tick", 0, 0...16_777_215, integer: true)]
        case .group: return [GeometryPort("mesh", .mesh, optional: true), GeometryPort("value", 1)]
        case .input, .parameter, .selection: return []
        }
    }
}

extension ShapeRecipe {
    public init(geometry: GeometryGraph, edits: [PolyEdit]? = nil) {
        self.init(kind: "geometry", edits: edits)
        self.geometry = geometry
    }
}
