import Foundation
import XCTest
@testable import Meridian

final class FractureTests: XCTestCase {
    private func wall(columns: Int, rows: Int, position: D3 = .zero, id: String = "wall") -> Entity {
        var result = Entity(id: id, position: position, scale: V3(Float(columns), Float(rows), 0.5), solid: true)
        result.fracture = Fracture(columns: columns, rows: rows)
        return result
    }

    func testCrackSurvivesSaveThenSeversUpperCoursesAtLargeCoordinates() throws {
        let game = Game(terrain: false)
        var column = wall(columns: 1, rows: 4, position: D3(1e12, 2, -1e12))
        column.yaw = .pi / 2
        try game.upsert(column)
        let point = column.position + D3(-0.25, -0.5, 0)
        let first = try game.damage(at: point, radius: 0.1, energy: 0.4)
        XCTAssertEqual(first, DamageReport(released: 0, affected: [column.id]))
        let loaded = Game(terrain: false)
        try loaded.load(game.save())
        let cracked = try XCTUnwrap(loaded.entities[column.id])
        XCTAssertEqual(cracked.fracture?.damage, [0, 0.4, 0, 0])
        XCTAssertEqual(fractureColliders(cracked).map(\.scale), [column.scale])
        let second = try loaded.damage(at: point, radius: 0.1, energy: 0.65)
        XCTAssertEqual(second.released, 3)
        let remainder = try XCTUnwrap(loaded.entities[column.id])
        XCTAssertEqual(remainder.fracture?.damage, [0, 1, 1, 1])
        let boxes = fractureColliders(remainder)
        XCTAssertEqual(boxes.map(\.position), [D3(1e12, 0.5, -1e12)])
        XCTAssertEqual(boxes.map(\.scale), [V3(1, 1, 0.5)])
        let debris = loaded.entities.values.filter { $0.body?.kind == .dynamic }
        XCTAssertEqual(debris.map(\.position.y).sorted(), [1.5, 2.5, 3.5])
        XCTAssertTrue(debris.allSatisfy { $0.body?.mass == 250 && $0.body?.angularVelocity != .zero })
        XCTAssertEqual(try loaded.damage(at: point, radius: 0.1, energy: 5), DamageReport())
        let restored = Game(terrain: false)
        try restored.load(loaded.save())
        XCTAssertEqual(restored.entities, loaded.entities)
    }

    func testStaggeredLoadPathsAndRotatedCollisionRuns() throws {
        let game = Game(terrain: false)
        var wall = wall(columns: 3, rows: 3, position: D3(10, 1.5, 8))
        wall.yaw = -0.72
        try game.upsert(wall)
        func point(_ x: Double, _ y: Double) -> D3 { wall.position + Basis(wall).rotate(D3(x, y, 0)) }
        let hole = point(-0.25, -1)
        XCTAssertEqual(try game.damage(at: hole, radius: 0.15, energy: 2).released, 1)
        let boxes = fractureColliders(try XCTUnwrap(game.entities[wall.id]))
        func occupied(_ p: D3) -> Bool {
            boxes.contains { box in
                let q = Basis(box).inverse(p - box.position) / D3(box.scale)
                return abs(q.x) < 0.5 && abs(q.y) < 0.5 && abs(q.z) < 0.5
            }
        }
        XCTAssertFalse(occupied(hole))
        XCTAssertTrue(occupied(point(-1, -1)))
        XCTAssertTrue(occupied(point(0.9, -1)))
        XCTAssertTrue(occupied(point(0, 0)))
        // One bearing remains under each block until the bottom right is gone.
        XCTAssertEqual(try game.damage(at: point(1, -1), radius: 0.1, energy: 1).released, 4)
        let broken = try XCTUnwrap(game.entities[wall.id]?.fracture)
        XCTAssertEqual(broken.damage, [0, 1, 1, 0, 1, 1, 0, 0, 1])
    }

    func testFragmentRetainsItsChartAndMaterialAfterParentRemoval() throws {
        let game = Game(terrain: false)
        let texture = try Texture2D(width: 2, height: 1, pixels: [V4(1, 0, 0, 1), V4(0, 1, 0, 1)])
        game.register(texture: texture, as: "paint")
        var wall = wall(columns: 2, rows: 1)
        wall.texture = "paint"
        wall.uv = UVMapping(scale: V2(2.5, 1.25), offset: V2(0.3, -0.2), rotation: 0.27)
        try game.upsert(wall)
        func paint(_ entity: Entity) throws -> [Vertex] {
            let draws = game.draws(for: entity)
            let skin = try XCTUnwrap(draws.first { $0.material.albedo === texture })
            return skin.mesh.vertices.filter { $0.normal.z > 0.9999 }
        }
        let left = try paint(wall).filter { $0.position.x < -0.125 }
        XCTAssertEqual(left.count, 4)
        try game.damage(at: D3(-0.625, 0, 0), radius: 0.2, energy: 2)
        let piece = try XCTUnwrap(game.entities.values.first { $0.body != nil })
        game.remove(wall.id)
        let chart = try paint(piece)
        XCTAssertEqual(Set(left.map(\.uv)), Set(chart.map(\.uv)))
        let core = try XCTUnwrap(game.draws(for: piece).first { $0.material.albedo !== texture })
        XCTAssertNotNil(core.material.normalMap)
        XCTAssertNotNil(core.material.albedo)
    }

    func testContactIgnoresSupportAndTransfersShockOnlyToStruckWall() throws {
        let game = Game(terrain: false)
        try game.upsert(wall(columns: 1, rows: 1))
        try game.upsert(wall(columns: 1, rows: 1, position: D3(0, 0, -0.5), id: "nearby"))
        try game.upsert(Entity(id: "crate", position: D3(0, 0, 0.75), body: Body(mass: 100)))
        func hit(_ impulse: Float) -> Contact {
            Contact(a: "crate", b: "wall", normal: V3(0, 0, 1), trigger: false,
                    impulse: impulse, point: D3(0, 0, 0.25))
        }
        game.resolveImpacts([hit(16.35)])
        XCTAssertEqual(game.entities["wall"]?.fracture?.isDamaged, false)
        game.resolveImpacts([hit(400)])
        XCTAssertEqual(game.entities["wall"]?.fracture?.damage, [1])
        XCTAssertEqual(game.entities["nearby"]?.fracture?.isDamaged, false)
        let debris = try XCTUnwrap(game.entities.values.first { $0.body != nil && $0.id != "crate" })
        XCTAssertLessThan(debris.velocity.z, 0)
    }

    func testCrushingRetainsMassAndDoesNotReplaceEarlierDebris() throws {
        let game = Game(terrain: false)
        let original = wall(columns: 1, rows: 1)
        try game.upsert(original)
        let hit = try game.damage(at: .zero, radius: 0.1, energy: 2.5)
        XCTAssertEqual(hit.released, 2)
        let pieces = game.entities.values.filter { $0.body != nil }
        XCTAssertEqual(pieces.reduce(Float.zero) { $0 + $1.body!.mass }, 250, accuracy: 0.001)
        XCTAssertTrue(pieces.contains { $0.position.x < 0 && $0.velocity.x < 0 })
        XCTAssertTrue(pieces.contains { $0.position.x > 0 && $0.velocity.x > 0 })
        try game.upsert(original)
        try game.damage(at: .zero, radius: 0.1, energy: 4)
        XCTAssertEqual(game.entities.values.filter { $0.body != nil }.count, 4)
        for piece in pieces { XCTAssertEqual(game.entities[piece.id], piece) }
    }

    func testPulseRollsBackAllWallsIfOneDebrisCenterIsOutsideWorld() throws {
        let game = Game(terrain: false)
        let point = D3(1e13, 0, 0)
        try game.upsert(wall(columns: 2, rows: 1, position: point, id: "edge"))
        try game.upsert(wall(columns: 2, rows: 1, position: point - D3(10, 0, 0), id: "before"))
        let before = game.entities
        XCTAssertThrowsError(try game.damage(at: point, radius: 100, energy: 5))
        XCTAssertEqual(game.entities, before)
        XCTAssertThrowsError(try game.damage(at: point, radius: .nan, energy: 1))
        XCTAssertThrowsError(try game.damage(at: point, radius: 1, energy: .infinity))
        XCTAssertEqual(game.entities, before)
    }
}
