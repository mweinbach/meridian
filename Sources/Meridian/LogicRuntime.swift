import Foundation

public struct LogicVisit: Equatable, Codable, Sendable {
    public let tick: Int
    public let owner, node: String
    /// Event that started this path, or the wait that resumed it.
    public let origin: String
    public let kind: LogicNode.Kind
    public let result: String
}

/// Execution state is part of the scene, including the edge latch and the
/// input accepted between fixed steps. The index is derived, never trusted.
public struct LogicComponent: Codable, Equatable, Sendable {
    public let graph: LogicGraph
    public fileprivate(set) var locals: [String: LogicValue]
    public fileprivate(set) var timers: [String: Int] = [:]
    public fileprivate(set) var inside = false
    public fileprivate(set) var interaction = false
    private let index: [String: Int]
    private let starts: [LogicNode.Kind: String]
    let requiresTrigger: Bool

    init(_ graph: LogicGraph) {
        self.graph = graph
        locals = graph.locals
        var ids: [String: Int] = [:], events: [LogicNode.Kind: String] = [:]
        for (i, node) in graph.nodes.enumerated() {
            ids[node.id] = i
            if node.kind.isEvent { events[node.kind] = node.id }
        }
        index = ids
        starts = events
        requiresTrigger = graph.requiresTrigger
    }

    private enum CodingKeys: CodingKey { case graph, locals, timers, inside, interaction }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(LogicGraph.self, forKey: .graph))
        locals = try c.decodeIfPresent([String: LogicValue].self, forKey: .locals) ?? graph.locals
        timers = try c.decodeIfPresent([String: Int].self, forKey: .timers) ?? [:]
        inside = try c.decodeIfPresent(Bool.self, forKey: .inside) ?? false
        interaction = try c.decodeIfPresent(Bool.self, forKey: .interaction) ?? false
    }

    func validate(on id: String, in entities: [String: Entity], shots: [String: Cutscene], assets: Assets) throws {
        try graph.validate(on: id, in: entities, shots: shots, assets: assets)
        guard graph.locals.count == locals.count,
              locals.allSatisfy({ $0.value.valid && $0.value.typeName == graph.locals[$0.key]?.typeName }),
              !inside || graph.requiresTrigger, !interaction || event(.interact) != nil else {
            throw SceneError.invalidEntity(id, reason: "logic state does not match the component")
        }
        for (key, count) in timers {
            guard let i = index[key], graph.nodes[i].kind == .wait,
                  case .integer(let ticks) = operand(graph.nodes[i]), (1...ticks).contains(count) else {
                throw SceneError.invalidEntity(id, reason: "invalid time remaining for logic timer '\(key)'")
            }
        }
    }

    fileprivate func event(_ kind: LogicNode.Kind) -> String? {
        starts[kind]
    }

    private func read(_ name: String) -> LogicValue? { locals[name] ?? graph.parameters[name] }

    private func operand(_ node: LogicNode) -> LogicValue? { node.value ?? node.source.flatMap(read) }

    private func passes(_ node: LogicNode) -> Bool {
        let a = node.variable.flatMap(read), b = operand(node)
        if let comparison = node.comparison, comparison != .equal,
           case .integer(let x) = a, case .integer(let y) = b {
            return comparison == .less ? x < y : x > y
        }
        return a == b
    }

    /// A single output is followed at each step. Timers are one-shot latches
    /// per node, so a tick feeding a wait cannot grow a queue or starve it.
    private mutating func fire(_ start: String?, resumedFrom timer: String? = nil, on id: String, in game: Game) {
        guard let start else { return }
        var cursor: String? = start
        for _ in graph.nodes.indices {
            guard let key = cursor, let i = index[key] else { return }
            let node = graph.nodes[i]
            cursor = node.next
            var result = ""
            switch node.kind {
            case .enter, .exit, .interact, .tick: break
            case .set:
                if let key = node.variable, let value = operand(node) {
                    locals[key] = value
                    result = "\(key) = \(value.label)"
                }
            case .branch:
                let pass = passes(node)
                if !pass { cursor = node.otherwise }
                result = pass ? "true" : "false"
            case .wait:
                if timers[key] != nil { result = "already waiting" }
                else if case .integer(let ticks) = operand(node) {
                    timers[key] = ticks
                    result = "\(ticks) ticks"
                }
                cursor = nil
            case .action:
                if let action = node.action { result = game.performTrigger(action, from: id) }
            }
            game.logicTrace.append(LogicVisit(tick: game.tick, owner: id, node: key, origin: timer ?? start,
                                             kind: node.kind, result: result))
        }
    }

    fileprivate mutating func advance(on id: String, overlapping: Bool, in game: Game) {
        // Finish counting before executing any continuation. A new wait on a
        // later node must never lose its first tick to the same iteration.
        var ready: [(id: String, target: String)] = []
        if !timers.isEmpty {
            for node in graph.nodes where node.kind == .wait {
                guard let remaining = timers[node.id] else { continue }
                timers[node.id] = remaining == 1 ? nil : remaining - 1
                if remaining == 1, let next = node.next { ready.append((node.id, next)) }
            }
        }
        for timer in ready { fire(timer.target, resumedFrom: timer.id, on: id, in: game) }
        if inside != overlapping {
            inside = overlapping
            fire(event(inside ? .enter : .exit), on: id, in: game)
        }
        if interaction {
            interaction = false
            fire(event(.interact), on: id, in: game)
        }
        fire(event(.tick), on: id, in: game)
    }
}

extension Game {
    func validateLogic(_ components: [String: LogicComponent]?, in restored: [String: Entity],
                       shots: [String: Cutscene], assets: Assets) throws {
        guard let components else { return }
        guard components.count <= LogicGraph.maximumGraphs else {
            throw SceneError.invalidSnapshot(reason: "Too many gameplay components")
        }
        for id in components.keys.sorted() {
            try components[id]?.validate(on: id, in: restored, shots: shots, assets: assets)
        }
    }

    /// Replace only after checking the whole candidate. Replacing resets its
    /// private state and continuations. Other instances keep their progress.
    public func setLogic(_ graph: LogicGraph?, on owner: String) throws {
        guard entities[owner] != nil else { throw SceneError.invalidEntity(owner, reason: "missing component owner") }
        if let graph {
            guard logic.count < LogicGraph.maximumGraphs || logic[owner] != nil else {
                throw SceneError.invalidSnapshot(reason: "Use at most \(LogicGraph.maximumGraphs) gameplay components")
            }
            try graph.validate(on: owner, in: entities, shots: cutscenes, assets: assets)
        }
        if logic[owner]?.graph.nodes.contains(where: { $0.action?.slide != nil }) == true ||
            graph?.nodes.contains(where: { $0.action?.slide != nil }) == true { invalidateOcean() }
        if logic[owner]?.graph != graph { worldPager = nil }
        logic[owner] = graph.map(LogicComponent.init)
        logicTrace.removeAll { $0.owner == owner }
    }

    func validateLogicOwner(_ entity: Entity) throws {
        if entity.body?.kind != .trigger, logic[entity.id]?.graph.requiresTrigger == true {
            throw SceneError.invalidEntity(entity.id, reason: "clear its logic crossing and interaction events before removing the trigger body")
        }
        if !entity.canSlide, logic.values.contains(where: { $0.graph.moves(entity.id) }) {
            throw SceneError.invalidEntity(entity.id, reason: "a logic slide needs " + Slide.requirement)
        }
    }

    func logicReferences(_ removed: Set<String>) -> Bool {
        logic.contains { !removed.contains($0.key) && $0.value.graph.references(removed) }
    }

    func acceptLogicInteraction() -> Bool {
        guard !logic.isEmpty else { return false }
        var accepted = false
        for id in playerTriggers where logic[id]?.event(.interact) != nil {
            logic[id]?.interaction = true
            accepted = true
        }
        return accepted
    }

    func advanceLogic(_ overlapping: Set<String>) {
        for id in logic.keys.sorted() {
            guard var component = logic[id] else { continue }
            component.advance(on: id, overlapping: component.requiresTrigger && overlapping.contains(id), in: self)
            logic[id] = component
            if logicTrace.count > 128 { logicTrace.removeFirst(logicTrace.count - 128) }
        }
    }
}
