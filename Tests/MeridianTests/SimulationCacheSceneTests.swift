import Foundation
import XCTest
@testable import Meridian

/// Caches hold whatever a save holds, so scene features added beside the
/// cache must come back from it exactly: shapes cut by other shapes, camera
/// entities and the shots through them, and animated shared materials.
final class SimulationCacheSceneTests: XCTestCase {
    private func stage() throws -> Game {
        let game = Game(terrain: false)
        game.usesRecordedAudio = false
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.modelShape(ShapeRecipe(kind: "box"), as: "Cutter")
        var cut = PolyEdit(kind: "boolean", offset: V3(0.5, 0.5, 0.5), mode: "difference")
        cut.modifier.operand = "Cutter"
        try game.modelShape(ShapeRecipe(kind: "box", edits: [cut]), as: "Notched")
        try game.setVisualMaterial(VisualMaterial(color: V3(0.2, 0.2, 0.2), roughness: 0.5), named: "Hull")
        var block = Entity(id: "block", mesh: "Notched", position: D3(0, 3, 0), body: Body(mass: 2))
        block.body?.angularVelocity = V3(2, 5, 1)
        block.visualMaterial = "Hull"
        try game.upsert(block)
        var lens = Entity(id: "Lens", position: D3(0, 2, 8), yaw: 0.1, pitch: -0.1, roll: 0.3)
        lens.camera = CameraRig(focalLength: 50, fStop: 2.8, focusDistance: 8)
        try game.upsert(lens)
        let glow = PropertyTrack(target: .material("Hull"), path: "emission",
                                 keys: [(0, [0, 0, 0]), (30, [4, 2, 0]), (60, [0, 0, 0])], interpolation: .linear)
        let dolly = PropertyTrack(target: .entity("Lens"), path: "position",
                                  keys: [(0, [0, 2, 8]), (60, [3, 2.5, 6])], interpolation: .linear)
        var take = Cutscene(duration: 61, cameras: [CameraKey(tick: 0, position: D3(0, 3, 9), yaw: 0, pitch: -0.2)],
                            tracks: [glow, dolly])
        take.shots = [Shot(name: "push", start: 0, end: 60, camera: "Lens")]
        try game.setCutscene(take, named: "take")
        return game
    }

    func testCachedFramesEqualSteppingForModifiedShapesCameraEntitiesAndMaterialTracks() throws {
        let game = try stage()
        let url = CacheStage.temporary("scene")
        let source = SimulationCacheSource(sequence: "take")
        try SimulationCache.bake(game, source: source, frames: 41, to: url, options: SimulationBakeOptions(keyInterval: 8))
        let stepped = try game.cacheStart(source)
        let player = try SimulationCachePlayer(url: url, scene: game)
        var saves = [Data]()
        for tick in 0...40 {
            if tick > 0 { stepped.step() }
            saves.append(try stepped.save())
        }
        for tick in [40, 5, 17, 0, 33] { XCTAssertEqual(try player.seek(tick).save(), saves[tick], "frame \(tick)") }
        // The restored frame draws what stepping draws: the cut shape, through the lens, with the animated material.
        let frame = try player.seek(15)
        stepped.rewindForTest(to: saves[15])
        XCTAssertEqual(try frame.shapePolygons("Notched").faceCount, try game.shapePolygons("Notched").faceCount)
        XCTAssertEqual(frame.viewCamera.position, stepped.viewCamera.position)
        XCTAssertEqual(frame.viewCamera.roll, stepped.viewCamera.roll)
        XCTAssertEqual(frame.viewCamera.roll ?? 0, 0.3, accuracy: 1e-5, "the view is through the rolled lens")
        let cached = try XCTUnwrap(frame.draws(for: try XCTUnwrap(frame.entities["block"])).first?.material.emission)
        XCTAssertEqual(cached, try XCTUnwrap(stepped.draws(for: try XCTUnwrap(stepped.entities["block"])).first?.material.emission))
        XCTAssertEqual(cached.x, 2, accuracy: 1e-4, "the material track is half way to its key")
        XCTAssertEqual(SimulationCache.status(of: url, scene: game, source: source), .ready(frames: 41, finished: true))
    }

    func testEditingAnOperandShapeMakesTheCacheStale() throws {
        let game = try stage()
        let url = CacheStage.temporary("stale")
        let source = SimulationCacheSource(sequence: "take")
        try SimulationCache.bake(game, source: source, frames: 5, to: url)
        try game.modelShape(ShapeRecipe(kind: "box", radius: 0.7), as: "Cutter")
        guard case .stale(let reasons) = SimulationCache.status(of: url, scene: game, source: source) else {
            return XCTFail("a cache baked with the old cutter is still accepted")
        }
        XCTAssertTrue(reasons.contains { $0.contains("shapes") }, "\(reasons)")
    }
}

private extension Game {
    func rewindForTest(to save: Data) { try! load(save) }
}
