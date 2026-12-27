import Foundation
import XCTest
@testable import Meridian

final class CompositeTransferTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func look(_ path: String) -> CompositeStack {
        CompositeStack(layers: [.init(kind: .lut3d(LUT3DGrade(path: path)))])
    }

    private func job(_ output: String) -> RenderJobItem {
        var item = RenderJobItem(output: output)
        item.width = 32
        item.height = 16
        item.ticks = 2
        item.renderer = .software
        return item
    }

    func testBundleIncludesEveryGradeScopeAndRendersAfterSourceRemoval() throws {
        let root = try folder(), game = Game(terrain: false)
        let package = root.appendingPathComponent("release", isDirectory: true)
        let manifest = GameProject.Manifest(name: "Stage", entryScene: "Scenes/Unit A/take.scene.json")
        let plate = "Art/plate.exr", lut = "Art/swap.cube"
        game.environment.grade = look("preset.cube")
        try game.storeEnvironment(as: "Fog")
        game.environment.grade = CompositeStack(layers: [
            .init(kind: .lut3d(LUT3DGrade(path: "bypassed.cube")))
        ], graph: CompositeGraph(nodes: [
            .init(id: "source", kind: .image, path: plate),
            .init(id: "look", kind: .layer, input: "source", layer: .init(kind: .lut3d(LUT3DGrade(path: lut)))),
            .init(id: "draft", kind: .image, path: "offline.exr")
        ], output: "look"))
        var shot = Shot(name: "Close", start: 0, end: 4)
        shot.grade = look("shot.cube")
        var sequence = Cutscene(duration: 4, cameras: [CameraKey(tick: 0, position: D3(0, 0, 2))])
        sequence.shots = [shot]
        try game.setCutscene(sequence, named: "take")
        let clip = EditClip(sequence: "take", grade: look("clip.cube"))
        let track = EditVideoClip(clip: EditClip(sequence: "take", grade: look("track.cube")), at: 0)
        try game.setEdit(Edit(clips: [clip], grade: look("master.cube"), videoTracks: [track]), named: "cut")
        let source = try GameProject.create(at: root.appendingPathComponent("Source", isDirectory: true),
                                            manifest: manifest, initial: game)
        let art = source.root.appendingPathComponent("Art")
        try FileManager.default.createDirectory(at: art, withIntermediateDirectories: true)
        let table = "LUT_3D_SIZE 2\n0 0 0\n0 0 1\n0 1 0\n0 1 1\n1 0 0\n1 0 1\n1 1 0\n1 1 1\n"
        let cubes = [lut, "preset.cube", "shot.cube", "clip.cube", "track.cube", "master.cube"]
        for path in cubes { try Data(table.utf8).write(to: source.root.appendingPathComponent(path)) }
        let frame = HDRFrame(width: 2, height: 2, pixels: Array(repeating: V3(1, 0, 0), count: 4))
        try frame.writeEXR(to: source.root.appendingPathComponent(plate))
        try frame.writeEXR(to: art.appendingPathComponent("sibling.exr"))
        XCTAssertTrue(game.meridianAssets.isEmpty)
        XCTAssertEqual(game.compositePaths(), Set(cubes + [plate]))

        try Game.bundle(scene: source.sceneURL, to: package)
        try FileManager.default.removeItem(at: source.root)
        let index = try Data(contentsOf: package.appendingPathComponent("resources.json"))
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: index), (cubes + [plate]).sorted())
        let reopened = Game(terrain: false)
        let scene = package.appendingPathComponent("main.scene.json")
        XCTAssertEqual(try reopened.openScene(at: scene).standardizedFileURL.path, package.standardizedFileURL.path)
        XCTAssertEqual(reopened.edits["cut"], game.edits["cut"])
        var item = job("picture.####.exr")
        item.scene = "release/main.scene.json"
        let plan = try item.plan()
        let report = try RenderSequence.render(plan, base: root, renderer: FrameRenderer.portable(plan))
        XCTAssertEqual(report.written, 1)
        XCTAssertEqual(try Compositor.loadImage("picture.0001.exr", root: root).pixels[0], V3(0, 0, 1))
    }

    func testTextureLimitPreservesARegisteredPanoramaAlsoUsedAsAPlate() throws {
        let root = try folder(), output = root.appendingPathComponent("cooked")
        let file = root.appendingPathComponent("sky.exr"), game = Game(terrain: false)
        let sky = HDRFrame(width: 8, height: 4, pixels: Array(repeating: V3(1, 2, 3), count: 32))
        try sky.writeEXR(to: file)
        try game.register(SceneAsset(kind: "environment", path: "sky.exr"), as: "sky", assetRoot: root)
        game.environment.grade = CompositeStack(graph: CompositeGraph(nodes: [
            .init(id: "sky", kind: .image, path: "sky.exr")
        ], output: "sky"))
        try game.bundle(assetRoot: root, to: output, maxTexture: 2)
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("sky.exr")), try Data(contentsOf: file))
    }

    func testBundleRequiresLiveInputsAndRejectsEscapesWithoutPublishing() throws {
        let root = try folder(), output = root.appendingPathComponent("build")
        let game = Game(terrain: false)
        game.environment.grade = look("missing.cube")
        XCTAssertThrowsError(try game.bundle(assetRoot: root, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        game.environment.grade = look("../outside.cube")
        XCTAssertThrowsError(try game.bundle(assetRoot: root, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testEditReceiptUsesIndependentClipsAndOnlyThePresetsInTheirSourceRanges() throws {
        let game = Game(terrain: false)
        game.environment.grade = look("first.cube")
        try game.storeEnvironment(as: "Day")
        game.environment.grade = look("later.cube")
        try game.storeEnvironment(as: "Night")
        game.environment.grade = look("outside.cube")
        var a = Shot(name: "Early", start: 0, end: 30)
        a.environment = "Day"
        var b = Shot(name: "Late", start: 30, end: 60)
        b.environment = "Night"
        b.grade = look("pinned.cube")
        var sequence = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 0, 2))])
        sequence.shots = [a, b]
        try game.setCutscene(sequence, named: "take")
        let track = EditVideoClip(clip: EditClip(sequence: "take", shot: "Late", grade: look("upper.cube")), at: 0)
        let cut = Edit(clips: [EditClip(sequence: "take", start: 0, end: 30)],
                       grade: look("master.cube"), videoTracks: [track])
        try game.setEdit(cut, named: "cut")
        var item = job("layers.####.exr")
        item.ticks = nil
        item.edit = "cut"
        XCTAssertEqual(try game.compositePaths(for: item.plan()), Set(["master.cube", "upper.cube", "first.cube"]))
        item.grade = look("job.cube")
        XCTAssertEqual(try game.compositePaths(for: item.plan()), Set(["job.cube"]))
        var take = job("take.####.exr")
        take.sequence = "take"
        XCTAssertEqual(try game.compositePaths(for: take.plan()), Set(["first.cube"]))
        take.shot = "Late"
        take.ticks = nil
        XCTAssertEqual(try game.compositePaths(for: take.plan()), Set(["pinned.cube"]))
    }

    func testReceiptIgnoresDisabledAndDisconnectedFilesAndOverriddenGrades() throws {
        let root = try folder(), game = Game(terrain: false)
        game.environment.grade = look("unused.cube")
        let draft = root.appendingPathComponent("draft.exr")
        let grade = CompositeStack(graph: CompositeGraph(nodes: [
            .init(id: "main", kind: .beauty),
            .init(id: "draft", kind: .image, path: "draft.exr"),
            .init(id: "muted", kind: .blend, input: "main", foreground: "draft", opacity: 0)
        ], output: "muted"))
        var item = job("picture.####.png")
        item.grade = grade
        let plan = try item.plan()
        let renderer = try FrameRenderer.portable(plan)
        XCTAssertEqual(try RenderSequence.render(plan, base: root, live: game, renderer: renderer).written, 1)
        try Data("draft".utf8).write(to: draft)
        XCTAssertEqual(try RenderSequence.render(plan, base: root, live: game, renderer: renderer).skipped, 1)
        item.grade = CompositeStack(enabled: false, layers: look("missing.cube").layers)
        XCTAssertTrue(try game.compositePaths(for: item.plan()).isEmpty)
    }
}
