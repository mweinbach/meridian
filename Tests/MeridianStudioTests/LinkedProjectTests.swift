#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class LinkedProjectTests: XCTestCase {
    @MainActor func testProjectOpenImportSaveConflictAndReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = try GameProject.create(at: root, manifest: .init(name: "Studio", folders: [
            "scenes": "Levels", "textures": "Art/Surfaces"
        ]), initial: Game(terrain: false))
        let editor = try Editor(url: root)
        XCTAssertEqual(editor.document?.path, project.sceneURL.path)
        let file = root.appendingPathComponent("sand.ppm")
        try Data("P3\n1 1\n255\n220 206 190\n".utf8).write(to: file)
        editor.importAsset(file, kind: "texture", assign: false)
        let path = try XCTUnwrap(editor.game.meridianAssets["sand"]?.path)
        XCTAssertTrue(path.hasPrefix("Art/Surfaces/"))
        try editor.writeScene(to: project.sceneURL)
        let second = try Editor(url: project.manifestURL)
        XCTAssertNotNil(second.game.texture("sand"))
        second.create("sweep")
        try second.writeScene(to: project.sceneURL)
        XCTAssertThrowsError(try editor.writeScene(to: project.sceneURL))
        try editor.open(project.sceneURL)
        XCTAssertEqual(editor.game.shapes.values.first?.kind, "sweep")
        XCTAssertThrowsError(try editor.writeScene(to: project.manifestURL))
        XCTAssertEqual(try GameProject(opening: root).manifest, project.manifest)
    }
}
#endif
