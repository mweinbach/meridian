import Foundation

/// A texture recipe written as a flat dictionary of named nodes. Each node
/// has a `kind` and inputs that are numbers, colours, choices or the names of
/// other nodes. `outputs` says which node feeds each map of the material set.
/// The same graph, size and seed give the same bytes on every run and for any
/// number of threads.
public struct TextureGraph: Codable, Equatable, Sendable {
    public var nodes: [String: TextureNode]
    /// Map name (color, normal, height, roughness, metallic, occlusion,
    /// emission, opacity) to a node name or a constant.
    public var outputs: [String: TextureValue]
    public var width: Int
    public var height: Int
    public var seed: UInt32
    /// Scales the normal map derived from the height output. One matches a
    /// `generateMesh` displacement of 0.03125 m per unit on a one-metre tile.
    public var normalStrength: Float?
    /// Maps to also write as linear 32-bit OpenEXR: height and emission.
    public var exr: [String]?
    public var surface: FootstepSurface?
    public var physicalMaterial: String?

    public init(nodes: [String: TextureNode], outputs: [String: TextureValue], width: Int = 512, height: Int = 512,
                seed: UInt32 = 1, normalStrength: Float? = nil, exr: [String]? = nil) {
        self.nodes = nodes
        self.outputs = outputs
        self.width = width
        self.height = height
        self.seed = seed
        self.normalStrength = normalStrength
        self.exr = exr
    }

    /// The maps a graph can feed, in the order they are reported.
    public static let outputNames = ["color", "opacity", "normal", "height", "occlusion", "roughness", "metallic", "emission"] + maskNames
    /// Scalar outputs written as their own linear 16-bit grey maps, for masks.
    public static let maskNames = ["flow", "deposition", "slope"]
    public static let sizeRange = 64...8192
    public static let maximumNodes = 512
}

/// One node: its kind and its inputs by name.
public struct TextureNode: Codable, Equatable, Sendable {
    public var kind: String
    public var inputs: [String: TextureValue]

    public init(_ kind: String, _ inputs: [String: TextureValue] = [:]) {
        self.kind = kind
        self.inputs = inputs
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        guard container.contains(Key(stringValue: "kind")) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "missing kind"))
        }
        kind = try container.decode(String.self, forKey: Key(stringValue: "kind"))
        var inputs = [String: TextureValue]()
        for key in container.allKeys where key.stringValue != "kind" {
            inputs[key.stringValue] = try container.decode(TextureValue.self, forKey: key)
        }
        self.inputs = inputs
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(kind, forKey: Key(stringValue: "kind"))
        for (key, value) in inputs { try container.encode(value, forKey: Key(stringValue: key)) }
    }
}

/// An input as written: a number, true or false, a string (a node name, a
/// choice or a "#rrggbb" sRGB colour) or a list such as [r,g,b] or ramp stops.
public indirect enum TextureValue: Codable, Equatable, Sendable, ExpressibleByFloatLiteral,
                                   ExpressibleByIntegerLiteral, ExpressibleByStringLiteral {
    case number(Double), flag(Bool), text(String), list([TextureValue])

    public init(floatLiteral value: Double) { self = .number(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(stringLiteral value: String) { self = .text(value) }

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let b = try? value.decode(Bool.self) { self = .flag(b) }
        else if let x = try? value.decode(Double.self) { self = .number(x) }
        else if let s = try? value.decode(String.self) { self = .text(s) }
        else { self = .list(try value.decode([TextureValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .number(let x):
            if x == x.rounded(), abs(x) < 1e15 { try value.encode(Int64(x)) } else { try value.encode(x) }
        case .flag(let b): try value.encode(b)
        case .text(let s): try value.encode(s)
        case .list(let a): try value.encode(a)
        }
    }

    var numbers: [Float]? {
        switch self {
        case .number(let x): return [Float(x)]
        case .list(let items):
            var result = [Float]()
            for item in items {
                guard case .number(let x) = item else { return nil }
                result.append(Float(x))
            }
            return result
        default: return nil
        }
    }

    /// A linear colour from [r,g,b] or an sRGB "#rrggbb" string.
    var colour: V3? {
        if case .text(let s) = self, s.hasPrefix("#") {
            let hex = s.dropFirst()
            guard hex.count == 6, let bits = UInt32(hex, radix: 16) else { return nil }
            func linear(_ shift: UInt32) -> Float {
                let c = Float((bits >> shift) & 255) / 255
                return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
            }
            return V3(linear(16), linear(8), linear(0))
        }
        guard let n = numbers, n.count == 3, case .list = self else { return nil }
        return V3(n[0], n[1], n[2])
    }

    var written: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? "?"
    }
}

/// A problem with a graph, naming the node and saying what is allowed.
public struct TextureGraphError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
