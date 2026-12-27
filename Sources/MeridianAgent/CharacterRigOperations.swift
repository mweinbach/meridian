import Foundation
import Meridian

private struct ControlReport: Encodable {
    struct Item: Encodable {
        let part: CharacterPart
        let controller, poleName: String?
        let joints: [String]
        let visible, selectable: Bool
        let keys: [Int]
        let mode: CharacterMode?
        let goal: CharacterGoal?

        init(_ group: CharacterGroup, tick: Int) {
            part = group.part
            controller = group.controller
            poleName = group.poleName
            joints = group.joints
            visible = group.visible
            selectable = group.selectable
            keys = group.keys.map(\.tick)
            let key = group.sample(at: Double(tick))
            mode = key?.mode
            goal = key?.goal
        }
    }
    let groups: [Item]
    init(_ groups: [CharacterGroup], tick: Int) { self.groups = groups.map { Item($0, tick: tick) } }
}

extension AgentSession {
    func controlOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        let id = try a.string("entity"), sequence = try a.optionalString("sequence")
        let tick = try a.integer("tick", default: 0)
        let current = try game.characterRig(on: id, sequence: sequence)
        guard tick >= 0, tick <= (sequence.flatMap { game.cutscenes[$0]?.duration } ?? 1_000_000_000) else {
            throw Fault("Control tick is outside the owner's range")
        }
        if op == "controlRig" {
            let action = try a.string("action", default: "inspect")
            guard action == "setup" || a.fields["groups"] == nil else { throw Fault("Only setup takes groups") }
            switch action {
            case "inspect": return ControlReport(current?.groups ?? [], tick: tick)
            case "suggest": return ControlReport(try game.suggestCharacterRig(on: id), tick: tick)
            case "remove":
                try game.removeCharacterRig(on: id, sequence: sequence)
                return changed(ControlReport([], tick: tick))
            case "setup":
                let groups: [CharacterGroup]
                if a.fields["groups"] != nil {
                    groups = try Catalog.poseSchemas["controlMap"]!.decode(a.array("groups"), at: "groups") { args in
                        let part = try args.controlPart()
                        return try CharacterGroup(part, joints: args.strings("joints"), visible: args.bool("visible", default: true),
                                                  selectable: args.bool("selectable", default: true))
                    }
                } else {
                    groups = try game.suggestCharacterRig(on: id).filter { !$0.joints.contains("") }
                }
                let saved = try game.configureCharacterRig(on: id, sequence: sequence, groups: groups)
                return changed(ControlReport(saved.groups, tick: tick))
            default: throw Fault("controlRig action must be inspect, suggest, setup or remove")
            }
        }

        let part = try a.controlPart()
        if op == "removeControlKey" {
            try game.deleteCharacterKey(on: id, sequence: sequence, part: part, at: tick)
            let updated = try game.characterRig(on: id, sequence: sequence)
            return changed(ControlReport(updated?.groups ?? [], tick: tick))
        }
        guard let mode = CharacterMode(rawValue: try a.string("mode")) else { throw Fault("mode must be ik or fk") }
        let key = try game.keyCharacterControl(on: id, sequence: sequence, part: part, at: tick, mode: mode,
                                               target: a.fields["target"]?.vector("target"), pole: a.fields["pole"]?.vector("pole"),
                                               joint: a.optionalString("joint"), rotation: a.fields["rotation"]?.vector("rotation"),
                                               translation: a.fields["translation"]?.vector("translation"))
        return changed(key)
    }
}

private extension Arguments {
    func controlPart() throws -> CharacterPart {
        guard let part = CharacterPart(rawValue: try string("part")) else {
            throw Fault("part must be one of " + CharacterPart.allCases.map(\.rawValue).joined(separator: ", "))
        }
        return part
    }
}
