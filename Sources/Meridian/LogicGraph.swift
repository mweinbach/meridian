import Foundation

/// Project JSON uses native scalar values. A declaration's initial value fixes its type.
public enum LogicValue: Equatable, Sendable, Codable {
    case flag(Bool), integer(Int), text(String)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .flag(b) }
        else if let n = try? c.decode(Int.self) { self = .integer(n) }
        else { self = .text(try c.decode(String.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .flag(let b): try c.encode(b)
        case .integer(let n): try c.encode(n)
        case .text(let s): try c.encode(s)
        }
    }

    public var typeName: String {
        switch self {
        case .flag: "boolean"
        case .integer: "integer"
        case .text: "string"
        }
    }

    public var label: String {
        switch self {
        case .flag(let b): String(b)
        case .integer(let n): String(n)
        case .text(let s): s
        }
    }

    var valid: Bool {
        if case .text(let text) = self { return text.utf8.count <= 256 }
        return true
    }
}

public struct LogicNode: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable, Hashable {
        case enter, exit, interact, tick, branch, set, wait, action

        public var isEvent: Bool {
            switch self {
            case .enter, .exit, .interact, .tick: true
            default: false
            }
        }
    }

    public enum Comparison: String, Codable, Sendable, CaseIterable {
        case equal, less, greater
    }

    public var id: String
    public var kind: Kind
    public var next, otherwise: String?
    public var variable: String?
    /// Exactly one operand on a branch, write or timer. A source reads a named
    /// input or local at execution time. Timers accept only constant durations.
    public var value: LogicValue?
    public var source: String?
    public var comparison: Comparison?
    public var action: TriggerAction?
    public var position: V2?

    public init(_ id: String, _ kind: Kind, next: String? = nil, otherwise: String? = nil,
                variable: String? = nil, value: LogicValue? = nil, source: String? = nil,
                comparison: Comparison? = nil, action: TriggerAction? = nil, position: V2? = nil) {
        self.id = id
        self.kind = kind
        self.next = next
        self.otherwise = otherwise
        self.variable = variable
        self.value = value
        self.source = source
        self.comparison = comparison
        self.action = action
        self.position = position
    }
}

/// One named, independently configured component per scene entity.
public struct LogicGraph: Codable, Equatable, Sendable {
    public static let maximumNodes = 64
    public static let maximumGraphs = 64
    public static let maximumTimers = 8
    public static let canvasLimit: Float = 3072

    public var name: String
    public var parameters: [String: LogicValue]
    public var locals: [String: LogicValue]
    public var nodes: [LogicNode]

    public init(name: String, parameters: [String: LogicValue] = [:], locals: [String: LogicValue] = [:],
                nodes: [LogicNode]) {
        self.name = name
        self.parameters = parameters
        self.locals = locals
        self.nodes = nodes
    }

    private enum CodingKeys: CodingKey { case name, parameters, locals, nodes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        parameters = try c.decodeIfPresent([String: LogicValue].self, forKey: .parameters) ?? [:]
        locals = try c.decodeIfPresent([String: LogicValue].self, forKey: .locals) ?? [:]
        nodes = try c.decode([LogicNode].self, forKey: .nodes)
    }

    var requiresTrigger: Bool { nodes.contains { [.enter, .exit, .interact].contains($0.kind) } }

    func moves(_ id: String) -> Bool { nodes.contains { $0.action?.slide?.target == id } }

    func references(_ ids: Set<String>) -> Bool {
        nodes.contains { node in
            guard let action = node.action else { return false }
            return [action.show, action.hide, action.slide?.target].compactMap { $0 }.contains(where: ids.contains)
        }
    }

    public func renaming(_ old: String, to new: String) -> Self {
        var graph = self
        for i in graph.nodes.indices {
            graph.nodes[i].action = nodes[i].action?.renaming(old, to: new)
        }
        return graph
    }

    func validate(on id: String, in entities: [String: Entity], shots: [String: Cutscene], assets: Assets) throws {
        func fail(_ reason: String) -> SceneError { .invalidEntity(id, reason: "logic \(name): \(reason)") }
        func validName(_ s: String) -> Bool {
            (1...96).contains(s.utf8.count) && s == s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let owner = entities[id] else { throw fail("missing component owner") }
        guard !requiresTrigger || owner.body?.kind == .trigger else { throw fail("enter, exit and interact need a trigger body") }
        guard validName(name), (1...Self.maximumNodes).contains(nodes.count) else {
            throw fail("use a trimmed name of 1...96 bytes and 1...\(Self.maximumNodes) nodes")
        }
        guard parameters.count + locals.count <= 32, parameters.keys.allSatisfy(validName),
              locals.keys.allSatisfy(validName), parameters.keys.allSatisfy({ locals[$0] == nil }),
              parameters.values.allSatisfy(\.valid), locals.values.allSatisfy(\.valid) else {
            throw fail("use at most 32 distinct, trimmed parameter and local names with text values up to 256 bytes")
        }
        var table: [String: LogicNode] = [:]
        var events = Set<LogicNode.Kind>()
        var timers = 0
        for node in nodes {
            guard validName(node.id), table.updateValue(node, forKey: node.id) == nil else {
                throw fail("invalid or duplicate node ID '\(node.id)'")
            }
            if let p = node.position, !(0...Self.canvasLimit).contains(p.x) || !(0...Self.canvasLimit).contains(p.y) {
                throw fail("\(node.id) canvas position must be in 0...\(Self.canvasLimit)")
            }
            if node.kind.isEvent {
                guard events.insert(node.kind).inserted else { throw fail("duplicate \(node.kind.rawValue) event") }
            }
            if node.kind == .wait { timers += 1 }
            try validate(node, on: id, in: entities, shots: shots, assets: assets)
        }
        guard timers <= Self.maximumTimers else { throw fail("at most \(Self.maximumTimers) timers per component") }
        var inputs = [String: Int]()
        for node in nodes {
            for target in [node.next, node.otherwise].compactMap({ $0 }) {
                guard let destination = table[target], !destination.kind.isEvent else {
                    throw fail("\(node.id) must link to an existing non-event node, got '\(target)'")
                }
                inputs[target, default: 0] += 1
            }
        }
        // Removing each root and its outgoing wires exposes any disconnected
        // islands and cycles, including a loop through a delayed continuation.
        var ready = nodes.filter { inputs[$0.id] == nil }
        guard ready.allSatisfy({ $0.kind.isEvent }) else { throw fail("every node must be reachable from an event") }
        var visited = 0
        while let node = ready.popLast() {
            visited += 1
            for target in [node.next, node.otherwise].compactMap({ $0 }) {
                inputs[target]! -= 1
                if inputs[target] == 0 { ready.append(table[target]!) }
            }
        }
        guard visited == nodes.count else { throw fail("cycle in node connections") }
    }

    private func validate(_ node: LogicNode, on owner: String, in entities: [String: Entity],
                          shots: [String: Cutscene], assets: Assets) throws {
        func fail(_ reason: String) -> SceneError { .invalidEntity(owner, reason: "logic \(name) / \(node.id): \(reason)") }
        let branch = node.kind == .branch, write = node.kind == .set, timer = node.kind == .wait
        guard branch || (node.otherwise == nil && node.comparison == nil),
              !branch || node.next != nil || node.otherwise != nil,
              (branch || write) == (node.variable != nil),
              (node.kind == .action) == (node.action != nil),
              !(node.kind.isEvent || timer) || node.next != nil else {
            throw fail("invalid fields or missing output for \(node.kind.rawValue)")
        }
        if let action = node.action { try action.validate(in: entities, shots: shots, assets: assets) }
        guard branch || write || timer else {
            guard node.value == nil, node.source == nil else { throw fail("unexpected value or source") }
            return
        }
        guard (node.value == nil) != (node.source == nil),
              let operand = node.value ?? node.source.flatMap({ parameters[$0] ?? locals[$0] }), operand.valid else {
            throw fail("choose one literal value or an existing source")
        }
        if timer {
            guard case .integer(let ticks) = operand, (1...216000).contains(ticks),
                  node.source.map({ parameters[$0] != nil }) ?? true else {
                throw fail("wait needs an integer literal or parameter of 1...216000 ticks")
            }
        } else if let key = node.variable {
            guard let initial = locals[key] ?? parameters[key], !write || locals[key] != nil else {
                throw fail("unknown variable or write to a read-only input '\(key)'")
            }
            guard initial.typeName == operand.typeName else { throw fail("\(key) needs a \(initial.typeName) value") }
            if let comparison = node.comparison, comparison != .equal {
                guard case .integer = initial else { throw fail("ordered comparison needs integers") }
            }
        }
    }
}
