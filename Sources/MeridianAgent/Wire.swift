import Foundation

struct Fault: Error, Encodable, CustomStringConvertible {
    let code: String
    let message: String

    init(_ message: String, code: String = "invalidRequest") {
        self.code = code
        self.message = message
    }

    var description: String { message }
}

// Keep booleans distinct from numbers and preserve integer request IDs across a round trip.
enum JSON: Codable, Equatable, Sendable {
    case null, bool(Bool), integer(Int), unsigned(UInt64), real(Double), string(String), array([JSON]), object([String: JSON])

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let b = try? value.decode(Bool.self) { self = .bool(b) }
        else if let i = try? value.decode(Int.self) { self = .integer(i) }
        else if let u = try? value.decode(UInt64.self) { self = .unsigned(u) }
        else if let x = try? value.decode(Double.self) { self = .real(x) }
        else if let s = try? value.decode(String.self) { self = .string(s) }
        else if let a = try? value.decode([JSON].self) { self = .array(a) }
        else { self = .object(try value.decode([String: JSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let b): try value.encode(b)
        case .integer(let i): try value.encode(i)
        case .unsigned(let u): try value.encode(u)
        case .real(let x): try value.encode(x)
        case .string(let s): try value.encode(s)
        case .array(let a): try value.encode(a)
        case .object(let o): try value.encode(o)
        }
    }

    var number: Double? {
        switch self {
        case .integer(let i): Double(i)
        case .unsigned(let u): Double(u)
        case .real(let x): x
        default: nil
        }
    }

    func vector<V: SIMD>(_ key: String) throws -> V where V.Scalar: BinaryFloatingPoint {
        var result = V(repeating: 0)
        guard case .array(let elements) = self, elements.count == result.scalarCount else {
            throw Fault("\(key) needs exactly \(result.scalarCount) components")
        }
        for (i, element) in elements.enumerated() {
            guard let n = element.number, V.Scalar(n).isFinite else { throw Fault("\(key)[\(i)] must be finite") }
            result[i] = V.Scalar(n)
        }
        return result
    }

    /// The first number, in key order, too large for a 32-bit float, and its place as `edits[0].amount`.
    /// Most fields are decoded as `Float`, where such a number would only fail as data that is not JSON.
    func oversized(at place: String = "") -> (place: String, value: Double)? {
        switch self {
        case .real(let x) where !(abs(x) <= Double(Float.greatestFiniteMagnitude)): return (place.isEmpty ? "the value" : place, x)
        case .array(let items):
            for (i, item) in items.enumerated() { if let found = item.oversized(at: "\(place)[\(i)]") { return found } }
        case .object(let fields):
            for key in fields.keys.sorted() { if let found = fields[key]!.oversized(at: place.isEmpty ? key : "\(place).\(key)") { return found } }
        default: break
        }
        return nil
    }

    func at(_ pointer: String) throws -> JSON? {
        if pointer.isEmpty { return self }
        guard pointer.first == "/" else { throw Fault("path must be a JSON Pointer starting with /") }
        var current = self
        for raw in pointer.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            var key = ""
            var chars = raw.makeIterator()
            while let char = chars.next() {
                if char != "~" { key.append(char); continue }
                switch chars.next() {
                case "0": key.append("~")
                case "1": key.append("/")
                default: throw Fault("Use ~0 and ~1 to escape ~ and / in a JSON Pointer")
                }
            }
            switch current {
            case .object(let object):
                guard let item = object[key] else { return nil }
                current = item
            case .array(let items):
                guard let i = Int(key), String(i) == key, items.indices.contains(i) else { return nil }
                current = items[i]
            default: return nil
            }
        }
        return current
    }
}

struct Arguments {
    let fields: [String: JSON]

    func string(_ key: String, default fallback: String? = nil) throws -> String {
        if fields[key] == nil, let fallback { return fallback }
        guard case .string(let value) = fields[key] else { throw Fault("\(key) must be a string") }
        return value
    }

    func mapName(_ key: String, keeping previous: String?) throws -> String? {
        guard let value = fields[key] else { return previous }
        return value == .null ? nil : try string(key)
    }

    func bool(_ key: String, default fallback: Bool) throws -> Bool {
        guard let value = fields[key] else { return fallback }
        guard case .bool(let b) = value else { throw Fault("\(key) must be a boolean") }
        return b
    }

    func integer(_ key: String, default fallback: Int) throws -> Int {
        guard let value = fields[key] else { return fallback }
        guard case .integer(let i) = value else { throw Fault("\(key) must be an integer") }
        return i
    }

    func float(_ key: String, default fallback: Float) throws -> Float {
        guard let value = fields[key] else { return fallback }
        guard let n = value.number, Float(n).isFinite else { throw Fault("\(key) must be a finite float") }
        return Float(n)
    }

    func double(_ key: String, default fallback: Double, in range: ClosedRange<Double>) throws -> Double {
        guard let value = fields[key] else { return fallback }
        guard let n = value.number, range.contains(n) else { throw Fault("\(key) must be a number in \(range)") }
        return n
    }

    func vector<V: SIMD>(_ key: String, default fallback: V) throws -> V where V.Scalar: BinaryFloatingPoint {
        try fields[key]?.vector(key) ?? fallback
    }

    func array(_ key: String) throws -> [JSON] {
        guard case .array(let values) = fields[key] else { throw Fault("\(key) must be an array") }
        return values
    }

    func vectors<V: SIMD>(_ key: String) throws -> [V] where V.Scalar: BinaryFloatingPoint {
        try array(key).enumerated().map { try $0.element.vector("\(key)[\($0.offset)]") }
    }
}
