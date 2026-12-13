import Foundation
import XCTest
@testable import Meridian

/// The character capsule on and against the new collider shapes.
final class ColliderCharacterTests: XCTestCase {
    /// Walk with the stick held in one direction and report where the feet went.
    func walk(_ game: Game, _ move: V3, ticks: Int) throws -> (from: D3, to: D3) {
        let start = try XCTUnwrap(game.player).feet
        game.step(Input(move: move), ticks: ticks)
        return (start, try XCTUnwrap(game.player).feet)
    }

    func testWalksAcrossAMeshFloorAndUpAMeshRamp() throws {
        let game = Game(terrain: false)
        // A floor at height two that rises one in four beyond x = 2, with a wavy patch of triangles in between.
        game.register(mesh: gridMesh(cells: 20) { x, _ in max(0, (x * 40 - 2) * 0.25) / 4 }, as: "ground")
        try game.upsert(Entity(id: "ground", mesh: "ground", position: D3(0, 2, 0), scale: V3(40, 4, 40),
                               body: Body(kind: .kinematic, shape: .mesh), surface: .wood))
        game.setView(.firstPerson, at: D3(-6.3, 2, 0.4))
        game.step(ticks: 10)
        var player = try XCTUnwrap(game.player)
        XCTAssertEqual(player.feet.y, 2, accuracy: 1e-6)
        XCTAssertTrue(player.grounded)
        XCTAssertEqual(player.supportID, "ground")
        // Along the flat: across many inner edges, never off the plane.
        game.camera.yaw = .pi / 2
        for _ in 0..<60 {
            game.step(Input(move: V3(0, 0, 4)))
            player = try XCTUnwrap(game.player)
            XCTAssertEqual(player.feet.y, 2, accuracy: 1e-6)
            XCTAssertTrue(player.grounded)
        }
        let flat = player.feet.x + 6.3
        XCTAssertGreaterThan(abs(flat), 2)
        XCTAssertEqual(player.feet.z, 0.4, accuracy: 1e-3)
        // Turn towards the ramp whichever way forward is, and climb it.
        let toward: Float = flat > 0 ? 4 : -4
        game.step(Input(move: V3(0, 0, toward)), ticks: 240)
        player = try XCTUnwrap(game.player)
        XCTAssertGreaterThan(player.feet.x, 8)
        // As on a tilted box, the feet ride the highest point under the walker's footprint.
        let rise = player.feet.y - (2 + (player.feet.x - 2) * 0.25)
        XCTAssertGreaterThan(rise, 0.06)
        XCTAssertLessThan(rise, 0.09)
        XCTAssertTrue(player.grounded)
        XCTAssertEqual(player.supportID, "ground")
        // The same walk on a fork ends in the same place.
        let again = Game(terrain: false)
        again.register(mesh: gridMesh(cells: 20) { x, _ in max(0, (x * 40 - 2) * 0.25) / 4 }, as: "ground")
        try again.load(game.save())
        game.step(Input(move: V3(1, 0, -toward)), ticks: 60)
        again.step(Input(move: V3(1, 0, -toward)), ticks: 60)
        XCTAssertEqual(again.player, game.player)
    }

    func testMeshWallCylinderPostAndHullBlockStopTheWalk() throws {
        for obstacle in ["wall", "block", "log", "ell"] {
            let game = Game(terrain: false)
            game.register(mesh: gridMesh(cells: 6), as: "sheet")
            game.register(mesh: prismMesh([(0, 0), (2, 0), (2, 1), (1, 1), (1, 2), (0, 2)], depth: 4), as: "ell")
            try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(60, 1, 60), solid: true))
            // Each presents a face at x = 3 to someone walking along +x.
            switch obstacle {
            case "wall":
                var wall = Entity(id: "wall", mesh: "sheet", position: D3(3, 2, 0), scale: V3(6, 1, 6),
                                  body: Body(kind: .kinematic, shape: .mesh, collider: ColliderSettings(twoSided: true)))
                wall.roll = .pi / 2
                try game.upsert(wall)
            case "block":
                try game.upsert(Entity(id: "block", position: D3(4, 1.5, 0), scale: V3(2, 3, 2), body: Body(kind: .kinematic, shape: .hull)))
            case "log":
                try game.upsert(Entity(id: "log", position: D3(4, 1, 0), scale: V3(2, 2, 6),
                                       body: Body(kind: .kinematic, shape: .capsule, collider: ColliderSettings(axis: .z))))
            default:
                try game.upsert(Entity(id: "ell", mesh: "ell", position: D3(3, 0, -2), body: Body(kind: .kinematic, shape: .decomposed)))
            }
            game.setView(.firstPerson, at: D3(0, 0, 0.1))
            game.camera.yaw = .pi / 2
            game.step(ticks: 2)
            var path = try walk(game, V3(0, 0, 1), ticks: 30)
            let forward: Float = path.to.x > path.from.x ? 1 : -1
            path = try walk(game, V3(0, 0, forward), ticks: 300)
            let radius = 3 - path.to.x
            XCTAssertGreaterThan(radius, 0.2, obstacle)
            XCTAssertLessThan(radius, 0.6, obstacle)
            XCTAssertEqual(path.to.y, 0, accuracy: 1e-6, obstacle)
            // Held against it, the walker stays put from tick to tick.
            let held = try walk(game, V3(0, 0, forward), ticks: 30)
            XCTAssertLessThan((held.to - held.from).norm, 0.02, obstacle)
        }
    }

    func testWalkerGoesRoundAPostWithoutCuttingThroughIt() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(60, 1, 60), solid: true))
        try game.upsert(Entity(id: "post", position: D3(4, 1.5, 0), scale: V3(2, 3, 2), body: Body(kind: .kinematic, shape: .cylinder)))
        game.setView(.firstPerson, at: D3(0, 0, 0.1))
        game.camera.yaw = .pi / 2
        game.step(ticks: 2)
        let path = try walk(game, V3(0, 0, 1), ticks: 30)
        let forward: Float = path.to.x > path.from.x ? 3 : -3
        var nearest = Double.infinity
        for _ in 0..<240 {
            game.step(Input(move: V3(0, 0, forward)))
            let feet = try XCTUnwrap(game.player).feet
            nearest = min(nearest, (feet.x - 4) * (feet.x - 4) + feet.z * feet.z)
            XCTAssertEqual(feet.y, 0, accuracy: 1e-6)
        }
        // A metre of post and a third of a metre of walker; the post is drawn as twelve flats.
        XCTAssertGreaterThan(nearest.squareRoot(), 1.26)
        XCTAssertLessThan(nearest.squareRoot(), 1.36)
        XCTAssertGreaterThan(try XCTUnwrap(game.player).feet.x, 6)
    }

    func testStandsOnShapesAndRidesAMovingMesh() throws {
        let game = Game(terrain: false)
        game.register(mesh: gridMesh(cells: 4), as: "sheet")
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(80, 1, 80), solid: true))
        try game.upsert(Entity(id: "drum", position: D3(0, 0.5, 0), scale: V3(3, 1, 3), body: Body(kind: .kinematic, shape: .cylinder)))
        try game.upsert(Entity(id: "crate", position: D3(10, 0.75, 0), scale: V3(3, 1.5, 3), body: Body(kind: .kinematic, shape: .hull)))
        try game.upsert(Entity(id: "pipe", position: D3(20, 1, 0), scale: V3(6, 2, 2),
                               body: Body(kind: .kinematic, shape: .capsule, collider: ColliderSettings(axis: .x))))
        try game.upsert(Entity(id: "lift", mesh: "sheet", position: D3(30, 1, 0), scale: V3(4, 1, 4), velocity: D3(1.5, 0.5, 0),
                               body: Body(kind: .kinematic, shape: .mesh)))
        for (at, id, height) in [(D3(0.4, 1, 0.3), "drum", 1.0), (D3(10.5, 1.5, -0.4), "crate", 1.5), (D3(20.5, 2, 0), "pipe", 2.0)] {
            game.setView(.firstPerson, at: at)
            game.step(ticks: 20)
            let player = try XCTUnwrap(game.player)
            XCTAssertEqual(player.supportID, id)
            XCTAssertTrue(player.grounded, id)
            XCTAssertEqual(player.feet.y, height, accuracy: 0.002, id)
            XCTAssertLessThan((player.feet - at).norm, 0.01, id)
        }
        // Spawned above the drum, the highest surface under the point is its top, not the floor.
        game.setView(.firstPerson, at: D3(0.4, 8, 0.3))
        game.step(ticks: 120)
        XCTAssertEqual(try XCTUnwrap(game.player).feet.y, 1, accuracy: 0.002)
        XCTAssertEqual(game.player?.supportID, "drum")
        // On the moving sheet the walker is carried along and up with it.
        game.setView(.firstPerson, at: try XCTUnwrap(game.entities["lift"]).position + D3(0.5, 0, 0.5))
        game.step(ticks: 60)
        let lift = try XCTUnwrap(game.entities["lift"]), rider = try XCTUnwrap(game.player)
        XCTAssertEqual(rider.supportID, "lift")
        XCTAssertEqual(rider.feet.x - lift.position.x, 0.5, accuracy: 0.01)
        XCTAssertEqual(rider.feet.y, lift.position.y, accuracy: 0.01)
        XCTAssertEqual(rider.feet.z, 0.5, accuracy: 0.01)
    }

    func testWalkerPushesADynamicCanAndTriggersSeeTheRealShape() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(60, 1, 60), solid: true))
        try game.upsert(Entity(id: "can", position: D3(2, 0.6, 0.1), scale: V3(0.8, 1.2, 0.8), body: Body(mass: 3, shape: .cylinder)))
        // A trigger ball whose box would reach the walker but whose round side does not.
        try game.upsert(Entity(id: "zone", position: D3(-1.6, 1, -1.6), scale: V3(3, 3, 3),
                               body: Body(kind: .trigger, shape: .cylinder)))
        game.setView(.firstPerson, at: D3(0, 0, 0.1))
        game.camera.yaw = .pi / 2
        game.step(ticks: 2)
        XCTAssertEqual(game.playerTriggers, [])
        var path = try walk(game, V3(0, 0, 1), ticks: 20)
        let forward: Float = path.to.x > path.from.x ? 1 : -1
        path = try walk(game, V3(0, 0, forward), ticks: 240)
        let can = try XCTUnwrap(game.entities["can"])
        XCTAssertGreaterThan(can.position.x, 2.5)
        XCTAssertGreaterThan(path.to.x, 1.5)
        let apart = D3(path.to.x - can.position.x, 0, path.to.z - can.position.z).norm
        XCTAssertGreaterThan(apart, 0.65)
        // Walking into the zone's round side enters it.
        game.setView(.firstPerson, at: D3(-1.6, 0, -1.6))
        game.step(ticks: 2)
        XCTAssertEqual(game.playerTriggers, ["zone"])
    }
}
