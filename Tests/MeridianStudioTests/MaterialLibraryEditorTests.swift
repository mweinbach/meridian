#if os(macOS)
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

final class MaterialLibraryEditorTests: XCTestCase {
    @MainActor func testShaderLayerAtomicUndoAndBakeResolution() throws {
        let editor = try stage()
        let name = try XCTUnwrap(editor.createMaterial())
        editor.editShader(name) { draft in
            draft.add(.noise)
            draft.add(.normalMap)
            draft.link("noise", to: nil, port: "bump")
            draft.link("normalMap", to: nil, port: "normal")
            draft.bakeSize = 128
        }
        let graph = try XCTUnwrap(editor.game.visualMaterials[name]?.shaderGraph)
        XCTAssertEqual(graph.bakeSize, 128)
        XCTAssertEqual(graph.outputs["normal"], "normalMap")
        let count = editor.history.undo.count
        editor.editShader(name) { $0.link("noise", to: nil, port: "normal") }
        XCTAssertEqual(editor.history.undo.count, count)
        XCTAssertEqual(editor.game.visualMaterials[name]?.shaderGraph, graph)
        editor.editShader(name) {
            $0.remove("noise")
            $0.bakeSize = 512
        }
        XCTAssertNil(editor.game.visualMaterials[name]?.shaderGraph?.outputs["bump"])
        editor.undo()
        XCTAssertEqual(editor.game.visualMaterials[name]?.shaderGraph, graph)
        editor.redo()
        XCTAssertEqual(editor.game.visualMaterials[name]?.shaderGraph?.bakeSize, 512)
    }

    @MainActor func testShaderGraphLiveRewireDeleteUndoRedoAndReload() throws {
        let editor = try stage()
        let key = try XCTUnwrap(editor.createMaterial())
        editor.assignMaterial(key, to: ["Bow", "Stern"])
        editor.editShader(key) { $0 = .example }
        let before = try XCTUnwrap(editor.game.visualMaterials[key]?.shaderGraph)
        let saved = try editor.game.save()
        let count = editor.history.undo.count
        editor.editShader(key) { $0.link("paint", to: "paint", port: "a") }
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.history.undo.count, count)
        XCTAssertEqual(editor.game.visualMaterials[key]?.shaderGraph, before)
        for x in [4, 5, 7] {
            editor.editShader(key, field: "tiles.frequency") { $0.nodes["tiles"]?.inputs["frequency"] = .number(Double(x)) }
        }
        XCTAssertEqual(editor.history.undo.count, count + 1)
        editor.undo()
        XCTAssertEqual(editor.game.visualMaterials[key]?.shaderGraph, before)
        editor.redo()
        XCTAssertEqual(editor.game.visualMaterials[key]?.shaderGraph?.nodes["tiles"]?.inputs["frequency"], .number(7))
        editor.editShader(key) { $0.link("blue", to: nil, port: "color") }
        XCTAssertEqual(editor.game.visualMaterials[key]?.shaderGraph?.outputs["color"], "blue")
        editor.editShader(key) { $0.remove("blue") }
        let next = try XCTUnwrap(editor.game.visualMaterials[key]?.shaderGraph)
        XCTAssertNil(next.outputs["color"])
        XCTAssertNil(next.nodes["paint"]?.inputs["a"])
        editor.undo()
        XCTAssertEqual(editor.game.visualMaterials[key]?.shaderGraph?.outputs["color"], "blue")
        try editor.game.load(saved)
        XCTAssertEqual(editor.game.visualMaterials[key]?.shaderGraph, before)
        XCTAssertEqual(editor.game.visualMaterialUsers(key), ["Bow", "Stern"])
    }

    @MainActor private func stage() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        for (i, id) in ["Bow", "Mast", "Stern"].enumerated() {
            try editor.game.upsert(Entity(id: id, position: D3(Double(i) * 2, 1, 0), color: V3(0.6, 0.3, 0.2), roughness: 0.4))
        }
        editor.choose(.entity("Bow"))
        return editor
    }

    @MainActor private func looks(_ editor: Editor) -> [String: Entity] {
        editor.game.entities.mapValues { editor.game.appearance(of: $0) }
    }

    @MainActor func testCreateRenameDuplicateAreSingleStepsAndRenameFollowsUsersAndTracks() throws {
        let editor = try stage()
        let original = try editor.game.save()
        let steps = editor.history.undo.count
        let steel = try XCTUnwrap(editor.createMaterial(from: "steel"))
        XCTAssertEqual(steel, "Steel")
        XCTAssertEqual(editor.game.visualMaterials[steel], VisualMaterial.presets["steel"])
        XCTAssertEqual(editor.createMaterial(from: "steel"), "Steel 2")
        XCTAssertEqual(editor.history.undo.count, steps + 2)
        editor.assignMaterial(steel, to: ["Bow", "Stern"])
        editor.edit("Add loop") { try $0.setLoop(SceneLoop(duration: 60, tracks: [PropertyTrack(target: .material(steel), path: "roughness",
                                                                              keys: [(0, [0.1]), (60, [0.9])])]), named: "Shine") }
        editor.renameMaterial(steel, to: "  Hull  ")
        XCTAssertEqual(editor.game.visualMaterialUsers("Hull"), ["Bow", "Stern"])
        XCTAssertEqual(editor.game.animations["Shine"]?.tracks.first?.target, .material("Hull"))
        editor.renameMaterial("Hull", to: "gold")
        XCTAssertNotNil(editor.message, "presets cannot be shadowed")
        editor.message = nil
        let copy = try XCTUnwrap(editor.duplicateMaterial("Hull"))
        XCTAssertEqual(copy, "Hull copy")
        XCTAssertEqual(editor.game.visualMaterials[copy], editor.game.visualMaterials["Hull"])
        XCTAssertEqual(editor.materialNames(), ["Hull", "Hull copy", "Steel 2"])
        XCTAssertEqual(editor.materialNames(sort: .users).first, "Hull")
        XCTAssertEqual(editor.materialNames(matching: "COPY"), ["Hull copy"])
        editor.undo()
        editor.undo()
        XCTAssertEqual(editor.game.visualMaterialUsers(steel), ["Bow", "Stern"])
        XCTAssertEqual(editor.game.animations["Shine"]?.tracks.first?.target, .material(steel))
        while editor.canUndo {
            let count = editor.history.undo.count
            editor.undo()
            XCTAssertLessThan(editor.history.undo.count, count, editor.message ?? "")
            if editor.history.undo.count >= count { break }
        }
        XCTAssertEqual(try editor.game.save(), original)
    }

    @MainActor func testSaveSelectionAsMaterialKeepsTheLookAndDeleteOffersThreeOutcomes() throws {
        let editor = try stage()
        editor.setSelection([.entity("Bow"), .entity("Mast")], active: .entity("Bow"))
        let before = looks(editor)
        let key = try XCTUnwrap(editor.saveSelectionAsMaterial("Painted"))
        XCTAssertEqual(editor.game.visualMaterialUsers(key), ["Bow", "Mast"])
        XCTAssertEqual(looks(editor)["Bow"]?.color, before["Bow"]?.color)
        XCTAssertEqual(editor.game.entities["Bow"]?.color, V3(repeating: 1), "the look moved into the material")
        XCTAssertEqual(editor.game.entities["Mast"]?.color, V3(0.6, 0.3, 0.2), "other objects keep their overrides")
        let bound = looks(editor)

        editor.deleteMaterial(key, users: .bake)
        XCTAssertNil(editor.game.visualMaterials[key])
        XCTAssertNil(editor.game.entities["Bow"]?.visualMaterial)
        for id in ["Bow", "Mast"] {
            XCTAssertEqual(looks(editor)[id]?.color, bound[id]?.color)
            XCTAssertEqual(looks(editor)[id]?.roughness, bound[id]?.roughness)
        }
        editor.undo()
        editor.deleteMaterial(key, users: .reassign("gold"))
        XCTAssertEqual(editor.game.visualMaterialUsers("gold"), ["Bow", "Mast"])
        editor.undo()
        editor.deleteMaterial(key, users: .unbind)
        XCTAssertNil(editor.game.entities["Mast"]?.visualMaterial)
        XCTAssertEqual(editor.game.entities["Mast"]?.color, V3(0.6, 0.3, 0.2))
        editor.undo()
        XCTAssertEqual(editor.game.visualMaterialUsers(key), ["Bow", "Mast"])
        editor.deleteMaterial(key, users: .reassign(key))
        XCTAssertNotNil(editor.game.visualMaterials[key], "a material cannot replace itself")
    }

    @MainActor func testMaterialEditsReachEveryUserAndCoalesceIntoOneStep() throws {
        let editor = try stage()
        let key = try XCTUnwrap(editor.createMaterial(from: "plastic"))
        editor.assignMaterial(key, to: ["Bow", "Mast", "Stern"])
        editor.clearAllOverrides(on: ["Bow", "Mast", "Stern"])
        let steps = editor.history.undo.count
        let before = try editor.game.save()
        for red: Float in [0.2, 0.35, 0.5, 0.65, 0.8, 0.9] {
            editor.updateMaterial(key, field: "color") { $0.color = V3(red, 0.1, 0.1) }
        }
        XCTAssertEqual(editor.history.undo.count, steps + 1, "a colour drag is one undo step")
        for id in ["Bow", "Mast", "Stern"] { XCTAssertEqual(looks(editor)[id]?.color.x ?? 0, 0.9, accuracy: 1e-5) }
        editor.updateMaterial(key, field: "roughness") { $0.roughness = 0.1 }
        XCTAssertEqual(editor.history.undo.count, steps + 2, "another field is another step")
        editor.beginGesture()
        for value in [Float(0.3), 0.5, 0.8] { editor.updateMaterial(key, field: "metallic") { $0.metallic = value } }
        editor.finishGesture(label: "Edit metallic")
        XCTAssertEqual(editor.history.undo.count, steps + 3)
        XCTAssertEqual(editor.history.undo.last?.label, "Edit metallic")
        editor.updateMaterial(key, field: "roughness") { $0.roughness = 2 }
        XCTAssertNotNil(editor.message)
        editor.undo(); editor.undo(); editor.undo()
        XCTAssertEqual(try editor.game.save(), before)
    }

    @MainActor func testAssignmentDropsOverridesAndMakeUnique() throws {
        let editor = try stage()
        let steel = try XCTUnwrap(editor.createMaterial(from: "steel"))
        XCTAssertFalse(editor.dropMaterial("Steel", on: "Bow"), "plain text is not a material drag")
        XCTAssertTrue(editor.dropMaterial(Editor.materialDragPrefix + steel, on: "Stern"))
        XCTAssertEqual(editor.game.visualMaterialUsers(steel), ["Stern"])
        editor.setSelection([.entity("Bow"), .entity("Mast")], active: .entity("Bow"))
        XCTAssertTrue(editor.dropMaterial(Editor.materialDragPrefix + steel, on: "Mast"), "dropping on a selected object assigns the selection")
        XCTAssertEqual(editor.game.visualMaterialUsers(steel), ["Bow", "Mast", "Stern"])
        XCTAssertFalse(editor.dropMaterial(Editor.materialDragPrefix + "Missing", on: "Bow"))

        // Metallic 0 is an exact override even though steel is fully metallic.
        editor.choose(.entity("Bow"))
        XCTAssertEqual(looks(editor)["Bow"]?.metallic, 1)
        editor.setPinned(.metallic, 0)
        XCTAssertEqual(looks(editor)["Bow"]?.metallic, 0)
        XCTAssertTrue(MaterialField.metallic.isSet(on: editor.game.entities["Bow"]!))
        XCTAssertEqual(Set(MaterialField.allCases.filter { $0.isSet(on: editor.game.entities["Bow"]!) }), [.color, .metallic, .roughness])
        editor.clearOverride(.metallic, on: ["Bow"])
        XCTAssertEqual(looks(editor)["Bow"]?.metallic, 1)
        XCTAssertNil(editor.game.entities["Bow"]?.materialOverrides)
        editor.clearAllOverrides(on: ["Bow"])
        XCTAssertEqual(looks(editor)["Bow"]?.color, VisualMaterial.presets["steel"]?.color)

        editor.setSelection([.entity("Bow"), .entity("Mast")], active: .entity("Bow"))
        let unique = try XCTUnwrap(editor.makeMaterialUnique())
        XCTAssertEqual(editor.game.visualMaterialUsers(unique), ["Bow", "Mast"])
        XCTAssertEqual(editor.game.visualMaterialUsers(steel), ["Stern"])
        editor.updateMaterial(unique, field: "color") { $0.color = V3(0, 0, 1) }
        XCTAssertEqual(looks(editor)["Stern"]?.color, VisualMaterial.presets["steel"]!.color * V3(0.6, 0.3, 0.2))
        editor.assignMaterial(nil, to: ["Bow"])
        XCTAssertNil(editor.game.entities["Bow"]?.visualMaterial)
        editor.selectMaterialUsers(steel)
        XCTAssertEqual(editor.selectedIDs, ["Stern"])
    }

    @MainActor func testMaterialFieldsKeyAtThePlayheadWhileTheLibraryStays() throws {
        let editor = try stage()
        let key = try XCTUnwrap(editor.createMaterial(from: "matte"))
        editor.assignMaterial(key, to: ["Bow"])
        editor.newSequence("Shot")
        editor.toggleTimeline()
        XCTAssertTrue(editor.keyingActive)
        let target = AnimationTarget.material(key)
        XCTAssertEqual(editor.keyState(target, "emission"), .none)
        editor.toggleKey(target, "emission")
        XCTAssertEqual(editor.keyState(target, "emission"), .keyed)
        editor.setPlayhead(60)
        editor.updateMaterial(key, field: "emission") { $0.emission = V3(5, 4, 3) }
        XCTAssertEqual(editor.sequence?.track(target, "emission")?.sample(at: 60), [5, 4, 3])
        XCTAssertEqual(editor.game.visualMaterials[key]?.emission, .zero, "the library keeps its stored value")
        XCTAssertEqual(editor.shownMaterial(key)?.emission, V3(5, 4, 3))
        editor.updateMaterial(key, field: "roughness") { $0.roughness = 0.3 }
        XCTAssertEqual(editor.game.visualMaterials[key]?.roughness, 0.3, "unanimated fields edit the library")
        editor.timeline.autoKey = true
        editor.updateMaterial(key, field: "metallic") { $0.metallic = 0.6 }
        XCTAssertNotNil(editor.sequence?.track(target, "metallic"))
        editor.renameMaterial(key, to: "Clay")
        XCTAssertNotNil(editor.sequence?.track(.material("Clay"), "emission"))
        editor.deleteMaterial("Clay", users: .bake)
        XCTAssertNil(editor.sequence?.tracks?.first { $0.target.materialName != nil })
        editor.undo()
        XCTAssertNotNil(editor.sequence?.track(.material("Clay"), "emission"))
    }

    @MainActor func testUSDExportAndImportRunOffTheMainActorAsOneUndoStep() async throws {
        let editor = try stage()
        let key = try XCTUnwrap(editor.createMaterial(from: "gold"))
        editor.assignMaterial(key, to: ["Mast"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let layer = folder.appendingPathComponent("yard.usda")
        editor.exportUSD(to: layer, options: USDExportOptions(camera: false, lights: false))
        XCTAssertNotNil(editor.materialStudio.transfer)
        await editor.materialStudio.transferTask?.value
        XCTAssertNil(editor.materialStudio.transfer)
        XCTAssertTrue(try String(contentsOf: layer, encoding: .utf8).contains("Mast"))
        XCTAssertTrue(editor.message?.hasPrefix("Exported yard.usda") == true, editor.message ?? "")

        let target = try stage()
        let steps = target.history.undo.count
        let before = try target.game.save()
        target.importUSD(layer, options: USDImportOptions(name: target.usdImportName(for: layer), camera: false))
        await target.materialStudio.transferTask?.value
        XCTAssertEqual(target.history.undo.count, steps + 1)
        XCTAssertEqual(target.history.undo.last?.label, "Import yard")
        XCTAssertTrue(target.message?.hasPrefix("Imported yard: 3 objects") == true, target.message ?? "")
        XCTAssertEqual(target.game.entities.count, 6, "IDs that collide get a suffix")
        XCTAssertEqual(Set(target.selectedIDs).count, 3)
        XCTAssertEqual(target.usdImportName(for: layer), "yard 2")
        target.undo()
        XCTAssertEqual(try target.game.save(), before)

        // An edit while the import runs abandons it and removes its files.
        target.importUSD(layer, options: USDImportOptions(name: "late", modelFolder: "late-models", camera: false))
        target.modify { $0.metallic = 0.5 }
        await target.materialStudio.transferTask?.value
        XCTAssertTrue(target.game.entities.keys.allSatisfy { !$0.hasSuffix("_2") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.root.appendingPathComponent("late-models/late").path))

        let report = try JSONDecoder().decode(USDImportReport.self, from: Data(#"""
            {"entities":["A"],"materials":[],"assets":[],"lights":0,"camera":false,"sun":false,"warnings":["Skipped Cube prim"]}
            """#.utf8))
        let summary = Editor.summary(of: report, name: "Pier")
        XCTAssertTrue(summary.contains("1 object,") && summary.contains("• Skipped Cube prim"))
    }

    @MainActor func testEditableMeshSourceAndSmoothing() throws {
        let editor = try stage()
        XCTAssertEqual(Array(editor.editableMeshSources.prefix(2)), ["cube", "sphere"])
        editor.createEditableMesh(from: "sphere")
        let key = try XCTUnwrap(editor.entity?.mesh)
        XCTAssertEqual(editor.game.shapes[key]?.kind, "mesh")
        XCTAssertEqual(editor.game.shapes[key]?.source, "sphere")
        var recipe = try XCTUnwrap(editor.game.shapes[key])
        recipe.smoothing = 0.2
        editor.setShape(key, recipe)
        XCTAssertEqual(editor.game.shapes[key]?.smoothing, 0.2)
        recipe.source = "cube"
        editor.setShape(key, recipe)
        XCTAssertEqual(editor.game.mesh(key)?.indices.count, 36)
        recipe.source = "Missing"
        editor.setShape(key, recipe)
        XCTAssertNotNil(editor.message)
        editor.createEditableMesh(from: "Missing")
        XCTAssertEqual(editor.game.shapes.values.filter { $0.kind == "mesh" }.count, 1)
    }

    @MainActor func testPanelsLayOutAndSwatchesRenderOffTheMainActor() async throws {
        let editor = try stage()
        let key = try XCTUnwrap(editor.createMaterial(from: "gold"))
        editor.assignMaterial(key, to: ["Bow"])
        editor.materialStudio.focused = key
        for view in [AnyView(MaterialLibraryPanel(editor: editor, studio: editor.materialStudio)),
                     AnyView(MaterialAssignmentPanel(editor: editor, item: editor.entity!)),
                     AnyView(MultiMaterialPanel(editor: editor)), AnyView(MaterialEditorPanel(editor: editor, name: key))] {
            XCTAssertGreaterThan(NSHostingView(rootView: view.frame(width: 295)).fittingSize.height, 40)
        }
        let goldImage = await MaterialStudio.render(VisualMaterial.presets["gold"]!, albedo: nil, size: 32)
        let matteImage = await MaterialStudio.render(VisualMaterial.presets["matte"]!, albedo: nil, size: 32)
        let gold = try XCTUnwrap(goldImage), matte = try XCTUnwrap(matteImage)
        func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
            let bytes = CFDataGetBytePtr(image.dataProvider!.data)!
            return (0..<4).map { bytes[(y * image.bytesPerRow) + x * 4 + $0] }
        }
        XCTAssertEqual(pixel(gold, 0, 0)[3], 0, "outside the sphere is clear")
        XCTAssertEqual(pixel(gold, 16, 16)[3], 255)
        XCTAssertGreaterThan(Int(pixel(gold, 16, 16)[0]), Int(pixel(gold, 16, 16)[2]), "gold reads warm")
        XCTAssertNotEqual(pixel(gold, 16, 16), pixel(matte, 16, 16))
        let look = editor.game.visualMaterials[key]!
        let swatchKey = MaterialStudio.key(look, albedo: nil)
        await editor.materialStudio.prepare(swatchKey, name: key, look: look, albedo: nil)
        XCTAssertNotNil(editor.materialStudio.swatch(swatchKey, name: key))
        XCTAssertNotNil(editor.materialStudio.swatch("changed", name: key), "the last image shows while a new one renders")
    }
}
#endif
