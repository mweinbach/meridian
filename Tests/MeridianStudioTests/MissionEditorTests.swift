#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class MissionEditorTests: XCTestCase {
    @MainActor func testRenameUndoAndPlayDoNotLoseLoadedScene() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("studio.scene.json")
        let game = Game(terrain: false)
        let source = "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n"
        try Data(source.utf8).write(to: root.appendingPathComponent("flag.obj"))
        try game.register(SceneAsset(kind: "mesh", path: "flag.obj"), as: "flag", assetRoot: root)
        try game.upsert(Entity(id: "mast", mesh: "flag", position: D3(0, 1, -1)))
        try game.upsert(Entity(id: "masthead", position: D3(0, 2, 0), parent: "mast"))
        game.setView(.firstPerson, at: .zero)
        try game.save().write(to: url)
        let editor = try Editor(url: url)
        editor.addObjective("mast")
        editor.rename("mast", to: "Signal")
        XCTAssertEqual(editor.game.entities["masthead"]?.parent, "Signal")
        XCTAssertEqual(editor.game.mission?.current?.target, "Signal")
        editor.undo()
        XCTAssertEqual(editor.game.mission?.current?.target, "mast")
        editor.redo()
        XCTAssertTrue(editor.save())
        editor.testMission()
        XCTAssertTrue(editor.game.interact())
        XCTAssertTrue(editor.game.mission?.finished == true)
        editor.togglePlay()
        XCTAssertFalse(editor.dirty)
        XCTAssertEqual(editor.game.mission?.completedCount, 0)
        try editor.open(url)
        XCTAssertEqual(editor.game.mission?.current?.target, "Signal")
        XCTAssertEqual(editor.game.mesh("flag")?.indices.count, 3)
    }
}
#endif
