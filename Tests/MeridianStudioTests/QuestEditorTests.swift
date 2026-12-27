#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class QuestEditorTests: XCTestCase {
    @MainActor func testQuestEditRenameUndoRedoAndStoppingPlayRestoreTheAuthoredGraph() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("dock.scene.json")
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "dock", position: D3(0, 1, -1)))
        game.setView(.firstPerson, at: .zero)
        try game.save().write(to: url)
        let editor = try Editor(url: url)
        editor.addObjective("dock")
        let legacy = editor.game.mission
        let choice = QuestChoice(id: "stay", text: "Tomorrow.", next: "end")
        let definition = QuestDefinition(title: "Port", quest: Quest(project: "port", version: 1, entry: "talk"),
                                         steps: [MissionStep(target: "dock", title: "Ask about the ferry",
                                                             state: QuestState("talk", line: "Catch this boat?", choices: [choice]))])
        editor.authorQuest(definition)
        XCTAssertEqual(editor.game.mission?.questDefinition, definition)
        editor.undo()
        XCTAssertEqual(editor.game.mission, legacy)
        editor.redo()
        editor.rename("dock", to: "pier")
        XCTAssertEqual(editor.game.mission?.current?.target, "pier")
        XCTAssertEqual(editor.game.mission?.quest, definition.quest)
        XCTAssertEqual(editor.game.mission?.current?.state, definition.steps[0].state)
        XCTAssertTrue(editor.save())
        editor.testMission()
        XCTAssertTrue(editor.game.choose(state: "talk", choice: "stay"))
        XCTAssertTrue(editor.game.mission?.finished == true)
        editor.togglePlay()
        XCTAssertFalse(editor.dirty)
        XCTAssertEqual(editor.game.questStatus?.state, "talk")
        XCTAssertEqual(editor.game.questStatus?.history.count, 0)
    }
}
#endif
