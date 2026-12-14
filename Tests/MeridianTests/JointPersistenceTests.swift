import XCTest
@testable import Meridian

/// Joints replay bit for bit, fork and save mid-motion, and leave a scene
/// that does not use them exactly as it was saved before they existed.
final class JointPersistenceTests: XCTestCase {
    /// One of everything: a chain with a heavy end, a geared motor, a sprung
    /// slider with a soft stop, a cone with a drive, friction, a weld that a
    /// falling crate breaks, and a pulley.
    static func machine() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(40, 1, 40), solid: true))
        var last: String?
        for i in 0..<6 {
            let id = "link\(i)"
            try game.upsert(jointBox(id, D3(0.25 + 0.5 * Double(i), 6, 0), size: V3(0.5, 0.08, 0.08), mass: i == 5 ? 20 : 0.4, gravity: 1))
            try game.setBodyJoint(game.joint(.ball, a: id, b: last, anchor: D3(0.5 * Double(i), 6, 0)), named: "ball\(i)")
            last = id
        }
        try game.upsert(jointBox("small", D3(-3, 2, 0), size: V3(0.2, 0.4, 0.4), gravity: 1))
        try game.upsert(jointBox("large", D3(-3, 2, 0.8), size: V3(0.2, 0.8, 0.8), mass: 3, gravity: 1))
        var axle = try game.joint(.hinge, a: "small", anchor: D3(-3, 2, 0))
        axle.angular[0].motor = Joint.Motor(velocity: 4, maxForce: 6)
        try game.setBodyJoint(axle, named: "axleA")
        var second = try game.joint(.hinge, a: "large", anchor: D3(-3, 2, 0.8))
        second.angular[0].friction = 0.2
        try game.setBodyJoint(second, named: "axleB")
        try game.setCoupling(JointCoupling(a: "axleA", b: "axleB", ratio: 2), named: "mesh")

        try game.upsert(jointBox("piston", D3(3, 1, 3), size: V3(0.3, 0.3, 0.3), mass: 2, gravity: 1))
        var rail = try game.joint(.slider, a: "piston", anchor: D3(3, 1, 3), axis: D3(0, 1, 0))
        rail.linear[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: -0.3, upper: 0.5, stiffness: 900, damping: 20),
                                    spring: Joint.Spring(target: 0.2, frequency: 3, dampingRatio: 0.2))
        try game.setBodyJoint(rail, named: "rail")

        try game.upsert(jointBox("post", D3(-2, 0.5, -3), size: V3(0.3, 1, 0.3), mass: 8, gravity: 1))
        try game.upsert(jointBox("arm", D3(-2, 1.4, -3), size: V3(0.2, 0.8, 0.2), mass: 1, gravity: 1))
        var shoulder = try game.joint(.coneTwist, a: "arm", b: "post", anchor: D3(-2, 1, -3), axis: D3(0, 1, 0))
        shoulder.drive = Joint.OrientationDrive(target: Quaternion(axis: D3(0, 0, 1), angle: 0.5),
                                                spring: Joint.Spring(frequency: 4, dampingRatio: 0.7, maxForce: 30))
        try game.setBodyJoint(shoulder, named: "shoulder")

        try game.upsert(jointBox("shelf", D3(5, 2, -2), size: V3(1.2, 0.1, 0.6), mass: 1, gravity: 1))
        try game.setBodyJoint(Joint(.fixed, a: "shelf", frameB: Joint.Frame(position: D3(5, 2, -2)), breakForce: 150), named: "bracket")
        try game.upsert(jointBox("crate", D3(5.2, 3.5, -2), size: V3(0.4, 0.4, 0.4), mass: 6, gravity: 1))

        try game.upsert(jointBox("heavy", D3(8, 4, 0), size: V3(repeating: 0.3), mass: 3, gravity: 1))
        try game.upsert(jointBox("light", D3(9, 4, 0), size: V3(repeating: 0.3), mass: 1, gravity: 1))
        try game.setBodyJoint(game.joint(.slider, a: "heavy", anchor: D3(8, 4, 0), axis: D3(0, -1, 0)), named: "left")
        try game.setBodyJoint(game.joint(.slider, a: "light", anchor: D3(9, 4, 0), axis: D3(0, -1, 0)), named: "right")
        try game.setCoupling(JointCoupling(.pulley, a: "left", axisA: "x", b: "right", axisB: "x", length: 0.4), named: "cord")
        return game
    }

    func testTwoRunsAreBitIdenticalAndTheMachineDoesWhatItShould() throws {
        let a = try Self.machine(), b = try Self.machine()
        var broke = [Int]()
        for tick in 1...240 {
            a.step()
            b.step()
            if a.brokenJoints == ["bracket"] { broke.append(tick) }
            if tick % 40 == 0 { XCTAssertEqual(try a.save(), try b.save(), "tick \(tick)") }
        }
        XCTAssertEqual(broke.count, 1)
        XCTAssertNil(a.bodyJoints["bracket"])
        XCTAssertEqual(try XCTUnwrap(a.jointState(named: "axleA")).axes[3].rate, 4, accuracy: 1e-3)
        XCTAssertLessThan(a.jointError.linear, 0.001)
    }

    func testForkContinuesIdentically() throws {
        let game = try Self.machine()
        game.step(ticks: 45)
        let fork = try game.fork()
        game.step(ticks: 120)
        fork.step(ticks: 120)
        XCTAssertEqual(try game.save(), try fork.save())
    }

    func testSaveAndLoadMidMotionContinueIdentically() throws {
        for ticks in [1, 45, 110] {
            let game = try Self.machine()
            game.step(ticks: ticks)
            let saved = try game.save()
            let copy = Game(terrain: false)
            try copy.load(saved)
            XCTAssertEqual(copy.bodyJoints, game.bodyJoints)
            XCTAssertEqual(copy.couplings, game.couplings)
            XCTAssertEqual(try copy.save(), saved)
            game.step(ticks: 90)
            copy.step(ticks: 90)
            XCTAssertEqual(try game.save(), try copy.save(), "saved at tick \(ticks)")
        }
    }

    func testSceneWithoutJointsSavesNoNewFields() throws {
        let game = try DistanceJointGoldenTests.scene()
        game.step(ticks: 30)
        let text = String(decoding: try game.save(), as: UTF8.self)
        for key in ["bodyJoints", "couplings", "ragdolls"] { XCTAssertFalse(text.contains("\"\(key)\""), key) }
        // Adding and removing a joint leaves no trace either.
        try game.setBodyJoint(game.joint(.ball, a: "left", anchor: D3(-3, 2, -2)), named: "temporary")
        XCTAssertTrue(String(decoding: try game.save(), as: UTF8.self).contains("\"bodyJoints\""))
        try game.setBodyJoint(nil, named: "temporary")
        XCTAssertEqual(String(decoding: try game.save(), as: UTF8.self), text)
    }

    func testPlainJointSavesOnlyWhatDiffersFromItsKind() throws {
        var hinge = Joint(.hinge, a: "door", b: "frame", frameA: Joint.Frame(position: D3(0.5, 0, 0)))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(String(decoding: try encoder.encode(hinge), as: UTF8.self),
                       #"{"a":"door","b":"frame","frameA":{"position":[0.5,0,0]},"kind":"hinge"}"#)
        hinge.angular[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: 0, upper: 1.5), friction: 0.1)
        hinge.breakTorque = 40
        let data = try encoder.encode(hinge)
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       #"{"a":"door","angular":{"twist":{"friction":0.1,"limit":{"lower":0,"upper":1.5},"motion":"limited"}},"b":"frame","breakTorque":40,"frameA":{"position":[0.5,0,0]},"kind":"hinge"}"#)
        XCTAssertEqual(try JSONDecoder().decode(Joint.self, from: data), hinge)
    }

    func testLoadRejectsBrokenJointRecords() throws {
        let game = try Self.machine()
        game.step(ticks: 3)
        let saved = try JSONSerialization.jsonObject(with: game.save()) as! [String: Any]
        func load(_ change: (inout [String: Any]) -> Void) -> String {
            var scene = saved
            change(&scene)
            do { try Game(terrain: false).load(JSONSerialization.data(withJSONObject: scene)) } catch { return "\(error)" }
            return "loaded"
        }
        func edit(_ scene: inout [String: Any], _ group: String, _ name: String, _ change: (inout [String: Any]) -> Void) {
            var table = scene[group] as! [String: Any]
            var record = table[name] as! [String: Any]
            change(&record)
            table[name] = record
            scene[group] = table
        }
        XCTAssertEqual(load { _ in }, "loaded")
        XCTAssertEqual(load { edit(&$0, "bodyJoints", "rail", { $0["a"] = "nobody" }) }, "Joint rail: no entity named nobody")
        XCTAssertEqual(load { edit(&$0, "bodyJoints", "axleA", { $0["b"] = "small" }) }, "Joint axleA: connects small to itself")
        XCTAssertEqual(load { edit(&$0, "bodyJoints", "bracket", { $0["breakForce"] = -1.0 }) },
                       "Joint bracket: breakForce and breakTorque are 0.0001...1e15")
        XCTAssertEqual(load { edit(&$0, "couplings", "mesh", { $0["b"] = "gone" }) }, "Coupling mesh: no joint named gone")
        XCTAssertEqual(load { scene in
            var joints = scene["joints"] as? [String: Any] ?? [:]
            joints["rail"] = ["a": "piston", "length": 1.0]
            scene["joints"] = joints
        }, "Joint rail: a distance joint already has this name")
        XCTAssertNotEqual(load { edit(&$0, "bodyJoints", "rail", { $0["kind"] = "zipper" }) }, "loaded")
        // Loads kept for a joint that is no longer there are refused with the rest of the cache.
        XCTAssertNotEqual(load { scene in
            var joints = scene["bodyJoints"] as! [String: Any]
            joints["ball3"] = nil
            scene["bodyJoints"] = joints
        }, "loaded")
    }

    func testEntitiesHeldByJointsCannotBeRemovedOrMadeStatic() throws {
        let game = try Self.machine()
        XCTAssertFalse(game.remove("piston"))
        XCTAssertThrowsError(try game.upsert(Entity(id: "piston", position: D3(3, 1, 3), solid: false)))
        try game.setBodyJoint(nil, named: "rail")
        XCTAssertTrue(game.remove("piston"))
    }
}
