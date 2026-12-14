import Foundation
import XCTest
@testable import Meridian

/// A stage for deformable tests: no terrain, a floor one metre thick with its top at zero.
func deformableStage(floor: Bool = true) throws -> Game {
    let game = Game(terrain: false)
    game.usesRecordedAudio = false
    if floor { try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true)) }
    return game
}

/// A square cloth lying flat, `size` metres across, with `cells` quads a side.
@discardableResult
func addCloth(_ game: Game, _ id: String = "cloth", cells: Int, at position: D3, size: Float = 2,
              _ settings: Deformable = Deformable(kind: .cloth)) throws -> Entity {
    game.register(mesh: gridMesh(cells: cells), as: "sheet\(cells)")
    var entity = Entity(id: id, mesh: "sheet\(cells)", position: position, scale: V3(size, 1, size))
    entity.deformable = settings
    try game.upsert(entity)
    return entity
}

final class DeformableClothTests: XCTestCase {
    func testAHangingClothKeepsItsAreaAndItsPins() throws {
        let game = try deformableStage(floor: false)
        try addCloth(game, "flag", cells: 16, at: D3(0, 3, 0),
                     Deformable(kind: .cloth, pins: [DeformablePin(vertices: Array(0...16))]))
        let held = try XCTUnwrap(game.deformableParticles("flag")).prefix(17)
        game.step(ticks: 300)
        let report = try XCTUnwrap(game.deformableReport("flag"))
        XCTAssertEqual(report.particles, 289)
        XCTAssertEqual(report.pinned, 17)
        XCTAssertEqual(try XCTUnwrap(report.area), try XCTUnwrap(report.restArea), accuracy: 4 * 0.03, "area within 3%")
        XCTAssertLessThan(report.maxStrain, 0.05)
        // It swung down from flat to hang below its pinned edge.
        XCTAssertLessThan(report.low.y, 3 - 1.7)
        XCTAssertEqual(Array(try XCTUnwrap(game.deformableParticles("flag")).prefix(17)), Array(held))
    }

    func testAClothDrapesOverASphereACapsuleAndAHullWithoutPassingThrough() throws {
        // A ridge with a flat top and steep sides.
        let wedge = prismMesh([(-0.7, -0.5), (0.7, -0.5), (0.35, 0.5), (-0.35, 0.5)], depth: 1.2)
        for (shape, scale) in [(Body.Shape.sphere, V3(1, 1, 1)), (.capsule, V3(0.7, 1.6, 0.7)), (.hull, V3(1, 1, 1))] {
            let game = try deformableStage()
            game.register(mesh: wedge, as: "wedge")
            let centre = D3(0, Double(scale.y) / 2 + 0.05, shape == .hull ? -0.6 : 0)
            try game.upsert(Entity(id: "prop", mesh: shape == .hull ? "wedge" : "cube", position: centre, scale: scale,
                                   body: Body(kind: .kinematic, shape: shape)))
            let top = Double(scale.y) + 0.05
            try addCloth(game, cells: 16, at: D3(0, top + 0.3, 0))
            let body = game.rigidBody(try XCTUnwrap(game.worldEntity("prop")))
            var deepest = Double.infinity
            for _ in 0..<220 {
                game.step()
                let points = try XCTUnwrap(game.deformableParticles("cloth"))
                deepest = min(deepest, points.map { body.surface(at: $0).distance }.min()!)
                deepest = min(deepest, points.map(\.y).min()!)
            }
            let report = try XCTUnwrap(game.deformableReport("cloth")), points = try XCTUnwrap(game.deformableParticles("cloth"))
            XCTAssertGreaterThan(deepest, 0.004, "\(shape): no particle ever entered the prop or the floor")
            // The middle still lies on top of the prop, and the rim has fallen around it.
            XCTAssertGreaterThan(points[8 * 17 + 8].y, top - 0.05, "\(shape)")
            XCTAssertLessThan(points[8 * 17 + 8].y, top + 0.05, "\(shape)")
            XCTAssertLessThan(report.low.y, top - 0.4, "\(shape)")
            XCTAssertLessThan(report.maxStrain, 0.15, "\(shape)")
            XCTAssertEqual(try XCTUnwrap(report.area), 4, accuracy: 0.12, "\(shape)")
        }
    }

    /// A cloth falling a quarter of a metre a tick meets a plate two
    /// centimetres thick, and a sheet of triangles with no thickness at all.
    func testAFastClothDoesNotTunnelThroughAThinPlateOrAMesh() throws {
        for shape in [Body.Shape.box, .mesh] {
            let game = try deformableStage(floor: false)
            game.register(mesh: gridMesh(cells: 2), as: "plate")
            try game.upsert(Entity(id: "plate", mesh: shape == .mesh ? "plate" : "cube", position: D3(0, 0.5, 0),
                                   scale: V3(3, shape == .mesh ? 1 : 0.02, 3), body: Body(kind: .kinematic, shape: shape)))
            try addCloth(game, cells: 8, at: D3(0, 12, 0), size: 1,
                         Deformable(kind: .cloth, damping: 0, windResponse: 0))
            var fastest = 0.0
            for _ in 0..<150 {
                game.step()
                fastest = max(fastest, try XCTUnwrap(game.deformableReport("cloth")).peakSpeed)
            }
            XCTAssertGreaterThan(fastest, 14, "\(shape)")
            let low = try XCTUnwrap(game.deformableReport("cloth")).low.y
            XCTAssertGreaterThan(low, 0.5, "\(shape): every particle is still above the plate")
            XCTAssertLessThan(low, 0.6, "\(shape)")
        }
    }

    func testAClothLandsOnTerrain() throws {
        let game = Game()
        game.usesRecordedAudio = false
        let ground = game.terrain!.height(x: 40, z: 40)
        try addCloth(game, cells: 10, at: D3(40, ground + 1.5, 40), size: 3)
        game.step(ticks: 200)
        let points = try XCTUnwrap(game.deformableParticles("cloth"))
        for p in points {
            let gap = p.y - game.terrain!.height(x: p.x, z: p.z)
            XCTAssertGreaterThan(gap, 0.002)
            XCTAssertLessThan(gap, 0.3)
        }
    }

    /// Two loose sheets in one mesh: with self collision the upper one
    /// lands on the lower, without it falls straight through.
    func testSelfCollisionKeepsOneSheetOnAnother() throws {
        func upperHeight(selfCollision: Bool) throws -> (upper: Double, lower: Double) {
            let lower = gridMesh(cells: 8), upper = gridMesh(cells: 6)
            var vertices = lower.vertices, indices = lower.indices
            for v in upper.vertices {
                vertices.append(Vertex(position: V3(v.position.x * 0.6, 0.3, v.position.z * 0.6), normal: v.normal, uv: v.uv))
            }
            indices += upper.indices.map { $0 + UInt32(lower.vertices.count) }
            let game = try deformableStage(floor: false)
            game.register(mesh: Mesh(vertices: vertices, indices: indices), as: "layers")
            let rim = (0..<81).filter { $0 % 9 == 0 || $0 % 9 == 8 || $0 < 9 || $0 >= 72 }
            var entity = Entity(id: "layers", mesh: "layers", position: D3(0, 2, 0))
            entity.deformable = Deformable(kind: .cloth, selfCollision: selfCollision ? true : nil,
                                           pins: [DeformablePin(vertices: rim)])
            try game.upsert(entity)
            game.step(ticks: 120)
            let points = try XCTUnwrap(game.deformableParticles("layers"))
            return (points[81...].map(\.y).min()!, points[..<81].map(\.y).min()!)
        }
        let kept = try upperHeight(selfCollision: true), loose = try upperHeight(selfCollision: false)
        XCTAssertGreaterThan(kept.upper, kept.lower, "the upper sheet rests on the lower")
        XCTAssertGreaterThan(kept.upper, 1.7)
        XCTAssertLessThan(loose.upper, 0, "without self collision it has fallen away")
    }

    func testPinsFollowAnEntityAndAJoint() throws {
        let game = try deformableStage(floor: false)
        try game.upsert(Entity(id: "arm", position: D3(0, 3, -1), scale: V3(2, 0.1, 0.1)))
        try addCloth(game, "flag", cells: 6, at: D3(0, 3, 0),
                     Deformable(kind: .cloth, pins: [DeformablePin(vertices: Array(0...6), to: "arm")]))
        let offsets = try XCTUnwrap(game.entities["flag"]?.deformable?.pins?[0].offsets)
        XCTAssertEqual(offsets.count, 7)
        XCTAssertEqual(offsets[0].x, -0.5, accuracy: 1e-12, "offsets are in the arm's own axes, scale and all")
        for tick in 1...40 {
            var arm = try XCTUnwrap(game.entities["arm"])
            arm.position.x = Double(tick) * 0.03
            arm.yaw = Float(tick) * 0.02
            try game.upsert(arm)
            game.step()
        }
        let arm = try XCTUnwrap(game.presentedEntity("arm")), basis = Basis(arm)
        let points = try XCTUnwrap(game.deformableParticles("flag"))
        for (k, offset) in offsets.enumerated() {
            let expected = arm.position + basis.rotate(offset * D3(arm.scale))
            XCTAssertLessThan((points[k] - expected).norm, 1e-9)
        }
        XCTAssertLessThan(try XCTUnwrap(game.deformableReport("flag")).maxStrain, 0.1)

        // A rope from an actor's hand follows the hand as the actor is moved.
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models")
        let model = try Model(data: Data(contentsOf: folder.appendingPathComponent("Courier.gltf")), baseURL: folder)
        game.register(model: model, as: "courier")
        try game.upsert(Entity(id: "hero", mesh: "courier", position: D3(5, 0, 0)))
        let hand = try XCTUnwrap(game.jointPosition("mixamorig:LeftHand", on: "hero"))
        var leash = Entity(id: "leash", position: hand)
        leash.deformable = Deformable(kind: .rope, pins: [DeformablePin(vertices: [0], to: "hero", joint: "mixamorig:LeftHand")],
                                      rope: DeformableRope(points: [.zero, D3(0, -1, 0)], segments: 10))
        try game.upsert(leash)
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.position = D3(6, 0.5, 1)
        hero.yaw = 0.7
        try game.upsert(hero)
        game.step(ticks: 5)
        let moved = try XCTUnwrap(game.jointPosition("mixamorig:LeftHand", on: "hero"))
        XCTAssertGreaterThan((moved - hand).norm, 0.5)
        XCTAssertLessThan((try XCTUnwrap(game.deformableParticles("leash"))[0] - moved).norm, 1e-6)
    }
}
