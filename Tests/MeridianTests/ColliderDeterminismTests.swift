import Foundation
import XCTest
@testable import Meridian

/// The new shapes repeat exactly: run twice, forked, saved and loaded, and
/// whichever way the broadphase finds its pairs.
final class ColliderDeterminismTests: XCTestCase {
    let wedge = prismMesh([(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5)])
    let ell = prismMesh([(0, 0), (1, 0), (1, 0.4), (0.4, 0.4), (0.4, 1), (0, 1)], depth: 0.6)

    func register(_ game: Game) {
        game.register(mesh: wedge, as: "wedge")
        game.register(mesh: ell, as: "ell")
        game.register(mesh: gridMesh(cells: 10) { x, z in 0.04 * sin(9 * x) * cos(7 * z) + 0.25 * (x * x + z * z) }, as: "bowl")
    }

    /// A shallow bowl of triangles with `count` bodies of every shape dropped into it.
    func scene(count: Int = 28) throws -> Game {
        let game = Game(terrain: false)
        register(game)
        try game.upsert(Entity(id: "bowl", mesh: "bowl", position: .zero, scale: V3(24, 8, 24),
                               body: Body(kind: .kinematic, shape: .mesh)))
        try game.upsert(Entity(id: "post", position: D3(1.5, 0.6, -1), scale: V3(0.5, 2, 0.5),
                               body: Body(kind: .kinematic, shape: .cylinder)))
        var random = Lehmer(state: 99)
        for i in 0..<count {
            let p = D3(Double.random(in: -3...3, using: &random), 1.5 + Double(i) * 0.22, Double.random(in: -3...3, using: &random))
            let size = V3(Float.random(in: 0.3...0.6, using: &random), Float.random(in: 0.3...0.6, using: &random),
                          Float.random(in: 0.3...0.6, using: &random))
            var e: Entity
            switch i % 7 {
            case 0: e = Entity(id: "b\(i)", position: p, scale: size, body: Body())
            case 1: e = Entity(id: "b\(i)", position: p, scale: size, body: Body(shape: .sphere))
            case 2: e = Entity(id: "b\(i)", position: p, scale: size, body: Body(shape: .capsule, collider: ColliderSettings(axis: .x)))
            case 3: e = Entity(id: "b\(i)", position: p, scale: size, body: Body(shape: .cylinder))
            case 4: e = Entity(id: "b\(i)", position: p, scale: size, body: Body(shape: .hull))
            case 5: e = Entity(id: "b\(i)", mesh: "wedge", position: p, scale: size, body: Body(shape: .hull))
            default: e = Entity(id: "b\(i)", mesh: "ell", position: p, scale: size * 1.5, body: Body(shape: .decomposed))
            }
            e.yaw = Float.random(in: -3...3, using: &random)
            e.pitch = Float.random(in: -1...1, using: &random)
            e.body?.angularVelocity = V3(Float.random(in: -2...2, using: &random), 0, Float.random(in: -2...2, using: &random))
            try game.upsert(e)
        }
        return game
    }

    func testTwoRunsForkAndSaveLoadAgreeExactly() throws {
        let first = try scene(), second = try scene()
        first.step(ticks: 90)
        second.step(ticks: 90)
        XCTAssertEqual(first.entities, second.entities)
        XCTAssertEqual(first.contacts, second.contacts)
        // Something is actually happening: bodies in contact with the mesh and with one another.
        XCTAssertTrue(first.contacts.contains { $0.a == "bowl" || $0.b == "bowl" })
        XCTAssertTrue(first.contacts.contains { $0.a.hasPrefix("b") && $0.b.hasPrefix("b") })
        let fork = try first.fork()
        let restored = Game(terrain: false)
        register(restored)
        try restored.load(first.save())
        XCTAssertEqual(restored.entities, first.entities)
        for _ in 0..<12 {
            first.step(ticks: 10)
            fork.step(ticks: 10)
            restored.step(ticks: 10)
            XCTAssertEqual(fork.entities, first.entities)
            XCTAssertEqual(restored.entities, first.entities)
            XCTAssertEqual(fork.contacts, first.contacts)
            XCTAssertEqual(restored.contacts, first.contacts)
        }
        second.step(ticks: 120)
        XCTAssertEqual(first.entities, second.entities)
        // Nothing fell through the bowl or left it.
        for (id, e) in first.entities where id.hasPrefix("b") && id != "bowl" {
            let x = e.position.x / 24, z = e.position.z / 24
            XCTAssertLessThan(max(abs(x), abs(z)), 0.5, id)
            XCTAssertGreaterThan(e.position.y, 8 * (0.04 * sin(9 * x) * cos(7 * z) + 0.25 * (x * x + z * z)) - 0.05, id)
        }
        // Loaded at rest it stays at rest, and wakes the same way.
        first.step(ticks: 420)
        let asleep = Game(terrain: false)
        register(asleep)
        try asleep.load(first.save())
        try first.applyImpulse(D3(0, 3, 0), to: "b3", at: try XCTUnwrap(first.entities["b3"]).position)
        try asleep.applyImpulse(D3(0, 3, 0), to: "b3", at: try XCTUnwrap(asleep.entities["b3"]).position)
        first.step(ticks: 60)
        asleep.step(ticks: 60)
        XCTAssertEqual(asleep.entities, first.entities)
    }

    func testBoundsTreeAndAxisSweepFindTheSamePairsInTheSameOrder() throws {
        // The sweep hands over to the tree when it has too much to compare;
        // forcing either way must not change one bit of the outcome.
        let tree = try scene(count: 60), sweep = try scene(count: 60), chosen = try scene(count: 60)
        tree.physicsWorld.sweepLimit = 0
        sweep.physicsWorld.sweepLimit = .max
        for _ in 0..<9 {
            tree.step(ticks: 10)
            sweep.step(ticks: 10)
            chosen.step(ticks: 10)
            tree.physicsWorld.sweepLimit = 0
            sweep.physicsWorld.sweepLimit = .max
            XCTAssertEqual(tree.entities, sweep.entities)
            XCTAssertEqual(tree.contacts, sweep.contacts)
            XCTAssertEqual(chosen.entities, sweep.entities)
        }
        XCTAssertGreaterThan(tree.contacts.count, 20)
    }

    func testBoxesAndSpheresCarryNoShapeAndKeepTheirOwnPaths() throws {
        // A body without a shape cannot reach the general narrowphase, the
        // shape sweep or the shape terrain sampler: each tests for one first.
        let game = Game(terrain: false)
        for body in [Body(), Body(shape: .box), Body(shape: .sphere), Body(kind: .kinematic), Body(kind: .kinematic, shape: .sphere),
                     Body(kind: .trigger)] {
            let entity = Entity(id: "e", position: .zero, scale: V3(1, 2, 3), body: body)
            XCTAssertNil(game.rigidBody(entity).shape)
            XCTAssertNil(game.colliderShape(of: entity))
            XCTAssertNil(body.collider)
        }
        XCTAssertNil(game.rigidBody(Entity(id: "wall", position: .zero, solid: true)).shape)
        for shape in [Body.Shape.capsule, .cylinder, .hull] {
            XCTAssertNotNil(game.rigidBody(Entity(id: "e", position: .zero, body: Body(shape: shape))).shape)
        }
    }
}
