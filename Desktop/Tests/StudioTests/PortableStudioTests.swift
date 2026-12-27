import Foundation
import XCTest
import Meridian
@testable import Studio

final class PortableStudioTests: XCTestCase {
    private func scratch(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    func testProjectOpenEditSaveReopenAndPortableSaveAs() throws {
        try scratch { directory in
            let game = Game(terrain: false)
            game.camera = Camera(position: D3(0, 0, 5))
            try game.upsert(Entity(id: "fixture", position: .zero))
            try game.setCutscene(Cutscene(duration: 90, cameras: [CameraKey(tick: 0, position: game.camera.position)]), named: "Intro")
            try game.playCutscene("Intro", at: 12)
            let folder = directory.appendingPathComponent("Author project", isDirectory: true)
            let project = try GameProject.create(at: folder, manifest: .init(name: "Portable", folders: ["scenes": "Levels"]),
                                                 initial: game)
            let bytes = try Data(contentsOf: project.manifestURL)
            let doc = try StudioDocument(opening: project.root)
            XCTAssertEqual(doc.file?.standardizedFileURL, project.sceneURL.standardizedFileURL)
            XCTAssertEqual(doc.opening?.tick, 12)
            XCTAssertNil(doc.game.playback)
            XCTAssertFalse(doc.dirty)
            try doc.set("position", values: [2, 3, -1])
            try doc.set("rotation", values: [0.25, 0.5, -0.25])
            try doc.set("scale", values: [0.5, 1.5, 2])
            try doc.assign(material: "gold")
            try doc.set("color", values: [0.5, 0.25, 1])
            try doc.set("roughness", values: [0.7])
            try doc.set("metallic", values: [0])
            XCTAssertTrue(doc.dirty)
            try doc.save()
            XCTAssertFalse(doc.dirty)
            try doc.undo()
            XCTAssertTrue(doc.dirty)
            XCTAssertEqual(doc.game.appearance(of: try XCTUnwrap(doc.selected)).metallic, 1)
            try doc.undo(redo: true)
            XCTAssertFalse(doc.dirty)

            let native = Game(terrain: false)
            try native.openScene(at: project.manifestURL)
            XCTAssertEqual(native.playback?.name, "Intro")
            XCTAssertEqual(native.playback?.tick, 12)
            let item = try XCTUnwrap(native.entities["fixture"])
            XCTAssertEqual(item.position, D3(2, 3, -1))
            XCTAssertEqual(item.scale, V3(0.5, 1.5, 2))
            XCTAssertEqual(item.yaw, 0.25)
            XCTAssertEqual(item.pitch, 0.5)
            XCTAssertEqual(item.roll, -0.25)
            XCTAssertEqual(item.visualMaterial, "gold")
            XCTAssertEqual(item.color, V3(0.5, 0.25, 1))
            XCTAssertEqual(native.appearance(of: item).roughness, 0.7)
            XCTAssertEqual(native.appearance(of: item).metallic, 0)
            XCTAssertEqual(try Data(contentsOf: project.manifestURL), bytes)

            let nested = try StudioDocument(opening: project.sceneURL)
            let url = try project.resolve("@models/triangle.obj")
            let obj = "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n"
            try Data(obj.utf8).write(to: url)
            let path = try project.manifest.expand("@models/triangle.obj")
            try nested.insertAsset(path)
            try nested.save()
            let opened = try StudioDocument(opening: project.manifestURL)
            XCTAssertEqual(opened.game.entities["triangle"]?.mesh, "triangle")
            let copy = directory.appendingPathComponent("Detached/test.scene.json")
            try opened.save(to: copy)
            let detached = try StudioDocument(opening: copy)
            XCTAssertNotNil(detached.game.mesh("triangle"))
            XCTAssertEqual(detached.game.meridianAssets["triangle"]?.path, path)
            XCTAssertEqual(try Data(contentsOf: copy.deletingLastPathComponent().appendingPathComponent(path)), Data(obj.utf8))
            XCTAssertThrowsError(try detached.save(to: project.manifestURL))
            XCTAssertThrowsError(try detached.save(to: project.sceneURL))
            XCTAssertEqual(try Data(contentsOf: project.manifestURL), bytes)
        }
    }

    func testTreePickingAndRejectedEditsLeaveHistoryIntact() throws {
        let doc = try StudioDocument()
        doc.eye = Camera(position: D3(0, 0, 5))
        try doc.add(mesh: "cube", name: "Parent")
        try doc.add(mesh: "sphere", name: "Child")
        try doc.set("position", values: [0, 0, 2])
        try doc.reparent(to: "Parent")
        XCTAssertEqual(doc.selected?.parent, "Parent")
        XCTAssertEqual(doc.game.worldEntity("Child")?.position, D3(0, 0, 2))
        let workspace = Workspace(doc)
        workspace.refreshTree()
        XCTAssertEqual(workspace.tree.map(\.id), ["Parent", "Child"])
        XCTAssertEqual(workspace.tree.map(\.depth), [0, 1])
        doc.pick(V2(0.5, 0.5), aspect: 1)
        XCTAssertEqual(doc.selection, "Child")
        doc.selection = "Parent"
        let stable = doc.version
        XCTAssertThrowsError(try doc.reparent(to: "Child"))
        XCTAssertThrowsError(try doc.set("roughness", values: [2]))
        XCTAssertEqual(doc.version, stable)
        try doc.edit { try $0.setCollection(SceneCollection(name: "Reference", entities: ["Child"], locked: true)) }
        doc.pick(V2(0.5, 0.5), aspect: 1)
        XCTAssertEqual(doc.selection, "Parent")
        XCTAssertThrowsError(try doc.delete())
        try doc.undo()
        doc.selection = "Child"
        try doc.set("position", values: [0, 0, 3], dragging: true)
        try doc.set("position", values: [0, 0, 4], dragging: true)
        doc.finishDrag()
        try doc.undo()
        XCTAssertEqual(doc.selected?.position, D3(0, 0, 2))
        try doc.duplicate(as: "Twin")
        XCTAssertFalse(doc.canRedo)
        XCTAssertEqual(doc.selection, "Twin")
        try doc.delete()
        XCTAssertNil(doc.game.entities["Twin"])
        try doc.undo()
        XCTAssertEqual(doc.selection, "Twin")
    }

    func testPropertyKeysScrubPreviewAndIsolatedPlay() throws {
        try scratch { folder in
            let doc = try StudioDocument()
            doc.eye = Camera(position: D3(0, 0, 5))
            try doc.add(mesh: "cube", name: "Marker")
            try doc.newSequence("Take")
            try doc.key("position")
            try doc.seek(60)
            try doc.set("position", values: [4, 0, 0])
            try doc.set("roughness", values: [0.25])
            try doc.seek(30)
            XCTAssertEqual(doc.displayed.presentedEntity("Marker")?.position.x, 2)
            XCTAssertEqual(doc.selected?.position, D3.zero)
            try doc.key("position")
            XCTAssertEqual(doc.keyTimes("position"), [0, 30, 60])
            try doc.key("position", remove: true)
            XCTAssertEqual(doc.keyTimes("position"), [0, 60])
            try doc.undo()
            XCTAssertEqual(doc.keyTimes("position"), [0, 30, 60])
            try doc.undo(redo: true)
            let authored = try doc.game.save()
            try doc.togglePreview()
            try doc.step(Input(), ticks: 30)
            XCTAssertEqual(doc.tick, 60)
            XCTAssertEqual(doc.displayed.presentedEntity("Marker")?.position.x, 4)
            doc.stop()
            try doc.play()
            XCTAssertTrue(doc.playing)
            try doc.step(Input(move: V3(0, 0, 2)), ticks: 3)
            XCTAssertGreaterThan(doc.displayed.tick, doc.game.tick)
            XCTAssertThrowsError(try doc.set("scale", values: [1, 1, 2]))
            doc.stop()
            XCTAssertEqual(try doc.game.save(), authored)
            let url = folder.appendingPathComponent("take.scene.json")
            try doc.save(to: url)
            let other = try StudioDocument(opening: url)
            XCTAssertNil(other.game.playback)
            try other.choose("Take")
            try other.seek(30)
            XCTAssertEqual(other.displayed.presentedEntity("Marker")?.position.x, 2)
            XCTAssertEqual(other.shown?.roughness, 0.25)
            XCTAssertFalse(other.dirty)
        }
    }

    func testExternalChangesAndFailedOpenPreserveUnsavedWork() throws {
        try scratch { folder in
            let editor = try Workspace(StudioDocument())
            let url = folder.appendingPathComponent("draft.scene.json")
            try editor.request(.add("cube"))
            try editor.doc.save(to: url)
            try editor.request(.add("sphere"))
            let revision = editor.doc.version
            let external = Data("external change".utf8)
            try external.write(to: url)
            XCTAssertThrowsError(try editor.request(.save))
            XCTAssertEqual(try Data(contentsOf: url), external)
            try editor.request(.quit)
            XCTAssertFalse(editor.quitting)
            XCTAssertEqual(editor.prompt?.command, .confirm)
            editor.cancel()
            try editor.request(.open, file: url)
            editor.prompt?.type("DISCARD")
            XCTAssertThrowsError(try editor.submit())
            XCTAssertEqual(editor.doc.version, revision)
            XCTAssertTrue(editor.doc.dirty)
            XCTAssertEqual(editor.doc.game.entities.count, 2)
        }
    }

    func testInspectorClickDragAndScaledViewport() throws {
        let editor = try Workspace(StudioDocument())
        try editor.request(.add("cube"))
        let controls = StudioControls(editor, pixels: V2(2160, 1440))
        try editor.request(.frame)
        let view = controls.canvas.view
        let center = view.origin + view.size / 2
        editor.doc.selection = nil
        try controls.click(1, at: center, count: 1)
        XCTAssertEqual(editor.doc.selection, "Cube")
        let hit = try XCTUnwrap(controls.canvas.hits.first { $0.1 == .value("roughness", 0) })
        let p = hit.0.origin + hit.0.size / 2
        try controls.click(1, at: p, count: 1)
        try controls.endClick()
        editor.prompt?.type("0.4")
        try editor.submit()
        try controls.click(1, at: p, count: 1)
        try controls.move(to: p + V2(20, 0), by: V2(20, 0), fine: false)
        try controls.endClick()
        XCTAssertEqual(try XCTUnwrap(editor.doc.selected).roughness, 0.5, accuracy: 1e-5)
        try editor.request(.undo)
        XCTAssertEqual(editor.doc.selected?.roughness, 0.4)
        XCTAssertFalse(controls.canvas.hud.strokes.isEmpty)
    }

    func testDisplayFreeEntryPoint() throws {
        XCTAssertThrowsError(try LaunchOptions(["--smoke"]))
        XCTAssertThrowsError(try LaunchOptions(["--scene", "a", "--project", "b"]))
        try verify(nil)
    }

    func testPositionHandleDragAndScrubUseTheDrawnRectangles() throws {
        let doc = try StudioDocument()
        doc.eye = Camera(position: D3(0, 0, 5))
        try doc.add(mesh: "cube", name: "Target")
        try doc.newSequence("Move")
        try doc.key("position")
        let editor = Workspace(doc)
        let input = StudioControls(editor, pixels: V2(1440, 900))
        let ruler = input.canvas.ruler
        try input.click(1, at: ruler.origin + ruler.size / 2, count: 1)
        try input.endClick()
        XCTAssertEqual(doc.tick, 180)
        let x = try XCTUnwrap(input.canvas.handles.first { $0.axis == 0 })
        let offset = V2(36, 0)
        try input.click(1, at: x.end, count: 1)
        try input.move(to: x.end + offset, by: offset, fine: false)
        try input.endClick()
        XCTAssertEqual(doc.keyTimes("position"), [0, 180])
        XCTAssertEqual(try XCTUnwrap(doc.shown).position.x, Double(x.unitsPerPixel.x * 36), accuracy: 1e-6)
        XCTAssertEqual(doc.selected?.position, .zero)
        try doc.undo()
        XCTAssertEqual(doc.keyTimes("position"), [0])
    }
}
