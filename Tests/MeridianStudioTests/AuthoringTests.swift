#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class AuthoringTests: XCTestCase {
    @MainActor func testProjectRelativeSaveImportAndPortableSaveAs() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let levels = root.appendingPathComponent("Levels", isDirectory: true)
        let copy = root.appendingPathComponent("Copy", isDirectory: true)
        try fm.createDirectory(at: levels, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        try Data("P3\n1 1\n255\n255 50 30\n".utf8).write(to: levels.appendingPathComponent("test.ppm"))
        let source = Game(terrain: false)
        try source.register(SceneAsset(kind: "texture", path: "Levels/test.ppm"), as: "paint", assetRoot: root)
        let document = levels.appendingPathComponent("level.json")
        try source.save().write(to: document)
        let editor = try Editor(url: document)
        let wave = root.appendingPathComponent("signal.wav")
        try GameSound.wave([0.01, 0.01, -0.25, -0.25]).write(to: wave)
        editor.importAsset(wave, kind: "audio", assign: false)
        let relative = try XCTUnwrap(editor.game.meridianAssets["signal"]?.path)
        XCTAssertTrue(relative.hasPrefix("Levels/Assets/"))
        XCTAssertTrue(editor.save())
        XCTAssertFalse(fm.fileExists(atPath: levels.appendingPathComponent("Levels").path))
        XCTAssertEqual(try Editor(url: document).game.sound("signal")?.frames.count, 2)
        let bad = root.appendingPathComponent("corrupt.wav")
        try Data("invalid".utf8).write(to: bad)
        editor.importAsset(bad, kind: "audio", assign: false)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: levels.appendingPathComponent("Assets").path).count, 1)
        let portable = copy.appendingPathComponent("other.json")
        try editor.writeScene(to: portable)
        try fm.removeItem(at: levels)
        let reopened = try Editor(url: portable)
        XCTAssertEqual(reopened.game.sound("signal")?.frames.count, 2)
        XCTAssertNotNil(reopened.game.texture("paint"))
    }

    @MainActor func testRenameUpdatesTriggerAndSlideReferencesWithUndo() throws {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        try editor.game.upsert(Entity(id: "entry", position: .zero, body: Body(kind: .trigger)))
        try editor.game.upsert(Entity(id: "door", position: D3(0, 1, -2), body: Body(kind: .kinematic)))
        let move = Slide(target: "door", to: D3(0, 4, -2), duration: 60)
        try editor.game.setTrigger(TriggerBinding(enter: TriggerAction(slide: move)), on: "entry")
        editor.rename("door", to: "hatch")
        XCTAssertEqual(editor.game.triggers["entry"]?.enter?.slide?.target, "hatch")
        editor.rename("entry", to: "sensor")
        XCTAssertNil(editor.game.triggers["entry"])
        XCTAssertEqual(editor.game.triggers["sensor"]?.enter?.slide?.target, "hatch")
        editor.undo()
        editor.undo()
        XCTAssertEqual(editor.game.triggers["entry"]?.enter?.slide, move)
    }

    @MainActor func testClothCreationPlayAndUndo() throws {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        editor.create("cloth")
        let banner = try XCTUnwrap(editor.entity)
        XCTAssertEqual(banner.cloth, ClothSettings())
        XCTAssertEqual(editor.game.shapes[banner.mesh]?.kind, "plane")
        editor.togglePlay()
        editor.game.step(ticks: 6)
        editor.togglePlay()
        XCTAssertEqual(editor.game.entities[banner.id], banner)
        editor.undo()
        XCTAssertNil(editor.game.entities[banner.id])
        editor.redo()
        XCTAssertEqual(editor.game.entities[banner.id], banner)
    }

    func testFlattenUsesFirstHeightAndDoesNotBridgeOffTerrain() {
        var brush = TerrainBrush()
        brush.action = .flatten
        brush.radius = 10
        var stroke = TerrainStroke(brush: brush)
        var edits: [TerrainEdit] = []
        for hit: D3? in [D3(0, 7, 0), D3(1, 5, 0), D3(15, -2, 0), nil, D3(24, 0, 0)] {
            stroke.sample(hit, shift: false) { edits.append($0) }
        }
        XCTAssertEqual(edits.map { $0.center.x }, [0, 4.5, 9, 13.5, 24])
        XCTAssertTrue(edits.allSatisfy { $0.mode == .flatten && $0.value == 7 })
    }

    func testStampSpacingSurvivesCornersAndModifierChanges() {
        var brush = TerrainBrush()
        brush.radius = 10
        var stroke = TerrainStroke(brush: brush)
        var edits: [TerrainEdit] = []
        stroke.sample(.zero, shift: false) { edits.append($0) }
        stroke.sample(D3(3, 0, 0), shift: false) { edits.append($0) }
        stroke.sample(D3(3, 0, 7), shift: true) { edits.append($0) }
        XCTAssertEqual(edits.map(\.center), [.zero, SIMD2(3, 1.5), SIMD2(3, 6)])
        XCTAssertEqual(edits.map(\.value), [brush.height, -brush.height, -brush.height])
    }

    @MainActor func testWholeStrokeUndoAndCancellationPreserveRedo() throws {
        let editor = try Editor(url: nil)
        editor.activate(.sculpt)
        let start = try XCTUnwrap(editor.game.groundHeight(x: 0, z: 0))
        editor.beginStroke()
        editor.paint(at: D3(0, start, 0), shift: false)
        editor.paint(at: D3(12, start, 0), shift: false)
        editor.finishGesture()
        let raised = try XCTUnwrap(editor.game.groundHeight(x: 0, z: 0))
        XCTAssertGreaterThan(raised, start)
        let painted = editor.game.terrainEdits
        editor.undo()
        XCTAssertEqual(editor.game.groundHeight(x: 0, z: 0), start)
        XCTAssertTrue(editor.game.terrainEdits.isEmpty)
        XCTAssertFalse(editor.canUndo)
        editor.beginStroke()
        editor.paint(at: D3(0, start, 0), shift: true)
        editor.finishGesture(cancel: true)
        XCTAssertFalse(editor.dirty)
        editor.redo()
        XCTAssertEqual(editor.game.terrainEdits, painted)
        XCTAssertEqual(editor.game.groundHeight(x: 0, z: 0), raised)
    }

    @MainActor func testPlayDiscardsWallDamageWhileEditImpactRestoresWithHistory() throws {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        editor.addWall()
        let wall = try XCTUnwrap(editor.entity)
        let center = V2(repeating: 0.5)
        editor.testWall()
        let hit = try XCTUnwrap(editor.impact(uv: center, aspect: 1))
        XCTAssertTrue(hit.affected.contains(wall.id))
        XCTAssertGreaterThan(hit.released, 0)
        editor.togglePlay()
        XCTAssertEqual(editor.game.entities, [wall.id: wall])
        let authored = try XCTUnwrap(editor.impact(uv: center, aspect: 1))
        XCTAssertGreaterThan(authored.released, 0)
        let damaged = editor.game.entities
        editor.undo()
        XCTAssertEqual(editor.game.entities, [wall.id: wall])
        editor.redo()
        XCTAssertEqual(editor.game.entities, damaged)
    }
}
#endif
