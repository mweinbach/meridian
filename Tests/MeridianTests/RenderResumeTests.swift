import Foundation
import XCTest
@testable import Meridian

final class RenderResumeTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func job(_ output: String) -> RenderJobItem {
        var item = RenderJobItem(output: output)
        item.width = 32
        item.height = 16
        item.renderer = .software
        item.ticks = 2
        return item
    }

    @discardableResult
    private func run(_ item: RenderJobItem, _ game: Game, _ base: URL,
                     renderer: FrameRenderer? = nil) throws -> RenderItemReport {
        let plan = try item.plan()
        return try RenderSequence.render(plan, base: base, live: game, renderer: renderer ?? FrameRenderer.portable(plan))
    }

    func testSamePatternValidatesDimensionsLookSceneAndPolicy() throws {
        let root = try folder(), game = Game(terrain: false)
        for ext in ["png", "exr"] {
            var item = job("size.####." + ext)
            XCTAssertEqual(try run(item, game, root).written, 1)
            let file = root.appendingPathComponent("size.0001." + ext)
            item.name = "Same picture"
            item.resume = true
            XCTAssertEqual(try run(item, game, root).skipped, 1)
            item.width = 64
            item.height = 32
            XCTAssertEqual(try run(item, game, root).written, 1)
            let bytes = try Data(contentsOf: file)
            if ext == "png" {
                XCTAssertEqual(Array(bytes[16..<24]), [0, 0, 0, 64, 0, 0, 0, 32])
            } else {
                let layers = try ImageLayers(exr: bytes)
                XCTAssertEqual([layers.width, layers.height], [64, 32])
            }
            game.camera.yaw += 0.2
            XCTAssertEqual(try run(item, game, root).written, 1)
            game.environment.sunColor *= 0.5
            XCTAssertEqual(try run(item, game, root).written, 1)
            item.exposure = 1
            XCTAssertEqual(try run(item, game, root).written, 1)
            item.resume = false
            XCTAssertThrowsError(try run(item, game, root))
            item.overwrite = true
            XCTAssertEqual(try run(item, game, root).written, 1)
            item.resume = nil
            item.overwrite = nil
            XCTAssertEqual(try run(item, game, root).skipped, 1)
        }
    }

    func testInPlaceTextureEditInvalidatesEqualSceneJSON() throws {
        let root = try folder(), game = Game(terrain: false), item = job("asset.####.png")
        let source = root.appendingPathComponent("tile.png")
        func save(_ color: V3) throws {
            let tile = HDRFrame(width: 1, height: 1, pixels: [color])
            try tile.png(settings: RenderSettings(width: 2, height: 2)).write(to: source)
        }
        try save(V3(1, 0, 0))
        try game.register(SceneAsset(kind: "texture", path: "tile.png"), as: "tile", assetRoot: root)
        try game.upsert(Entity(id: "box", position: D3(0, 0, -3), texture: "tile"))
        let data = try game.save()
        XCTAssertEqual(try run(item, game, root).written, 1)
        XCTAssertEqual(try run(item, game, root).skipped, 1)
        try save(V3(0, 1, 0))
        let other = Game(terrain: false)
        try other.load(data, assetRoot: root)
        XCTAssertEqual(try other.save(), data)
        XCTAssertEqual(try run(item, other, root).written, 1)
        XCTAssertEqual(try run(item, other, root).skipped, 1)
    }

    func testActiveCompositorImageInvalidatesResumeWithoutAnAssetRegistration() throws {
        let root = try folder(), game = Game(terrain: false)
        let plate = root.appendingPathComponent("plate.exr")
        func write(_ color: V3) throws {
            try HDRFrame(width: 2, height: 2, pixels: Array(repeating: color, count: 4)).writeEXR(to: plate)
        }
        let grade = CompositeStack(graph: CompositeGraph(nodes: [
            .init(id: "plate", kind: .image, path: "plate.exr"),
            .init(id: "draft", kind: .image, path: "unused.exr")
        ], output: "plate"))
        var item = job("look.####.exr")
        item.grade = grade
        try write(V3(1, 0, 0))
        XCTAssertEqual(try run(item, game, root).written, 1)
        XCTAssertEqual(try run(item, game, root).skipped, 1)
        try write(V3(0, 1, 0))
        XCTAssertEqual(try run(item, game, root).written, 1)
        let result = try Compositor.loadImage("look.0001.exr", root: root)
        XCTAssertEqual(result.pixels[0], V3(0, 1, 0))
        XCTAssertEqual(try run(item, game, root).skipped, 1)

        try game.setCutscene(Cutscene(duration: 4, cameras: [CameraKey(tick: 0, position: D3(0, 0, 2))]), named: "take")
        let top = EditVideoClip(clip: EditClip(sequence: "take", grade: grade), at: 0)
        try game.setEdit(Edit(clips: [EditClip(sequence: "take")], videoTracks: [top]), named: "cut")
        item.output = "cut.####.exr"
        item.grade = nil
        item.ticks = nil
        item.edit = "cut"
        XCTAssertEqual(try run(item, game, root).written, 2)
        XCTAssertEqual(try run(item, game, root).skipped, 2)
        try write(V3(0, 0, 1))
        XCTAssertEqual(try run(item, game, root).written, 2)
        XCTAssertEqual(try Compositor.loadImage("cut.0001.exr", root: root).pixels[0], V3(0, 0, 1))
    }

    func testGradeLUTContentsAreInputsEvenWhenTheJobDoesNotChange() throws {
        let root = try folder(), game = Game(terrain: false)
        var item = job("look.####.png")
        let path = root.appendingPathComponent("look.cube")
        item.grade = CompositeStack(layers: [
            CompositeLayer(kind: .lut3d(LUT3DGrade(path: "look.cube")))
        ])
        let table = "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n"
        try Data(table.utf8).write(to: path)
        XCTAssertEqual(try run(item, game, root).written, 1)
        XCTAssertEqual(try run(item, game, root).skipped, 1)
        try Data(table.replacingOccurrences(of: "1 1 1", with: "0 1 1").utf8).write(to: path)
        XCTAssertEqual(try run(item, game, root).written, 1)
    }

    func testPassListSidecarsAndInterruptedSet() throws {
        let root = try folder(), game = Game(terrain: false)
        var item = job("passes.####.exr")
        item.passes = [.depth]
        item.passFiles = true
        try run(item, game, root)
        let depth = root.appendingPathComponent("passes.depth.0001.exr")
        let existing = try Data(contentsOf: depth)
        item.passes = [.motion, .depth]
        XCTAssertEqual(try run(item, game, root).written, 1)
        item.passes?.reverse()
        XCTAssertEqual(try run(item, game, root).skipped, 1)
        let beauty = root.appendingPathComponent("passes.0001.exr")
        XCTAssertNotNil(try ImageLayers(exr: Data(contentsOf: beauty)).channels["motion.u"])
        try existing.prefix(40).write(to: depth)
        XCTAssertEqual(try run(item, game, root).written, 1)
        XCTAssertEqual(try Data(contentsOf: depth), existing)
        try FileManager.default.removeItem(at: depth)
        XCTAssertEqual(try run(item, game, root).written, 1)
        XCTAssertEqual(try run(item, game, root).skipped, 1)
        item.passFiles = false
        XCTAssertEqual(try run(item, game, root).written, 1)
        item.passes = [.depth]
        XCTAssertEqual(try run(item, game, root).written, 1)
        XCTAssertNil(try ImageLayers(exr: Data(contentsOf: beauty)).channels["motion.u"])
        XCTAssertEqual(try Data(contentsOf: depth), existing, "unused sidecars are left alone")
    }

    func testForeignFilesAndLostMetadataRequireExplicitOverwrite() throws {
        let root = try folder(), game = Game(terrain: false)
        var item = job("owned.####.png")
        let file = root.appendingPathComponent("owned.0001.png")
        let unrelated = HDRFrame.png(width: 1, height: 1, rgb: [5, 7, 9])
        try unrelated.write(to: file)
        XCTAssertTrue(FrameFile.isComplete(file))
        XCTAssertThrowsError(try run(item, game, root))
        XCTAssertEqual(try Data(contentsOf: file), unrelated)
        item.overwrite = true
        try run(item, game, root)
        item.overwrite = nil
        try unrelated.write(to: file)
        XCTAssertThrowsError(try run(item, game, root))
        XCTAssertEqual(try Data(contentsOf: file), unrelated)
        let receipt = root.appendingPathComponent(".meridian-resume/owned.0001.png.json")
        try Data("{".utf8).write(to: receipt)
        XCTAssertThrowsError(try run(item, game, root))
        XCTAssertEqual(try Data(contentsOf: file), unrelated)
        try FileManager.default.removeItem(at: receipt)
        XCTAssertThrowsError(try run(item, game, root))
        XCTAssertEqual(try Data(contentsOf: file), unrelated)
    }

    func testRendererFailureLeavesOnlyCommittedFramesReusable() throws {
        let root = try folder(), game = Game(terrain: false)
        var item = job("break.####.png")
        item.ticks = 6
        let real = try FrameRenderer.portable(item.plan())
        var drawn = 0
        let interrupted = FrameRenderer(name: real.name, indirect: real.indirect) { scene, settings, seed in
            drawn += 1
            if drawn == 2 { throw CancellationError() }
            return try real.render(scene, settings, seed)
        }
        XCTAssertThrowsError(try run(item, game, root, renderer: interrupted))
        let retry = try run(item, game, root)
        XCTAssertEqual([retry.written, retry.skipped], [2, 1])
        XCTAssertEqual(try run(item, game, root).skipped, 3)
    }

    func testPartialEncodingDoesNotPublishAPassSetOrReplaceThePreviousFrame() throws {
        let root = try folder(), game = Game(terrain: false)
        var item = job("commit.####.png")
        try run(item, game, root)
        let first = root.appendingPathComponent("commit.0001.png")
        let before = try Data(contentsOf: first)
        item.passes = [.depth]
        let plan = try item.plan()
        let store = try RenderFrameStore(plan, game: game, base: root, renderer: FrameRenderer.portable(plan),
                                         ticks: 2, frames: 0..<1)
        XCTAssertThrowsError(try store.write(0) { url in
            try Data("unfinished".utf8).write(to: url(plan.path(frame: 0)))
            throw CancellationError()
        })
        XCTAssertEqual(try Data(contentsOf: first), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("commit.depth.0001.exr").path))
        item.passes = nil
        XCTAssertEqual(try run(item, game, root).skipped, 1)
    }

    func testReplacingOnlyTheIndependentTrackCacheInvalidatesResume() throws {
        let root = try folder(), game = Game(terrain: false)
        try game.upsert(Entity(id: "falling", position: D3(0, 1, 0), body: Body(mass: 1)))
        let camera = CameraKey(tick: 0, position: D3(0, 0, 4))
        try game.setCutscene(Cutscene(duration: 2, cameras: [camera]), named: "base")
        try game.setCutscene(Cutscene(duration: 12, cameras: [camera]), named: "inset")
        let top = EditVideoClip(clip: EditClip(sequence: "inset", start: 10), at: 0)
        try game.setEdit(Edit(clips: [EditClip(sequence: "base")], videoTracks: [top]), named: "cut")

        // Encode the falling body's height so the two bake qualities give distinct pixels.
        let probe = FrameRenderer(name: "height", indirect: false) { scene, settings, _ in
            let height = try XCTUnwrap(scene.allDraws.first).offset.y
            return HDRFrame(width: settings.width, height: settings.height,
                            pixels: Array(repeating: V3(repeating: height), count: settings.width * settings.height))
        }
        for timed in [false, true] {
            let cache = root.appendingPathComponent("inset.mcache")
            let source = SimulationCacheSource(sequence: "inset")
            var item = job("cut-\(timed).####.exr")
            item.ticks = nil
            item.edit = "cut"
            item.cache = "{sequence}.mcache"
            if timed { item.subTick = .blend }
            let output = "cut-\(timed).0001.exr"
            func bake(_ substeps: Int) throws {
                try SimulationCache.bake(game, source: source, frames: 12, to: cache,
                                         options: .init(quality: .init(substeps: substeps), replace: true))
            }
            try bake(1)
            XCTAssertEqual(try run(item, game, root, renderer: probe).written, 1)
            let before = try Compositor.loadImage(output, root: root).pixels[0]
            XCTAssertEqual(try run(item, game, root, renderer: probe).skipped, 1)
            try bake(8)
            XCTAssertEqual(try run(item, game, root, renderer: probe).written, 1)
            XCTAssertNotEqual(try Compositor.loadImage(output, root: root).pixels[0], before)
            XCTAssertEqual(try run(item, game, root, renderer: probe).skipped, 1)
        }
    }

    func testSteppedAndTimedSequencesAndEditsShareResumeRules() throws {
        let root = try folder(), game = Game(terrain: false)
        try game.setCutscene(Cutscene(duration: 4, cameras: [CameraKey(tick: 0, position: D3(0, 0, 2))]), named: "take")
        try game.setEdit(Edit(clips: [EditClip(sequence: "take")]), named: "cut")
        for timed in [false, true] {
            for edit in [false, true] {
                var item = job("\(timed)-\(edit).####.exr")
                item.ticks = nil
                if edit { item.edit = "cut" } else { item.sequence = "take" }
                if timed { item.subTick = .blend }
                XCTAssertEqual(try run(item, game, root).written, 2)
                XCTAssertEqual(try run(item, game, root).skipped, 2)
                item.width = 64
                XCTAssertEqual(try run(item, game, root).written, 2)
                if timed || edit {
                    item.frameRange = [2, 2]
                    XCTAssertEqual(try run(item, game, root).skipped, 1)
                }
                try game.setCutscene(Cutscene(duration: 4, cameras: [CameraKey(tick: 0, position: D3(1, 0, 3))]), named: "take")
                XCTAssertEqual(try run(item, game, root).skipped, 0)
                try game.setCutscene(Cutscene(duration: 4, cameras: [CameraKey(tick: 0, position: D3(0, 0, 2))]), named: "take")
            }
        }
    }
}
