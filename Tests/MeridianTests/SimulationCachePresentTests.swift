import Foundation
import XCTest
@testable import Meridian

final class SimulationCachePresentTests: XCTestCase {
    func testRestoringIntoACopyMatchesSeekingAndStepping() throws {
        let game = Game(terrain: false)
        game.usesRecordedAudio = false
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.upsert(Entity(id: "crate", position: D3(0, 2, 0), velocity: D3(1, 0, 0), body: Body(mass: 1)))
        try game.setCutscene(Cutscene(duration: 40, cameras: [CameraKey(tick: 0, position: D3(0, 2, 8))]), named: "Drop")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("present-\(UUID().uuidString).mcache")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let source = SimulationCacheSource(sequence: "Drop")
        XCTAssertNil(SimulationCache.manifest(of: url))
        try SimulationCache.bake(game, source: source, frames: 41, to: url, options: SimulationBakeOptions(floatBits: nil, keyInterval: 8))
        let manifest = try XCTUnwrap(SimulationCache.manifest(of: url))
        XCTAssertEqual(manifest.source, source)
        XCTAssertEqual(manifest.keyInterval, 8)
        XCTAssertNil(manifest.floatBits)

        let player = try SimulationCachePlayer(url: url, scene: game, source: source)
        let target = try game.fork()
        try target.playCutscene("Drop")
        let stepped = try game.fork()
        try stepped.playCutscene("Drop")
        for n in [1, 2, 3, 17, 9, 40] {
            try player.restore(n, into: target)
            XCTAssertEqual(try target.save(), try player.seek(n).save(), "frame \(n)")
        }
        try player.restore(25, into: target)
        stepped.step(ticks: 25)
        XCTAssertEqual(try target.save(), try stepped.save(), "a restored frame equals the stepped state")
        XCTAssertEqual(target.presentationFraction, 0)
    }
}
