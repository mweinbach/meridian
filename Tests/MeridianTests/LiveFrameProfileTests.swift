#if canImport(MetalKit)
import MetalKit
import XCTest
@testable import Meridian

final class LiveFrameProfileTests: XCTestCase {
    @MainActor func testWarmupDrainsBeforeTimingAndWallTimeIncludesFinalCompletions() throws {
        var time: UInt64 = 0
        let game = Game(terrain: false)
        game.onTick = { _, _ in time += 1_000_000 }
        let settings = try RenderSettings(width: 160, height: 90, scale: 0.5)
        var events = [Int](), slots = [Int]()
        let report = try LiveFrameProfile.run(game, frames: 5, warmup: 2, settings: settings,
                                               renderer: "test", now: { time }) { _, slot in
            let tick = game.tick
            events.append(tick)
            slots.append(slot)
            time += 2_000_000
            return {
                events.append(-tick)
                time += 7_000_000
            }
        }
        XCTAssertEqual(events, [1, 2, -1, -2, 3, 4, 5, -3, 6, -4, 7, -5, -6, -7])
        XCTAssertEqual(slots, [0, 1, 0, 1, 2, 0, 1])
        XCTAssertEqual(report.completedFrames, 5)
        XCTAssertEqual(report.warmup, 2)
        XCTAssertEqual(report.maxPendingFrames, 3)
        XCTAssertEqual(report.elapsedSeconds, 0.05, accuracy: 1e-9)
        XCTAssertEqual(report.completedFramesPerSecond, 100, accuracy: 1e-9)
        XCTAssertEqual(report.cpuSubmissionP50MS, 2)
        XCTAssertEqual(report.cpuSubmissionP95MS, 2)
        XCTAssertEqual(report.cpuFrameP50MS, 3)
        XCTAssertEqual(report.cpuFrameP95MS, 3)
        XCTAssertEqual(report.cpuFrameP99MS, 3)
        XCTAssertEqual(report.slowest.count, 5)
        XCTAssertEqual([report.width, report.height, report.outputWidth, report.outputHeight], [80, 45, 160, 90])
    }

    @MainActor func testSlowSubmissionsReportTheirOwnTransferAndSkipWarmup() throws {
        let game = Game(terrain: false)
        var elapsed: UInt64 = 0, metrics = TextureResidency()
        let result = try LiveFrameProfile.run(game, frames: 6, warmup: 1,
            settings: RenderSettings(width: 32, height: 32), renderer: "test",
            residency: { metrics }, now: { elapsed }) { _,_ in
                let weight = game.tick == 1 ? 99 : game.tick
                metrics.uploadBytes = weight * 10
                metrics.prefetchUploadBytes = weight
                elapsed += UInt64(weight) * 1_000_000
                return {}
            }
        XCTAssertEqual(result.slowest.map(\.tick), [7,6,5,4,3])
        XCTAssertEqual(result.cpuFrameP99MS, 7)
        XCTAssertEqual(result.slowest.first?.submissionMS, 7)
        XCTAssertEqual(result.slowest.first?.uploadBytes, 70)
        XCTAssertEqual(result.slowest.first?.prefetchUploadBytes, 7)
    }

    @MainActor func testSubmissionOrCompletionErrorDrainsOtherCommittedFrames() throws {
        enum Failure: Error { case encode, complete }
        for failure in [Failure.encode, .complete] {
            let game = Game(terrain: false)
            var drained = [Int]()
            let settings = try RenderSettings(width: 16, height: 16)
            XCTAssertThrowsError(try LiveFrameProfile.run(game, frames: 5, warmup: 1, settings: settings,
                                                           renderer: "test") { _, _ in
                let tick = game.tick
                if failure == .encode && tick == 4 { throw failure }
                return {
                    drained.append(tick)
                    if failure == .complete && tick == 2 { throw failure }
                }
            }) { XCTAssertEqual($0 as? Failure, failure) }
            XCTAssertEqual(drained, failure == .encode ? [1, 2, 3] : [1, 2, 3, 4])
        }
    }

    @MainActor func testOffscreenSDRPassWritesThreeIndependentPrivateTargets() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        var backends: [AppleRenderer.Backend] = [.classic]
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported { backends.append(.metal4) }
        #endif
        for backend in backends {
            let renderer = try AppleRenderer(backend: backend)
            let settings = try RenderSettings(width: 96, height: 54, scale: 0.5)
            let targets = try (0..<3).map { _ in
                try metalTarget(.bgra8Unorm_srgb, width: 96, height: 54, device: renderer.device, usage: [])
            }
            let source = Mesh.cube()
            var waits = [MetalCompletion]()
            for (index, target) in targets.enumerated() {
                var light = V3.zero
                light[index] = 3
                // Only the correct pose for this slot covers its center
                // pixel. A reused vertex buffer would move it off screen.
                let shift = Float(index - 1) * 2
                var vertices = source.vertices
                for i in vertices.indices { vertices[i].position.x += shift }
                let pose = Mesh(deforming: source, vertices: vertices)
                let panel = Draw(mesh: pose, material: Material(color: .zero, emission: light),
                                 offset: V3(-4*shift, 0, -3), scale: V3(4, 3, 1))
                let scene = RenderScene(camera: Camera(), draws: [panel], sunColor: .zero, fogDensity: 0)
                waits.append(try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(target))))
            }
            for wait in waits { try wait() }

            // Read only in this test, after the three presentation passes completed.
            let queue = try XCTUnwrap(renderer.device.makeCommandQueue())
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let readback = try XCTUnwrap(renderer.device.makeBuffer(length: 3 * 256, options: .storageModeShared))
            let copy = try XCTUnwrap(command.makeBlitCommandEncoder())
            for (index, target) in targets.enumerated() {
                copy.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 48, y: 27, z: 0),
                          sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: readback,
                          destinationOffset: index * 256, destinationBytesPerRow: 256, destinationBytesPerImage: 256)
            }
            copy.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            XCTAssertNil(command.error)
            for index in 0..<3 {
                let pixel = readback.contents().advanced(by: index * 256).assumingMemoryBound(to: UInt8.self)
                XCTAssertGreaterThan(pixel[2 - index], 150, renderer.name)
                XCTAssertLessThan(pixel[(3 - index) % 3], 100, renderer.name)
                XCTAssertEqual(pixel[3], 255)
            }
            let game = Game(terrain: false)
            let report = try LiveFrameProfile.measure(game, frames: 7, warmup: 4, settings: settings, renderer: renderer)
            XCTAssertEqual(game.tick, 11)
            XCTAssertEqual(report.completedFrames, 7)
            XCTAssertGreaterThan(report.completedFramesPerSecond, 0)
            XCTAssertGreaterThanOrEqual(report.cpuSubmissionP95MS, report.cpuSubmissionP50MS)
        }
    }
}
#endif
