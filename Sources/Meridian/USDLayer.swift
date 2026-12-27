import Foundation

/// A layer identifier and the optional prim within it. Empty identifiers
/// name the current layer stack, empty targets use the layer's defaultPrim.
struct USDArc: Equatable {
    var file = ""
    var target = ""
    var offset = 0.0
    var scale = 1.0
}

struct USDArcEdit {
    let operation: String
    let arcs: [USDArc]
}

indirect enum USDValue: Equatable {
    // Adjacent int64 point IDs can round to the same Double.
    case integer(Int64)
    case number(Double), string(String), asset(String), path(String), token(String)
    case tuple([USDValue]), list([USDValue]), dictionary([String: USDValue]), arc(USDArc), none

    var number: Double? {
        switch self {
        case .number(let v): v
        case .integer(let v): Double(v)
        default: nil
        }
    }
    var pointID: Int64? {
        if case .integer(let v) = self { return v }
        return number.flatMap { Int64(exactly: $0) }
    }
    var text: String? {
        switch self {
        case .string(let s), .token(let s), .asset(let s), .path(let s): s
        default: nil
        }
    }
    var items: [USDValue] {
        switch self {
        case .tuple(let v), .list(let v): v
        default: []
        }
    }
    var numbers: [Double] { items.compactMap(\.number) }
    /// Out-of-range or fractional entries become -1, which callers reject as an index.
    var integers: [Int] { numbers.map { $0.isFinite && abs($0) <= 2e9 && $0.rounded() == $0 ? Int($0) : -1 } }
    var v3: D3? { let n = numbers; return n.count == 3 ? D3(n[0], n[1], n[2]) : nil }
}

struct USDAttribute {
    var type = ""
    var value: USDValue?
    var samples: [(time: Double, value: USDValue)] = []
    var connections: [String] = []
    var metadata: [String: USDValue] = [:]

    /// The authored default, else the sample at or before `time`, else the first sample.
    func value(at time: Double) -> USDValue? {
        if let value, value != .none { return value }
        return samples.last { $0.time <= time }?.value ?? samples.first?.value
    }

    /// First sample strictly after a time. Integer point data (indices,
    /// identities and masks) uses the preceding sample without interpolation.
    private func upperBound(_ time: Double) -> Int {
        var next = 0, high = samples.count
        while next < high {
            let middle = (next + high) / 2
            if samples[middle].time > time { high = middle } else { next = middle + 1 }
        }
        return next
    }

    func held(at time: Double) -> USDValue? {
        guard !samples.isEmpty else { return value }
        return samples[max(0, upperBound(time) - 1)].value
    }

    /// Samples win over a default here, as USD resolves them, and numbers
    /// between two samples blend linearly, quaternions along the shorter arc.
    func interpolated(at time: Double) -> USDValue? {
        guard !samples.isEmpty else { return value }
        let next = upperBound(time)
        guard next < samples.count else { return samples.last?.value }
        guard next > 0 else { return samples[0].value }
        let a = samples[next - 1], b = samples[next]
        let u = (time - a.time) / (b.time - a.time)
        guard u.isFinite, u > 0 else { return a.value }
        if type.hasPrefix("quat") {
            func rotate(_ x: USDValue, _ y: USDValue) -> USDValue {
                guard let from = Self.quaternion(x), let to = Self.quaternion(y) else { return x }
                let q = from.slerp(to: to, u)
                return .tuple([q.w, q.x, q.y, q.z].map { .number($0) })
            }
            if case .list(let x) = a.value, case .list(let y) = b.value, x.count == y.count {
                return .list(zip(x, y).map { rotate($0, $1) })
            }
            if case .tuple = a.value { return rotate(a.value, b.value) }
        }
        return Self.blend(a.value, b.value, u)
    }

    /// A value written real part first, as USD does, made a unit quaternion.
    static func quaternion(_ value: USDValue) -> Quaternion? {
        let n = value.numbers
        return n.count == 4 ? Quaternion(x: n[1], y: n[2], z: n[3], w: n[0]).normalized : nil
    }

    static func blend(_ a: USDValue, _ b: USDValue, _ u: Double) -> USDValue {
        switch (a, b) {
        case (.number(let x), .number(let y)): return .number(x + (y - x) * u)
        case (.tuple(let x), .tuple(let y)) where x.count == y.count: return .tuple(zip(x, y).map { blend($0, $1, u) })
        case (.list(let x), .list(let y)) where x.count == y.count: return .list(zip(x, y).map { blend($0, $1, u) })
        default: return a
        }
    }

    var sampleTimes: [Double] { samples.map(\.time) }

    /// Whether the default or any sample is this token.
    func everReads(_ token: String) -> Bool { value?.text == token || samples.contains { $0.value.text == token } }
}

final class USDPrim {
    let specifier, type, name, path: String
    var arcs: [String: [USDArcEdit]] = [:]
    var variants: [String: [String: USDPrim]] = [:]
    var metadata: [String: USDValue] = [:]
    var attributes: [String: USDAttribute] = [:]
    var relationships: [String: [String]] = [:]
    var children: [USDPrim] = []
    /// Geometry and looks can be read once per composed prototype.
    var prototypePath: String?
    weak var parent: USDPrim?

    /// Rebase prim and property paths together, without matching siblings
    /// whose name merely starts with the prototype or reference name.
    static func remap(_ path: String, from root: String, to destination: String) -> String {
        guard !root.isEmpty, path == root || path.hasPrefix(root + "/") || path.hasPrefix(root + ".") else { return path }
        return destination + String(path.dropFirst(root.count))
    }

    init(specifier: String, type: String, name: String, path: String) {
        self.specifier = specifier
        self.type = type
        self.name = name
        self.path = path
    }
}

struct USDLayer {
    var prototypes: Set<String> = []
    var metadata: [String: USDValue] = [:]
    var prims: [USDPrim] = []
    var warnings: [String] = []
    var index: [String: USDPrim] = [:]
}

public struct USDError: Error, CustomStringConvertible, Equatable {
    public let description: String
    init(_ description: String) { self.description = description }
}
