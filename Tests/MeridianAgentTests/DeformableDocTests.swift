import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/Deformables.md and checks what the prose claims.
final class DeformableDocTests: XCTestCase {
    private static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    private func number(_ value: JSON, _ path: String, file: StaticString = #filePath, line: UInt = #line) throws -> Double {
        try XCTUnwrap(value.at(path)?.number, path, file: file, line: line)
    }

    func testTheExamplesRunAsDocumentedAndMatchTheScript() throws {
        let text = try String(contentsOf: Self.repository.appendingPathComponent("Docs/Deformables.md"), encoding: .utf8)
        let session = try AgentSession(workspace: workspace)
        var blocks: [[JSON]] = [], commands = [String](), inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") {
                inBlock = line == "```jsonl"
                if inBlock { blocks.append([]) }
                continue
            }
            guard inBlock else { continue }
            commands.append(String(line))
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, "\(line)\n" + String(decoding: response.response.prefix(600), as: UTF8.self))
            blocks[blocks.count - 1].append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        XCTAssertEqual(blocks.map(\.count), [8, 8, 10, 15, 12, 10, 12, 11])
        let script = try String(contentsOf: Self.repository.appendingPathComponent("Examples/Deformables.jsonl"), encoding: .utf8)
        XCTAssertEqual(script.split(separator: "\n").map(String.init), commands, "the example script is the document's commands")

        // The cover drapes over the ball and keeps its area.
        let cover = blocks[0][7]
        XCTAssertEqual(try number(cover, "/state/particles"), 441)
        XCTAssertEqual(try number(cover, "/state/high/1"), 1.21, accuracy: 0.005)
        XCTAssertEqual(try number(cover, "/state/low/1"), 0.12, accuracy: 0.01)
        XCTAssertEqual(try number(cover, "/state/area"), 4.012, accuracy: 0.002)
        XCTAssertLessThan(try number(cover, "/state/maxStrain"), 0.05)

        // The flag is held along the pole and flies in the wind.
        let flag = blocks[1][6]
        XCTAssertEqual(try number(flag, "/state/pinned"), 13)
        XCTAssertEqual(try number(flag, "/state/high/0") - 3, 1.47, accuracy: 0.01)
        XCTAssertEqual(try number(flag, "/state/peakSpeed"), 4.6, accuracy: 0.05)
        XCTAssertEqual(try number(flag, "/state/area"), 1.5, accuracy: 0.0015)

        // The crate swings on a line that keeps its length; the cable starts hanging.
        let rope = blocks[2], crate = rope[4]
        let out = [try number(crate, "/0") + 5, try number(crate, "/1") - 3, try number(crate, "/2") - 2]
        XCTAssertEqual(out.reduce(0) { $0 + $1 * $1 }.squareRoot(), 2.003, accuracy: 0.001)
        XCTAssertEqual(try number(rope[5], "/state/length"), 2.006, accuracy: 0.001)
        XCTAssertEqual(try number(rope[5], "/state/peakSpeed"), 6.3, accuracy: 0.2)
        XCTAssertEqual(try number(rope[5], "/state/attached"), 1)
        XCTAssertEqual(try number(rope[8], "/state/length"), 3.6, accuracy: 0.002)
        XCTAssertEqual(try number(rope[8], "/state/low/1"), 1.01, accuracy: 0.005)
        XCTAssertLessThan(try number(rope[8], "/state/maxStrain"), 0.001)

        // The jelly squashes, recovers and sleeps; the cushion holds the slab.
        let soft = blocks[3]
        XCTAssertEqual(try number(soft[4], "/state/particles"), 56)
        XCTAssertEqual(try number(soft[4], "/state/mass"), 590, accuracy: 3)
        XCTAssertEqual(try number(soft[4], "/state/restVolume"), 1.4807, accuracy: 0.0001)
        let squash = soft[6], jelly = soft[9]
        XCTAssertEqual(try number(squash, "/state/particles"), 482)
        XCTAssertEqual(try number(squash, "/state/high/1") - number(squash, "/state/low/1"), 1.82, accuracy: 0.01)
        XCTAssertEqual(try number(squash, "/state/high/0") - number(squash, "/state/low/0"), 2.02, accuracy: 0.01)
        XCTAssertEqual(try number(squash, "/state/volume") / number(squash, "/state/restVolume"), 0.999, accuracy: 0.0005)
        XCTAssertEqual(try number(squash, "/state/restVolume"), 4.122, accuracy: 0.001)
        XCTAssertEqual(try jelly.at("/state/atRest"), .bool(true))
        XCTAssertEqual(try number(jelly, "/state/high/1") - number(jelly, "/state/low/1"), 1.93, accuracy: 0.01)
        XCTAssertEqual(try number(jelly, "/state/volume") / number(jelly, "/state/restVolume"), 1, accuracy: 0.0002)
        XCTAssertEqual(try number(soft[10], "/state/volume"), 1.4803, accuracy: 0.0002)
        XCTAssertLessThan(try number(soft[10], "/state/peakSpeed"), 0.02, "the cushion is still under the slab")
        XCTAssertEqual(try XCTUnwrap(soft[11].number), 0.908, accuracy: 0.001)
        // With the wind gone the cable hangs in its plane again, and the flag along the pole.
        XCTAssertEqual(try number(soft[12], "/state/low/1"), 1.01, accuracy: 0.01)
        XCTAssertLessThan(try number(soft[12], "/state/maxStrain"), 0.005)
        XCTAssertEqual(try soft[12].at("/state/atRest"), .bool(true))
        XCTAssertLessThan(try number(soft[13], "/state/peakSpeed"), 0.02)
        XCTAssertEqual(try soft[14].at("/state/atRest"), .bool(false))
        XCTAssertLessThan(try number(soft[14], "/state/high/0") - 3, 0.5)

        // Deformables v2: mass-independent compliance, inter-deformable drape, plasticity, tearing.
        XCTAssertEqual(try number(blocks[4][10], "/state/high/1"), 0.573, accuracy: 0.005)
        XCTAssertEqual(try number(blocks[4][11], "/state/high/1"), 0.573, accuracy: 0.005)
        XCTAssertEqual(try number(blocks[5][8], "/state/high/1"), 1.196, accuracy: 0.005)
        XCTAssertEqual(try number(blocks[5][9], "/state/high/1"), 1.175, accuracy: 0.005)
        XCTAssertEqual(try number(blocks[6][11], "/state/high/1"), 0.511, accuracy: 0.005)
        XCTAssertEqual(try number(blocks[6][11], "/state/maxPlasticStrain"), 0.456, accuracy: 0.005)
        XCTAssertEqual(try blocks[6][11].at("/state/atRest"), .bool(true))
        XCTAssertEqual(try number(blocks[7][9], "/state/tornCount"), 1)
        let curtain = blocks[7][10]
        XCTAssertEqual(try number(curtain, "/state/tornCount"), 49)
        XCTAssertEqual(try number(curtain, "/state/particles"), 338)
        XCTAssertEqual(try number(curtain, "/state/mass"), 1.728, accuracy: 0.001)
        let shot = try XCTUnwrap(session.game.entities["shot"])
        XCTAssertLessThan(shot.position.z, try number(curtain, "/state/low/2"))
    }
}
