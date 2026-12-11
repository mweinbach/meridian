import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class SoundLevelsTests: XCTestCase {
    private func measure(_ samples: [Float]) -> SoundLevels {
        SoundLevels(preview: GameSound.wave(samples), frames: samples.count / 2)
    }

    func testSilenceAndStereoCancellationAreDistinctAndJSONSafe() throws {
        let quiet = measure([Float](repeating: 0, count: 4800))
        XCTAssertTrue(quiet.silent)
        XCTAssertNil(quiet.samplePeakdBFS)
        XCTAssertNil(quiet.loudestWindow)
        XCTAssertNil(quiet.correlation)
        XCTAssertNoThrow(try JSONEncoder().encode(quiet))
        let cancelled = measure([0.5, -0.5, -0.5, 0.5])
        XCTAssertFalse(cancelled.silent)
        XCTAssertEqual(cancelled.correlation, -1)
        XCTAssertNil(cancelled.monoRMSdBFS)
        XCTAssertNil(cancelled.loudestWindow)
        XCTAssertEqual(try XCTUnwrap(cancelled.leftRMSdBFS), -6.0206, accuracy: 0.0001)
        let rails = measure([-1, 0, 1, 0])
        XCTAssertEqual(rails.fullScaleSamples, 2)
        XCTAssertEqual(rails.samplePeakdBFS, 0)
        XCTAssertNil(rails.rightRMSdBFS)
        XCTAssertNil(rails.correlation)
        XCTAssertEqual(try XCTUnwrap(rails.loudestWindow).durationSeconds, 2.0 / 48_000)
    }

    func testQuarterSecondUsesEarliestLoudestGridWindowAndKeepsTailInRMS() throws {
        // Two equally loud regions separated by 50 ms and followed by
        // a partial window. Unequal channels test the mono fold.
        let total = 36_154
        var samples = [Float](repeating: 0, count: 2 * total)
        for start in [7200, 21600] {
            for i in start..<(start+12_000) {
                samples[2*i] = 0.75
                samples[2*i+1] = 0.25
            }
        }
        samples[2*total-2] = -1
        let levels = measure(samples)
        let w = try XCTUnwrap(levels.loudestWindow)
        XCTAssertEqual(w.startSeconds, 0.15)
        XCTAssertEqual(w.durationSeconds, 0.25)
        XCTAssertEqual(w.monoRMSdBFS, -6.0206, accuracy: 0.0001)
        let expected = 10 * log10(0.25 * 24001 / Double(total))
        XCTAssertEqual(try XCTUnwrap(levels.monoRMSdBFS), expected, accuracy: 1e-9)
        XCTAssertEqual(levels.fullScaleSamples, 1)
        XCTAssertEqual(try XCTUnwrap(levels.samplePeakdBFS), 0)
    }

    func testMCPReturnsSpatialLevelsEvenWithMediaDisabled() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        session.game = Game(terrain: false)
        session.game.camera = Camera(position: .zero)
        let clip = try AudioClip(sampleRate: 48_000, frames: [V2(repeating: 0.125)])
        session.game.register(sound: clip, as: "probe")
        let source = SoundEmitter(clip: "probe", gain: 0.3, maxDistance: 12, occlusion: false)
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        func sound(_ p: D3) throws -> JSON {
            try session.game.upsert(Entity(id: "test", position: p, audio: source))
            let request = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"sound","arguments":{"includeMedia":false,"seconds":0.2,"path":"meter.wav"}}}"#
            let result = try XCTUnwrap(server.execute(Data(request.utf8)))
            let response = try JSONDecoder().decode(JSON.self, from: result)
            XCTAssertEqual(try response.at("/result/isError"), .bool(false))
            XCTAssertNil(try response.at("/result/content/1"))
            guard case .string(let text) = try response.at("/result/content/0/text") else {
                XCTFail("Missing text response")
                return .null
            }
            let record = try JSONDecoder().decode(JSON.self, from: Data(text.utf8))
            let wave = try Data(contentsOf: root.appendingPathComponent("meter.wav"))
            let expected = SoundLevels(preview: wave, frames: 9600)
            let levels = try XCTUnwrap(record.at("/result/levels"))
            XCTAssertEqual(levels, try JSONDecoder().decode(JSON.self, from: JSONEncoder().encode(expected)))
            return levels
        }
        let near = try sound(D3(1,0,-1))
        let far = try sound(D3(2,0,-2))
        let right = try XCTUnwrap(near.at("/rightRMSdBFS")?.number)
        let left = try XCTUnwrap(near.at("/leftRMSdBFS")?.number)
        XCTAssertGreaterThan(right, left + 6)
        XCTAssertEqual(right - (try XCTUnwrap(far.at("/rightRMSdBFS")?.number)), 6.02, accuracy: 0.08)
        let other = try sound(D3(-1,0,-1))
        XCTAssertEqual(try XCTUnwrap(other.at("/leftRMSdBFS")?.number), right, accuracy: 0.001)
        XCTAssertEqual(try sound(D3(0,0,-18)).at("/silent"), .bool(true))
        XCTAssertEqual(session.game.tick, 0)
    }
}
