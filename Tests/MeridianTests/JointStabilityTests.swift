import XCTest
@testable import Meridian

/// Long chains and heavy loads on light links, the cases a row-by-row solver
/// stretches. `Game.jointError` is the measure throughout.
final class JointStabilityTests: XCTestCase {
    /// Twenty planks hung between two posts with a sag, joined by pins.
    static func bridge(_ game: Game, planks: Int = 20, mass: Float = 2) throws -> D3 {
        let length = 0.5
        var point = D3(0, 5, 0), last: String?
        for i in 0..<planks {
            let angle = -0.35 + 0.7 * (Double(i) + 0.5) / Double(planks)
            let along = D3(cos(angle), sin(angle), 0)
            var plank = Entity(id: "plank\(i)", position: point + along * (length / 2), scale: V3(Float(length), 0.06, 1),
                               body: Body(mass: mass, restitution: 0, gravity: 1))
            plank.orientation = Quaternion(axis: D3(0, 0, 1), angle: angle)
            try game.upsert(plank)
            try game.setBodyJoint(game.joint(.hinge, a: plank.id, b: last, anchor: point, axis: D3(0, 0, 1)), named: "pin\(i)")
            last = plank.id
            point += along * length
        }
        try game.setBodyJoint(game.joint(.hinge, a: last!, anchor: point, axis: D3(0, 0, 1)), named: "pin\(planks)")
        return point
    }

    func testTwentyPlankBridgeCarriesAHeavyLoad() throws {
        var errors = [Bool: Double]()
        for direct in [true, false] {
            let game = Game(terrain: false)
            game.physicsWorld.mechanism.direct = direct
            game.physicsWorld.mechanism.stiffness.enabled = direct
            let end = try Self.bridge(game)
            try game.upsert(Entity(id: "crate", position: D3(end.x / 2, 4.6, 0), scale: V3(0.8, 0.8, 0.8),
                                   body: Body(mass: 200, restitution: 0, friction: 0.8, gravity: 1)))
            var worst = 0.0
            for tick in 0..<600 {
                game.step()
                if tick >= 30 { worst = max(worst, game.jointError.linear) }
            }
            errors[direct] = worst
            guard direct else { continue }
            let crate = game.entities["crate"]!
            // The crate rides the sagging deck: it has not fallen through or been thrown off.
            XCTAssertEqual(crate.position.x, end.x / 2, accuracy: 0.6)
            XCTAssertGreaterThan(crate.position.y, 2.5)
            XCTAssertLessThan(crate.velocity.norm, 0.05)
            XCTAssertLessThan(worst, 0.002)
        }
        // Solving each mechanism's locks together is what holds it.
        XCTAssertLessThan(errors[true]! * 5, errors[false]!)
    }

    func testLightChainHoldsAWeightATenThousandTimesItsLinks() throws {
        let game = Game(terrain: false)
        var last: String?
        for i in 0..<12 {
            let end = i == 11
            let id = end ? "weight" : "link\(i)"
            try game.upsert(Entity(id: id, position: D3(0, 9.75 - 0.5 * Double(i), 0), scale: end ? V3(repeating: 0.4) : V3(0.05, 0.5, 0.05),
                                   body: Body(mass: end ? 500 : 0.05, restitution: 0, gravity: 1)))
            try game.setBodyJoint(game.joint(.ball, a: id, b: last, anchor: D3(0, 10 - 0.5 * Double(i), 0)), named: "ball\(i)")
            last = id
        }
        try game.applyImpulse(D3(400, 0, 150), to: "weight")
        var worst = 0.0, top = 0.0
        for _ in 0..<600 {
            game.step()
            worst = max(worst, game.jointError.linear)
            top = max(top, try XCTUnwrap(game.jointState(named: "ball0")).force)
        }
        XCTAssertLessThan(worst, 0.001)
        // The top link carries the whole weight, and more at the bottom of the swing.
        let weight = Double(500 + 11 * 0.05) * game.physics.gravity
        XCTAssertGreaterThan(top, weight)
        XCTAssertLessThan(top, 1.3 * weight)
        XCTAssertEqual((game.entities["weight"]!.position - D3(0, 10, 0)).norm, 5.75, accuracy: 0.005)
    }

    func testFortyLinkChainSwingsWithoutGainingEnergy() throws {
        let game = Game(terrain: false)
        var last: String?
        for i in 0..<40 {
            let id = "link\(i)"
            try game.upsert(Entity(id: id, position: D3(0.125 + 0.25 * Double(i), 20, 0), scale: V3(0.25, 0.05, 0.05),
                                   body: Body(mass: 0.5, restitution: 0, gravity: 1)))
            try game.setBodyJoint(game.joint(.ball, a: id, b: last, anchor: D3(0.25 * Double(i), 20, 0)), named: "ball\(i)")
            last = id
        }
        func energy() -> Double {
            game.entities.values.reduce(0) { sum, e in
                guard let body = e.body, body.kind == .dynamic else { return sum }
                let m = Double(body.mass), w = D3(body.angularVelocity ?? .zero)
                // Slender rods: turning energy about the two short axes dominates.
                let turning = 0.5 * m * 0.25 * 0.25 / 12 * w.norm * w.norm
                return sum + m * game.physics.gravity * e.position.y + 0.5 * m * e.velocity.norm * e.velocity.norm + turning
            }
        }
        let start = energy()
        var worst = 0.0, highest = start
        for _ in 0..<900 {
            game.step()
            worst = max(worst, game.jointError.linear)
            highest = max(highest, energy())
        }
        XCTAssertLessThan(worst, 0.001)
        XCTAssertLessThan(highest - start, 0.5)
        XCTAssertTrue(game.entities.values.allSatisfy { $0.position.inWorld && $0.velocity.norm < 40 })
    }

    func testStackOfWeldedBlocksStandsOnALightBase() throws {
        // Heavy on light through fixed joints and a contact with the floor.
        // The welds hold exactly. The floor contact is still solved row by
        // row against the light base alone, so the stack settles into the
        // floor by about a hundredth of a millimetre per unit of mass ratio.
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        var last: String?
        for i in 0..<6 {
            let id = "block\(i)"
            try game.upsert(Entity(id: id, position: D3(0, 0.25 + 0.5 * Double(i), 0), scale: V3(repeating: 0.5),
                                   body: Body(mass: i == 5 ? 30 : 0.3, restitution: 0, friction: 0.8, gravity: 1)))
            if let last {
                try game.setBodyJoint(game.joint(.fixed, a: id, b: last, anchor: D3(0, 0.5 * Double(i), 0)), named: "weld\(i)")
            }
            last = id
        }
        game.step(ticks: 600)
        XCTAssertLessThan(game.jointError.linear, 0.0005)
        XCTAssertLessThan(game.jointError.angular, 0.001)
        XCTAssertEqual(game.entities["block5"]!.position.y, 2.75, accuracy: 0.004)
        XCTAssertEqual(game.entities["block5"]!.position.x, 0, accuracy: 0.01)
    }
}
