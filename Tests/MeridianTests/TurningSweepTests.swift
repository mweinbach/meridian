import XCTest
@testable import Meridian

/// Sweeps that follow rotation: what a fast turn carries round is stopped
/// where it touches, and a body turning about a contact does not stop time.
final class TurningSweepTests: XCTestCase {
    /// A free 2 m bar, 2 cm thick, turning about its middle with a 2 cm
    /// plate standing in the way of its tip.
    private func bar(spin: Double, substeps: Int, wallAt angle: Double) throws -> Game {
        let game = Game(terrain: false)
        game.physics.substeps = substeps
        try game.upsert(Entity(id: "bar", position: .zero, scale: V3(2, 0.1, 0.02),
                               body: Body(mass: 5, restitution: 0, friction: 0, gravity: 0,
                                          angularVelocity: V3(0, Float(spin), 0))))
        var wall = Entity(id: "wall", position: D3(cos(angle), 0, -sin(angle)), scale: V3(0.5, 0.5, 0.02), solid: true)
        wall.rotation = Quaternion(axis: D3(0, 1, 0), angle: angle)
        try game.upsert(wall)
        return game
    }

    func testASpinningBarIsStoppedByAThinWall() throws {
        for (spin, substeps) in [(40.0, 1), (40, 2), (40, 4), (120, 4)] {
            for step in 0..<12 {
                let angle = 0.30 + 0.03 * Double(step)
                let game = try bar(spin: spin, substeps: substeps, wallAt: angle)
                let onward = D3(-sin(angle), 0, -cos(angle))
                var touched = false, beyond = 0.0
                for _ in 0..<2 {
                    game.step()
                    touched = touched || game.contacts.contains { Set([$0.a, $0.b]) == ["bar", "wall"] }
                    let bar = try XCTUnwrap(game.entities["bar"])
                    for n in 8...10 {
                        let point = bar.position + bar.rotation.rotate(D3(0.1 * Double(n), 0, 0))
                        beyond = max(beyond, (point * onward).sum())
                    }
                }
                let scene = "spin \(spin), \(substeps) substeps, wall at \(angle)"
                XCTAssertTrue(touched, "the bar never touched the wall: \(scene)")
                XCTAssertLessThan(beyond, 0.02, "the tip came out the far side: \(scene)")
            }
        }
    }

    func testAMotorDrivenBladeDoesNotPassAThinPost() throws {
        for angle in [2.0, 2.3, 2.6, 2.9, 3.2, 3.5, 3.8] {
            let game = Game(terrain: false)
            try game.upsert(Entity(id: "blade", position: D3(0, 1, 0), scale: V3(2, 0.2, 0.01),
                                   body: Body(mass: 2, restitution: 0, friction: 0.3, gravity: 1)))
            var hub = try game.joint(.hinge, a: "blade", anchor: D3(0, 1, 0), axis: D3(0, 1, 0))
            hub.angular[0].motor = Joint.Motor(velocity: 60, maxForce: 400)
            try game.setBodyJoint(hub, named: "hub")
            try game.upsert(Entity(id: "post", position: D3(0.9 * cos(angle), 1, -0.9 * sin(angle)),
                                   scale: V3(0.02, 1, 0.02), solid: true))
            var turned = 0.0, last = 0.0
            for _ in 0..<60 {
                game.step()
                let tip = try XCTUnwrap(game.entities["blade"]).rotation.rotate(D3(1, 0, 0))
                var now = atan2(-tip.z, tip.x)
                while now < last - .pi { now += 2 * .pi }
                while now > last + .pi { now -= 2 * .pi }
                last = now
                turned = max(turned, abs(now))
            }
            // Past half a turn away it is the blade's other end that arrives.
            let reach = angle < .pi ? angle : angle - .pi
            XCTAssertGreaterThan(turned, reach - 0.2, "the blade never reached the post at \(angle)")
            XCTAssertLessThan(turned, reach + 0.1, "the blade went through the post at \(angle)")
        }
    }

    /// A one-sided sheet 80 m across in 16 cells, and far off a ball in
    /// free fall that tells whether time still passes.
    private func sheet() throws -> Game {
        let game = Game(terrain: false)
        game.register(mesh: gridMesh(cells: 16), as: "grid")
        try game.upsert(Entity(id: "sheet", mesh: "grid", position: .zero, scale: V3(80, 1, 80),
                               body: Body(kind: .kinematic, restitution: 0, friction: 0.6, shape: .mesh)))
        try game.upsert(Entity(id: "bystander", position: D3(8, 50, 0), body: Body(mass: 1, gravity: 1)))
        return game
    }

    private func baton(length: Double = 2, radius: Double, at position: D3, tilt: Double, velocity: D3,
                       spin: Double) -> Entity {
        var baton = Entity(id: "baton", position: position,
                           scale: V3(Float(length), Float(2 * radius), Float(2 * radius)), velocity: velocity,
                           body: Body(mass: 1, restitution: 0, friction: 0.6, gravity: 1,
                                      angularVelocity: V3(0, 0, Float(spin)), shape: .capsule,
                                      collider: ColliderSettings(axis: .x)))
        baton.rotation = Quaternion(axis: D3(0, 0, 1), angle: tilt)
        return baton
    }

    /// Thirty ticks of free fall from 50 m.
    private let fallen = 48.764

    func testATumblingCapsuleFoldsFlatOntoAOneSidedMesh() throws {
        // One end is down on the sheet and the rest comes round after it.
        for (radius, spin) in [(0.01, 3.0), (0.005, 4.0), (0.02, 12.0), (0.01, 12.0)] {
            let game = try sheet()
            let tilt = 0.5
            try game.upsert(baton(radius: radius, at: D3(cos(tilt), sin(tilt) + radius + 0.001, 0.2), tilt: tilt,
                                  velocity: D3(spin * sin(tilt), -spin * cos(tilt), 0), spin: -spin))
            var slices = 0
            for _ in 0..<30 {
                game.step()
                slices = max(slices, game.physicsWorld.work.slices)
            }
            let scene = "radius \(radius), \(spin) rad/s"
            let height = try XCTUnwrap(game.entities["baton"]).position.y
            XCTAssertEqual(height, radius, accuracy: radius, "the capsule does not lie on the sheet: \(scene)")
            XCTAssertLessThan(slices, 64, "a tick ran out of slices: \(scene)")
            XCTAssertEqual(try XCTUnwrap(game.entities["bystander"]).position.y, fallen, accuracy: 0.01,
                           "time stopped for the rest of the world: \(scene)")
        }
    }

    func testAFastTumblingCapsuleDroppedOnAOneSidedMeshStaysAbove() throws {
        for (radius, spin, substeps) in [(0.005, 40.0, 4), (0.01, 120, 4), (0.01, 60, 2), (0.01, 40, 1)] {
            for step in 0..<4 {
                let game = try sheet()
                game.physics.substeps = substeps
                try game.upsert(baton(radius: radius, at: D3(0.13, 1.2 + 0.004 * Double(step), 0.21), tilt: 0,
                                      velocity: D3(0, -2, 0), spin: spin))
                var under = 0.0
                for _ in 0..<90 {
                    game.step()
                    let baton = try XCTUnwrap(game.entities["baton"])
                    let end = baton.rotation.rotate(D3(1 - radius, 0, 0))
                    under = max(under, radius + abs(end.y) - baton.position.y)
                }
                let scene = "radius \(radius), \(spin) rad/s, \(substeps) substeps, drop \(step)"
                XCTAssertLessThan(under, 0.5 * radius, "an end went under the sheet: \(scene)")
                XCTAssertGreaterThan(try XCTUnwrap(game.entities["baton"]).position.y, 0, "fell through: \(scene)")
            }
        }
    }

    /// Two 2 m bars whose middles are 1.8 m apart, turning the same way,
    /// so that their tips cross going opposite ways.
    private func crossing(thick: Double, lead: Double) throws -> Game {
        let game = Game(terrain: false)
        for (id, x) in [("one", -0.9), ("two", 0.9)] {
            var bar = Entity(id: id, position: D3(x, 0, 0), scale: V3(2, 0.1, Float(thick)),
                             body: Body(mass: 5, restitution: 0, friction: 0, gravity: 0, angularVelocity: V3(0, 40, 0)))
            bar.rotation = Quaternion(axis: D3(0, 1, 0), angle: -lead)
            try game.upsert(bar)
        }
        return game
    }

    func testTwoCrossingSpinningBarsStrikeEachOther() throws {
        for thick in [0.02, 0.01, 0.005] {
            for step in 0..<10 {
                let lead = 0.20 + 0.025 * Double(step)
                let game = try crossing(thick: thick, lead: lead)
                var touched = false
                for _ in 0..<2 {
                    game.step()
                    touched = touched || game.contacts.contains { Set([$0.a, $0.b]) == ["one", "two"] }
                }
                let spin = Double(try XCTUnwrap(game.entities["one"]?.body?.angularVelocity).y)
                XCTAssertTrue(touched, "the bars passed through each other: \(thick) thick, lead \(lead)")
                XCTAssertLessThan(spin, 39.9, "nothing slowed the bar: \(thick) thick, lead \(lead)")
            }
        }
    }

    func testAPlankFallingFlatAboutTheEndItRestsOnDoesNotStopTime() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(40, 1, 40), solid: true))
        let tilt = 0.5, half = 2.0
        var plank = Entity(id: "plank", position: D3(half * cos(tilt), half * sin(tilt) + 0.021, 0),
                           scale: V3(4, 0.04, 0.4), velocity: D3(3 * half * sin(tilt), -3 * half * cos(tilt), 0),
                           body: Body(mass: 20, restitution: 0, friction: 0.8, gravity: 1, angularVelocity: V3(0, 0, -3)))
        plank.rotation = Quaternion(axis: D3(0, 0, 1), angle: tilt)
        try game.upsert(plank)
        try game.upsert(Entity(id: "bystander", position: D3(8, 5, 0), body: Body(mass: 1, gravity: 1)))
        var slices = 0
        for _ in 0..<12 {
            game.step()
            slices = max(slices, game.physicsWorld.work.slices)
        }
        XCTAssertLessThan(slices, 16, "the plank used up a tick's slices")
        XCTAssertEqual(try XCTUnwrap(game.entities["plank"]).position.y, 0.02, accuracy: 0.01, "the plank is not flat")
        // Twelve ticks of free fall from 5 m.
        XCTAssertEqual(try XCTUnwrap(game.entities["bystander"]).position.y, 4.804, accuracy: 0.01)
    }

    func testFollowedTurningIsTheSameOnEveryRunForkAndThreadCount() throws {
        func scene(threads: Int) throws -> Game {
            let game = try crossing(thick: 0.01, lead: 0.25)
            for (index, angle) in [0.4, 0.9].enumerated() {
                var wall = Entity(id: "wall\(index)", position: D3(6 + cos(angle), 0, -sin(angle)),
                                  scale: V3(0.5, 0.5, 0.02), solid: true)
                wall.rotation = Quaternion(axis: D3(0, 1, 0), angle: angle)
                try game.upsert(wall)
            }
            try game.upsert(Entity(id: "far", position: D3(6, 0, 0), scale: V3(2, 0.1, 0.02),
                                   body: Body(mass: 5, restitution: 0.2, friction: 0.2, gravity: 0,
                                              angularVelocity: V3(0, 40, 0))))
            game.physicsThreads = threads
            return game
        }
        let first = try scene(threads: 1), again = try scene(threads: 1), threaded = try scene(threads: 4)
        for game in [first, again, threaded] { game.step(ticks: 3) }
        let fork = try first.fork()
        let reloaded = Game(terrain: false)
        try reloaded.load(try first.save())
        for game in [first, again, threaded, fork, reloaded] { game.step(ticks: 20) }
        let spin = Double(try XCTUnwrap(first.entities["far"]?.body?.angularVelocity).y)
        XCTAssertLessThan(spin, 39.9, "the scene never struck anything")
        let saved = try first.save()
        XCTAssertEqual(try again.save(), saved, "a second run differs")
        XCTAssertEqual(try fork.save(), saved, "a fork differs")
        XCTAssertEqual(try reloaded.save(), saved, "a reloaded game differs")
        XCTAssertEqual(try threaded.save(), saved, "four threads differ from one")
    }
}
