import Foundation
import XCTest
@testable import Meridian

final class SceneAssemblyTests: XCTestCase {
    private let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")

    /// Reuse one small skin enough times to exercise overlapped preparation
    /// without loading the full game's materials and animations.
    private func largeActor() throws -> Model {
        typealias Object = [String: Any]
        let folder = examples.appendingPathComponent("Models")
        let data = try Data(contentsOf: folder.appendingPathComponent("Courier.gltf"))
        var gltf = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
        var nodes = try XCTUnwrap(gltf["nodes"] as? [Object])
        let mesh = try XCTUnwrap(nodes.first { $0["skin"] != nil })
        let start = nodes.count
        nodes.append(contentsOf: repeatElement(mesh, count: 44))
        var scenes = try XCTUnwrap(gltf["scenes"] as? [Object])
        let roots = try XCTUnwrap(scenes[0]["nodes"] as? [Int])
        scenes[0]["nodes"] = roots + Array(start..<nodes.count)
        gltf["nodes"] = nodes
        gltf["scenes"] = scenes
        return try Model(data: JSONSerialization.data(withJSONObject: gltf), baseURL: folder)
    }

    func testPausedScrubKeepsDrawOrderAttachmentsAndOffscreenCasters() throws {
        let game = Game(terrain: false)
        let actor = try largeActor()
        XCTAssertGreaterThan(actor.parts.reduce(0) { $0 + $1.mesh.vertices.count }, 80_000)
        game.register(model: actor, as: "actor")
        try game.upsert(Entity(id: "before", position: D3(0,0,30), color: V3(1,0,0)))
        try game.upsert(Entity(id: "hero", mesh: "actor", position: .zero))
        var marker = Entity(id: "marker", position: D3(actor.parts[1].mesh.vertices[132].position), parent: "hero")
        marker.joint = "mixamorig:RightHand"
        try game.upsert(marker)
        try game.upsert(Entity(id: "tail", position: D3(0,1,0), color: V3(0,1,0)))
        try game.setAvatar(PlayerAvatar(entity: "hero", idle: "Wave", walk: "Stride"))
        game.setView(.thirdPerson, at: .zero)
        game.environment.ocean = Ocean(level: -1)
        let shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0,1,3), yaw: 0, pitch: 0)],
                            actors: ["hero": [ActorKey(tick: 0, position: .zero, yaw: 0),
                                              ActorKey(tick: 60, position: D3(3,0,0), yaw: 0)]],
                            clips: ["hero": [AnimationKey(tick: 0, clip: "Wave")]])
        try game.setCutscene(shot, named: "take")
        try game.playCutscene("take")
        game.pauseCutscene()
        var locations: [V3] = []
        for tick in [0, 24, 0] {
            try game.seekCutscene(to: tick)
            let scene = game.scene()
            let draws = scene.allDraws
            XCTAssertEqual(draws.count, actor.parts.count + 4)
            XCTAssertEqual(draws[0].material.kind, .water)
            XCTAssertEqual(draws[1].material.color, V3(1,0,0))
            XCTAssertFalse(scene.draws.contains { $0.material.color == V3(1,0,0) })
            XCTAssertEqual(draws.last?.material.color, V3(0,1,0))
            XCTAssertTrue(try XCTUnwrap(scene.reflection()).allDraws.contains { $0.material.color == V3(1,0,0) })
            for i in actor.parts.indices {
                XCTAssertTrue(draws[i + 2].mesh.topology === actor.parts[i].mesh.topology)
            }
            let glove = draws[3], hand = glove.transform(glove.mesh.vertices[132].position)
            XCTAssertLessThan(length(hand - draws[draws.count - 2].offset), 1e-5)
            XCTAssertTrue(game.scene().allDraws[3].mesh === glove.mesh)
            locations.append(hand)
        }
        XCTAssertNotEqual(locations[0], locations[1])
        XCTAssertEqual(locations[0], locations[2])
        XCTAssertEqual(game.tick, 0)
    }

    func testPreviewLensAndSameTickAttachmentEditUseCurrentMesh() throws {
        let game = Game(terrain: false)
        try game.register(SceneAsset(kind: "model", path: "Models/Courier.gltf"), as: "actor", assetRoot: examples)
        try game.register(SceneAsset(kind: "groom", path: "Breakwater/Art/Models/Mara/Crown.groom.json"),
                          as: "hair", assetRoot: examples)
        try game.upsert(Entity(id: "hero", mesh: "actor", position: .zero))
        var hair = Entity(id: "locks", mesh: "hair", position: D3(0,1.64,0), parent: "hero", pitch: 0.12)
        hair.joint = "mixamorig:Head"
        try game.upsert(hair)
        let full = try XCTUnwrap(game.mesh("hair"))
        game.camera = Camera(position: hair.position + D3(0,0,Double(full.radius) * 10), fovY: 2.5)
        var preview = game.camera
        preview.fovY = 0.35
        let close = try XCTUnwrap(game.scene(from: preview).allDraws.last?.mesh)
        XCTAssertTrue(close.topology === full.topology)
        hair.pitch = 0.4
        try game.upsert(hair)
        let tilted = try XCTUnwrap(game.scene(from: preview).allDraws.last?.mesh)
        XCTAssertNotEqual(tilted.vertices[0].position, close.vertices[0].position)
        XCTAssertTrue(tilted === game.scene(from: preview).allDraws.last?.mesh)
        let wide = try XCTUnwrap(game.scene().allDraws.last?.mesh)
        XCTAssertLessThan(wide.vertices.count, tilted.vertices.count)
    }
}
