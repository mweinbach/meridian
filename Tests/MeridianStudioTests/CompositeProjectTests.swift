#if os(macOS)
import Foundation
import XCTest
import Meridian
@testable import MeridianStudio

final class CompositeProjectTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func media(in root: URL) throws -> CompositeStack {
        let directory = root.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let red = HDRFrame(width: 2, height: 2, pixels: Array(repeating: V3(1, 0, 0), count: 4))
        try red.writeEXR(to: directory.appendingPathComponent("plate.exr"))
        let table = "LUT_3D_SIZE 2\n0 0 0\n0 0 1\n0 1 0\n0 1 1\n1 0 0\n1 0 1\n1 1 0\n1 1 1\n"
        try Data(table.utf8).write(to: directory.appendingPathComponent("look.cube"))
        try Data(table.utf8).write(to: directory.appendingPathComponent("muted.cube"))
        try red.writeEXR(to: directory.appendingPathComponent("draft.exr"))
        try red.writeEXR(to: directory.appendingPathComponent("sibling.exr"))
        return CompositeStack(layers: [
            .init(enabled: false, kind: .lut3d(LUT3DGrade(path: "Media/muted.cube")))
        ], graph: CompositeGraph(nodes: [
            .init(id: "plate", kind: .image, path: "Media/plate.exr"),
            .init(id: "grade", kind: .layer, input: "plate", layer: .init(kind: .lut3d(LUT3DGrade(path: "Media/look.cube")))),
            .init(id: "draft", kind: .image, path: "Media/draft.exr"),
            .init(id: "missing", kind: .image, path: "Media/offline.exr")
        ], output: "grade"))
    }

    private func job() -> RenderJobItem {
        var item = RenderJobItem(output: "picture.####.exr")
        item.renderer = .software
        item.ticks = 2
        item.width = 32
        item.height = 16
        return item
    }

    @MainActor func testSaveAsPreflightsConflictsAndKeepsDraftsAcrossNestedProjects() throws {
        let root = try folder(), files = FileManager.default
        let game = Game(terrain: false)
        let source = try GameProject.create(at: root.appendingPathComponent("From", isDirectory: true),
                                            manifest: .init(name: "From"), initial: game)
        let target = try GameProject.create(at: root.appendingPathComponent("To", isDirectory: true),
                                            manifest: .init(name: "To", entryScene: "Scenes/Day/finish.scene.json"),
                                            initial: Game(terrain: false))
        let original = try Data(contentsOf: target.sceneURL)
        let editor = try Editor(url: source.sceneURL)
        editor.game.environment.grade = try media(in: source.root)
        let plate = target.root.appendingPathComponent("Media/plate.exr")
        try files.createDirectory(at: plate.deletingLastPathComponent(), withIntermediateDirectories: true)
        let unrelated = Data("a different picture".utf8)
        try unrelated.write(to: plate)
        XCTAssertThrowsError(try editor.writeScene(to: target.sceneURL))
        XCTAssertEqual(try Data(contentsOf: plate), unrelated)
        XCTAssertEqual(try Data(contentsOf: target.sceneURL), original)
        XCTAssertFalse(files.fileExists(atPath: target.root.appendingPathComponent("Media/look.cube").path))
        XCTAssertEqual(editor.root.standardizedFileURL.path, source.root.standardizedFileURL.path)

        try files.removeItem(at: plate)
        let cube = source.root.appendingPathComponent("Media/look.cube")
        let table = try Data(contentsOf: cube)
        try files.removeItem(at: cube)
        XCTAssertThrowsError(try editor.writeScene(to: target.sceneURL))
        XCTAssertFalse(files.fileExists(atPath: plate.path))
        XCTAssertEqual(try Data(contentsOf: target.sceneURL), original)
        try table.write(to: cube)
        try table.write(to: target.root.appendingPathComponent("Media/look.cube"))
        try editor.writeScene(to: target.sceneURL)
        try files.removeItem(at: source.root)
        let reopened = try Editor(url: target.sceneURL)
        XCTAssertEqual(reopened.root.standardizedFileURL.path, target.root.standardizedFileURL.path)
        XCTAssertTrue(reopened.game.meridianAssets.isEmpty)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: plate.deletingLastPathComponent().path).sorted(),
                       ["draft.exr", "look.cube", "muted.cube", "plate.exr"])
        let plan = try job().plan()
        _ = try RenderSequence.render(plan, base: reopened.root, live: reopened.game, renderer: FrameRenderer.portable(plan))
        XCTAssertEqual(try Compositor.loadImage("picture.0001.exr", root: reopened.root).pixels[0], V3(0, 0, 1))
    }

    @MainActor func testCopiedQueueUsesItsPrivateGradeBeforeAndAfterRelaunch() async throws {
        let output = try folder(), files = FileManager.default
        let source = output.appendingPathComponent("Temporary", isDirectory: true)
        let directory = output.appendingPathComponent("Queue", isDirectory: true)
        let game = Game(terrain: false)
        game.environment.grade = CompositeStack(layers: [.init(kind: .lut3d(LUT3DGrade(path: "replaced.cube")))])
        var item = job()
        item.grade = try media(in: source)
        let queue = RenderQueue(directory: directory)
        let first = try queue.enqueue(item, from: game, base: output, assetRoot: source, copyAssets: true)
        item.output = "retry.####.exr"
        let second = try queue.enqueue(item, from: game, base: output, assetRoot: source, copyAssets: true)
        queue.cancel(second)
        let snapshot = try XCTUnwrap(second.snapshot)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: snapshot.assetRoot.appendingPathComponent("Media").path).sorted(),
                       ["look.cube", "plate.exr"])
        try files.removeItem(at: source)
        await queue.idle()
        XCTAssertEqual(first.status, .done)
        XCTAssertEqual(try Compositor.loadImage("picture.0001.exr", root: output).pixels[0], V3(0, 0, 1))
        let restored = RenderQueue(directory: directory)
        let row = try XCTUnwrap(restored.entries.last)
        let cube = snapshot.assetRoot.appendingPathComponent("Media/look.cube")
        let original = try Data(contentsOf: cube)
        try Data("changed".utf8).write(to: cube)
        restored.resume(row)
        await restored.idle()
        guard case .failed = row.status else { return XCTFail("A changed private look must fail verification") }
        XCTAssertFalse(files.fileExists(atPath: row.outputURL.path))
        try original.write(to: cube)
        restored.resume(row)
        await restored.idle()
        XCTAssertEqual(row.status, .done)
        XCTAssertEqual(try Compositor.loadImage("retry.0001.exr", root: output).pixels[0], V3(0, 0, 1))
    }

    @MainActor func testQueueRejectsMissingLivePlateWithoutLeavingASnapshot() throws {
        let root = try folder(), directory = root.appendingPathComponent("store")
        let game = Game(terrain: false)
        game.environment.grade = try media(in: root)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Media/plate.exr"))
        let queue = RenderQueue(directory: directory)
        XCTAssertThrowsError(try queue.enqueue(job(), from: game, base: root, copyAssets: true))
        XCTAssertTrue(queue.entries.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @MainActor func testSavedQueueReadsTheSceneRootAndVerifiesExternalPlates() async throws {
        let root = try folder(), source = root.appendingPathComponent("Scene", isDirectory: true)
        let files = FileManager.default, store = root.appendingPathComponent("Store")
        let game = Game(terrain: false)
        game.environment.grade = try media(in: source)
        let queue = RenderQueue(directory: store)
        let entry = try queue.enqueue(job(), from: game, base: root, assetRoot: source)
        queue.cancel(entry)
        await queue.idle()
        let plate = source.appendingPathComponent("Media/plate.exr")
        let original = try Data(contentsOf: plate)
        let interrupted = RenderQueue(directory: store)
        let row = try XCTUnwrap(interrupted.entries.first)
        try Data("substitution".utf8).write(to: plate)
        interrupted.resume(row)
        await interrupted.idle()
        guard case .failed = row.status else { return XCTFail("A substituted plate must invalidate the queued job") }
        try original.write(to: plate)
        try files.removeItem(at: source.appendingPathComponent("Media/draft.exr"))
        interrupted.resume(row)
        await interrupted.idle()
        XCTAssertEqual(row.status, .done)
        XCTAssertEqual(try Compositor.loadImage("picture.0001.exr", root: root).pixels[0], V3(0, 0, 1))
    }
}
#endif
