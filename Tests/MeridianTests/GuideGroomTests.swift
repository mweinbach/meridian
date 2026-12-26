import Foundation
import XCTest
@testable import Meridian

final class GuideGroomTests: XCTestCase {
    private func fixture() -> HairGroom {
        let right = (0..<11).map { i in V3(0.09, 0.1 - Float(i) * 0.025, 0.05) }
        return HairGroom(guides: [
            .init(points: right, width: 0.013, column: 2, pinned: 0.38, response: 0.69),
            .init(points: right.map { V3(-$0.x, $0.y, $0.z) }, width: 0.009, column: 3, response: 0),
            .init(points: [.zero, V3(0, 0.1, 0), V3(-0.1, 0.11, 0)], width: 0.002, column: 7, pinned: 1)
        ])
    }

    func testGuideValidationAndFiniteFramesEvenOnRadialCurve() throws {
        let source = fixture()
        let mesh = try source.build()
        XCTAssertTrue(mesh.vertices.allSatisfy { abs(length($0.normal) - 1) < 0.001 })
        XCTAssertTrue(mesh.vertices.allSatisfy { $0.uv.x > 0 && $0.uv.x < 1 && $0.uv.y > 0 && $0.uv.y < 1 })
        var bad = source
        bad.guides[0].points = [.zero, .zero]
        XCTAssertThrowsError(try bad.build())
        bad = source
        bad.guides[1].column = 8
        XCTAssertThrowsError(try bad.build())
        bad = source
        bad.guides[2].response = 4
        XCTAssertThrowsError(try bad.build())
    }

    func testParentedGuideMeetsMovingRailAndSolvedDrape() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try JSONEncoder().encode(fixture()).write(to: temp.appendingPathComponent("sample.groom.json"))
        func stage(world: Bool, cloth: Bool) throws -> Game {
            let game = Game(terrain: false)
            try game.register(SceneAsset(kind: "groom", path: "sample.groom.json"), as: "Strands", assetRoot: temp)
            try game.upsert(Entity(id: "head", position: D3(0, 2, 0), velocity: D3(0.03, 0, 0), spin: 0.08))
            var hair = Entity(id: "locks", mesh: "Strands", position: .zero)
            hair.parent = "head"
            hair.hair = HairSettings(gravity: 0, windResponse: 0, collisions: world, clothCollisions: cloth)
            try game.upsert(hair)
            return game
        }
        let legacy = try stage(world: false, cloth: false)
        let game = try stage(world: true, cloth: false)
        let rail = Entity(id: "rail", position: D3(0.09, 1.85, 0.09), scale: V3(0.13, 0.055, 0.06),
                          velocity: D3(0, 0, -0.24), solid: true)
        try game.upsert(rail)
        try legacy.upsert(rail)
        legacy.step(ticks: 6)
        game.step(ticks: 6)
        func samples(_ scene: Game) throws -> [V3] {
            try XCTUnwrap(scene.groomMotion["locks"]?.particles).map(\.point)
        }
        let rest = try samples(legacy), pushed = try samples(game)
        XCTAssertEqual(pushed[0], rest[0])
        XCTAssertLessThan(pushed.last!.z, rest.last!.z - 0.008)
        let restored = Game(terrain: false)
        try restored.load(game.save(), assetRoot: temp)
        game.step(ticks: 3)
        restored.step(ticks: 3)
        XCTAssertEqual(try game.save(), try restored.save())

        // The drape has no rigid body. Only the solved grid can catch the tip.
        let drape = try stage(world: false, cloth: true)
        try drape.modelShape(ShapeRecipe(kind: "plane", radius: 0.25, height: 0.5, segments: 4), as: "panel")
        var sheet = Entity(id: "cape", mesh: "panel", position: D3(0, 1.85, 0.061), velocity: D3(0, 0, -0.18),
                           pitch: .pi / 2)
        sheet.cloth = ClothSettings(gravity: 0, windResponse: 0, collisions: false)
        try drape.upsert(sheet)
        drape.step(ticks: 6)
        let combed = try samples(drape)
        XCTAssertEqual(combed[0], rest[0])
        XCTAssertLessThan(combed.last!.z, rest.last!.z - 0.002)
        XCTAssertEqual(try JSONDecoder().decode(HairSettings.self, from: Data("{}".utf8)), HairSettings())
    }

    func testPinnedRootsWindAngularInertiaReplayAndLOD() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try JSONEncoder().encode(fixture()).write(to: temp.appendingPathComponent("sample.groom.json"))
        let game = Game(terrain: false)
        try game.register(SceneAsset(kind: "groom", path: "sample.groom.json"), as: "Strands", assetRoot: temp)
        var head = Entity(id: "head", position: D3(0, 0, -0.6), scale: V3(repeating: 1))
        try game.upsert(head)
        var hair = Entity(id: "locks", mesh: "Strands", position: .zero)
        hair.parent = head.id
        hair.hair = HairSettings(gravity: 0)
        try game.upsert(hair)
        let rest = try XCTUnwrap(game.mesh("Strands"))
        game.step(ticks: 3)
        head.yaw = 0.21
        try game.upsert(head)
        game.step()
        let rotated = try XCTUnwrap(game.groomMotion["locks"]?.particles)
        XCTAssertEqual(rotated.count, GroomRig.knots)
        XCTAssertGreaterThan(length(rotated.last!.point - rotated.last!.prior), 0.001)
        game.environment.weather = Weather(wind: V3(5, 0, -1), wetness: 0.7)
        game.step(ticks: 60)
        let state = try XCTUnwrap(game.groomMotion["locks"]?.particles)
        let rig = try XCTUnwrap(game.assets.grooms["Strands"])
        XCTAssertEqual(state[0].point, rig.binding.points[0])
        for i in 1..<state.count {
            XCTAssertEqual(length(state[i].point - state[i-1].point), rig.binding.lengths[i], accuracy: 0.00001)
        }
        let near = game.scene().allDraws.first { $0.material.kind == .hair }!.mesh
        XCTAssertTrue(near.topology === rest.topology)
        XCTAssertEqual(near.vertices[0].position, rest.vertices[0].position)
        XCTAssertNotEqual(near.vertices[38].position, rest.vertices[38].position)
        XCTAssertEqual(near.vertices.last?.position, rest.vertices.last?.position)
        let copy = Game(terrain: false)
        try copy.load(game.save(), assetRoot: temp)
        for _ in 0..<16 { game.step(); _ = game.scene() }
        copy.step(ticks: 16)
        XCTAssertEqual(try copy.save(), try game.save())
        game.camera.position.z = 100
        let far = game.scene().allDraws.first { $0.material.kind == .hair }!.mesh
        XCTAssertLessThan(far.indices.count, near.indices.count)
        try game.register(SceneAsset(kind: "groom", path: "sample.groom.json"), as: "Strands", assetRoot: temp)
        XCTAssertNil(game.groomMotion["locks"])
    }

    func testAtlasReproducibilityAndSeparatedCoverage() throws {
        let a = try HairGroom.atlasPNG(size: 512, seed: 22)
        XCTAssertEqual(try HairGroom.atlasPNG(size: 512, seed: 22), a)
        let map = try Texture2D(data: a)
        let base = map.levels[0]
        var density = [Float](repeating: 0, count: 8)
        for (i, p) in base.pixels.enumerated() { density[i % 512 / 64] += p.w }
        XCTAssertGreaterThan(density[0], 3 * density[7])
        XCTAssertGreaterThan(density[7], 0)
        XCTAssertThrowsError(try HairGroom.atlasPNG(size: 400))
    }
}
