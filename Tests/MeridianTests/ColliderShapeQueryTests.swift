import Foundation
import XCTest
@testable import Meridian

/// Rays, swept shapes and overlap tests against every kind of collider.
final class ColliderShapeQueryTests: XCTestCase {
    let ell = prismMesh([(0, 0), (2, 0), (2, 1), (1, 1), (1, 2), (0, 2)])

    func scene(twoSided: Bool = false) throws -> Game {
        let game = Game(terrain: false)
        game.register(mesh: gridMesh(cells: 4), as: "grid")
        game.register(mesh: ell, as: "ell")
        game.register(mesh: prismMesh([(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5)]), as: "wedge")
        try game.upsert(Entity(id: "floor", mesh: "grid", position: .zero, scale: V3(8, 1, 8),
                               body: Body(kind: .kinematic, shape: .mesh, collider: twoSided ? ColliderSettings(twoSided: true) : nil),
                               surface: .stone))
        try game.upsert(Entity(id: "log", position: D3(10, 0.3, 0), scale: V3(2, 0.6, 0.6),
                               body: Body(kind: .kinematic, shape: .capsule, collider: ColliderSettings(axis: .x))))
        try game.upsert(Entity(id: "post", position: D3(20, 1, 0), scale: V3(1, 2, 1), body: Body(kind: .kinematic, shape: .cylinder)))
        try game.upsert(Entity(id: "ramp", mesh: "wedge", position: D3(30, 0.5, 0), body: Body(kind: .kinematic, shape: .hull)))
        try game.upsert(Entity(id: "ell", mesh: "ell", position: D3(40, 0, 0), body: Body(shape: .decomposed)))
        return game
    }

    func testRaysReportPointNormalDistanceAndTriangleOrPart() throws {
        let game = try scene()
        // Straight down onto the sheet: the triangle is the one in the mesh's own index list.
        var hit = try XCTUnwrap(game.castSegment(from: D3(0.3, 5, 0.2), to: D3(0.3, -5, 0.2)))
        XCTAssertEqual(hit.id, "floor")
        XCTAssertEqual(hit.distance, 5, accuracy: 1e-9)
        XCTAssertLessThan((hit.point - D3(0.3, 0, 0.2)).norm, 1e-9)
        XCTAssertEqual(hit.normal, V3(0, 1, 0))
        XCTAssertEqual(hit.triangle, 20)
        XCTAssertNil(hit.part)
        XCTAssertEqual(hit.surface, .stone)
        XCTAssertEqual(game.castSegment(from: D3(1.9, 5, 1.9), to: D3(1.9, -5, 1.9))?.triangle, 21)
        XCTAssertEqual(game.castSegment(from: D3(-3.9, 3, -3.9), to: D3(-3.9, -1, -3.9))?.triangle, 0)
        // From below a one-sided sheet there is nothing; a two-sided one answers with its underside.
        XCTAssertNil(game.castSegment(from: D3(0.3, -5, 0.2), to: D3(0.3, 5, 0.2)))
        hit = try XCTUnwrap(try scene(twoSided: true).castSegment(from: D3(0.3, -5, 0.2), to: D3(0.3, 5, 0.2)))
        XCTAssertEqual(hit.normal, V3(0, -1, 0))
        XCTAssertEqual(hit.distance, 5, accuracy: 1e-9)
        XCTAssertEqual(hit.triangle, 20)
        // Past the edge of the sheet, and stopping short of it.
        XCTAssertNil(game.castSegment(from: D3(4.5, 5, 0), to: D3(4.5, -5, 0)))
        XCTAssertNil(game.castSegment(from: D3(0.3, 5, 0.2), to: D3(0.3, 0.01, 0.2)))

        // A capsule: its side, and its rounded end.
        hit = try XCTUnwrap(game.castSegment(from: D3(10.4, 5, 0), to: D3(10.4, 0.3, 0)))
        XCTAssertEqual(hit.id, "log")
        XCTAssertEqual(hit.distance, 4.4, accuracy: 1e-6)
        XCTAssertLessThan(length(hit.normal - V3(0, 1, 0)), 1e-5)
        hit = try XCTUnwrap(game.castSegment(from: D3(15, 0.3, 0), to: D3(5, 0.3, 0)))
        XCTAssertEqual(hit.distance, 4, accuracy: 1e-6)
        XCTAssertLessThan(length(hit.normal - V3(1, 0, 0)), 1e-5)
        XCTAssertNil(game.castSegment(from: D3(10.95, 5, 0.25), to: D3(10.95, 0.3, 0.25)), "beside the round end")
        // A cylinder: flat on top, round at the side, and a sharp shoulder a ball cap would miss.
        hit = try XCTUnwrap(game.castSegment(from: D3(20.3, 6, 0.2), to: D3(20.3, 1, 0.2)))
        XCTAssertEqual(hit.id, "post")
        XCTAssertEqual(hit.distance, 4, accuracy: 1e-6)
        XCTAssertLessThan(length(hit.normal - V3(0, 1, 0)), 1e-5)
        hit = try XCTUnwrap(game.castSegment(from: D3(20, 1.4, 5), to: D3(20, 1.4, -5)))
        XCTAssertEqual(hit.distance, 4.5, accuracy: 1e-6)
        XCTAssertLessThan(length(hit.normal - V3(0, 0, 1)), 1e-5)
        hit = try XCTUnwrap(game.castSegment(from: D3(20.45, 6, 0), to: D3(20.45, 1, 0)))
        XCTAssertEqual(hit.distance, 4, accuracy: 0.011)
        // A hull: the slope of the wedge faces up and along +x.
        hit = try XCTUnwrap(game.castSegment(from: D3(30.2, 5, 0.5), to: D3(30.2, 0, 0.5)))
        XCTAssertEqual(hit.id, "ramp")
        XCTAssertEqual(hit.point.y, 0.5 - 0.2, accuracy: 1e-6)
        XCTAssertLessThan(length(hit.normal - V3(1, 1, 0) * Float(0.5.squareRoot())), 1e-5)
        // A decomposition: into the notch the ray finds the lower arm, and says which part.
        hit = try XCTUnwrap(game.castSegment(from: D3(41.5, 5, 0.5), to: D3(41.5, 0, 0.5)))
        XCTAssertEqual(hit.id, "ell")
        XCTAssertEqual(hit.point.y, 1, accuracy: 1e-6)
        let low = try XCTUnwrap(hit.part)
        let high = try XCTUnwrap(game.castSegment(from: D3(40.5, 5, 0.5), to: D3(40.5, 0, 0.5)))
        XCTAssertEqual(high.point.y, 2, accuracy: 1e-6)
        XCTAssertNotEqual(high.part, low)
        XCTAssertEqual(game.colliderReport("ell")?.parts?.count, 2)
        // The nearest of several, and exclusion.
        hit = try XCTUnwrap(game.castSegment(from: D3(-10, 0.3, 0), to: D3(50, 0.3, 0)))
        XCTAssertEqual(hit.id, "log")
        XCTAssertEqual(game.castSegment(from: D3(5, 0.3, 0), to: D3(50, 0.3, 0), excluding: "log")?.id, "post")
    }

    func testShapeSweepsStopAtFirstTouch() throws {
        let game = try scene()
        // A ball lowered onto the sheet stops a radius above it.
        var hit = try XCTUnwrap(game.castShape(QueryShape(.sphere, size: V3(repeating: 0.6)), from: D3(1, 5, 1), to: D3(1, -5, 1)))
        XCTAssertEqual(hit.id, "floor")
        XCTAssertEqual(hit.distance, 4.7, accuracy: 1e-5)
        XCTAssertLessThan((hit.point - D3(1, 0, 1)).norm, 1e-4)
        XCTAssertLessThan(length(hit.normal - V3(0, 1, 0)), 1e-5)
        XCTAssertNotNil(hit.triangle)
        // A box lowered flat onto it, and one turned on its edge.
        hit = try XCTUnwrap(game.castShape(QueryShape(.box, size: V3(1, 0.4, 1)), from: D3(1, 5, 1), to: D3(1, -5, 1)))
        XCTAssertEqual(hit.distance, 4.8, accuracy: 1e-5)
        let turned = QueryShape(.box, size: V3(1, 1, 1), orientation: Quaternion(axis: D3(0, 0, 1), angle: .pi / 4))
        hit = try XCTUnwrap(game.castShape(turned, from: D3(1, 5, 1), to: D3(1, -5, 1)))
        XCTAssertEqual(hit.distance, 5 - 0.5.squareRoot(), accuracy: 1e-5)
        // A capsule pushed along the ground into the post, and a cylinder dropped on the lying log.
        hit = try XCTUnwrap(game.castShape(QueryShape(.capsule, size: V3(0.6, 1.6, 0.6)), from: D3(15, 0.9, 0), to: D3(25, 0.9, 0)))
        XCTAssertEqual(hit.id, "post")
        XCTAssertEqual(hit.distance, 5 - 0.5 - 0.3, accuracy: 1e-4)
        XCTAssertLessThan(length(hit.normal - V3(-1, 0, 0)), 1e-4)
        hit = try XCTUnwrap(game.castShape(QueryShape(.cylinder, size: V3(0.8, 0.4, 0.8)), from: D3(10, 4, 0), to: D3(10, 0, 0)))
        XCTAssertEqual(hit.id, "log")
        XCTAssertEqual(hit.distance, 4 - 0.6 - 0.2, accuracy: 1e-4)
        // Onto the slope of the wedge, and into the notch of the L, which a hull would have filled.
        hit = try XCTUnwrap(game.castShape(QueryShape(.sphere, size: V3(repeating: 0.4)), from: D3(30, 5, 0.5), to: D3(30, 0, 0.5)))
        XCTAssertEqual(hit.id, "ramp")
        XCTAssertLessThan(length(hit.normal - V3(1, 1, 0) * Float(0.5.squareRoot())), 1e-4)
        XCTAssertEqual(hit.distance, 5 - (0.5 + 0.2 * 2.0.squareRoot()), accuracy: 1e-4)
        hit = try XCTUnwrap(game.castShape(QueryShape(.sphere, size: V3(repeating: 0.4)), from: D3(41.5, 5, 0.5), to: D3(41.5, 0, 0.5)))
        XCTAssertEqual(hit.id, "ell")
        XCTAssertEqual(hit.distance, 5 - 1.2, accuracy: 1e-4)
        XCTAssertNotNil(hit.part)
        // A long fast sweep cannot skip a sheet with no thickness, and a miss is a miss.
        hit = try XCTUnwrap(game.castShape(QueryShape(.sphere, size: V3(repeating: 0.02)), from: D3(3.3, 4000, -2.1), to: D3(3.3, -4000, -2.1)))
        XCTAssertEqual(hit.distance, 3999.99, accuracy: 1e-4)
        XCTAssertNil(game.castShape(QueryShape(.sphere, size: V3(repeating: 0.6)), from: D3(5, 5, 5), to: D3(5, -5, 5)))
        XCTAssertNil(game.castShape(QueryShape(.sphere, size: V3(repeating: 0.6)), from: D3(1, 5, 1), to: D3(1, 0.4, 1)))
        XCTAssertNil(game.castShape(QueryShape(.sphere, size: V3(0.6, 0, 0.6)), from: D3(1, 5, 1), to: D3(1, -5, 1)), "no size")
        XCTAssertNil(game.castShape(QueryShape(.sphere, size: V3(repeating: 0.6)), from: D3(1, 5, 1), to: D3(1, 5, 1)), "no travel")
        XCTAssertEqual(game.castShape(QueryShape(.sphere, size: V3(repeating: 0.6)), from: D3(5, 0.5, 0), to: D3(50, 0.5, 0), excluding: "log")?.id, "post")
        // Boxes and spheres are swept against as well.
        try game.upsert(Entity(id: "crate", position: D3(0, 3, 20), scale: V3(2, 2, 2), solid: true))
        hit = try XCTUnwrap(game.castShape(QueryShape(.capsule, size: V3(0.5, 0.5, 2), axis: .z), from: D3(0, 3, 10), to: D3(0, 3, 30)))
        XCTAssertEqual(hit.id, "crate")
        XCTAssertEqual(hit.distance, 8, accuracy: 1e-4)
    }

    func testOverlapsListEveryColliderTouchedWithDepthAndDirection() throws {
        let game = try scene()
        var found = game.overlaps(QueryShape(.sphere, size: V3(repeating: 1)), at: D3(1, 0.4, 1))
        XCTAssertEqual(found.map(\.id), ["floor"])
        XCTAssertEqual(found[0].depth, 0.1, accuracy: 1e-9)
        XCTAssertLessThan(length(found[0].normal - V3(0, 1, 0)), 1e-6)
        XCTAssertNotNil(found[0].triangle)
        XCTAssertEqual(found[0].point.y, 0, accuracy: 0.06)
        XCTAssertTrue(game.overlaps(QueryShape(.sphere, size: V3(repeating: 1)), at: D3(1, 0.6, 1)).isEmpty)
        // A long box across the log and the floor at once, in order of name.
        found = game.overlaps(QueryShape(.box, size: V3(10, 0.5, 0.5)), at: D3(6, 0.2, 0))
        XCTAssertEqual(found.map(\.id), ["floor", "log"])
        XCTAssertGreaterThan(try XCTUnwrap(found.first { $0.id == "log" }).depth, 0.2)
        XCTAssertEqual(game.overlaps(QueryShape(.box, size: V3(10, 0.5, 0.5)), at: D3(6, 0.2, 0), excluding: "floor").map(\.id), ["log"])
        // A cylinder pressed into the post's side, a capsule into the wedge's slope.
        found = game.overlaps(QueryShape(.cylinder, size: V3(0.6, 1, 0.6)), at: D3(20.75, 1, 0))
        XCTAssertEqual(found.map(\.id), ["post"])
        XCTAssertEqual(found[0].depth, 0.05, accuracy: 1e-6)
        XCTAssertLessThan(length(found[0].normal - V3(1, 0, 0)), 1e-3)
        found = game.overlaps(QueryShape(.capsule, size: V3(0.4, 1, 0.4)), at: D3(30.3, 0.75, 0.5))
        XCTAssertEqual(found.map(\.id), ["ramp"])
        // The notch of the L is empty; its arms are not, and each says which part.
        XCTAssertTrue(game.overlaps(QueryShape(.sphere, size: V3(repeating: 0.8)), at: D3(41.5, 1.5, 0.5)).isEmpty)
        let lower = try XCTUnwrap(game.overlaps(QueryShape(.sphere, size: V3(repeating: 0.8)), at: D3(41.5, 1.3, 0.5)).first)
        let upper = try XCTUnwrap(game.overlaps(QueryShape(.sphere, size: V3(repeating: 0.8)), at: D3(40.5, 2.3, 0.5)).first)
        XCTAssertEqual(lower.depth, 0.1, accuracy: 1e-6)
        XCTAssertNotNil(lower.part)
        XCTAssertNotEqual(lower.part, upper.part)
        // Triggers only when asked for.
        try game.upsert(Entity(id: "zone", position: D3(1, 3, 1), scale: V3(2, 2, 2), body: Body(kind: .trigger)))
        XCTAssertTrue(game.overlaps(QueryShape(.sphere, size: V3(repeating: 1)), at: D3(1, 3, 1)).isEmpty)
        XCTAssertEqual(game.overlaps(QueryShape(.sphere, size: V3(repeating: 1)), at: D3(1, 3, 1), includeTriggers: true).map(\.id), ["zone"])
        XCTAssertNil(game.castSegment(from: D3(1, 6, 1), to: D3(1, 2, 1)))
        XCTAssertEqual(game.castShape(QueryShape(.sphere, size: V3(repeating: 0.2)), from: D3(1, 6, 1), to: D3(1, 2, 1), includeTriggers: true)?.id, "zone")
    }

    func testQueriesFollowMovedAndEditedColliders() throws {
        let game = try scene()
        try game.upsert(Entity(id: "lift", mesh: "grid", position: D3(60, 0, 0), scale: V3(4, 1, 4), velocity: D3(0, 1, 0),
                               body: Body(kind: .kinematic, shape: .mesh)))
        try game.upsert(Entity(id: "pad", position: D3(41, -0.5, 0.5), scale: V3(6, 1, 6), solid: true))
        game.step(ticks: 120)
        var hit = try XCTUnwrap(game.castSegment(from: D3(60.5, 10, 0.5), to: D3(60.5, -10, 0.5)))
        XCTAssertEqual(hit.id, "lift")
        XCTAssertEqual(hit.point.y, 2, accuracy: 1e-6)
        // The dynamic L has come to rest on its pad, and is found where it lies.
        hit = try XCTUnwrap(game.castSegment(from: D3(41.5, 5, 0.5), to: D3(41.5, -1, 0.5)))
        XCTAssertEqual(hit.point.y, 1, accuracy: 0.003)
        var log = try XCTUnwrap(game.entities["log"])
        log.body?.collider = ColliderSettings(axis: .z)
        log.scale = V3(0.6, 0.6, 2)
        try game.upsert(log)
        XCTAssertNil(game.castSegment(from: D3(10.8, 5, 0), to: D3(10.8, 0.3, 0)))
        XCTAssertEqual(game.castSegment(from: D3(10, 5, 0.8), to: D3(10, 0.3, 0.8))?.id, "log")
        XCTAssertTrue(game.remove("log"))
        XCTAssertNil(game.castSegment(from: D3(10, 5, 0.8), to: D3(10, 0.3, 0.8)))
    }
}
