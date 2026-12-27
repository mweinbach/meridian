import Foundation
import Meridian

extension Catalog {
    static let questCommands: [String: Operation] = [
        "quest": Operation("Author a branching mission, replacing progress only after validating the graph, inventory and scene references.",
                           required: ["title", "project", "version", "entry", "steps"], [
            "title": "mission title", "project": "stable portable project ID, 1...64 ASCII letters, digits, - or _",
            "version": "positive integer save compatibility version", "entry": "starting state ID",
            "items": "up to 64 distinct inventory item IDs", "steps": "missionStep objects each with a named state. Use next or choices, and end to finish"
        ]),
        "questStatus": Operation("Read current dialogue, enabled answers, inventory and decisions. Inspect /mission for the authored graph."),
        "choose": Operation("Answer a dialogue once while in interaction range. Returns missionStatus.", required: ["state", "choice"], [
            "state": "expected active state ID", "choice": "enabled answer ID from questStatus"
        ]),
        "saveProgress": Operation("Atomically save or replace one project and version bound player slot. Leaves the authored scene untouched.",
                                  required: ["slot"], ["slot": "1...48 lowercase letters, digits, - or _"]),
        "loadProgress": Operation("Resume one player slot after loading its matching authored quest. Returns missionStatus.",
                                  required: ["slot"], ["slot": "saved slot name"]),
        "continueQuest": Operation("Enter a fresh set in the same project with matching quest states. Carry choices, inventory and time.",
                                   required: ["path"], ["path": "destination .scene.json with an authored player spawn"])
    ]

    static let questStep = Operation(step.description, required: step.required + ["state"],
                                     step.fields.merging(["state": "named graph node with next or choices"]) { a, _ in a })
    static let questState = Operation("One objective and its outgoing dialogue.", required: ["id"], [
        "id": "unique state ID", "next": "next state ID or end; omit for choices", "speaker": "speaker name",
        "line": "authored line of dialogue", "choices": "1...8 manual answers, each with id, text and next",
        "items": "state item predicates, costs and rewards before the selected answer"
    ])
    static let questChoice = Operation("One explicit reply.", required: ["id", "text", "next"], [
        "id": "answer ID", "text": "authored reply", "next": "state ID or end", "items": "item conditions and effects"
    ])
    static let questItems = Operation("Item IDs mapped to counts of 1...999.", [
        "needs": "require without spending", "take": "consume on success", "give": "award on success"
    ])

    static func decodeQuestState(_ value: JSON) throws -> QuestState {
        func exchange(_ args: Arguments) throws -> QuestItems? {
            guard let object = args.fields["items"] else { return nil }
            return try questItems.decode(object, at: "items") { fields in
                func counts(_ key: String) throws -> [String: Int]? {
                    guard let value = fields.fields[key] else { return nil }
                    guard case .object(let entries) = value else { throw Fault("\(key) must map item IDs to counts") }
                    return try entries.mapValues {
                        guard case .integer(let count) = $0 else { throw Fault("\(key) needs integer counts") }
                        return count
                    }
                }
                return try QuestItems(needs: counts("needs"), take: counts("take"), give: counts("give"))
            }
        }
        return try questState.decode(value, at: "state") { state in
            let answers: [QuestChoice]? = try state.fields["choices"].map { _ in
                try questChoice.decode(state.array("choices"), at: "choices") { answer in
                    try QuestChoice(id: answer.string("id"), text: answer.string("text"), next: answer.string("next"),
                                    items: exchange(answer))
                }
            }
            return try QuestState(state.string("id"), speaker: state.mapName("speaker", keeping: nil),
                                  line: state.mapName("line", keeping: nil), next: state.mapName("next", keeping: nil),
                                  choices: answers, items: exchange(state))
        }
    }
}

extension AgentSession {
    func questOperation(_ op: String, _ args: Arguments) throws -> any Encodable {
        let slots = QuestSlots(root: root)
        switch op {
        case "quest":
            let items: [String] = try args.fields["items"].map { _ in
                try args.array("items").map {
                    guard case .string(let item) = $0 else { throw Fault("items must be an array of item IDs") }
                    return item
                }
            } ?? []
            let quest = try Quest(project: args.string("project"), version: args.integer("version", default: 1),
                                  entry: args.string("entry"), items: items)
            try setMission(args, quest: quest)
        case "questStatus":
            guard let status = game.questStatus else { throw Fault("Open a named quest before reading its dialogue") }
            return status
        case "choose":
            guard try game.choose(state: args.string("state"), choice: args.string("choice")) else {
                throw Fault("Stale, unknown or unavailable answer. Check questStatus and approach the speaker.")
            }
        case "saveProgress":
            let slot = try args.string("slot")
            try slots.save(slot, from: game)
            return ["saved": slot]
        case "loadProgress":
            try slots.load(args.string("slot"), into: game)
            clearSceneHistory()
        case "continueQuest":
            let path = try expanded(args.string("path"))
            let data = try Data(contentsOf: file(path, suffix: ".scene.json"))
            try game.loadContinuingQuest(data, assetRoot: root)
            if let link { self.link = try ProjectLink(link.project, scene: path, disk: data, game: game) }
            clearSceneHistory()
        default: throw Fault("Unknown quest operation \(op)")
        }
        return changed(game.missionStatus)
    }
}
