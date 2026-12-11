import XCTest
@testable import Meridian

final class StreamingProfileTests: XCTestCase {
    func testPreparedSectorIsInvisibleUntilConsumedAndEditsInvalidateIt() async throws {
        let stream = TerrainStream(seed: 17)
        let first = D3(0, 22, 12.1), next = D3(0, 22, 11.9)
        let before = stream.draws(around: first)
        let count = stream.residentCount
        stream.prefetch(around: next)
        XCTAssertEqual(stream.sectorLoads, 1)
        XCTAssertEqual(stream.residentCount, count)
        let deadline = ContinuousClock.now + .seconds(45)
        while !stream.prefetchReady && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(stream.prefetchReady)
        XCTAssertTrue(before[0].mesh === stream.draws(around: first)[0].mesh)
        let swapped = stream.draws(around: next)
        XCTAssertEqual(stream.prefetchedLoads, 1)
        XCTAssertEqual(stream.sectorLoads, 2)
        XCTAssertEqual(stream.residentCount, count)
        let fresh = TerrainStream(seed: 17).draws(around: next)
        XCTAssertEqual(swapped.map(\.offset), fresh.map(\.offset))
        XCTAssertEqual(swapped.map { $0.mesh.indices.count }, fresh.map { $0.mesh.indices.count })
        for (a, b) in zip(swapped, fresh) { XCTAssertEqual(a.mesh.vertices.first?.position, b.mesh.vertices.first?.position) }
        stream.prefetch(around: first)
        stream.replaceEdits([TerrainEdit(center: SIMD2(0, 12), radius: 4, mode: .flatten, value: 42)])
        _ = stream.draws(around: first)
        XCTAssertEqual(stream.height(x: 0, z: 12), 42)
        XCTAssertEqual(stream.prefetchedLoads, 1)
    }

    func testProfilerIncludesAudioAndDoesNotAdvanceOriginal() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(40, 1, 40), solid: true))
        game.setView(.firstPerson, at: .zero)
        let before = try game.save()
        let renderer = SoftwareRenderer()
        var calls = 0
        let report = try FrameProfile.measure(game, frames: 5, warmup: 2,
                                               settings: RenderSettings(width: 64, height: 36, scale: 0.5),
                                               renderer: "Software", input: Input(move: V3(0, 0, 4))) { scene, settings in
            calls += 1
            return renderer.render(scene, settings: settings)
        }
        XCTAssertEqual(calls, 7)
        XCTAssertEqual(report.frames, 5)
        XCTAssertEqual([report.width, report.height, report.outputWidth, report.outputHeight], [32, 18, 64, 36])
        XCTAssertEqual(report.maxFootstepVoices, 1)
        XCTAssertGreaterThan(report.peakSample, 0)
        XCTAssertGreaterThanOrEqual(report.total.p95, report.total.median)
        XCTAssertGreaterThan(report.total.mean, 0)
        XCTAssertEqual(report.slowest.first?.totalMS, report.total.maximum)
        XCTAssertEqual(before, try game.save())
    }
}
