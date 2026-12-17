import Foundation
import XCTest
@testable import Meridian

final class PhysicsCacheTests: XCTestCase {
    private func stack(_ count: Int = 3, drop: Double = 0.01) throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(30, 1, 30), solid: true))
        for i in 0..<count {
            try game.upsert(Entity(id: "box\(i)", position: D3(0, Double(i) * (1 + drop) + 0.5 + drop, 0),
                                   body: Body(mass: 2, restitution: 0)))
        }
        return game
    }

    private func cache(_ game: Game) -> PhysicsCache? { game.physicsWorld.saved(for: game.joints) }

    private func manifold(_ game: Game, _ a: String, _ b: String) -> PhysicsCache.Manifold? {
        cache(game)?.manifolds?.first { Set([$0.a, $0.b]) == Set([a, b]) }
    }

    /// Step until every listed pair carries a load while the world is still
    /// awake, so that what follows really depends on the cache.
    private func load(_ game: Game, _ pairs: [(String, String)], line: UInt = #line) {
        for _ in 0..<240 {
            game.step()
            if pairs.allSatisfy({ manifold(game, $0.0, $0.1) != nil }) { break }
        }
        XCTAssertTrue(pairs.allSatisfy { manifold(game, $0.0, $0.1) != nil }, line: line)
        XCTAssertFalse(game.physicsSleeping, line: line)
    }

    /// A saved copy and a fork must both continue exactly as the original
    /// does. A copy that lost the cache must not, or the test proves nothing.
    private func assertContinues(_ game: Game, ticks: Int, expectCache: Bool = true, moving: Bool = true,
                                 file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try game.save()
        let copy = Game(terrain: false), bare = Game(terrain: false)
        try copy.load(data)
        let fork = try game.fork()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["physicsCache"] != nil, expectCache, file: file, line: line)
        object["physicsCache"] = nil
        try bare.load(JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(cache(copy), cache(game), file: file, line: line)
        XCTAssertEqual(cache(fork), cache(game), file: file, line: line)
        var diverged = false
        for tick in 0..<ticks {
            game.step()
            copy.step()
            fork.step()
            bare.step()
            guard copy.entities == game.entities, fork.entities == game.entities else {
                return XCTFail("diverged \(tick + 1) ticks after the save", file: file, line: line)
            }
            if bare.entities != game.entities { diverged = true }
        }
        XCTAssertEqual(copy.contacts, game.contacts, file: file, line: line)
        XCTAssertEqual(cache(copy), cache(game), file: file, line: line)
        XCTAssertEqual(cache(fork), cache(game), file: file, line: line)
        XCTAssertEqual(try copy.save(), try game.save(), file: file, line: line)
        if expectCache && moving { XCTAssertTrue(diverged, "the cache changed nothing", file: file, line: line) }
    }

    func testRestingContactsRememberTheWeightTheyCarry() throws {
        let game = try stack()
        game.step(ticks: 7)
        XCTAssertFalse(game.physicsSleeping)
        let work = game.physicsWorld.work
        XCTAssertGreaterThan(work.rows, 0)
        XCTAssertGreaterThan(Double(work.resumed), 0.9 * Double(work.rows))
        // Loads are forces. Each interface holds up everything above it.
        let weight = 2 * 9.80665
        for (level, pair) in [("floor", "box0"), ("box0", "box1"), ("box1", "box2")].enumerated() {
            let points = try XCTUnwrap(manifold(game, pair.0, pair.1)).points
            XCTAssertEqual(points.count, 5)
            XCTAssertEqual(Set(points.map(\.feature)).count, 5)
            XCTAssertEqual(points.reduce(0) { $0 + $1.normal }, weight * Double(3 - level), accuracy: 0.15 * weight)
        }
        game.physicsWorld.warmStarts = false
        game.step()
        XCTAssertEqual(game.physicsWorld.work.resumed, 0)
    }

    func testFeaturesNameTheSameCornersWhileABoxSlidesAndTurns() throws {
        let floor = RigidBody(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(8, 1, 8), solid: true))
        func features(_ entity: Entity, under: RigidBody? = nil) -> [ContactFeature] {
            var patch = ContactPatch()
            patch.intersect(under ?? floor, RigidBody(entity))
            return patch.hits.map(\.feature)
        }
        var box = Entity(id: "box", position: D3(0.3, 0.499, -0.2), yaw: 0.2, body: Body())
        let first = features(box)
        XCTAssertEqual(first.count, 5)
        XCTAssertEqual(Set(first).count, 5)
        box.position += D3(0.17, 0.0004, 0.31)
        box.yaw = 0.31
        box.pitch = 0.0005
        XCTAssertEqual(Set(features(box)), Set(first))
        // Another face down is a different set of corners.
        box.pitch = .pi / 2
        XCTAssertTrue(Set(features(box)).isDisjoint(with: Set(first).subtracting([0x7f])))
        // Hanging over the rim, two corners come from the floor's side plane.
        box.pitch = nil
        box.position = D3(3.8, 0.499, 0)
        box.yaw = 0
        let rim = features(box)
        XCTAssertEqual(Set(rim).count, rim.count)
        XCTAssertEqual(Set(rim).intersection(first).count, 3)
        box.position.z = 0.4
        XCTAssertEqual(Set(features(box)), Set(rim))
        // Edge against edge is one point named by the two edges.
        var bar = Entity(id: "bar", position: D3(0, 0.5 + 0.5.squareRoot() - 0.001, 0), scale: V3(4, 1, 1), yaw: .pi / 2,
                         pitch: .pi / 4, body: Body())
        var ridge = Entity(id: "ridge", position: D3(0, 0, 0), scale: V3(4, 1, 1), body: Body())
        ridge.orientation = Quaternion(axis: D3(1, 0, 0), angle: .pi / 4)
        let crossing = features(bar, under: RigidBody(ridge))
        XCTAssertEqual(crossing.count, 1)
        XCTAssertNotEqual(crossing[0] & (1 << 20), 0)
        bar.position.x = 0.3
        XCTAssertEqual(features(bar, under: RigidBody(ridge)), crossing)
        let ball = Entity(id: "ball", mesh: "sphere", position: D3(0, 0.49, 0), body: Body(shape: .sphere))
        XCTAssertEqual(features(ball), [0])
    }

    func testSavedAndForkedWorldsContinueExactlyThroughSettlingSleepAndWaking() throws {
        // Mid-settle, with every manifold loaded.
        let settling = try stack(4, drop: 0.2)
        load(settling, [("floor", "box0"), ("box0", "box1"), ("box1", "box2"), ("box2", "box3")])
        try assertContinues(settling, ticks: 40)

        // Asleep. The original no longer steps; the copies step once more.
        let resting = try stack()
        resting.step(ticks: 90)
        XCTAssertTrue(resting.physicsSleeping)
        XCTAssertNotNil(cache(resting))
        let before = cache(resting)
        try assertContinues(resting, ticks: 5, moving: false)
        XCTAssertEqual(cache(resting), before)
        // Struck awake on the same tick in all three.
        try resting.upsert(Entity(id: "shot", mesh: "sphere", position: D3(-6, 1.5, 0), scale: V3(repeating: 0.5),
                                  velocity: D3(24, 0, 0), body: Body(mass: 3, gravity: 0, shape: .sphere)))
        resting.step(ticks: 3)
        try assertContinues(resting, ticks: 90)
    }

    func testSleepingIslandKeepsItsLoadsUntilSomethingWakesIt() throws {
        let game = try stack()
        try game.upsert(Entity(id: "shot", mesh: "sphere", position: D3(-17, 0.55, 0), scale: V3(repeating: 0.5),
                               velocity: D3(8, 0, 0), body: Body(mass: 3, gravity: 0, shape: .sphere)))
        game.step(ticks: 60)
        XCTAssertEqual(game.sleepingBodyCount, 3)
        XCTAssertFalse(game.physicsSleeping)
        let asleep = try XCTUnwrap(cache(game))
        XCTAssertEqual(asleep.manifolds?.count, 3)
        game.step(ticks: 20)
        XCTAssertEqual(cache(game), asleep)
        // The shot arrives during this run and the stack wakes bearing its
        // weight. A copy that lost the cache wakes unloaded and parts ways.
        try assertContinues(game, ticks: 100)
        XCTAssertGreaterThan(game.entities["box0"]!.position.x, 0.05)
    }

    func testJointsFixturesMoversAndTerrainResumeTheirLoads() throws {
        let game = Game(seed: 3, terrain: true)
        let ground = try XCTUnwrap(game.groundHeight(x: 0, z: 0))
        try game.upsert(Entity(id: "deck", position: D3(0, ground + 3, 0), scale: V3(12, 0.5, 12), solid: true))
        // A weight on a rope, a compound body on the deck, a crate on a moving
        // platform and loose shapes on the terrain beside it.
        try game.upsert(Entity(id: "bob", position: D3(-3, ground + 5, 0), scale: V3(repeating: 0.4), body: Body(mass: 5)))
        try game.setJoint(DistanceJoint(a: "bob", anchorB: D3(-3, ground + 7, 0.5), length: 2, mode: .rope), named: "rope")
        try game.upsert(Entity(id: "link", position: D3(-3, ground + 4.4, 0), scale: V3(repeating: 0.3), body: Body(mass: 1)))
        try game.setJoint(DistanceJoint(a: "link", b: "bob", length: 0.6), named: "rod")
        try game.upsert(Entity(id: "hull", position: D3(2, ground + 3.76, 2), scale: V3(1.5, 0.5, 1), body: Body(mass: 8)))
        try game.upsert(Entity(id: "mast", position: D3(0.5, 0.6, 0), scale: V3(0.2, 0.7, 0.2), parent: "hull", solid: true))
        try game.upsert(Entity(id: "lift", position: D3(3, ground + 3.5, -3), scale: V3(2, 0.5, 2), velocity: D3(0, 0.3, 0),
                               solid: true, body: Body(kind: .kinematic)))
        try game.upsert(Entity(id: "crate", position: D3(3, ground + 4.26, -3), body: Body(mass: 4, restitution: 0)))
        for i in 0..<4 {
            let x = 9 + Double(i) * 1.5
            let y = try XCTUnwrap(game.groundHeight(x: x, z: 0)) + 1
            try game.upsert(Entity(id: "rock\(i)", mesh: i % 2 == 0 ? "cube" : "sphere", position: D3(x, y, 0),
                                   scale: V3(repeating: 0.8), body: Body(mass: 6, shape: i % 2 == 0 ? .box : .sphere)))
        }
        game.step(ticks: 45)
        let saved = try XCTUnwrap(cache(game))
        XCTAssertNotNil(saved.joints?["rope"])
        XCTAssertNotNil(saved.joints?["rod"])
        XCTAssertTrue(saved.manifolds?.contains { $0.b.isEmpty } == true, "no terrain manifold")
        XCTAssertNotNil(manifold(game, "crate", "lift"))
        // The rope carries the bob and the link below it, give or take the swing.
        XCTAssertEqual(try XCTUnwrap(saved.joints?["rope"]?.first), -6 * 9.80665, accuracy: 0.5 * 6 * 9.80665)
        try assertContinues(game, ticks: 120)
    }

    func testFracturedWallKeepsItsRunsApartAndSurvivesBreaking() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(30, 1, 30), solid: true))
        var wall = Entity(id: "wall", position: D3(0, 1.5, 0), scale: V3(3, 3, 0.5), solid: true)
        wall.fracture = Fracture(columns: 3, rows: 3)
        try game.upsert(wall)
        try game.damage(at: D3(0, 1.5, 0), radius: 0.15, energy: 2)
        XCTAssertGreaterThan(fractureColliders(game.entities["wall"]!).count, 1)
        for i in 0..<3 {
            try game.upsert(Entity(id: "lean\(i)", position: D3(Double(i) - 1, 3.52, 0), scale: V3(0.9, 1, 0.9),
                                   body: Body(mass: 2, restitution: 0)))
        }
        game.step(ticks: 20)
        let parts = Set((cache(game)?.manifolds ?? []).filter { $0.a == "wall" || $0.b == "wall" }
            .map { $0.a == "wall" ? $0.partA ?? 0 : $0.partB ?? 0 })
        XCTAssertGreaterThan(parts.count, 1, "every box rests on the same run")
        try assertContinues(game, ticks: 30)
        // Breaking more of the wall changes its runs. Nothing measured against
        // the old ones may survive, and stepping must not trip on stale storage.
        try game.damage(at: D3(-1, 2.5, 0), radius: 0.3, energy: 50)
        XCTAssertFalse((cache(game)?.manifolds ?? []).contains { $0.a == "wall" || $0.b == "wall" })
        game.step(ticks: 4)
        try assertContinues(game, ticks: 60)
    }

    func testEditsForgetExactlyWhatTheyInvalidate() throws {
        func settled() throws -> Game {
            let game = try stack()
            try game.upsert(Entity(id: "apart", position: D3(6, 0.51, 0), body: Body(mass: 2, restitution: 0)))
            try game.upsert(Entity(id: "rider", position: D3(0, 0.7, 0), scale: V3(repeating: 0.2), parent: "apart", solid: true))
            try game.upsert(Entity(id: "cap", position: D3(6, 1.33, 0), scale: V3(0.5, 0.2, 0.5), body: Body(mass: 1, restitution: 0)))
            try game.upsert(Entity(id: "bob", position: D3(-6, 2, 0), scale: V3(repeating: 0.4), body: Body(mass: 5)))
            try game.setJoint(DistanceJoint(a: "bob", anchorB: D3(-6, 4, 0), length: 2), named: "rod")
            try game.upsert(Entity(id: "bob2", position: D3(-8, 2, 0), scale: V3(repeating: 0.4), body: Body(mass: 5)))
            try game.setJoint(DistanceJoint(a: "bob2", anchorB: D3(-8, 4, 0), length: 2), named: "rod2")
            game.step(ticks: 14)
            return game
        }
        func names(_ game: Game) -> Set<String> {
            Set((cache(game)?.manifolds ?? []).map { [$0.a, $0.b].sorted().joined(separator: "+") })
        }
        let all: Set = ["box0+floor", "box0+box1", "box1+box2", "apart+floor", "cap+rider"]
        var game = try settled()
        XCTAssertEqual(names(game), all)
        XCTAssertEqual(Set(cache(game)?.joints?.keys.map { $0 } ?? []), ["rod", "rod2"])

        // A push changes no geometry. Every load stands.
        var entity = game.entities["box1"]!
        entity.velocity = D3(0.2, 0, 0)
        entity.body?.angularVelocity = V3(0, 0.1, 0)
        try game.upsert(entity)
        XCTAssertEqual(names(game), all)

        entity.position.x += 0.05
        try game.upsert(entity)
        XCTAssertEqual(names(game), ["box0+floor", "apart+floor", "cap+rider"])
        // An edit that is saved at once and one that is stepped agree.
        try assertContinues(game, ticks: 30)

        game = try settled()
        entity = game.entities["box2"]!
        entity.body?.mass = 9
        try game.upsert(entity)
        XCTAssertEqual(names(game), all.subtracting(["box1+box2"]))

        game = try settled()
        entity = game.entities["box0"]!
        entity.scale.x = 1.4
        try game.upsert(entity)
        XCTAssertEqual(names(game), ["box1+box2", "apart+floor", "cap+rider"])

        // The rider is welded to the edited body and moves with it.
        game = try settled()
        entity = game.entities["apart"]!
        entity.yaw = 0.3
        try game.upsert(entity)
        XCTAssertEqual(names(game), ["box0+floor", "box0+box1", "box1+box2"])
        XCTAssertEqual(Set(cache(game)?.joints?.keys.map { $0 } ?? []), ["rod", "rod2"])

        game = try settled()
        game.remove("box1")
        XCTAssertEqual(names(game), ["box0+floor", "apart+floor", "cap+rider"])
        game.step()
        XCTAssertNil(game.physicsWorld.layout.first["box1"])

        // A joint edit drops that joint's row. A moved endpoint does too.
        game = try settled()
        try game.setJoint(DistanceJoint(a: "bob", anchorB: D3(-6, 4, 0), length: 2.1), named: "rod")
        XCTAssertEqual(Set(cache(game)?.joints?.keys.map { $0 } ?? []), ["rod2"])
        XCTAssertEqual(names(game), all)
        entity = game.entities["bob2"]!
        entity.position.y -= 0.01
        try game.upsert(entity)
        XCTAssertNil(cache(game)?.joints)
        try game.setJoint(nil, named: "rod2")
        game.step(ticks: 2)
        XCTAssertNil(game.physicsWorld.jointLoads["rod2"])

        // New solver settings change what every load means.
        game = try settled()
        game.physics.velocityIterations = 12
        XCTAssertNil(cache(game))
        try assertContinues(game, ticks: 20, expectCache: false)
    }

    func testAddingAndRemovingCollidersRenumbersHandlesButKeepsEveryOtherLoad() throws {
        let game = try stack(3, drop: 0.2)
        load(game, [("floor", "box0"), ("box0", "box1"), ("box1", "box2")])
        // The same scene without the detour, as the reference.
        let plain = try stack(3, drop: 0.2)
        plain.step(ticks: game.tick)
        let before = try XCTUnwrap(cache(game))
        XCTAssertEqual(cache(plain), before)
        let slot = try XCTUnwrap(game.physicsWorld.layout.first["box1"])
        // Sorts ahead of everything, so every handle moves up by one.
        try game.upsert(Entity(id: "anvil", position: D3(9, 0.5, 9), solid: true))
        XCTAssertEqual(cache(game), before)
        game.step()
        plain.step()
        XCTAssertEqual(game.physicsWorld.layout.first["box1"], slot + 1)
        XCTAssertGreaterThan(game.physicsWorld.work.resumed, 0)
        // With `stacked` keeping `box0-floor` on its initial face, one corner
        // of `box0-box1` carries exact zero instead of a ~3e-16 N rounding
        // residual, so 14/15 rows per substep (56/60) are cached on both worlds.
        XCTAssertEqual(game.physicsWorld.work.resumed, plain.physicsWorld.work.resumed)
        // Exactly the loads of a world whose handles never moved.
        XCTAssertEqual(cache(game), cache(plain))
        try assertContinues(game, ticks: 5, moving: false)
        game.remove("anvil")
        game.step()
        plain.step(ticks: 6)
        XCTAssertEqual(game.physicsWorld.layout.first["box1"], slot)
        XCTAssertEqual(game.physicsWorld.work.rows, plain.physicsWorld.work.rows)
        XCTAssertEqual(game.physicsWorld.work.resumed, plain.physicsWorld.work.resumed)
        for id in ["box0", "box1", "box2"] { XCTAssertEqual(game.entities[id], plain.entities[id]) }
    }

    func testMalformedCacheIsRejectedWithoutReplacingTheWorld() throws {
        let game = try stack()
        try game.upsert(Entity(id: "bob", position: D3(-6, 2, 0), scale: V3(repeating: 0.4), body: Body(mass: 5)))
        try game.setJoint(DistanceJoint(a: "bob", anchorB: D3(-6, 4, 0), length: 2), named: "rod")
        try game.upsert(Entity(id: "ghost", position: D3(4, 4, 4)))
        game.step(ticks: 14)
        let data = try game.save()
        let live = try stack(2)
        live.step(ticks: 5)
        let entities = live.entities, loads = cache(live)
        func attempt(_ edit: (inout [String: Any]) -> Void, accepted: Bool = false, line: UInt = #line) throws {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var saved = try XCTUnwrap(object["physicsCache"] as? [String: Any], line: line)
            edit(&saved)
            object["physicsCache"] = saved
            let bytes = try JSONSerialization.data(withJSONObject: object)
            if accepted { return XCTAssertNoThrow(try Game(terrain: false).load(bytes), line: line) }
            XCTAssertThrowsError(try live.load(bytes), line: line)
            XCTAssertEqual(live.entities, entities, line: line)
            XCTAssertEqual(cache(live), loads, line: line)
        }
        func first(_ saved: inout [String: Any], _ edit: (inout [String: Any]) -> Void) {
            var all = saved["manifolds"] as! [[String: Any]]
            edit(&all[0])
            saved["manifolds"] = all
        }
        func point(_ saved: inout [String: Any], _ key: String, _ value: Any) {
            first(&saved) { m in
                var points = m["points"] as! [[String: Any]]
                points[0][key] = value
                m["points"] = points
            }
        }
        try attempt({ _ in }, accepted: true)
        try attempt { first(&$0) { $0["a"] = "nobody" } }
        try attempt { first(&$0) { $0["a"] = "ghost" } }
        try attempt { first(&$0) { $0["b"] = "" } }
        try attempt { first(&$0) { $0["partA"] = 1 } }
        try attempt { first(&$0) { $0["partB"] = -1 } }
        try attempt { first(&$0) { $0["points"] = [[String: Any]]() } }
        try attempt { first(&$0) { $0["points"] = Array(repeating: ["feature": 1, "normal": 1.0], count: 65) } }
        try attempt { point(&$0, "normal", -1.0) }
        try attempt { point(&$0, "normal", 1e19) }
        try attempt { point(&$0, "friction", [0.0, 1e19, 0.0]) }
        try attempt { point(&$0, "rolling", [0.0, 0.0]) }
        try attempt { point(&$0, "feature", -1) }
        try attempt { $0["joints"] = ["nothing": [1.0]] }
        try attempt { $0["joints"] = ["rod": [Double]()] }
        try attempt { $0["joints"] = ["rod": Array(repeating: 1.0, count: 17)] }
        try attempt { $0["joints"] = ["rod": [1e19]] }
        // Points for a pair that no longer touches are harmless and are dropped.
        try attempt({ first(&$0) { $0["a"] = "bob" } }, accepted: true)
        // A scene saved before the cache existed loads and starts cold.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["physicsCache"] = nil
        let cold = Game(terrain: false)
        try cold.load(JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(cache(cold))
        XCTAssertNil(cold.physicsWorld.pending)
    }

    func testWorkingStorageFollowsBodiesAndJointsThatComeAndGo() throws {
        let game = try stack(2)
        try game.upsert(Entity(id: "bob", position: D3(-6, 2, 0), scale: V3(repeating: 0.4), body: Body(mass: 5)))
        try game.setJoint(DistanceJoint(a: "bob", anchorB: D3(-6, 4, 0), length: 2), named: "rod")
        game.step(ticks: 5)
        try game.setJoint(nil, named: "rod")
        game.step(ticks: 60)
        XCTAssertLessThan(game.entities["bob"]!.position.y, 0.5)
        for i in 0..<6 {
            try game.upsert(Entity(id: "late\(i)", position: D3(3, 0.5 + Double(i) * 1.01, 3), body: Body(restitution: 0)))
            game.step(ticks: 2)
        }
        for i in 0..<6 {
            game.remove("late\(5 - i)")
            game.step(ticks: 2)
        }
        XCTAssertEqual(game.physicsWorld.bodies.count, 5)
        XCTAssertEqual(game.entities["box1"]!.position.y, 1.5, accuracy: 0.01)
    }

    func testAnEmptyWorldSavesNoCacheAndOldFilesStayByteIdentical() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(30, 1, 30), solid: true))
        try game.upsert(Entity(id: "falling", position: D3(0, 50, 0), body: Body()))
        game.step(ticks: 10)
        XCTAssertNil(cache(game))
        XCTAssertFalse(String(decoding: try game.save(), as: UTF8.self).contains("physicsCache"))
    }
}
