import Foundation

extension Game {
    public func validateQuest(_ document: QuestDefinition) throws {
        let authored = Mission(title: document.title, steps: document.steps, quest: document.quest)
        try authored.validate(in: entities, cutscenes: cutscenes)
    }
}

extension Mission {
    /// Legacy documents have neither named states nor a journal. For quests
    /// re-derive every item and transition from the journal before installation.
    func validateQuest() throws {
        func fail(_ reason: String) -> SceneError { .invalidSnapshot(reason: "Quest: \(reason)") }
        guard let quest else {
            guard progress == nil, !steps.contains(where: { $0.state != nil }) else {
                throw fail("named states and progress require a quest")
            }
            return
        }
        func name(_ name: String) -> Bool {
            !name.isEmpty && name.utf8.count <= 64 && name.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }
        }
        func text(_ text: String) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= 512
        }
        let items = Set(quest.items)
        guard name(quest.project), quest.version > 0, items.count == quest.items.count,
              items.count <= 64, items.allSatisfy(name) else {
            throw fail("use a project ID, positive version and up to 64 unique item IDs (1...64 letters, digits, - or _)")
        }
        func check(_ exchange: QuestItems?, at id: String) throws {
            guard let exchange else { return }
            for counts in [exchange.needs, exchange.take, exchange.give] {
                for (item, amount) in counts ?? [:] {
                    guard items.contains(item), (1...999).contains(amount) else {
                        throw fail("\(id) references undeclared item or invalid count \(item) × \(amount)")
                    }
                }
            }
        }
        var states: [String: QuestState] = [:]
        for (i, step) in steps.enumerated() {
            guard let state = step.state, name(state.id), state.id != "end", states[state.id] == nil
            else { throw fail("steps[\(i)] needs a unique state ID other than end") }
            let choices = state.choices ?? []
            guard state.choices?.isEmpty != true, state.speaker.map(text) != false, state.line.map(text) != false,
                  state.speaker == nil || state.line != nil,
                  (state.next != nil) == choices.isEmpty, choices.count <= 8,
                  !step.automatic || choices.isEmpty,
                  Set(choices.map(\.id)).count == choices.count
            else { throw fail("\(state.id) needs valid dialogue and either next or 1...8 distinct manual choices") }
            try check(state.items, at: state.id)
            for choice in choices {
                guard name(choice.id), text(choice.text) else { throw fail("invalid choice at \(state.id)") }
                try check(choice.items, at: "\(state.id).\(choice.id)")
            }
            states[state.id] = state
        }
        var visiting = Set<String>(), visited = Set<String>()
        func visit(_ id: String) throws {
            if id == "end" || visited.contains(id) { return }
            guard let state = states[id] else { throw fail("missing state \(id)") }
            guard visiting.insert(id).inserted else { throw fail("cycle through \(id) would repeat objective effects") }
            if let next = state.next { try visit(next) }
            for choice in state.choices ?? [] { try visit(choice.next) }
            visiting.remove(id)
            visited.insert(id)
        }
        try visit(quest.entry)
        if let id = states.keys.sorted().first(where: { !visited.contains($0) }) {
            throw fail("state \(id) is unreachable from \(quest.entry)")
        }

        // A structurally reachable ticket gate can still be impossible after a
        // purchase. Explore each distinct (state, bag) once, including joins.
        var seen: [String: Set<[String: Int]>] = [:]
        var pending = [QuestProgress(quest)]
        var combinations = 0
        while let path = pending.popLast() {
            guard let id = path.state, let state = states[id],
                  seen[id, default: []].insert(path.inventory).inserted else { continue }
            combinations += 1
            guard combinations <= 4096 else { throw fail("more than 4096 state/inventory combinations") }
            let actions: [String?] = state.choices?.map { Optional($0.id) } ?? [nil]
            var possible = false
            for action in actions {
                var next = path
                if state.advance(&next, choice: action) {
                    possible = true
                    if next.state != nil { pending.append(next) }
                }
            }
            guard possible else { throw fail("no affordable route out of \(id) on a reachable path") }
        }
        if let id = states.keys.sorted().first(where: { seen[$0] == nil }) {
            throw fail("item requirements make \(id) unreachable")
        }
        guard let progress, progress.history.count == completedCount, completedCount <= steps.count else {
            throw fail("missing or inconsistent history")
        }
        var rebuilt = QuestProgress(quest)
        for visit in progress.history {
            guard let state = states[visit.state], state.advance(&rebuilt, choice: visit.choice)
            else { throw fail("invalid saved transition at \(visit.state)") }
        }
        guard progress == rebuilt else { throw fail("saved state or inventory differs from its history") }
    }
}
