import XCTest
@testable import Meridian

/// Two limbs flung into one another must not stop the clock. A turning
/// pair that closes where it already touches cuts a slice to nothing, and
/// used to cut every slice after it as well for as long as it went on
/// closing there, which the solver's rows at another point of the same
/// overlap could not prevent.
final class SweepStallTests: XCTestCase {
    func testAHeapOfFiguresKeepsFallingWhileItsLimbsMeet() throws {
        // Whether the limbs meet that way is a matter of how the heap falls.
        // They do in the one that falls without `rollingLoad`, `corners` and
        // `carried`, so the rule is held against that heap as well as the one
        // that falls now.
        for without in [Set<PhysicsChange>(), [.rollingLoad], [.rollingLoad, .corners], [.rollingLoad, .corners, .carried]] {
            let heap = try PhysicsBenchmark.ragdolls.run(ticks: 80, timed: false, without: without)
            // Four substeps a tick, and a cut for each blow.
            XCTAssertLessThan(heap.slices, 80 * 6)
            // With all sixteen corrections, doll6 finishes its downward drop
            // just after tick 80 (402 slices, 377 J at tick 80 -> 17 J at 90).
            let landed = without.isEmpty ? try PhysicsBenchmark.ragdolls.run(ticks: 90, timed: false) : heap
            XCTAssertLessThan(landed.kineticEnergy, 200, "it has landed")
        }
        try skipUnlessRecordedHere()
        // Left out, three pairs of limbs spend all sixty-four slices of each
        // of twenty-five ticks on nothing, and the heap is still coming down.
        let stalled = try PhysicsBenchmark.ragdolls.run(ticks: 80, timed: false, without: [.stalls, .rollingLoad, .corners, .carried, .slack, .rolled, .downslope, .stacked, .paired])
        XCTAssertGreaterThan(stalled.slices, 80 * 20)
        XCTAssertGreaterThan(stalled.kineticEnergy, 1000)
    }
}
