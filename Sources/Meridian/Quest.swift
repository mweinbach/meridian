import Foundation

/// The project ID travels with a bundle. Bump version when changing what saved
/// choices mean. Scene filenames and installation paths are deliberately absent.
public struct Quest: Codable, Equatable, Sendable {
    public var project: String
    public var version: Int
    public var entry: String
    public var items: [String]

    public init(project: String, version: Int, entry: String, items: [String] = []) {
        self.project = project
        self.version = version
        self.entry = entry
        self.items = items
    }
}

/// The editable document, independent of the player's current run.
public struct QuestDefinition: Codable, Equatable, Sendable {
    public var title: String
    public var quest: Quest
    public var steps: [MissionStep]

    public init(title: String, quest: Quest, steps: [MissionStep]) {
        self.title = title
        self.quest = quest
        self.steps = steps
    }
}

/// Predicates read the pre-transaction inventory. Costs and rewards commit
/// together, so an objective cannot pay for itself with its own reward.
public struct QuestItems: Codable, Equatable, Sendable {
    public var needs, take, give: [String: Int]?

    public init(needs: [String: Int]? = nil, take: [String: Int]? = nil, give: [String: Int]? = nil) {
        self.needs = needs
        self.take = take
        self.give = give
    }

    func applying(to inventory: [String: Int]) -> [String: Int]? {
        var result = inventory
        for (item, count) in needs ?? [:] where inventory[item, default: 0] < count { return nil }
        for (item, count) in take ?? [:] {
            let amount = inventory[item, default: 0] - count
            guard amount >= 0 else { return nil }
            result[item] = amount > 0 ? amount : nil
        }
        for (item, count) in give ?? [:] {
            let amount = result[item, default: 0] + count
            guard amount <= 999 else { return nil }
            result[item] = amount
        }
        return result
    }
}

public struct QuestChoice: Codable, Equatable, Sendable {
    public var id, text, next: String
    public var items: QuestItems?

    public init(id: String, text: String, next: String, items: QuestItems? = nil) {
        self.id = id
        self.text = text
        self.next = next
        self.items = items
    }
}

/// Exactly one outgoing next (including "end") or an ordered list of choices.
public struct QuestState: Codable, Equatable, Sendable {
    public var id: String
    public var speaker, line, next: String?
    public var choices: [QuestChoice]?
    public var items: QuestItems?

    public init(_ id: String, speaker: String? = nil, line: String? = nil, next: String? = nil,
                choices: [QuestChoice]? = nil, items: QuestItems? = nil) {
        self.id = id
        self.speaker = speaker
        self.line = line
        self.next = next
        self.choices = choices
        self.items = items
    }

    /// A HUD can ask about availability without copying or appending a journal.
    fileprivate func transition(_ progress: QuestProgress, choice: String?) -> (next: String, bag: [String: Int])? {
        guard progress.state == id else { return nil }
        let destination: String
        var inventory = progress.inventory
        if let items {
            guard let after = items.applying(to: inventory) else { return nil }
            inventory = after
        }
        if let choice, let answer = choices?.first(where: { $0.id == choice }) {
            if let items = answer.items {
                guard let after = items.applying(to: inventory) else { return nil }
                inventory = after
            }
            destination = answer.next
        } else if choice == nil, let next {
            destination = next
        } else { return nil }
        return (destination, inventory)
    }

    /// Both the live simulation and saved-history validation use this transition.
    func advance(_ progress: inout QuestProgress, choice: String?) -> Bool {
        guard let result = transition(progress, choice: choice) else { return false }
        progress.history.append(QuestDecision(state: id, choice: choice))
        progress.state = result.next == "end" ? nil : result.next
        progress.inventory = result.bag
        return true
    }
}

/// Address choices by both IDs so a delayed response cannot select a different
/// line with a reused answer ID. A nil choice records an ordinary interaction.
public struct QuestDecision: Codable, Equatable, Sendable {
    public let state: String
    public let choice: String?

    public init(state: String, choice: String?) {
        self.state = state
        self.choice = choice
    }
}

public struct QuestProgress: Codable, Equatable, Sendable {
    public internal(set) var state: String?
    public internal(set) var inventory: [String: Int] = [:]
    public internal(set) var history: [QuestDecision] = []

    init(_ quest: Quest) { state = quest.entry }
}

public struct QuestStatus: Codable, Equatable, Sendable {
    public struct Answer: Codable, Equatable, Sendable {
        public let id, text: String
        public let enabled: Bool
    }

    public let state, speaker, line: String?
    public let choices: [Answer]
    public let inventory: [String: Int]
    public let history: [QuestDecision]
}

extension Mission {
    public var questDefinition: QuestDefinition? {
        quest.map { QuestDefinition(title: title, quest: $0, steps: steps) }
    }

    public var currentIndex: Int? {
        if let progress {
            guard let state = progress.state else { return nil }
            return steps.firstIndex { $0.state?.id == state }
        }
        return steps.indices.contains(completedCount) ? completedCount : nil
    }

    public func completed(_ index: Int) -> Bool {
        guard steps.indices.contains(index) else { return false }
        guard let progress else { return index < completedCount }
        return progress.history.contains { $0.state == steps[index].state?.id }
    }

    func status(inReach: Bool) -> QuestStatus? {
        guard let progress else { return nil }
        let state = current?.state
        let answers = (state?.choices ?? []).map { answer in
            let enabled = inReach && state?.transition(progress, choice: answer.id) != nil
            return QuestStatus.Answer(id: answer.id, text: answer.text, enabled: enabled)
        }
        return QuestStatus(state: progress.state, speaker: state?.speaker, line: state?.line, choices: answers,
                           inventory: progress.inventory, history: progress.history)
    }
}

extension Game {
    public var questStatus: QuestStatus? { missionStatus?.quest }

    @discardableResult public func choose(state: String, choice: String) -> Bool {
        guard playback == nil, mission?.progress?.state == state else { return false }
        return completeObjective(automatic: false, choice: choice)
    }
}
