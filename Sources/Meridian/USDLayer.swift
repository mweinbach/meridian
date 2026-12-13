import Foundation

indirect enum USDValue: Equatable {
    case number(Double), string(String), asset(String), path(String), token(String)
    case tuple([USDValue]), list([USDValue]), dictionary([String: USDValue]), none

    var number: Double? { if case .number(let v) = self { v } else { nil } }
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
}

final class USDPrim {
    let specifier, type, name, path: String
    var metadata: [String: USDValue] = [:]
    var attributes: [String: USDAttribute] = [:]
    var relationships: [String: [String]] = [:]
    var children: [USDPrim] = []
    weak var parent: USDPrim?

    init(specifier: String, type: String, name: String, path: String) {
        self.specifier = specifier
        self.type = type
        self.name = name
        self.path = path
    }
}

struct USDLayer {
    var metadata: [String: USDValue] = [:]
    var prims: [USDPrim] = []
    var warnings: [String] = []
    var index: [String: USDPrim] = [:]
}

public struct USDError: Error, CustomStringConvertible, Equatable {
    public let description: String
    init(_ description: String) { self.description = description }
}
