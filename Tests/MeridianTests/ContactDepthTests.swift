import XCTest
@testable import Meridian

/// No point of a contact patch may be reported deeper than its pair.
final class ContactDepthTests: XCTestCase {
    /// The deepest any pair of the mixed heap was found in its first 100
    /// ticks, while it is still falling in.
    private func deepest(without: Set<PhysicsChange>) throws -> Double {
        let (game, _) = try PhysicsBenchmark.shapes.build()
        game.physicsWorld.changes = PhysicsChanges(without: without)
        let probe = SweepProbe()
        game.physicsWorld.probe = probe
        for tick in 0..<100 {
            probe.tick = tick
            game.step()
        }
        return probe.overlaps.reduce(0) { max($0, $1.depth) }
    }

    /// A tumbling box met the leaning cap of a cylinder and one corner of
    /// the patch was reported 1.02 m deep, in a pair whose bodies are half
    /// a metre across. The position pass threw the cylinder 18 cm into the floor.
    func testNoPointOfAPatchIsDeeperThanTheBodiesAreThick() throws {
        XCTAssertLessThan(try deepest(without: []), 0.15)
    }

    /// The heap as it fell before any correction of this kind, and the same
    /// heap with this one alone in force.
    func testLeavingTheBoundOutReportsTheMetreDeepCornerAgain() throws {
        try skipUnlessRecordedHere()
        let all = Set(PhysicsChange.allCases)
        XCTAssertEqual(try deepest(without: all), 1.0169, accuracy: 0.001)
        XCTAssertLessThan(try deepest(without: all.subtracting([.depths])), 0.15)
    }

    /// Boxes and balls take another path and resting patches never reach
    /// the bound, so the scenes without mixed shapes are untouched by it.
    func testTheBoundLeavesAStackAndAPyramidAsTheyWere() throws {
        for scene in [PhysicsBenchmark.stack, .pyramid, .bridge] {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false).checksum,
                           try scene.run(ticks: 120, timed: false, without: [.depths]).checksum, scene.rawValue)
        }
    }
}
