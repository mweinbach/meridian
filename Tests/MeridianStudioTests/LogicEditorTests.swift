#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class LogicEditorTests: XCTestCase {
    @MainActor func testApplyAndDetachAreAtomicUndoSteps() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "pad", position: .zero, body: Body(kind: .trigger)))
        editor.install(game, url: nil, root: root, name: "Logic", selection: .entity("pad"))
        let graph = LogicGraph(name: "Entry light", locals: ["lit": .flag(false)], nodes: [
            LogicNode("enter", .enter, next: "on", position: V2(60, 80)),
            LogicNode("on", .set, variable: "lit", value: .flag(true), position: V2(310, 80))
        ])
        XCTAssertTrue(editor.applyLogic(graph, on: "pad"))
        var bad = graph
        bad.nodes[0].next = "dangling"
        XCTAssertFalse(editor.applyLogic(bad, on: "pad"))
        XCTAssertEqual(editor.game.logic["pad"]?.graph, graph)
        editor.undo()
        XCTAssertTrue(editor.game.logic.isEmpty)
        editor.redo()
        XCTAssertEqual(editor.game.logic["pad"]?.graph, graph)
        editor.rename("pad", to: "sensor")
        XCTAssertEqual(editor.game.logic["sensor"]?.graph, graph)
        XCTAssertNil(editor.game.logic["pad"])
        editor.undo()
        XCTAssertNil(editor.game.logic["sensor"])
        XCTAssertEqual(editor.game.logic["pad"]?.graph, graph)
        XCTAssertTrue(editor.applyLogic(nil, on: "pad"))
        editor.undo()
        XCTAssertEqual(editor.game.logic["pad"]?.graph, graph)
    }
}
#endif
