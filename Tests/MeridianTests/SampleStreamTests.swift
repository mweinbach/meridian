#if canImport(AVFoundation)
import XCTest
@testable import Meridian

final class SampleStreamTests: XCTestCase {
    private func pull(_ stream: inout SampleStream, _ frames: Int) -> [Float] {
        var left = [Float](repeating: 9, count: frames), right = left
        XCTAssertTrue(stream.render(frames, &left, &right))
        return left
    }

    func testQueuedSamplesPlayInOrderAndRampOutWhenDrained() {
        var stream = SampleStream()
        var left = [Float](repeating: 0, count: 4), right = left
        XCTAssertFalse(stream.render(4, &left, &right), "an empty stream leaves the game's mix playing")
        stream.receive(.init(samples: (0..<8).flatMap { [Float($0), -Float($0)] }))
        XCTAssertEqual(pull(&stream, 3), [0, 1, 2])
        stream.receive(.init(drain: 4))
        XCTAssertEqual(pull(&stream, 6), [3, 4 * 0.75, 5 * 0.5, 6 * 0.25, 0, 0], "a pause ramps out and falls silent")

        // Samples queued after a drain in the same delivery play at full level.
        stream.receive(.init(samples: [1, 1, 2, 2, 3, 3]))
        stream.receive(.init(samples: [4, 4], drain: 1))
        XCTAssertEqual(pull(&stream, 3), [1, 4, 0])

        // A burst after a stall keeps only the newest frames.
        stream.receive(.init(samples: (0..<10).flatMap { [Float($0), 0] }, latest: 2))
        XCTAssertEqual(pull(&stream, 3), [8, 9, 0])
    }
}
#endif
