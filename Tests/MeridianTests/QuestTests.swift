import Foundation
import XCTest
@testable import Meridian

final class QuestTests: XCTestCase {
    // The named order intentionally differs from array order. Pay and work
    // visit different numbers of states on their way to the same checkpoint.
    private func ferry(project: String = "harbor", version: Int = 1, offset: Double = 0) throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(offset, -0.5, 0), scale: V3(30, 1, 30), solid: true))
        for id in ["desk", "cargo", "gate", "deck"] {
            try game.upsert(Entity(id: id, position: D3(offset, 1, -1)))
        }
        game.setView(.firstPerson, at: D3(offset, 0, 0))
        let quest = Quest(project: project, version: version, entry: "start", items: ["coin", "ticket", "stamp"])
        let choices = [
            QuestChoice(id: "pay", text: "One crossing.", next: "board", items: QuestItems(take: ["coin": 1], give: ["ticket": 1])),
            QuestChoice(id: "work", text: "I'll unload.", next: "lift"),
            QuestChoice(id: "reuse", text: "I have a ticket.", next: "board", items: QuestItems(needs: ["ticket": 1]))
        ]
        try game.setMission(title: "Crossing", steps: [
            MissionStep(target: "deck", title: "Find a seat", state: QuestState("seat", next: "end", items: QuestItems(needs: ["stamp": 1]))),
            MissionStep(target: "desk", title: "Collect pay", state: QuestState("start", next: "fare", items: QuestItems(give: ["coin": 1]))),
            MissionStep(target: "desk", title: "Speak to Ada", state: QuestState("fare", speaker: "Ada", line: "Pay or work?", choices: choices)),
            MissionStep(target: "cargo", title: "Lift crate", hide: true,
                        state: QuestState("lift", next: "board", items: QuestItems(give: ["ticket": 1]))),
            MissionStep(target: "gate", title: "Board", hide: true, checkpoint: true,
                        state: QuestState("board", next: "seat", items: QuestItems(take: ["ticket": 1], give: ["stamp": 1])))
        ], quest: quest)
        return game
    }

    func testChoiceIsExplicitAtomicAndBoundToTheCurrentState() throws {
        let game = try ferry()
        XCTAssertEqual(game.mission?.currentIndex, 1)
        XCTAssertTrue(game.interact())
        let before = try game.save()
        XCTAssertFalse(game.interact())
        XCTAssertFalse(game.choose(state: "wrong", choice: "pay"))
        XCTAssertFalse(game.choose(state: "fare", choice: "missing"))
        XCTAssertFalse(game.choose(state: "fare", choice: "reuse"))
        XCTAssertEqual(try game.save(), before)
        XCTAssertEqual(game.questStatus?.speaker, "Ada")
        XCTAssertEqual(game.questStatus?.choices.map(\.enabled), [true, true, false])
        game.setView(.firstPerson, at: D3(15, 0, 0))
        XCTAssertEqual(game.questStatus?.choices.map(\.enabled), [false, false, false])
        XCTAssertFalse(game.choose(state: "fare", choice: "pay"))
        game.setView(.firstPerson, at: .zero)
        XCTAssertTrue(game.choose(state: "fare", choice: "pay"))
        XCTAssertFalse(game.choose(state: "fare", choice: "pay"))
        XCTAssertEqual(game.questStatus?.inventory, ["ticket": 1])
        XCTAssertEqual(game.mission?.current?.target, "gate")
        XCTAssertTrue(game.interact())
        XCTAssertEqual(game.questStatus?.inventory, ["stamp": 1])
        XCTAssertTrue(game.interact())
        XCTAssertFalse(game.interact())
        XCTAssertTrue(game.mission?.finished == true)
        XCTAssertEqual(game.mission?.completedCount, 4)
        XCTAssertFalse(game.mission!.completed(3))
        let copy = Game(terrain: false)
        try copy.load(game.save())
        XCTAssertEqual(copy.questStatus, game.questStatus)
        XCTAssertTrue(copy.restartMission())
        XCTAssertEqual(copy.questStatus?.inventory, [:])
        XCTAssertEqual(copy.questStatus?.state, "start")
        XCTAssertNil(copy.entities["gate"]?.hidden)
    }

    func testLegacyDocumentsHaveNoQuestFieldsAndKeepTheirLinearCheckpoint() throws {
        let game = try ferry()
        let steps = [MissionStep(target: "desk", title: "Visit", checkpoint: true),
                     MissionStep(target: "gate", title: "Leave")]
        try game.setMission(title: "Port", steps: steps)
        XCTAssertTrue(game.interact())
        let bytes = try game.save()
        let scene = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let mission = try XCTUnwrap(scene["mission"] as? [String: Any])
        let values = try XCTUnwrap(mission["steps"] as? [[String: Any]])
        XCTAssertNil(mission["quest"])
        XCTAssertNil(mission["progress"])
        XCTAssertTrue(values.allSatisfy { $0["state"] == nil })
        let copy = Game(terrain: false)
        try copy.load(bytes)
        XCTAssertEqual(copy.mission?.current, steps[1])
        XCTAssertTrue(copy.respawn())
        XCTAssertTrue(copy.interact())
        XCTAssertTrue(copy.mission?.finished == true)
        XCTAssertNil(copy.questStatus)
    }

    func testAutomaticEntryAndRepeatedSceneReadsNeverPayTheSameWageAgain() throws {
        let game = try ferry()
        var authored = try XCTUnwrap(game.mission?.questDefinition)
        authored.steps[1].automatic = true
        try game.setQuest(authored)
        game.step(ticks: 120)
        let expected = game.questStatus
        XCTAssertEqual(expected?.history.count, 1)
        XCTAssertEqual(expected?.inventory, ["coin": 1])
        for _ in 0..<3 {
            try game.load(game.save())
            game.step(ticks: 60)
            XCTAssertEqual(game.questStatus, expected)
            XCTAssertFalse(game.interact())
            XCTAssertEqual(game.mission?.completedCount, 1)
        }
    }

    func testValidationRejectsDanglingUnreachableCyclicAndBlockedRoutesBeforeReplacingRun() throws {
        let game = try ferry()
        XCTAssertTrue(game.interact())
        let initial = try game.save()
        let authored = try XCTUnwrap(game.mission?.questDefinition)
        func reject(_ edit: (inout QuestDefinition) -> Void) throws {
            var invalid = authored
            edit(&invalid)
            XCTAssertThrowsError(try game.setQuest(invalid))
            XCTAssertEqual(try game.save(), initial)
        }
        try reject { $0.quest.entry = "missing" }
        try reject { $0.steps[2].state?.choices?[0].next = "nowhere" }
        try reject { $0.steps[2].state?.choices?[1].next = "end" }
        try reject { $0.steps[0].state?.next = "start" }
        try reject { $0.steps[0].state?.id = "fare" }
        try reject { $0.steps[2].automatic = true }
        try reject { $0.steps[2].state?.items = QuestItems(needs: ["unlisted": 1]) }
        try reject { $0.steps[4].state?.items = QuestItems(take: ["ticket": 2]) }
        try reject { $0.steps[0].target = "missing" }
        try reject { $0.steps[1].cutscene = "missing" }
        try reject { $0.steps[4].state?.items = QuestItems(give: ["stamp": Int.max]) }
    }

    func testFixedTickDecisionReplaySurvivesAnInFlightSnapshot() throws {
        let game = try ferry()
        let track = GameReplay(duration: 6, keys: [
            .init(tick: 0, action: .interact),
            .init(tick: 1, decision: .init(state: "fare", choice: "work")),
            .init(tick: 2, decision: .init(state: "fare", choice: "pay")),
            .init(tick: 3, action: .interact), .init(tick: 4, action: .interact), .init(tick: 5, action: .interact)
        ])
        try game.playReplay(track)
        game.step(ticks: 2)
        XCTAssertEqual(game.questStatus?.state, "lift")
        let copy = Game(terrain: false)
        try copy.load(game.save())
        game.step(ticks: 4)
        copy.step(ticks: 4)
        XCTAssertEqual(try game.save(), try copy.save())
        XCTAssertTrue(copy.mission?.finished == true)
        XCTAssertEqual(copy.questStatus?.inventory, ["coin": 1, "stamp": 1])
        XCTAssertEqual(copy.questStatus?.history.count, 5)
        XCTAssertNil(copy.replay)
        XCTAssertTrue(copy.restartMission())
        try copy.playReplay(track)
        copy.step(ticks: 6)
        XCTAssertEqual(copy.questStatus, game.questStatus)
    }

    func testTravelPreservesBagAndJournalAndRebindsTheCheckpointWithoutReplayingGifts() throws {
        let game = try ferry()
        let otherSet = try ferry(offset: 40)
        let destination = try otherSet.save()
        XCTAssertTrue(game.interact())
        XCTAssertTrue(game.choose(state: "fare", choice: "work"))
        XCTAssertTrue(game.interact())
        game.step(ticks: 6)
        let previous = try game.save()
        XCTAssertThrowsError(try game.loadContinuingQuest(ferry(project: "foreign").save()))
        XCTAssertEqual(try game.save(), previous)
        try game.loadContinuingQuest(destination)
        XCTAssertEqual(game.entities["cargo"]?.hidden, true)
        XCTAssertEqual(game.questStatus?.inventory, ["coin": 1, "ticket": 1])
        XCTAssertEqual(game.mission?.elapsedTicks, 6)
        XCTAssertTrue(game.interact())
        let receipt = game.questStatus
        try game.loadContinuingQuest(destination)
        try game.loadContinuingQuest(destination)
        XCTAssertEqual(game.questStatus, receipt)
        XCTAssertTrue(game.respawn())
        XCTAssertEqual(game.player?.feet.x, 40)
        let copy = Game()
        try copy.load(game.save())
        XCTAssertEqual(copy.questStatus, receipt)
        XCTAssertTrue(copy.restartMission())
        XCTAssertNil(copy.entities["cargo"]?.hidden)
        XCTAssertNil(copy.entities["gate"]?.hidden)
        XCTAssertTrue(copy.questStatus?.inventory.isEmpty == true)
    }

    func testSlotCheckpointResumeIsIdempotentAndCleanReplayRetainsItsAuthoredStart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let slots = QuestSlots(root: folder)
        let game = try ferry()
        let opening = try game.save()
        XCTAssertTrue(game.interact())
        XCTAssertTrue(game.choose(state: "fare", choice: "pay"))
        game.setView(.firstPerson, at: D3(1, 0, 0))
        XCTAssertTrue(game.interact())
        let checkpoint = try game.save()
        try slots.save("pier", from: game)
        XCTAssertTrue(game.interact())
        try slots.save("deck", from: game)
        let reopened = Game(terrain: false)
        try reopened.load(opening)
        try reopened.markLevelStart()
        for _ in 0..<2 {
            try slots.load("pier", into: reopened)
            XCTAssertEqual(try reopened.save(), checkpoint)
            reopened.setView(.firstPerson, at: .zero)
            XCTAssertTrue(reopened.respawn())
            XCTAssertEqual(reopened.player?.feet, D3(1, 0, 0))
            XCTAssertEqual(reopened.questStatus?.inventory, ["stamp": 1])
            XCTAssertFalse(reopened.choose(state: "fare", choice: "pay"))
        }
        try slots.load("deck", into: reopened)
        XCTAssertTrue(reopened.mission?.finished == true)
        XCTAssertTrue(reopened.playAgain())
        XCTAssertEqual(try reopened.save(), opening)
        XCTAssertEqual(reopened.questStatus?.inventory, [:])
        XCTAssertTrue(reopened.interact())
        XCTAssertTrue(reopened.choose(state: "fare", choice: "work"))
    }

    func testInterruptedAndIncompatibleSlotCannotReplaceTheLiveGame() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try ferry()
        let slots = QuestSlots(root: folder)
        XCTAssertThrowsError(try slots.save("../outside", from: game))
        let binding = try XCTUnwrap(game.mission?.quest)
        let file = try slots.url(for: "dock", in: binding)
        XCTAssertTrue(game.interact())
        try slots.save("dock", from: game)
        let valid = try Data(contentsOf: file)
        let camera = game.camera
        game.camera.pitch = .nan
        XCTAssertThrowsError(try slots.save("dock", from: game))
        XCTAssertEqual(try Data(contentsOf: file), valid)
        game.camera = camera
        let partial = valid.prefix(valid.count / 2)
        // An interrupted replacement leaves an unpublished sibling. The
        // loader only reads the exact committed record, never that sibling.
        try partial.write(to: file.appendingPathExtension("tmp"))
        XCTAssertTrue(game.choose(state: "fare", choice: "pay"))
        try slots.load("dock", into: game)
        XCTAssertEqual(game.questStatus?.inventory, ["coin": 1])
        let live = try game.save()
        try partial.write(to: file)
        XCTAssertThrowsError(try slots.load("dock", into: game))
        XCTAssertEqual(try game.save(), live)
        try valid.write(to: file)
        for foreign in [try ferry(project: "foreign"), try ferry(version: 2)] {
            let before = try foreign.save()
            let mismatched = try slots.url(for: "dock", in: XCTUnwrap(foreign.mission?.quest))
            try FileManager.default.createDirectory(at: mismatched.deletingLastPathComponent(), withIntermediateDirectories: true)
            try valid.write(to: mismatched)
            XCTAssertThrowsError(try slots.load("dock", into: foreign))
            XCTAssertEqual(try foreign.save(), before)
        }
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        var scene = try XCTUnwrap(record["scene"] as? [String: Any])
        var mission = try XCTUnwrap(scene["mission"] as? [String: Any])
        var run = try XCTUnwrap(mission["progress"] as? [String: Any])
        run["inventory"] = ["ticket": 900]
        mission["progress"] = run
        scene["mission"] = mission
        record["scene"] = scene
        try JSONSerialization.data(withJSONObject: record).write(to: file)
        XCTAssertThrowsError(try slots.load("dock", into: game))
        XCTAssertEqual(try game.save(), live)
    }
}
