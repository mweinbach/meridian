#if canImport(Darwin) || canImport(Glibc)
import Foundation
import Dispatch
import XCTest
@testable import Meridian

final class RenderFarmTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func item(_ output: String = "frames/take.####.png") -> RenderJobItem {
        var item = RenderJobItem(output: output)
        item.width = 32
        item.height = 16
        item.fps = 30
        item.renderer = .software
        item.scene = "take.scene.json"
        item.ticks = 10
        return item
    }

    private func inputs(_ items: [RenderJobItem], in root: URL, scene: Game? = nil) throws {
        let game = scene ?? Game(terrain: false)
        try game.save().write(to: root.appendingPathComponent("take.scene.json"))
        try JSONEncoder().encode(RenderJob(items: items)).write(to: root.appendingPathComponent("job.json"))
    }

    func testDistributedEditUsesTheExactPictureRate() throws {
        let root = try folder(), scene = Game(terrain: false)
        try scene.setCutscene(Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: .zero)]), named: "take")
        try scene.setEdit(Edit(clips: [.init(sequence: "take")], fps: 24_000, fpsDenominator: 1001), named: "cut")
        var edit = item()
        edit.ticks = nil
        edit.edit = "cut"
        edit.fps = 24_000
        edit.fpsDenominator = 1001
        try inputs([edit], in: root, scene: scene)
        let farm = try RenderFarm.create(in: root, framesPerChunk: 6, workerLimit: 1)
        XCTAssertEqual(try farm.status().totalFrames, 24)
    }

    func testTwoWorkersOutOfOrderMatchSingleMachineIncludingPassesRangesAndEdits() throws {
        let root = try folder(), other = try folder(), scene = Game(terrain: false)
        let keys = [CameraKey(tick: 0, position: D3(0, 1, 3)), CameraKey(tick: 9, position: D3(1, 1, 3))]
        try scene.setCutscene(Cutscene(duration: 12, cameras: keys), named: "take")
        try scene.upsert(Entity(id: "box", position: D3(0, 1, 0)))
        try scene.setEdit(Edit(clips: [EditClip(sequence: "take")]), named: "cut")
        var sequence = item()
        sequence.firstFrame = 1001
        sequence.fps = 24
        sequence.ticks = 12
        sequence.sequence = "take"
        sequence.passes = [.depth, .motion]
        var timed = item("frames/blur.####.exr")
        timed.sequence = "take"
        timed.subTick = .blend
        timed.frameRange = [2, 4]
        var edit = item("frames/edit.####.png")
        edit.ticks = nil
        edit.edit = "cut"
        edit.frameRange = [1, 4]
        let items = [sequence, timed, edit]
        try inputs(items, in: root, scene: scene)
        try inputs(items, in: other, scene: scene)
        let a = try RenderFarm.create(in: root, framesPerChunk: 2, workerLimit: 2)
        let b = try RenderFarm(directory: root)
        let initial = try a.status()
        XCTAssertEqual(initial.totalFrames, 12)
        XCTAssertEqual(initial.totalChunks, 7)
        XCTAssertGreaterThan(initial.workerBytes, 0)
        XCTAssertGreaterThan(initial.outputBytes, initial.stagingBytes)
        XCTAssertNil(initial.etaSeconds)
        let first = try XCTUnwrap(a.claim(worker: "one"))
        let second = try XCTUnwrap(b.claim(worker: "two"))
        XCTAssertEqual([first.first, first.last, second.first, second.last], [1001, 1002, 1003, 1004])
        XCTAssertNil(try b.claim(worker: "third"))
        let later = try b.render(second, renderer: { try FrameRenderer.portable($0) })
        try b.finish(second, report: later)
        XCTAssertEqual(try a.status().sampledFrames, 2)
        XCTAssertNotNil(try a.status().etaSeconds)
        let earlier = try a.render(first, renderer: { try FrameRenderer.portable($0) })
        try a.finish(first, report: earlier)
        for _ in 2..<initial.totalChunks {
            XCTAssertNotNil(try b.work(worker: "two"))
        }
        XCTAssertNil(try a.work(worker: "one"))
        XCTAssertEqual(try a.status().completedFrames, 12)
        XCTAssertEqual(try a.status().etaSeconds, 0.0)
        try a.verify()

        for item in items {
            let plan = try item.plan()
            let renderer = try FrameRenderer.portable(plan)
            let report = try RenderSequence.render(plan, base: other, renderer: renderer)
            XCTAssertEqual(report.written, report.frames)
        }
        func collect(_ directory: URL) throws -> [String: Data] {
            let frames = directory.appendingPathComponent("frames")
            let files = try FileManager.default.contentsOfDirectory(atPath: frames.path).filter { !$0.hasPrefix(".") }
            return try Dictionary(uniqueKeysWithValues: files.map { ($0, try Data(contentsOf: frames.appendingPathComponent($0))) })
        }
        let shared = try collect(root), local = try collect(other)
        XCTAssertEqual(shared.count, 22)
        XCTAssertEqual(shared, local)
        for item in items {
            let plan = try item.plan()
            let resumed = try RenderSequence.render(plan, base: root, renderer: FrameRenderer.portable(plan))
            XCTAssertEqual(resumed.skipped, resumed.frames, "single-machine resume must accept every shared receipt")
        }
    }

    func testSimultaneousClaimsAreExclusiveAndWorkerLimitIsGlobal() throws {
        let root = try folder()
        try inputs([item()], in: root)
        let farm = try RenderFarm.create(in: root, framesPerChunk: 1, workerLimit: 2)
        DispatchQueue.concurrentPerform(iterations: 6) { index in
            do { _ = try farm.claim(worker: "worker-\(index)") }
            catch { XCTFail(error.localizedDescription) }
        }
        let status = try farm.status()
        XCTAssertEqual(status.active.map(\.chunk).sorted(), [0, 1])
        XCTAssertEqual(Set(status.active.map(\.worker)).count, 2)
        let busy = try XCTUnwrap(status.active.first)
        XCTAssertThrowsError(try farm.claim(worker: busy.worker))
        XCTAssertThrowsError(try RenderFarm.create(in: root))
        XCTAssertEqual(try farm.status().active.count, 2)
    }

    func testCrashedWriterHeartbeatExpiryAndFencingEvenWithSameWorkerID() throws {
        let root = try folder()
        try inputs([item()], in: root)
        let original = try RenderFarm.create(in: root, framesPerChunk: 3, workerLimit: 1, leaseSeconds: 30)
        let peer = try RenderFarm(directory: root)
        let now = Date()
        let old = try XCTUnwrap(original.claim(worker: "mac", at: now.addingTimeInterval(-55)))
        try original.heartbeat(old, at: now.addingTimeInterval(-28))
        XCTAssertNil(try peer.claim(worker: "peer", at: now.addingTimeInterval(-10)))
        let successor = try XCTUnwrap(peer.claim(worker: "mac", at: now.addingTimeInterval(3)))
        XCTAssertEqual(successor.frames, old.frames)
        XCTAssertNotEqual(old.token, successor.token)
        XCTAssertThrowsError(try original.heartbeat(old))
        XCTAssertThrowsError(try original.publish(old, frame: 0) { XCTFail("Late publication") })
        XCTAssertThrowsError(try peer.publish(successor, frame: 3) { XCTFail("Outside range") })
        try original.release(old)
        XCTAssertEqual(try peer.status().active.first?.token, successor.token)
        // Simulate a process lost after the files were installed but before its chunk checkpoint.
        let report = try peer.render(successor, renderer: { try FrameRenderer.portable($0) })
        XCTAssertEqual(report.written, 3)
        let retry = try XCTUnwrap(original.claim(worker: "replacement", at: now.addingTimeInterval(300)))
        XCTAssertEqual(retry.frames, successor.frames)
        XCTAssertThrowsError(try peer.finish(successor, report: report))
        let resumed = try original.render(retry, renderer: { try FrameRenderer.portable($0) })
        XCTAssertEqual([resumed.written, resumed.skipped], [0, 3])
        try original.finish(retry, report: resumed)
        XCTAssertEqual(try original.status().completedFrames, 3)
    }

    func testInterruptedWriterRetriesOnlyUncommittedFramesAndVerifiesAllPasses() throws {
        let root = try folder()
        var job = item()
        job.passes = [.depth]
        try inputs([job], in: root)
        let farm = try RenderFarm.create(in: root, framesPerChunk: 5)
        var calls = 0
        XCTAssertThrowsError(try farm.work(worker: "first", renderer: { plan in
            let real = try FrameRenderer.portable(plan)
            return FrameRenderer(name: real.name, indirect: real.indirect) { scene, settings, seed in
                calls += 1
                if calls == 2 { throw CancellationError() }
                return try real.render(scene, settings, seed)
            }
        }))
        XCTAssertTrue(try farm.status().active.isEmpty)
        XCTAssertEqual(try farm.status().completedFrames, 0)
        let retry = try XCTUnwrap(farm.work(worker: "second"))
        XCTAssertEqual([retry.written, retry.skipped], [4, 1])
        let pass = root.appendingPathComponent("frames/take.depth.0003.exr")
        let good = try Data(contentsOf: pass)
        try good.prefix(8).write(to: pass)
        try farm.verify()
        XCTAssertEqual(try farm.status().completedFrames, 0)
        let repair = try XCTUnwrap(farm.work(worker: "first"))
        XCTAssertEqual([repair.written, repair.skipped], [1, 4])
        XCTAssertEqual(try Data(contentsOf: pass), good)
        try farm.verify()
        XCTAssertEqual(try farm.status().completedFrames, 5)
        try Data("foreign frame".utf8).write(to: pass)
        XCTAssertThrowsError(try farm.verify())
        XCTAssertEqual(try farm.status().mode, .paused)
        XCTAssertEqual(try farm.status().completedFrames, 0)
        XCTAssertEqual(try Data(contentsOf: pass), Data("foreign frame".utf8))
    }

    func testPauseDuringEncodingFencesPublicationAndCancelIsTerminal() throws {
        let root = try folder()
        try inputs([item()], in: root)
        let farm = try RenderFarm.create(in: root, framesPerChunk: 2)
        let beauty = root.appendingPathComponent("frames/take.0001.png")
        XCTAssertThrowsError(try farm.work(worker: "one", renderer: { plan in
            let real = try FrameRenderer.portable(plan)
            return FrameRenderer(name: real.name, indirect: real.indirect) { scene, settings, seed in
                let rendered = try real.render(scene, settings, seed)
                try farm.setMode(.paused)
                return rendered
            }
        }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: beauty.path))
        XCTAssertNil(try farm.claim(worker: "two"))
        try farm.setMode(.running)
        XCTAssertEqual(try farm.work(worker: "two")?.written, 2)
        let bytes = try Data(contentsOf: beauty)
        let late = try XCTUnwrap(farm.claim(worker: "one"))
        try farm.setMode(.cancelled)
        XCTAssertThrowsError(try farm.publish(late, frame: 2) { XCTFail("Cancelled") })
        XCTAssertThrowsError(try farm.setMode(.running))
        XCTAssertNil(try farm.work(worker: "two"))
        XCTAssertEqual(try Data(contentsOf: beauty), bytes)
    }

    func testRejectsChangedAssetsSettingsRendererAndForeignOutputs() throws {
        let root = try folder(), scene = Game(terrain: false)
        let file = root.appendingPathComponent("tile.png")
        func paint(_ color: V3) throws {
            let tile = HDRFrame(width: 1, height: 1, pixels: [color])
            try tile.png(settings: RenderSettings(width: 2, height: 2)).write(to: file)
        }
        try paint(V3(1, 0, 0))
        try scene.register(SceneAsset(kind: "texture", path: "tile.png"), as: "tile", assetRoot: root)
        try scene.upsert(Entity(id: "box", position: D3(0, 0, -3), texture: "tile"))
        var job = item()
        try inputs([job], in: root, scene: scene)
        let farm = try RenderFarm.create(in: root)
        let original = try Data(contentsOf: root.appendingPathComponent("job.json"))
        try paint(V3(0, 1, 0))
        XCTAssertThrowsError(try farm.work(worker: "incompatible"))
        try paint(V3(1, 0, 0))
        XCTAssertThrowsError(try farm.work(worker: "wrong-renderer", renderer: { plan in
            let real = try FrameRenderer.portable(plan)
            return FrameRenderer(name: "Another renderer", indirect: real.indirect, render: real.render)
        }))
        job.width = 64
        try inputs([job], in: root, scene: scene)
        XCTAssertThrowsError(try farm.work(worker: "changed-job"))
        try original.write(to: root.appendingPathComponent("job.json"))
        let output = root.appendingPathComponent("frames")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let foreign = output.appendingPathComponent("take.0001.png")
        let data = Data("belongs to another render".utf8)
        try data.write(to: foreign)
        XCTAssertThrowsError(try farm.work(worker: "one"))
        XCTAssertEqual(try Data(contentsOf: foreign), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("take.0002.png").path))
        XCTAssertEqual(try farm.status().completedFrames, 0)
    }

    func testValidLocalFrameWithDifferentProvenanceIsPreserved() throws {
        let root = try folder()
        var other = item()
        try inputs([other], in: root)
        other.width = 64
        let plan = try other.plan()
        _ = try RenderSequence.render(plan, base: root, renderer: FrameRenderer.portable(plan))
        let url = root.appendingPathComponent(plan.path(frame: 0))
        let bytes = try Data(contentsOf: url)
        let farm = try RenderFarm.create(in: root)
        XCTAssertThrowsError(try farm.work(worker: "strict"))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try farm.status().completedChunks, 0)
        let resumed = try RenderSequence.render(plan, base: root, renderer: FrameRenderer.portable(plan))
        XCTAssertEqual(resumed.skipped, resumed.frames)
    }

    func testRejectsUnsafePlansBeforePublishingMetadata() throws {
        let root = try folder()
        for output in ["frames/final.mov", "../outside.####.png", "/tmp/path.####.exr", "frames/../escape.####.png"] {
            try inputs([item(output)], in: root)
            XCTAssertThrowsError(try RenderFarm.create(in: root))
        }
        var shot = item()
        shot.overwrite = true
        try inputs([shot], in: root)
        XCTAssertThrowsError(try RenderFarm.create(in: root))
        shot.overwrite = false
        shot.passes = [.depth]
        try inputs([shot, item("frames/take.depth.##.exr")], in: root)
        XCTAssertThrowsError(try RenderFarm.create(in: root))
        try inputs([item()], in: root)
        let outside = try folder()
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("frames"), withDestinationURL: outside)
        XCTAssertThrowsError(try RenderFarm.create(in: root))
        XCTAssertThrowsError(try RenderFarm.create(in: root, workerLimit: 0))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".meridian-farm").path))
    }
}
#endif
