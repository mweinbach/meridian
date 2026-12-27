#if os(macOS)
import Foundation
import Meridian
import XCTest
@testable import MeridianStudio

@MainActor final class PaintMaterialPersistenceTests: XCTestCase {
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func project(_ name: String, textures: String) throws -> GameProject {
        try GameProject.create(at: base.appendingPathComponent(name, isDirectory: true),
                               manifest: .init(name: name, folders: ["textures": textures]),
                               initial: Game(terrain: false))
    }

    private func painting(in project: GameProject) throws -> Editor {
        let editor = try Editor(url: project.root, audioEnabled: false)
        try editor.game.upsert(Entity(id: "Box", mesh: "cube", position: .zero))
        editor.choose(.entity("Box"))
        editor.enterPaintMode()
        editor.changePaint { $0.draft.name = "Coat"; $0.draft.size = 256 }
        editor.createPaintDocument()
        _ = try XCTUnwrap(editor.openPaint)
        return editor
    }

    func testRebakePreservesSharedLookAndSwapsSamePathPixelsOnUndo() throws {
        let project = try self.project("Library", textures: "Art/Maps")
        let editor = try Editor(url: project.root, audioEnabled: false)
        var graph = TextureGraph(nodes: [:], outputs: ["color": "#cc4422", "height": 0.4], width: 64, height: 64)
        try TextureGraphEditorState.bake(graph: graph, named: "Enamel", into: editor, createMaterial: true, threads: 1)
        var look = try XCTUnwrap(editor.game.visualMaterials["Enamel"])
        XCTAssertEqual(look.metallic, 1)
        look.color = V3(0.8, 0.9, 0.6)
        look.roughness = 0.42
        look.metallic = 0.58
        look.clearcoat = 0.67
        look.clearcoatRoughness = 0.17
        look.transmission = 0.3
        look.anisotropy = 0.53
        look.anisotropyRotation = 0.4
        look.emissionStrength = 2
        look.clearcoatMap = "Enamel/color"
        try editor.game.setVisualMaterial(look, named: "Enamel")
        for id in ["A", "B"] {
            var item = Entity(id: id, mesh: "cube", position: .zero)
            item.visualMaterial = "Enamel"
            try editor.game.upsert(item)
        }
        let dir = try project.resolve("@textures/Enamel")
        let image = dir.appendingPathComponent("color.png")
        let firstPNG = try Data(contentsOf: image)
        let first = try XCTUnwrap(editor.game.texture("Enamel/color")?.levels.first?.pixels.first)
        let count = editor.history.undo.count
        graph.outputs["color"] = "#2244cc"
        try TextureGraphEditorState.bake(graph: graph, named: "Enamel", into: editor, createMaterial: true, threads: 1)
        let secondPNG = try Data(contentsOf: image)
        let second = try XCTUnwrap(editor.game.texture("Enamel/color")?.levels.first?.pixels.first)
        XCTAssertNotEqual(firstPNG, secondPNG)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(editor.history.undo.count, count + 1)
        XCTAssertEqual(editor.game.visualMaterials["Enamel"], look)
        editor.undo()
        XCTAssertEqual(editor.game.visualMaterials["Enamel"], look)
        XCTAssertEqual(try Data(contentsOf: image), firstPNG)
        XCTAssertEqual(editor.game.texture("Enamel/color")?.levels.first?.pixels.first, first)
        editor.redo()
        XCTAssertEqual(try Data(contentsOf: image), secondPNG)
        XCTAssertEqual(editor.game.texture("Enamel/color")?.levels.first?.pixels.first, second)

        // Swap one output, then verify the old graph and both bound objects survive history and reload.
        graph.outputs["height"] = nil
        graph.outputs["emission"] = "#335577"
        try TextureGraphEditorState.bake(graph: graph, named: "Enamel", into: editor, createMaterial: true, threads: 1)
        var updated = look
        updated.height = nil
        updated.emissionMap = "Enamel/emission"
        XCTAssertEqual(editor.game.visualMaterials["Enamel"], updated)
        editor.undo()
        XCTAssertEqual(editor.game.visualMaterials["Enamel"], look)
        XCTAssertNotNil(try TextureGraphEditorState.load(named: "Enamel", in: editor.root).graph.outputs["height"])
        editor.redo()
        XCTAssertEqual(editor.game.visualMaterials["Enamel"], updated)
        try editor.writeScene(to: project.sceneURL)
        let reopened = try Editor(url: project.root, audioEnabled: false)
        XCTAssertEqual(reopened.game.visualMaterials["Enamel"], updated)
        XCTAssertEqual(reopened.game.visualMaterialUsers("Enamel"), ["A", "B"])
        XCTAssertEqual(try TextureGraphEditorState.load(named: "Enamel", in: reopened.root).graph, graph)
    }

    func testRebakeRespectsOtherTextureSetsAndTheMaterialsCheckbox() throws {
        let project = try self.project("Samples", textures: "Lookdev")
        let editor = try Editor(url: project.root, audioEnabled: false)
        let graph = TextureGraph(nodes: [:], outputs: ["color": "#aa4422"], width: 64, height: 64)
        try TextureGraphEditorState.bake(graph: graph, named: "Primer", into: editor, threads: 1)
        let authored = VisualMaterial(roughness: 0.18, texture: "Primer/color", normalMap: "Primer/normal",
                                      clearcoat: 0.5, opacity: 0.7)
        try editor.game.setVisualMaterial(authored, named: "Finish")
        try TextureGraphEditorState.bake(graph: graph, named: "Finish", into: editor, createMaterial: false, threads: 1)
        XCTAssertEqual(editor.game.visualMaterials["Finish"], authored)
        try TextureGraphEditorState.bake(graph: graph, named: "Finish", into: editor, createMaterial: true, threads: 1)
        var updated = authored
        updated.orm = "Finish/orm"
        XCTAssertEqual(editor.game.visualMaterials["Finish"], updated)
        editor.undo()
        XCTAssertEqual(editor.game.visualMaterials["Finish"], authored)
        editor.redo()
        XCTAssertEqual(editor.game.visualMaterials["Finish"], updated)
    }

    func testRebakeRejectsFailedRegistrationAndExternalEditsWithoutReplacingEarlierFiles() throws {
        let project = try self.project("Tiles", textures: "Surfaces")
        let editor = try Editor(url: project.root, audioEnabled: false)
        var graph = TextureGraph(nodes: [:], outputs: ["color": "#4080ff"], width: 64, height: 64)
        let first = try TextureGraphEditorState.bake(graph: graph, named: "Wall", into: editor, createMaterial: true, threads: 1)
        let scene = try editor.game.save()
        let count = editor.history.undo.count
        graph.outputs["color"] = "#ff8040"
        graph.physicalMaterial = "MissingSubstance"
        XCTAssertThrowsError(try TextureGraphEditorState.bake(graph: graph, named: "Wall", into: editor, createMaterial: true, threads: 1))
        XCTAssertEqual(try editor.game.save(), scene)
        XCTAssertEqual(editor.history.undo.count, count)
        for (path, expected) in first.files {
            XCTAssertEqual(try Data(contentsOf: project.resolve(path)), expected)
        }
        graph.physicalMaterial = nil
        let second = try TextureGraphEditorState.bake(graph: graph, named: "Wall", into: editor, createMaterial: true, threads: 1)
        let file = try project.resolve("@textures/Wall/material.json")
        let other = Data("A later edit".utf8)
        try other.write(to: file, options: .atomic)
        editor.undo()
        XCTAssertEqual(try Data(contentsOf: file), other)
        XCTAssertEqual(try Data(contentsOf: project.resolve("@textures/Wall/color.png")), second.files["Surfaces/Wall/color.png"])
        XCTAssertEqual(editor.history.undo.count, count + 1)
    }

    func testFillGraphApplyUndoRedoAndStaleEditOnDisk() throws {
        let project = try self.project("Layers", textures: "Surfaces")
        let editor = try painting(in: project)
        let open = try XCTUnwrap(editor.openPaint)
        editor.addPaintLayer(.fill)
        editor.changePaintLayer("Fill", "Set up fill") {
            $0.fill = PaintFill(graph: .init(nodes: [:], outputs: ["color": "#991100"], size: 64), scale: 2.5)
            $0.opacity = 0.8
            $0.mask = PaintMask(base: 0.8)
        }
        let original = open.canvas.document
        let firstMaps = open.canvas.maps()
        let url = try project.resolve("@textures/Coat/paint.json")
        let draft = try XCTUnwrap(TextureGraphEditorState(editor: editor, paintLayer: "Fill"))
        draft.setOutput("#0066ff", for: "color")
        XCTAssertEqual(try Data(contentsOf: url), try original.encoded())
        draft.undo()
        XCTAssertEqual(draft.graph.outputs, original.layer("Fill")?.fill?.graph?.outputs)
        draft.redo()
        let count = editor.history.undo.count
        try draft.applyToFill()
        let edited = try SurfacePaint.decode(Data(contentsOf: url))
        XCTAssertEqual(editor.history.undo.count, count + 1)
        var expected = original
        try expected.update("Fill") { $0.fill?.graph?.outputs["color"] = "#0066ff" }
        XCTAssertEqual(edited, expected)
        XCTAssertNotEqual(open.canvas.maps(), firstMaps)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try project.resolve("@textures/Fill/material.json").path))
        XCTAssertTrue(editor.game.visualMaterials.isEmpty)
        editor.undo()
        XCTAssertEqual(try Data(contentsOf: url), try original.encoded())
        XCTAssertEqual(open.canvas.maps(), firstMaps)
        editor.redo()
        XCTAssertEqual(try Data(contentsOf: url), try expected.encoded())
        let stale = try XCTUnwrap(TextureGraphEditorState(editor: editor, paintLayer: "Fill"))
        stale.setOutput("#110055", for: "color")
        try original.encoded().write(to: url, options: .atomic)
        XCTAssertThrowsError(try stale.applyToFill())
        XCTAssertEqual(try Data(contentsOf: url), try original.encoded())
    }

    func testSaveAsMovesLayerAndMaskTilesAcrossAliasesAndReopensWithoutSource() throws {
        let source = try project("Source", textures: "Art/Surfaces")
        let target = try project("Target", textures: "Maps/Editable")
        let editor = try painting(in: source)
        let open = try XCTUnwrap(editor.openPaint)
        let stencil = TextureGraph(nodes: [:], outputs: ["color": "#e0e0e0"], width: 64, height: 64)
        try TextureGraphEditorState.bake(graph: stencil, named: "Stamp", into: editor, threads: 1)
        editor.changePaintLayer("Paint", "Add mask") { $0.mask = PaintMask(base: 1) }
        let hit = PaintHit(point: V3(0, 0, 0.5), normal: V3(0, 0, 1))
        for mask in [false, true] {
            editor.changePaint {
                $0.onMask = mask
                $0.brush.radius = 0.1
                $0.brush.maskValue = 0.2
                $0.brush.stamp = "Stamp/color"
            }
            editor.beginPaintStroke(at: hit, pressure: 1)
            editor.endPaintStroke()
        }
        editor.flattenPaint(["Paint"])
        editor.beginPaintStroke(at: hit, pressure: 1)
        editor.endPaintStroke()
        let layer = try XCTUnwrap(open.canvas.document.layer("Paint"))
        XCTAssertEqual(layer.mask?.strokes?.last?.stamp?.texture, "Stamp/color")
        let pixels = try XCTUnwrap(layer.pixels), mask = try XCTUnwrap(layer.mask?.pixels)
        editor.addPaintLayer(.fill)
        editor.changePaintLayer("Fill", "Add graph") {
            $0.fill = PaintFill(graph: .init(nodes: [:], outputs: ["color": "#885511"], size: 64))
        }
        let old = try source.resolve("@textures/Coat/paint.json")
        let data = try Data(contentsOf: old)
        let maps = open.canvas.maps()
        try Data("Unrelated".utf8).write(to: source.resolve("@textures/Coat/unrelated.txt"))
        try editor.writeScene(to: target.sceneURL)
        let copy = try target.resolve("@textures/Coat/paint.json")
        XCTAssertEqual(try Data(contentsOf: copy), data)
        XCTAssertEqual(editor.game.meridianAssets["Coat/color"]?.path, "Maps/Editable/Coat/color.png")
        for name in [pixels, mask, "color.png"] {
            XCTAssertEqual(try Data(contentsOf: source.resolve("@textures/Coat/" + name)),
                           try Data(contentsOf: target.resolve("@textures/Coat/" + name)))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try target.resolve("@textures/Coat/unrelated.txt").path))
        XCTAssertTrue(editor.openPaint === open)
        editor.undo()
        XCTAssertNil(try SurfacePaint.decode(Data(contentsOf: copy)).layer("Fill")?.fill?.graph)
        XCTAssertEqual(try Data(contentsOf: old), data)
        editor.redo()
        XCTAssertEqual(try Data(contentsOf: copy), data)
        try FileManager.default.moveItem(at: source.root, to: base.appendingPathComponent("Offline"))
        let reopened = try Editor(url: target.root, audioEnabled: false)
        reopened.choose(.entity("Box"))
        reopened.enterPaintMode()
        let reopenedPaint = try XCTUnwrap(reopened.openPaint)
        XCTAssertEqual(reopenedPaint.canvas.document, open.canvas.document)
        XCTAssertEqual(reopenedPaint.canvas.maps(), maps)
        XCTAssertNotNil(reopened.game.texture("Coat/color"))
        XCTAssertNotNil(reopened.game.texture("Stamp/color"))
        reopened.changePaintLayer("Paint", "Fade paint") { $0.opacity = 0.35 }
        XCTAssertEqual(try SurfacePaint.decode(Data(contentsOf: copy)).layer("Paint")?.opacity, 0.35)
    }

    func testSaveAsIncludesUnregisteredDocumentsAndRejectsConflicts() throws {
        let source = try project("Original", textures: "OriginalArt")
        let target = try project("Copy", textures: "TargetArt")
        let editor = try painting(in: source)
        editor.leavePaintMode()
        editor.paintBook.clear()
        XCTAssertNil(editor.game.meridianAssets["Coat/color"])
        let old = try source.resolve("@textures/Coat/paint.json")
        let copy = try target.resolve("@textures/Coat/paint.json")
        let saved = try Data(contentsOf: target.sceneURL)
        let sentinel = Data("Existing paint".utf8)
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sentinel.write(to: copy)
        XCTAssertThrowsError(try editor.writeScene(to: target.sceneURL))
        XCTAssertEqual(try Data(contentsOf: copy), sentinel)
        XCTAssertEqual(try Data(contentsOf: target.sceneURL), saved)
        XCTAssertEqual(editor.root.path, source.root.path)
        try FileManager.default.removeItem(at: copy)
        try editor.writeScene(to: target.sceneURL)
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: old))
    }

    func testMissingTileStopsCopyBeforePublishingDocumentOrChangingRoot() throws {
        let source = try project("Drafts", textures: "Textures")
        let target = try project("Archive", textures: "Materials")
        let editor = try painting(in: source)
        let open = try XCTUnwrap(editor.openPaint)
        let old = try source.resolve("@textures/Coat/paint.json")
        let scene = try Data(contentsOf: target.sceneURL)
        editor.leavePaintMode()
        editor.paintBook.clear()
        var broken = open.canvas.document
        try broken.update("Paint") { $0.pixels = "layers/missing.tiles" }
        let bytes = try broken.encoded()
        try bytes.write(to: old, options: .atomic)
        XCTAssertThrowsError(try editor.writeScene(to: target.sceneURL))
        XCTAssertEqual(try Data(contentsOf: old), bytes)
        XCTAssertEqual(try Data(contentsOf: target.sceneURL), scene)
        XCTAssertEqual(editor.root.path, source.root.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try target.resolve("@textures/Coat/paint.json").path))
    }

    func testFailedScenePublishRollsBackCopiedPaintAndRecognizesSymlinkedTiles() throws {
        let source = try project("Painting", textures: "OldMaps")
        let target = try project("Other", textures: "NewMaps")
        let editor = try painting(in: source)
        editor.flattenPaint(["Paint"])
        let open = try XCTUnwrap(editor.openPaint)
        let oldMaps = editor.game.meridianAssets
        let oldBytes = open.bytes
        let missingParent = try target.resolve("@scenes/missing/copy.scene.json")
        XCTAssertThrowsError(try editor.writeScene(to: missingParent))
        XCTAssertTrue(editor.openPaint === open)
        XCTAssertEqual(editor.root.path, source.root.path)
        XCTAssertEqual(editor.game.meridianAssets, oldMaps)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try target.resolve("@textures/Coat/paint.json").path))
        let pixels = try XCTUnwrap(open.canvas.document.layer("Paint")?.pixels)
        let tile = try source.resolve("@textures/Coat/" + pixels)
        let elsewhere = base.appendingPathComponent("elsewhere.tiles")
        try FileManager.default.moveItem(at: tile, to: elsewhere)
        let saved = try Data(contentsOf: elsewhere)
        try FileManager.default.createSymbolicLink(at: tile, withDestinationURL: elsewhere)
        XCTAssertThrowsError(try editor.writeScene(to: target.sceneURL))
        XCTAssertEqual(try Data(contentsOf: elsewhere), saved)
        XCTAssertEqual(try Data(contentsOf: source.resolve("@textures/Coat/paint.json")), oldBytes)
    }
}
#endif
