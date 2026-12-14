import XCTest
@testable import Meridian

/// Two limbs flung into one another must not stop the clock. A turning
/// pair that closes where it already touches cuts a slice to nothing, and
/// used to cut every slice after it as well for as long as it went on
/// closing there, which the solver's rows at another point of the same
/// overlap could not prevent.
final class SweepStallTests: XCTestCase {
    func testAHeapOfFiguresKeepsFallingWhileItsLimbsMeet() throws {
        let heap = try PhysicsBenchmark.ragdolls.run(ticks: 80, timed: false)
        // Four substeps a tick, and a cut for each blow.
        XCTAssertLessThan(heap.slices, 80 * 6)
        XCTAssertLessThan(heap.kineticEnergy, 200, "it has landed")
        // Left out, three pairs of limbs spend all sixty-four slices of each
        // of twenty-five ticks on nothing, and the heap is still coming down.
        let stalled = try PhysicsBenchmark.ragdolls.run(ticks: 80, timed: false, without: [.stalls])
        XCTAssertGreaterThan(stalled.slices, 80 * 20)
        XCTAssertGreaterThan(stalled.kineticEnergy, 1000)
    }
}
