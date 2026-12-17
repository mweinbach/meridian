import Foundation
import XCTest
@testable import Meridian

/// The new collider shapes under the solver: rest, rolling, speed and repeatability.
final class ColliderDynamicsTests: XCTestCase {
    /// A wedge and a table, so hulls and decompositions are not just boxes.
    let wedge = prismMesh([(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5)])
    let table = prismMesh([(0, 0), (0.2, 0), (0.2, 0.8), (1.8, 0.8), (1.8, 0), (2, 0), (2, 1), (0, 1)], depth: 1)

    func stage(sheet cells: Int? = nil, size: Float = 30) throws -> Game {
        let game = Game(terrain: false)
        game.register(mesh: wedge, as: "wedge")
        game.register(mesh: table, as: "table")
        if let cells {
            game.register(mesh: gridMesh(cells: cells), as: "grid")
            try game.upsert(Entity(id: "floor", mesh: "grid", position: .zero, scale: V3(size, 1, size),
                                   body: Body(kind: .kinematic, shape: .mesh)))
        } else {
            try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(size, 1, size), solid: true))
        }
        return game
    }

    /// One of each dynamic shape, a little above the ground, with the height its origin rests at.
    func cast() -> [(Entity, Double)] {
        func body(_ shape: Body.Shape, axis: ColliderSettings.Axis? = nil) -> Body {
            Body(mass: 2, restitution: 0, shape: shape, collider: axis.map { ColliderSettings(axis: $0) })
        }
        return [
            (Entity(id: "box", position: D3(-6, 0.9, 0), scale: V3(0.6, 1.4, 0.6), body: body(.box)), 0.7),
            (Entity(id: "ball", position: D3(-4, 0.9, 0), scale: V3(repeating: 0.6), body: body(.sphere)), 0.3),
            (Entity(id: "pill", position: D3(-2, 0.9, 0), scale: V3(0.6, 1.4, 0.6), body: body(.capsule)), 0.7),
            (Entity(id: "log", position: D3(0, 0.5, 0), scale: V3(1.4, 0.6, 0.6), body: body(.capsule, axis: .x)), 0.3),
            (Entity(id: "can", position: D3(2, 0.9, 0), scale: V3(0.6, 1.4, 0.6), body: body(.cylinder)), 0.7),
            (Entity(id: "drum", position: D3(4, 0.5, 0), scale: V3(0.6, 0.6, 1.4), body: body(.cylinder, axis: .z)), 0.3),
            (Entity(id: "crate", position: D3(6, 0.9, 0), scale: V3(0.6, 1.4, 0.6), body: body(.hull)), 0.7),
            (Entity(id: "wedge", mesh: "wedge", position: D3(-6, 0.7, 3), body: body(.hull)), 0.5),
            (Entity(id: "table", mesh: "table", position: D3(-3, 0.2, 3), body: body(.decomposed)), 0),
        ]
    }

    func testEveryShapeComesToRestOnASlabAndOnAMesh() throws {
        for cells in [nil, 12] as [Int?] {
            let game = try stage(sheet: cells)
            for (entity, _) in cast() { try game.upsert(entity) }
            game.step(ticks: 300)
            for (entity, height) in cast() {
                let rested = try XCTUnwrap(game.entities[entity.id]), name = "\(entity.id) on \(cells == nil ? "slab" : "mesh")"
                XCTAssertEqual(rested.position.y, height, accuracy: 0.003, name)
                XCTAssertLessThan(rested.velocity.norm, 0.002, name)
                XCTAssertLessThan(length(rested.body?.angularVelocity ?? .zero), 0.01, name)
                XCTAssertLessThan(abs(rested.position.x - entity.position.x) + abs(rested.position.z - entity.position.z), 0.02, name)
                XCTAssertLessThan(abs(rested.pitch ?? 0) + abs(rested.roll ?? 0), 0.01, name)
            }
            XCTAssertTrue(game.physicsSleeping, cells == nil ? "slab" : "mesh")
            // A tick later nothing has moved at all.
            let before = game.entities
            game.step(ticks: 120)
            XCTAssertEqual(game.entities, before)
        }
    }

    func testStacksOfRoundAndHullShapesStayUp() throws {
        let game = try stage()
        // Cans on end, a crate on a lying drum pair, and a wedge on a crate.
        for i in 0..<4 {
            try game.upsert(Entity(id: "can\(i)", position: D3(0, 0.4 + 0.8 * Double(i), 0), scale: V3(0.7, 0.8, 0.7),
                                   body: Body(restitution: 0, shape: .cylinder)))
            try game.upsert(Entity(id: "crate\(i)", position: D3(3, 0.3 + 0.6 * Double(i), 0), scale: V3(0.9, 0.6, 0.9),
                                   yaw: Float(i) * 0.4, body: Body(restitution: 0, shape: .hull)))
        }
        try game.upsert(Entity(id: "wedge", mesh: "wedge", position: D3(3, 2.8, 0), scale: V3(0.8, 0.8, 0.8),
                               body: Body(restitution: 0, shape: .hull)))
        for (i, z) in [-0.45, 0.45].enumerated() {
            try game.upsert(Entity(id: "log\(i)", position: D3(-3, 0.25, z), scale: V3(1.6, 0.5, 0.5),
                                   body: Body(restitution: 0, shape: .capsule, collider: ColliderSettings(axis: .x))))
        }
        try game.upsert(Entity(id: "plank", position: D3(-3, 0.6, 0), scale: V3(1.2, 0.2, 1.4), body: Body(restitution: 0)))
        let start = game.entities
        game.step(ticks: 600)
        for (id, entity) in start where entity.body != nil {
            let now = try XCTUnwrap(game.entities[id])
            XCTAssertLessThan((now.position - entity.position).norm, 0.02, id)
            XCTAssertLessThan(now.velocity.norm, 0.002, id)
            XCTAssertLessThan(abs((now.pitch ?? 0) - (entity.pitch ?? 0)) + abs((now.roll ?? 0) - (entity.roll ?? 0)), 0.01, id)
        }
        XCTAssertTrue(game.physicsSleeping)
    }

    func testCylinderAndCapsuleRollDownASlopeAtTheRateTheirInertiaAllows() throws {
        // a = g sin θ / (1 + k²/r²): two thirds of the slide for a solid cylinder,
        // five sevenths for a ball, and between the two for a capsule.
        let game = Game(terrain: false)
        let tilt = 0.2, g = game.physics.gravity, r = 0.25
        var ramp = Entity(id: "ramp", position: .zero, scale: V3(60, 1, 12), solid: true)
        ramp.roll = Float(-tilt)
        try game.upsert(ramp)
        let along = D3(cos(tilt), -sin(tilt), 0), normal = D3(sin(tilt), cos(tilt), 0)
        func place(_ id: String, _ shape: Body.Shape, z: Double, scale: V3, axis: ColliderSettings.Axis?) throws {
            var e = Entity(id: id, position: along * -20 + normal * (0.5 + r) + D3(0, 0, z), scale: scale,
                           body: Body(restitution: 0, friction: 1, shape: shape, collider: axis.map { ColliderSettings(axis: $0) }))
            e.roll = Float(-tilt)
            try game.upsert(e)
        }
        try place("drum", .cylinder, z: -3, scale: V3(0.5, 0.5, 1.2), axis: .z)
        try place("ball", .sphere, z: 0, scale: V3(repeating: 0.5), axis: nil)
        try place("pill", .capsule, z: 3, scale: V3(0.5, 0.5, 1.2), axis: .z)
        let pill = try XCTUnwrap(ColliderShape(primitive: try XCTUnwrap(game.entities["pill"])))
        let ticks = 120, time = Double(ticks) / 60
        game.step(ticks: ticks)
        for (id, k2) in [("drum", r * r / 2), ("ball", 0.4 * r * r), ("pill", pill.gyration.z)] {
            let e = try XCTUnwrap(game.entities[id]), expected = g * sin(tilt) / (1 + k2 / (r * r)) * time
            let speed = e.velocity.projected(on: along)
            XCTAssertEqual(speed, expected, accuracy: expected * 0.03, id)
            // Rolling without slipping: the surface speed of the spin matches the travel.
            let spin = Double(try XCTUnwrap(e.body?.angularVelocity).z)
            XCTAssertEqual(-spin * r, speed, accuracy: speed * 0.03, id)
            XCTAssertLessThan(abs(e.velocity.z), 0.02, id)
            XCTAssertEqual((e.position - D3(0, 0, e.position.z)).projected(on: normal), 0.5 + r, accuracy: 0.003, id)
        }
        XCTAssertGreaterThan(try XCTUnwrap(game.entities["ball"]).velocity.x, try XCTUnwrap(game.entities["pill"]).velocity.x)
        XCTAssertGreaterThan(try XCTUnwrap(game.entities["pill"]).velocity.x, try XCTUnwrap(game.entities["drum"]).velocity.x)
    }

    func testRollingLogAndPillSlowDownOnTheFlatAsABallDoes() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(60, 1, 20), solid: true))
        try game.upsert(Entity(id: "ball", mesh: "sphere", position: D3(0, 0.25, -4), scale: V3(repeating: 0.5), velocity: D3(1, 0, 0),
                               body: Body(angularVelocity: V3(0, 0, -4), shape: .sphere)))
        for (id, shape, z) in [("log", Body.Shape.cylinder, 0.0), ("pill", .capsule, 4)] {
            try game.upsert(Entity(id: id, position: D3(0, 0.25, z), scale: V3(0.5, 0.5, 1), velocity: D3(1, 0, 0),
                                   body: Body(angularVelocity: V3(0, 0, -4), shape: shape, collider: ColliderSettings(axis: .z))))
        }
        game.step(ticks: 300)
        // Rolling resistance acts on the radius a body rolls on, whatever its ends look like.
        let ball = try XCTUnwrap(game.entities["ball"]).velocity.x
        XCTAssertEqual(ball, 0.95, accuracy: 0.005)
        for id in ["log", "pill"] {
            let entity = try XCTUnwrap(game.entities[id])
            XCTAssertEqual(entity.velocity.x, ball, accuracy: 0.006, id)
            XCTAssertLessThan(abs(entity.position.z - (id == "log" ? 0 : 4)), 0.01, id)
        }
    }

    func testRollingCylinderCrossesAMeshWithoutLosingItsLineOrSpeed() throws {
        let game = try stage(sheet: 24, size: 48)
        try game.upsert(Entity(id: "drum", position: D3(-10, 0.3, 0.37), scale: V3(0.6, 0.6, 1.4), velocity: D3(3, 0, 0),
                               body: Body(restitution: 0, friction: 0.8, angularVelocity: V3(0, 0, -10), shape: .cylinder,
                                          collider: ColliderSettings(axis: .z))))
        game.step(ticks: 240)
        let drum = try XCTUnwrap(game.entities["drum"])
        XCTAssertEqual(drum.velocity.x, 3, accuracy: 0.06)
        XCTAssertEqual(drum.position.x, 2, accuracy: 0.2)
        XCTAssertEqual(drum.position.z, 0.37, accuracy: 0.05)
        XCTAssertEqual(drum.position.y, 0.3, accuracy: 0.002)
        XCTAssertEqual(Double(try XCTUnwrap(drum.body?.angularVelocity).z), -10, accuracy: 0.25)
    }

    func testFastSmallBodiesDoNotPassThroughAThinMesh() throws {
        // A sheet with no thickness at all, struck at 900 m/s: fifteen metres a tick.
        for (shape, axis) in [(Body.Shape.box, nil), (.sphere, nil), (.capsule, ColliderSettings.Axis.z), (.capsule, .x),
                              (.cylinder, .z), (.cylinder, .y), (.hull, nil), (.decomposed, nil)] as [(Body.Shape, ColliderSettings.Axis?)] {
            for twoSided in [false, true] {
                let game = Game(terrain: false)
                game.register(mesh: gridMesh(cells: 16), as: "grid")
                var wall = Entity(id: "wall", mesh: "grid", position: .zero, scale: V3(8, 1, 8),
                                  body: Body(kind: .kinematic, restitution: 0, shape: .mesh,
                                             collider: twoSided ? ColliderSettings(twoSided: true) : nil))
                wall.pitch = .pi / 2
                try game.upsert(wall)
                let facing = game.rigidBody(try XCTUnwrap(game.entities["wall"])).basis.rotate(D3(0, 1, 0))
                XCTAssertEqual(abs(facing.z), 1, accuracy: 1e-6)
                // Approach from the side its faces look at; a two-sided wall is also met from behind.
                let side = twoSided ? -facing.z : facing.z
                try game.upsert(Entity(id: "fast", position: D3(0.31, 0.17, 2.5 * side), scale: V3(0.12, 0.12, 0.2),
                                       velocity: D3(0, 0, -900 * side),
                                       body: Body(mass: 2, restitution: 0, friction: 0, gravity: 0, shape: shape,
                                                  collider: axis.map { ColliderSettings(axis: $0) })))
                game.step()
                let name = "\(shape) \(axis.map { "\($0)" } ?? "") \(twoSided ? "from behind" : "")"
                let fast = try XCTUnwrap(game.entities["fast"])
                XCTAssertEqual(fast.velocity.z, 0, accuracy: 0.01, name)
                XCTAssertGreaterThan(fast.position.z * side, 0.05, name)
                XCTAssertLessThan(fast.position.z * side, 0.11, name)
                let hit = try XCTUnwrap(game.contacts.first, name)
                XCTAssertEqual(hit.impulse, 1800, accuracy: 0.5, name)
                XCTAssertEqual(hit.point.z, 0, accuracy: 0.001, name)
                game.step(ticks: 5)
                XCTAssertEqual(try XCTUnwrap(game.entities["fast"]).position.z, fast.position.z, accuracy: 0.001, name)
            }
        }
    }

    func testFastBodyStrikesAMovingBodyAndAThinHullBetweenTicks() throws {
        // A dart through a rolling can, and a ball at a paper-thin hull plate.
        let game = try stage()
        try game.upsert(Entity(id: "can", position: D3(0, 0.7, 0), scale: V3(0.6, 1.4, 0.6), velocity: D3(0, 0, 3),
                               body: Body(mass: 50, restitution: 0, friction: 0, gravity: 0, shape: .cylinder)))
        try game.upsert(Entity(id: "dart", position: D3(-7, 0.7, 0.02), scale: V3(0.3, 0.05, 0.05), velocity: D3(600, 0, 0),
                               body: Body(mass: 0.05, restitution: 0, friction: 0, gravity: 0, shape: .capsule,
                                          collider: ColliderSettings(axis: .x))))
        try game.upsert(Entity(id: "plate", position: D3(0, 5, -20), scale: V3(4, 4, 0.004),
                               body: Body(kind: .kinematic, restitution: 0, shape: .hull)))
        try game.upsert(Entity(id: "shot", position: D3(0.3, 5.2, -10), scale: V3(repeating: 0.1), velocity: D3(0, 0, -800),
                               body: Body(restitution: 0, friction: 0, gravity: 0, shape: .sphere)))
        game.step()
        let dart = try XCTUnwrap(game.entities["dart"]), shot = try XCTUnwrap(game.entities["shot"])
        XCTAssertLessThan(dart.position.x, -0.3)
        XCTAssertLessThan(dart.velocity.x, 10)
        XCTAssertEqual(shot.position.z, -20 + 0.002 + 0.05, accuracy: 0.001)
        XCTAssertEqual(shot.velocity.z, 0, accuracy: 0.001)
        XCTAssertTrue(game.contacts.contains { Set([$0.a, $0.b]) == ["can", "dart"] })
        XCTAssertTrue(game.contacts.contains { Set([$0.a, $0.b]) == ["plate", "shot"] })
    }

    func testMovingMeshCarriesWhatRestsOnIt() throws {
        let game = Game(terrain: false)
        game.register(mesh: gridMesh(cells: 8), as: "grid")
        try game.upsert(Entity(id: "deck", mesh: "grid", position: .zero, scale: V3(12, 1, 12), velocity: D3(1.5, 0.5, 0),
                               body: Body(kind: .kinematic, friction: 0.9, shape: .mesh)))
        try game.upsert(Entity(id: "crate", position: D3(0.3, 0.3, 0.2), scale: V3(0.8, 0.6, 0.8), body: Body(restitution: 0, friction: 0.9)))
        try game.upsert(Entity(id: "can", position: D3(-1.3, 0.4, 0.2), scale: V3(0.6, 0.8, 0.6),
                               body: Body(restitution: 0, friction: 0.9, shape: .cylinder)))
        try game.upsert(Entity(id: "wedge", mesh: "cube", position: D3(1.7, 0.25, -1), scale: V3(0.7, 0.5, 0.7),
                               body: Body(restitution: 0, friction: 0.9, shape: .hull)))
        game.step(ticks: 180)
        let deck = try XCTUnwrap(game.entities["deck"])
        XCTAssertEqual(deck.position.x, 4.5, accuracy: 1e-9)
        XCTAssertEqual(deck.position.y, 1.5, accuracy: 1e-9)
        for (id, x, y) in [("crate", 0.3, 0.3), ("can", -1.3, 0.4), ("wedge", 1.7, 0.25)] {
            let e = try XCTUnwrap(game.entities[id])
            XCTAssertEqual(e.velocity.x, 1.5, accuracy: 0.02, id)
            XCTAssertEqual(e.velocity.y, 0.5, accuracy: 0.02, id)
            XCTAssertEqual(e.position.x - deck.position.x, x, accuracy: 0.1, id)
            XCTAssertEqual(e.position.y - deck.position.y, y, accuracy: 0.004, id)
        }
        // Stopped, the deck holds them where they are.
        try game.upsert({ var e = deck; e.velocity = .zero; return e }())
        game.step(ticks: 120)
        for id in ["crate", "can", "wedge"] {
            let e = try XCTUnwrap(game.entities[id])
            XCTAssertLessThan(e.velocity.norm, 0.01, id)
            XCTAssertEqual(e.position.y - 1.5, id == "crate" ? 0.3 : (id == "can" ? 0.4 : 0.25), accuracy: 0.004, id)
        }
    }

    func testShapesRestOnTerrain() throws {
        let game = Game(seed: 3)
        game.register(mesh: wedge, as: "wedge")
        // The most level stretch nearby, so what cannot roll stays where it lands.
        var origin = D3.zero, flattest = Double.infinity
        for i in 0..<40 {
            for j in 0..<40 {
                let x = 20 + Double(i) * 6, z = 20 + Double(j) * 6
                var low = Double.infinity, high = -Double.infinity
                for (dx, dz) in [(0.0, 0.0), (14.0, 0.0), (0.0, 4.0), (14.0, 4.0), (7.0, 2.0)] {
                    let h = try XCTUnwrap(game.groundHeight(x: x + dx, z: z + dz))
                    low = min(low, h)
                    high = max(high, h)
                }
                if high - low < flattest { flattest = high - low; origin = D3(x, 0, z) }
            }
        }
        XCTAssertLessThan(flattest, 0.6)
        var heights = [String: Double]()
        for (entity, height) in cast() where entity.id != "table" {
            var e = entity
            let x = origin.x + 7 + entity.position.x, z = origin.z + entity.position.z
            e.position = D3(x, try XCTUnwrap(game.groundHeight(x: x, z: z)) + height + 0.2, z)
            try game.upsert(e)
            heights[e.id] = height
        }
        game.step(ticks: 480)
        for (id, height) in heights {
            let e = try XCTUnwrap(game.entities[id])
            let ground = try XCTUnwrap(game.groundHeight(x: e.position.x, z: e.position.z))
            // None may sink into the ground or be thrown off it.
            XCTAssertGreaterThan(e.position.y - ground, min(height, 0.3) - 0.05, id)
            XCTAssertLessThan(e.position.y - ground, height + 0.1, id)
            XCTAssertLessThan(e.velocity.norm, 3, id)
        }
        // What stands on a flat face has stopped; only the round ones may still be rolling.
        for id in ["box", "crate", "wedge", "can"] {
            XCTAssertLessThan(try XCTUnwrap(game.entities[id]).velocity.norm, 0.01, id)
        }
        XCTAssertGreaterThanOrEqual(game.sleepingBodyCount, 4)
    }
}
