import Foundation
import XCTest
@testable import Meridian

/// A shape bound to an authored skeleton, through the features built beside
/// rigging: simulation caches and USD export.
final class RigSceneTests: XCTestCase {
    private let bulge = ShapeKeySource.edits([PolyEdit(kind: "transform", select: PolySelector(
        kind: "box", element: .vertex, low: V3(-1, 1.3, -1), high: V3(1, 3, 1)), scale: V3(1.2, 1, 1.2), pivot: .zero)])

    private static func all(_ prim: USDPrim) -> [USDPrim] { [prim] + prim.children.flatMap(all) }

    /// The bound tube bending at the elbow while a key widens its forearm.
    private func stage() throws -> Game {
        let game = try RigFixture.game()
        game.usesRecordedAudio = false
        try game.setShapeKey("bulge", on: "arm", from: bulge)
        try game.setShapeKeyValue("bulge", 0, on: "arm", entity: "hero")
        try game.setPoseClip(RigFixture.bend(), named: "Bend")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Bend"
        try game.upsert(hero)
        let grow = PropertyTrack(target: .entity("hero"), path: "shapeKey.bulge", keys: [(0, [0]), (60, [1])], interpolation: .linear)
        try game.setCutscene(Cutscene(duration: 61, cameras: [CameraKey(tick: 0, position: D3(0, 1, 6))], tracks: [grow]), named: "take")
        return game
    }

    func testCachedFramesPresentTheSameBentAndKeyedSurfaceAsStepping() throws {
        let game = try stage()
        let url = CacheStage.temporary("rig")
        let source = SimulationCacheSource(sequence: "take")
        try SimulationCache.bake(game, source: source, frames: 41, to: url, options: SimulationBakeOptions(keyInterval: 8))
        let stepped = try game.cacheStart(source)
        let player = try SimulationCachePlayer(url: url, scene: game)
        let rest = try RigFixture.posed(stepped).map(\.position)
        var saves = [Data](), surfaces = [[V3]]()
        for tick in 0...40 {
            if tick > 0 { stepped.step() }
            saves.append(try stepped.save())
            surfaces.append(try RigFixture.posed(stepped).map(\.position))
        }
        for tick in [40, 7, 23, 0] {
            let frame = try player.seek(tick)
            XCTAssertEqual(try frame.save(), saves[tick], "frame \(tick)")
            XCTAssertEqual(try RigFixture.posed(frame).map(\.position), surfaces[tick], "surface at \(tick)")
        }
        // The surface really moves: bent by the clip and widened by the key.
        let moved = zip(rest, surfaces[40]).map { length($0 - $1) }.max() ?? 0
        XCTAssertGreaterThan(moved, 0.3)
        XCTAssertEqual(SimulationCache.status(of: url, scene: game, source: source), .ready(frames: 41, finished: true))
    }

    func testRepaintingWeightsMakesTheCacheStale() throws {
        let game = try stage()
        let url = CacheStage.temporary("rig-stale")
        let source = SimulationCacheSource(sequence: "take")
        try SimulationCache.bake(game, source: source, frames: 5, to: url)
        _ = try game.editWeights("arm", [WeightEdit(kind: "smooth", count: 3)])
        guard case .stale = SimulationCache.status(of: url, scene: game, source: source) else {
            return XCTFail("a cache baked with the old weights is still accepted")
        }
    }

    func testBoundShapeExportsItsSkeletonSkinWeightsAndKeyToUSD() throws {
        let game = try stage()
        try game.playCutscene("take")
        var options = USDExportOptions()
        options.start = 0; options.end = 60; options.frameRate = 30; options.skeletons = true
        let text = try game.exportUSD(options).layer
        XCTAssertEqual(try game.exportUSD(options).layer, text)
        let stage = try USDParser.parse(Data(text.utf8))
        let root = try XCTUnwrap(stage.index["/World/hero"])
        XCTAssertEqual(root.type, "SkelRoot")
        let skeleton = try XCTUnwrap(root.children.first { $0.type == "Skeleton" })
        XCTAssertEqual(skeleton.attributes["joints"]?.value?.items.count, 2)
        let motion = try XCTUnwrap(skeleton.children.first { $0.type == "SkelAnimation" })
        XCTAssertGreaterThan(motion.attributes["rotations"]?.samples.count ?? 0, 1, "the elbow's bend is sampled")
        let mesh = try XCTUnwrap(Self.all(root).first { $0.type == "Mesh" })
        XCTAssertNotNil(mesh.attributes["primvars:skel:jointWeights"]?.value)
        XCTAssertNotNil(mesh.children.first { $0.type == "BlendShape" }, "the shape key is a blend shape")
        let weights = try XCTUnwrap(motion.attributes["blendShapeWeights"]?.samples)
        XCTAssertEqual(weights.last?.value.items.first?.number ?? 0, 58.0 / 60, accuracy: 1e-4, "and its track is sampled")
    }
}
