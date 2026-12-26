#if os(macOS)
import Foundation
import XCTest
import Meridian
@testable import MeridianStudio

final class AssetLibraryStudioTests: XCTestCase {
    @MainActor
    func testBrowserOperationsAreUndoableScenesAndRedoUsesCachedRevision() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Game(terrain: false)
        let file = root.appendingPathComponent("Library.scene.json")
        try library.upsert(Entity(id: "Lamp", position: .zero))
        try library.save().write(to: file)
        let editor = try Editor(url: nil, audioEnabled: false)
        editor.install(Game(terrain: false), url: nil, root: root, name: "Consumer", selection: .world)
        editor.placeLibraryEntity(source: file.lastPathComponent, entity: "Lamp")
        let link = try XCTUnwrap(editor.game.assetLinks["Lamp"])
        XCTAssertEqual(editor.selection, .entity("Lamp"))
        editor.undo()
        XCTAssertTrue(editor.game.assetLinks.isEmpty)
        XCTAssertNil(editor.game.entities["Lamp"])
        editor.redo()
        XCTAssertEqual(editor.game.assetLinks["Lamp"]?.id, link.id)
        editor.rename("Lamp", to: "Lamp A")
        XCTAssertNil(editor.game.assetLinks["Lamp"])
        XCTAssertEqual(editor.game.assetLinks["Lamp A"]?.id, link.id)
        editor.edit("Move") { game in
            var local = try XCTUnwrap(game.entities["Lamp A"])
            local.position = D3(8, 2, 1)
            try game.upsert(local)
        }
        try library.upsert(Entity(id: "Lamp", mesh: "sphere", position: D3(1, 2, 3)))
        try library.save().write(to: file, options: .atomic)
        editor.refreshLibraryEntity("Lamp A")
        XCTAssertEqual(editor.game.entities["Lamp A"]?.mesh, "sphere")
        XCTAssertEqual(editor.game.entities["Lamp A"]?.position, D3(8, 2, 1))
        try FileManager.default.removeItem(at: file)
        editor.undo()
        XCTAssertEqual(editor.game.entities["Lamp A"]?.mesh, "cube")
        editor.redo()
        XCTAssertEqual(editor.game.entities["Lamp A"]?.mesh, "sphere")
        editor.makeLibraryEntityUnique("Lamp A")
        XCTAssertNil(editor.game.assetLinks["Lamp A"])
        editor.undo()
        XCTAssertEqual(editor.game.assetLinks["Lamp A"]?.id, link.id)
        editor.redo()
        XCTAssertTrue(editor.game.assetLinks.isEmpty)
    }
}
#endif
