import XCTest
@testable import Meridian

/// The jointed benchmark scenes do what their descriptions say.
final class JointBenchmarkTests: XCTestCase {
    func testBridgeHoldsItsCratesAndTheBlockSolveKeepsItTogether() throws {
        let block = try PhysicsBenchmark.bridge.run(ticks: 240, timed: false)
        let rows = try PhysicsBenchmark.bridge.run(ticks: 240, timed: false, direct: false)
        XCTAssertLessThan(block.drift, 0.0005)
        XCTAssertLessThan(block.drift, 0.1 * rows.drift)
        XCTAssertNil(block.restTick)

        let game = try PhysicsBenchmark.bridge.build().game
        game.step(ticks: 240)
        for n in 0..<6 {
            let crate = try XCTUnwrap(game.entities["crate\(n)"])
            XCTAssertGreaterThan(crate.position.y, 4, crate.id)
            XCTAssertLessThan(crate.velocity.norm, 0.5, crate.id)
        }
    }

    func testCartDrivesUprightOnItsSuspensionAndSteers() throws {
        let game = try PhysicsBenchmark.cart.build().game
        let start = try XCTUnwrap(game.entities["chassis"]).position
        var worst = 0.0, lean = 1.0
        for _ in 0..<300 {
            game.step()
            worst = max(worst, game.jointError.linear)
            lean = min(lean, game.entities["chassis"]!.rotation.rotate(D3(0, 1, 0)).y)
        }
        let chassis = try XCTUnwrap(game.entities["chassis"])
        XCTAssertGreaterThan((chassis.position - start).norm, 12)
        XCTAssertEqual(chassis.velocity.norm, 4, accuracy: 1)
        XCTAssertGreaterThan(lean, 0.9)
        XCTAssertLessThan(worst, 0.0005)
        // The rear wheels run near their motor's speed, the inner one slower
        // in the curve, and the front wheels hold their steering angle.
        let rear = try XCTUnwrap(game.jointState(named: "rearLAxle")), front = try XCTUnwrap(game.jointState(named: "frontLAxle"))
        XCTAssertEqual(rear.axes[3].rate, 4 / 0.35, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(game.jointState(named: "rearRAxle")).axes[3].rate, 4 / 0.35, accuracy: 1.5)
        XCTAssertEqual(front.axes[4].value, 0.12, accuracy: 0.02)
        XCTAssertLessThan(abs(front.axes[1].value), 0.2)
        // Steering turns it: the heading has left +Z towards +X.
        XCTAssertGreaterThan(chassis.rotation.rotate(D3(0, 0, 1)).x, 0.2)
    }

    func testTwoLimpFiguresComeToRestOnTheFloor() throws {
        let game = Game(seed: 7, terrain: false)
        try PhysicsBenchmark.figures(game, count: 2)
        let ids = game.entities.keys.filter { game.entities[$0]?.body?.kind == .dynamic }.sorted()
        XCTAssertEqual(ids.count, 22)
        var worst = 0.0, slices = 0
        for _ in 0..<300 {
            game.step()
            worst = max(worst, game.jointError.linear)
            slices = max(slices, game.physicsWorld.work.slices)
        }
        XCTAssertLessThan(worst, 0.002)
        XCTAssertLessThan(slices, 40)
        var energy = 0.0
        for id in ids {
            let body = game.entities[id]!
            energy += 0.5 * Double(body.body!.mass) * body.velocity.projected(on: body.velocity)
            XCTAssertGreaterThan(body.position.y, 0, id)
            XCTAssertLessThan(body.position.y, 1, id)
        }
        XCTAssertLessThan(energy, 0.05)
    }

    func testFiguresKeepBoxLimbsUnlessCapsulesAreAskedFor() throws {
        try skipUnlessRecordedHere()
        let boxed = try PhysicsBenchmark.ragdolls.build().game, round = try PhysicsBenchmark.ragdolls.build(capsuleLimbs: true).game
        for limb in ["armL", "forearmR", "thighL", "shinR"] {
            XCTAssertEqual(boxed.entities["doll0." + limb]?.body?.shape, .box, limb)
            XCTAssertEqual(round.entities["doll0." + limb]?.body?.shape, .capsule, limb)
        }
        for other in ["pelvis", "torso"] { XCTAssertEqual(round.entities["doll5." + other]?.body?.shape, .box, other) }
        XCTAssertEqual(round.entities["doll5.head"]?.body?.shape, .sphere)
        XCTAssertEqual(try PhysicsBenchmark.crowd.build(capsuleLimbs: true).game.entities["doll31.shinL"]?.body?.shape, .capsule)
        // The figures as they were first measured: the checksum the box limbs gave before capsules
        // existed, which they still give when turning is not followed and the corrections made since are left out.
        let all = Set(PhysicsChange.allCases)
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, turning: false, without: all).checksum, "bb3a0ee93e6359e")
        // Limbs flung onto one another turn fast, and are stopped where they touch.
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: all).checksum, "4161b94bcbd5dc69")
        // Their heads are balls, which friction now keeps from spinning in place and whose patch grows with
        // the load, the locks of each joint answer its stops and its friction at once, two limbs that
        // meet no longer stop the clock, and a limb that lands on one corner is kept from spinning there.
        let plain = try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false)
        XCTAssertEqual(plain.checksum, "5fdbcf6cbb92eedc")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.paired]).checksum, "ce3eec5b84835cd5")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.stacked, .paired]).checksum, "ce3eec5b84835cd5")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.downslope, .stacked, .paired]).checksum, "ce3eec5b84835cd5")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.rolled, .downslope, .stacked, .paired]).checksum, "ce3eec5b84835cd5")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.slack, .rolled, .downslope, .stacked, .paired]).checksum, "ce3eec5b84835cd5")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.carried, .slack, .rolled, .downslope, .stacked, .paired]).checksum, "f623ae04071576df")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.shared, .meshCorners, .paired]).checksum, "a318051d050c31c0")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.shared, .meshCorners, .stacked, .paired]).checksum, "58a7e60c9a27c506")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.shared, .meshCorners, .carried, .slack, .rolled, .downslope, .stacked, .paired]).checksum, "d15e248a097b314b")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.rollingLoad, .paired]).checksum, "5614659cd67a0a3e")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.rollingLoad, .shared, .meshCorners, .paired]).checksum, "2724d2eff9251a29")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.rollingLoad, .shared, .meshCorners, .carried, .slack, .rolled, .downslope, .stacked, .paired]).checksum, "3d5dcea0fc58692")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.corners, .paired]).checksum, "4243d899495dd0c8")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 120, timed: false, without: [.rollingLoad, .corners, .paired]).checksum,
                       "72a2d4db98d473ae")
        // At two seconds the heap is still falling in and overlaps by millimetres whatever the limbs
        // are, so the capsules are judged a little later, once it lies.
        let capsules = try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true)
        XCTAssertEqual(capsules.checksum, "502f002a22763217")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.paired]).checksum, "485ec27a384d008e")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.stacked, .paired]).checksum, "485ec27a384d008e")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.downslope, .stacked, .paired]).checksum, "485ec27a384d008e")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.rolled, .downslope, .stacked, .paired]).checksum, "485ec27a384d008e")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.slack, .rolled, .downslope, .stacked, .paired]).checksum, "485ec27a384d008e")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.carried, .slack, .rolled, .downslope, .stacked, .paired]).checksum, "59e49397568cd508")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.shared, .meshCorners, .paired]).checksum, "dc908a49cc9a8a35")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.shared, .meshCorners, .carried, .slack, .rolled, .downslope, .stacked, .paired]).checksum, "6870cdf9b8889cc6")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.rollingLoad, .paired]).checksum, "240594eda5038faf")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.rollingLoad, .shared, .meshCorners, .paired]).checksum, "5c485d5cee421c45")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.rollingLoad, .shared, .meshCorners, .carried, .slack, .rolled, .downslope, .stacked, .paired]).checksum, "91dc475c65f115ec")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.corners, .paired]).checksum, "478bf316d262a5cc")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.corners, .stacked, .paired]).checksum, "478bf316d262a5cc")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.corners, .downslope, .stacked, .paired]).checksum, "478bf316d262a5cc")
        XCTAssertEqual(try PhysicsBenchmark.ragdolls.run(ticks: 160, timed: false, capsuleLimbs: true, without: [.corners, .rolled, .downslope, .stacked, .paired]).checksum, "f60d5479268dde3e")
        XCTAssertLessThan(capsules.drift, 0.002)
        XCTAssertLessThan(capsules.penetration, 0.002)
        // Scenes without figures are not touched by the option.
        XCTAssertEqual(try PhysicsBenchmark.chain.run(ticks: 20, timed: false, capsuleLimbs: true).checksum,
                       try PhysicsBenchmark.chain.run(ticks: 20, timed: false).checksum)
    }
}
