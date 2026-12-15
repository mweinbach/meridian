import XCTest
@testable import Meridian

final class PhysicsBenchmarkTests: XCTestCase {
    func testEveryWorkloadRepeatsExactlyAndReportsItsSolverWork() throws {
        let ticks: [PhysicsBenchmark: Int] = [.stack: 90, .pyramid: 40, .chain: 180, .pile: 60, .shapes: 60, .landscape: 50, .scatter: 8,
                                              .bridge: 40, .ragdolls: 24, .cart: 60, .piles: 30, .mound: 40, .field: 12, .crowd: 24,
                                              .mill: 40, .rollers: 60, .sprung: 30, .loaded: 60]
        for scene in PhysicsBenchmark.allCases {
            let first = try scene.run(ticks: ticks[scene]!, timed: false)
            let again = try scene.run(ticks: ticks[scene]!, timed: true)
            XCTAssertEqual(first, again, scene.rawValue)
            XCTAssertEqual(first.checksum, again.checksum)
            XCTAssertNil(first.millisecondsPerTick)
            XCTAssertNotNil(again.millisecondsPerTick)
            XCTAssertEqual(first.bodies, [.stack: 10, .pyramid: 55, .chain: 20, .pile: 200, .shapes: 200, .landscape: 200, .scatter: 2500,
                                          .bridge: 36, .ragdolls: 88, .cart: 5, .piles: 600, .mound: 392, .field: 1601,
                                          .crowd: 352, .mill: 21, .rollers: 40, .sprung: 36, .loaded: 28][scene])
            XCTAssertGreaterThan(first.slices, 0)
            XCTAssertGreaterThan(first.rows, 0)
            // A push a contact still contests is iterated once more over, at most (`IslandSolver.settle`).
            XCTAssertLessThanOrEqual(first.velocityIterations, [.cart, .mill, .sprung].contains(scene) ? 48 : 24)
            XCTAssertLessThanOrEqual(first.positionIterations, 10)
            XCTAssertTrue(first.penetration.isFinite && first.penetration < 0.1, "\(scene) \(first.penetration)")
            XCTAssertTrue(first.kineticEnergy.isFinite && first.energyChange.isFinite)
            let cold = try scene.run(ticks: ticks[scene]!, warm: false, timed: false)
            XCTAssertEqual(cold.resumed, 0)
            // The figures are still falling at this length, and a joint in free fall carries no load to resume.
            // A crate lying flat bears on one of its five points, and the others have no load to resume.
            // Many of the bodies on springs touch nothing until they arrive.
            XCTAssertGreaterThan(first.resumed, scene == .ragdolls || scene == .crowd ? 0 : scene == .field ? 0.2 : scene == .sprung ? 0.4 : 0.5, scene.rawValue)
            // Crates set down on a floor end where they began whatever the first guess.
            if scene != .field { XCTAssertNotEqual(cold.checksum, first.checksum) }
        }
    }

    func testKeptLoadsSettleTheStackAndHoldTheChainTogether() throws {
        let stack = try PhysicsBenchmark.stack.run(ticks: 240, timed: false)
        let rest = try XCTUnwrap(stack.restTick)
        XCTAssertLessThan(rest, 120)
        XCTAssertEqual(stack.kineticEnergy, 0)
        XCTAssertEqual(stack.moving, 0)
        XCTAssertLessThan(stack.drift, 0.005)
        let coldStack = try PhysicsBenchmark.stack.run(ticks: 240, warm: false, timed: false)
        XCTAssertGreaterThan(coldStack.restTick ?? .max, rest)

        let pyramid = try PhysicsBenchmark.pyramid.run(ticks: 60, timed: false)
        XCTAssertNotNil(pyramid.restTick)
        XCTAssertLessThan(pyramid.drift, 0.001)

        let chain = try PhysicsBenchmark.chain.run(ticks: 600, timed: false)
        let coldChain = try PhysicsBenchmark.chain.run(ticks: 600, warm: false, timed: false)
        XCTAssertLessThan(chain.drift, 0.004)
        XCTAssertLessThan(chain.drift, 0.5 * coldChain.drift)
        // Rods do no work. What is missing was lost to the solver.
        XCTAssertLessThan(abs(chain.energyChange), abs(coldChain.energyChange))
    }

    func testBoundsTreeAndAxisSweepGiveTheSameRun() throws {
        for (scene, ticks) in [(PhysicsBenchmark.shapes, 45), (.scatter, 6)] {
            let chosen = try scene.run(ticks: ticks, timed: false)
            XCTAssertGreaterThan(chosen.rows, 0)
            for pairs in [PhysicsBenchmark.PairSearch.sweep, .tree] {
                XCTAssertEqual(try scene.run(ticks: ticks, timed: false, pairs: pairs), chosen, "\(scene) \(pairs)")
            }
        }
    }

    func testSettingsAreValidatedAndFewerIterationsDoLessWork() throws {
        XCTAssertThrowsError(try PhysicsBenchmark.stack.run(ticks: 0))
        XCTAssertThrowsError(try PhysicsBenchmark.stack.run(ticks: 3601))
        XCTAssertThrowsError(try PhysicsBenchmark.stack.run(physics: WorldPhysics(velocityIterations: 65), ticks: 10))
        let lean = try PhysicsBenchmark.stack.run(physics: WorldPhysics(velocityIterations: 8, positionIterations: 4),
                                                  ticks: 60, timed: false)
        XCTAssertLessThanOrEqual(lean.velocityIterations, 8)
        XCTAssertLessThanOrEqual(lean.positionIterations, 4)
    }
}
